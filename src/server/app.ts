import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import express, { type Express, type Request, type Response, type NextFunction } from 'express';
import { NavigationSyncStateMachine } from '../domain/nav-state-machine.js';
import { PresencePowerEvaluator } from '../domain/power-presence.js';
import { TelemetrySessionAggregator, computeBatteryHealthSnapshot } from '../domain/analytics-engine.js';
import {
  AppleIapVerifyAdapter,
  MEMBERSHIP_PLANS,
  MembershipService,
  WeChatPayV3Adapter,
} from '../domain/membership-service.js';
import {
  InMemoryAppDataStore,
  type AppDataStore,
} from './firestore-store.js';
import {
  mintSpareCockpitCustomToken,
  verifyFirebaseIdToken,
  type VerifiedCaller,
} from './firebase-admin.js';
import {
  VehicleTelemetrySimulator,
  applyRemoteVehicleCommand,
  buildTeslaOAuthAuthorizeUrl,
  buildVirtualKeyPairingUrl,
  createInitialVehicleTick,
  getTeslaPublicKeyPem,
  type SimulatorScenario,
} from './tesla-fleet-adapter.js';
import { CockpitWsHub } from './ws-hub.js';
import type {
  CoordMode,
  DeviceRole,
  PlanId,
  TariffConfig,
  TelemetryTick,
  TeslaRegion,
  VehicleRecord,
  WsServerFrame,
} from '../shared/types.js';

export { InMemoryAppDataStore };

export interface AppDependencies {
  dataStore: AppDataStore;
  nowFn?: () => number;
  verifyToken?: (token: string) => Promise<VerifiedCaller>;
  mintCustomToken?: (
    uid: string,
    claims: { deviceRole: DeviceRole; deviceId: string; vehicleId: string },
  ) => Promise<string>;
}

interface VehicleRuntimeEngine {
  navSm: NavigationSyncStateMachine;
  powerEval: PresencePowerEvaluator;
  analytics: TelemetrySessionAggregator;
}

export function createServerApp(deps: AppDependencies): {
  app: Express;
  httpServer: http.Server;
  wsHub: CockpitWsHub;
} {
  const nowFn = deps.nowFn ?? (() => Date.now());
  const verifyToken = deps.verifyToken ?? verifyFirebaseIdToken;
  const mintToken = deps.mintCustomToken ?? mintSpareCockpitCustomToken;
  const membership = new MembershipService(deps.dataStore);
  const simulator = new VehicleTelemetrySimulator();
  const appleIap = new AppleIapVerifyAdapter();
  const wechatPay = new WeChatPayV3Adapter();

  const engines = new Map<string, VehicleRuntimeEngine>();
  function getEngine(vehicleId: string): VehicleRuntimeEngine {
    let eng = engines.get(vehicleId);
    if (!eng) {
      eng = {
        navSm: new NavigationSyncStateMachine(),
        powerEval: new PresencePowerEvaluator(),
        analytics: new TelemetrySessionAggregator(),
      };
      engines.set(vehicleId, eng);
    }
    return eng;
  }

  const app = express();
  app.use(express.json({ limit: '1mb' }));

  const httpServer = http.createServer(app);

  const wsHub = new CockpitWsHub(httpServer, {
    verifyToken,
    buildInitialSnapshot: async (uid, vehicleId, role) => {
      const vehicle = await deps.dataStore.getVehicle(vehicleId);
      if (!vehicle || vehicle.ownerId !== uid) {
        throw new Error('VEHICLE_ACCESS_DENIED');
      }
      const nowMs = nowFn();
      const entitlement = await membership.evaluateEntitlement(uid, nowMs);
      const eng = getEngine(vehicleId);
      const navSnap = eng.navSm.getSnapshot();
      const frames: WsServerFrame[] = [
        {
          type: 'SNAPSHOT',
          vehicle,
          navMode: entitlement.cockpitNavAllowed ? navSnap.mode : 'IDLE_CRUISE',
          activeDestination: entitlement.cockpitNavAllowed ? navSnap.active : null,
          powerState: eng.powerEval.getState(),
          entitlement,
          timestampMs: nowMs,
        },
      ];
      if (role === 'spare_cockpit' && !entitlement.cockpitNavAllowed) {
        frames.push({
          type: 'ENTITLEMENT_LOCKED',
          reason: '15 天免费试用或 VIP 会员已到期，车载同步导航已锁定，请在随身主力机续费 VIP 后立即恢复。',
          status: entitlement.status,
          timestampMs: nowMs,
        });
      }
      return frames;
    },
  });

  async function ingestTickForVehicle(
    vehicle: VehicleRecord,
    tick: TelemetryTick,
    tariff: TariffConfig,
  ): Promise<VehicleRecord> {
    const eng = getEngine(vehicle.vehicleId);
    const entitlement = await membership.evaluateEntitlement(vehicle.ownerId, tick.timestampMs);

    const powerEvt = eng.powerEval.ingest({
      gear: tick.gear,
      locked: tick.locked,
      doorOpen: tick.doorOpen,
      driverSeatOccupied: tick.driverSeatOccupied,
      bleConnected: Boolean(tick.bleConnected),
      usbCharging: Boolean(tick.usbCharging),
      speedKmh: tick.speedKmh,
      nowMs: tick.timestampMs,
    });
    if (powerEvt) {
      wsHub.broadcastToVehicle(vehicle.vehicleId, {
        type: powerEvt.action,
        power: powerEvt,
        timestampMs: tick.timestampMs,
      });
    }

    const navEvt = eng.navSm.ingest({
      destinationLat: tick.destinationLat,
      destinationLng: tick.destinationLng,
      destinationName: tick.destinationName,
      routeLine: tick.routeLine,
      minutesToArrival: tick.minutesToArrival,
      milesToArrival: tick.milesToArrival,
      expectedSocAtArrival: tick.expectedSocAtArrival,
      coordMode: vehicle.coordMode,
      nowMs: tick.timestampMs,
    });
    if (navEvt) {
      wsHub.broadcastToVehicle(
        vehicle.vehicleId,
        {
          type: navEvt.type,
          event: navEvt,
          timestampMs: tick.timestampMs,
        },
        { entitlement },
      );
    }

    const analyticsOut = eng.analytics.processTick(tick, tariff);
    if (analyticsOut.completedTrip) {
      await deps.dataStore.saveTrip(analyticsOut.completedTrip);
    }
    if (analyticsOut.completedCharge) {
      await deps.dataStore.saveChargingSession(analyticsOut.completedCharge);
    }
    if (analyticsOut.batterySnapshot) {
      await deps.dataStore.saveBatterySnapshot(analyticsOut.batterySnapshot);
    }

    const updatedVehicle: VehicleRecord = {
      ...vehicle,
      telemetryStreamEnabled: entitlement.telemetryStreamEnabled,
      latestTick: tick,
      activeNav: eng.navSm.getSnapshot().active,
      updatedAt: tick.timestampMs,
    };
    await deps.dataStore.saveVehicle(updatedVehicle);

    wsHub.broadcastToVehicle(vehicle.vehicleId, {
      type: 'VEHICLE_STATE',
      tick,
      timeline24h: eng.analytics.get24hTimeline(tick.timestampMs),
      timestampMs: tick.timestampMs,
    });
    return updatedVehicle;
  }

  // Official Tesla 3P Virtual Key public key endpoint
  app.get('/.well-known/appspecific/com.tesla.3p.public-key.pem', (_req, res) => {
    res.type('application/x-pem-file').send(getTeslaPublicKeyPem());
  });

  app.get('/api/health', (_req, res) => {
    res.json({ status: 'ok', timestampMs: nowFn() });
  });

  app.get('/api/membership/plans', (_req, res) => {
    res.json({ plans: MEMBERSHIP_PLANS });
  });

  // Unauthenticated pairing code claim endpoint for dedicated car spare phone
  app.post('/api/pairing/claim', async (req, res) => {
    try {
      const code = String(req.body?.code ?? '');
      const deviceId = String(req.body?.deviceId ?? `spare_${crypto.randomUUID().slice(0, 6)}`);
      const nowMs = nowFn();
      const claimed = await membership.claimPairingCode(code, deviceId, nowMs);
      const customToken = await mintToken(claimed.ownerId, {
        deviceRole: 'spare_cockpit',
        deviceId,
        vehicleId: claimed.vehicleId,
      });
      res.json({
        customToken,
        ownerId: claimed.ownerId,
        vehicleId: claimed.vehicleId,
        deviceRole: 'spare_cockpit',
      });
    } catch (err) {
      const msg = err instanceof Error ? err.message : 'PAIRING_CLAIM_FAILED';
      const status = msg.includes('EXPIRED') || msg.includes('USED') || msg.includes('NOT_FOUND') ? 400 : 500;
      res.status(status).json({ error: msg });
    }
  });

  // Auth middleware for protected routes
  interface AuthedRequest extends Request {
    caller?: VerifiedCaller;
  }

  async function requireAuth(req: AuthedRequest, res: Response, next: NextFunction): Promise<void> {
    try {
      const header = req.headers.authorization || '';
      const token = header.startsWith('Bearer ') ? header.slice(7).trim() : '';
      if (!token) {
        res.status(401).json({ error: 'MISSING_AUTH_TOKEN' });
        return;
      }
      req.caller = await verifyToken(token);
      next();
    } catch {
      res.status(401).json({ error: 'INVALID_AUTH_TOKEN' });
    }
  }

  app.get('/api/me', requireAuth, async (req: AuthedRequest, res) => {
    const caller = req.caller!;
    const nowMs = nowFn();
    const profile = await deps.dataStore.getOrCreateUserProfile(caller.uid, caller.email, caller.displayName ?? null);
    const vehicles = await deps.dataStore.listVehiclesByOwner(caller.uid);
    const subscription = await deps.dataStore.getSubscription(caller.uid);
    const entitlement = await membership.evaluateEntitlement(caller.uid, nowMs);
    const orders = await deps.dataStore.listOrders(caller.uid);
    res.json({ profile, vehicles, subscription, entitlement, orders, plans: MEMBERSHIP_PLANS });
  });

  app.post('/api/vehicles/bind', requireAuth, async (req: AuthedRequest, res) => {
    const caller = req.caller!;
    const nowMs = nowFn();
    const profile = await deps.dataStore.getOrCreateUserProfile(caller.uid, caller.email, caller.displayName ?? null);

    const vin = String(req.body?.vin || 'LRW3E7FA9PC680001').toUpperCase().trim();
    const region: TeslaRegion = req.body?.region === 'global' ? 'global' : 'cn';
    const coordMode: CoordMode = req.body?.coordMode === 'gcj02' ? 'gcj02' : 'auto_wgs84';
    const originalPackKwh = Number(req.body?.originalPackKwh || 66.0);
    const vehicleId = `veh_${vin.slice(-8).toLowerCase()}_${caller.uid.slice(0, 6)}`;

    const trialResult = await membership.activateTrialOnFirstBind(caller.uid, vehicleId, nowMs);

    let vehicle: VehicleRecord = {
      vehicleId,
      ownerId: caller.uid,
      vin,
      displayName: String(req.body?.displayName || '我的特斯拉').trim(),
      modelName: String(req.body?.modelName || 'Model Y').trim(),
      region,
      coordMode,
      virtualKeyPaired: true,
      telemetryStreamEnabled: trialResult.telemetryStreamEnabled,
      teslaAuthorized: true,
      originalPackKwh,
      latestTick: null,
      activeNav: null,
      updatedAt: nowMs,
    };

    const initialTick = createInitialVehicleTick(vehicle, nowMs);
    vehicle = await ingestTickForVehicle(vehicle, initialTick, profile.tariff);

    const initialSoh = computeBatteryHealthSnapshot({
      ownerId: caller.uid,
      vehicleId,
      recordedAt: nowMs,
      odometerKm: initialTick.odometerKm,
      nominalFullPackKwh: initialTick.nominalFullPackKwh,
      originalPackKwh,
      lifetimeEnergyChargedKwh: initialTick.lifetimeEnergyChargedKwh,
    });
    await deps.dataStore.saveBatterySnapshot(initialSoh);

    const hostHeader = req.get('host') || 'localhost:8080';
    const oauthUrl = buildTeslaOAuthAuthorizeUrl({
      region,
      clientId: process.env.TESLA_CLIENT_ID || 'tesla_3p_client_configured_in_env',
      redirectUri: `https://${hostHeader}/api/tesla/oauth/callback`,
      state: vehicleId,
    });
    const virtualKeyUrl = buildVirtualKeyPairingUrl(region, hostHeader);

    res.json({
      vehicle,
      subscription: trialResult.subscription,
      oauthUrl,
      virtualKeyUrl,
    });
  });

  app.delete('/api/vehicles/:vehicleId', requireAuth, async (req: AuthedRequest, res) => {
    const caller = req.caller!;
    const ok = await deps.dataStore.deleteVehicle(String(req.params.vehicleId), caller.uid);
    if (!ok) {
      res.status(404).json({ error: 'VEHICLE_NOT_FOUND' });
      return;
    }
    res.json({ deleted: true });
  });

  app.get('/api/vehicles/:vehicleId/dashboard', requireAuth, async (req: AuthedRequest, res) => {
    const caller = req.caller!;
    const vehicleId = String(req.params.vehicleId);
    const vehicle = await deps.dataStore.getVehicle(vehicleId);
    if (!vehicle || vehicle.ownerId !== caller.uid) {
      res.status(404).json({ error: 'VEHICLE_NOT_FOUND' });
      return;
    }
    const nowMs = nowFn();
    const entitlement = await membership.evaluateEntitlement(caller.uid, nowMs);
    const eng = getEngine(vehicleId);
    res.json({
      vehicle: {
        ...vehicle,
        telemetryStreamEnabled: entitlement.telemetryStreamEnabled,
      },
      timeline24h: eng.analytics.get24hTimeline(nowMs),
      navSnapshot: eng.navSm.getSnapshot(),
      powerState: eng.powerEval.getState(),
      entitlement,
    });
  });

  app.post('/api/vehicles/:vehicleId/command', requireAuth, async (req: AuthedRequest, res) => {
    const caller = req.caller!;
    const vehicleId = String(req.params.vehicleId);
    const vehicle = await deps.dataStore.getVehicle(vehicleId);
    if (!vehicle || vehicle.ownerId !== caller.uid) {
      res.status(404).json({ error: 'VEHICLE_NOT_FOUND' });
      return;
    }
    const nowMs = nowFn();
    const profile = await deps.dataStore.getOrCreateUserProfile(caller.uid, caller.email);
    const baseTick = vehicle.latestTick ?? createInitialVehicleTick(vehicle, nowMs);
    const command = String(req.body?.command || '');
    const payload = (req.body?.payload as Record<string, unknown> | undefined) ?? {};
    const { nextTick, message } = applyRemoteVehicleCommand(baseTick, command, payload, nowMs);
    const updatedVehicle = await ingestTickForVehicle(vehicle, nextTick, profile.tariff);
    res.json({ ok: true, message, vehicle: updatedVehicle });
  });

  app.get('/api/vehicles/:vehicleId/reports', requireAuth, async (req: AuthedRequest, res) => {
    const caller = req.caller!;
    const vehicleId = String(req.params.vehicleId);
    const vehicle = await deps.dataStore.getVehicle(vehicleId);
    if (!vehicle || vehicle.ownerId !== caller.uid) {
      res.status(404).json({ error: 'VEHICLE_NOT_FOUND' });
      return;
    }
    const [trips, chargingSessions, batterySnapshots, profile] = await Promise.all([
      deps.dataStore.listTrips(vehicleId, caller.uid),
      deps.dataStore.listChargingSessions(vehicleId, caller.uid),
      deps.dataStore.listBatterySnapshots(vehicleId, caller.uid),
      deps.dataStore.getOrCreateUserProfile(caller.uid, caller.email),
    ]);
    res.json({ trips, chargingSessions, batterySnapshots, tariff: profile.tariff });
  });

  app.put('/api/settings/tariff', requireAuth, async (req: AuthedRequest, res) => {
    const caller = req.caller!;
    const incoming = req.body as Partial<TariffConfig>;
    const current = (await deps.dataStore.getOrCreateUserProfile(caller.uid, caller.email)).tariff;
    const nextTariff: TariffConfig = {
      currency: incoming.currency || current.currency,
      peakPricePerKwh: Number(incoming.peakPricePerKwh ?? current.peakPricePerKwh),
      flatPricePerKwh: Number(incoming.flatPricePerKwh ?? current.flatPricePerKwh),
      valleyPricePerKwh: Number(incoming.valleyPricePerKwh ?? current.valleyPricePerKwh),
      peakWindows: Array.isArray(incoming.peakWindows) ? incoming.peakWindows : current.peakWindows,
      valleyWindows: Array.isArray(incoming.valleyWindows) ? incoming.valleyWindows : current.valleyWindows,
    };
    const updated = await deps.dataStore.updateUserTariff(caller.uid, nextTariff);
    res.json({ tariff: updated.tariff });
  });

  app.post('/api/pairing/create', requireAuth, async (req: AuthedRequest, res) => {
    const caller = req.caller!;
    const vehicleId = String(req.body?.vehicleId || '');
    const vehicle = await deps.dataStore.getVehicle(vehicleId);
    if (!vehicle || vehicle.ownerId !== caller.uid) {
      res.status(404).json({ error: 'VEHICLE_NOT_FOUND' });
      return;
    }
    const pairing = await membership.createPairingCode(caller.uid, vehicleId, nowFn());
    res.json(pairing);
  });

  app.post('/api/membership/checkout', requireAuth, async (req: AuthedRequest, res) => {
    try {
      const caller = req.caller!;
      const planId = String(req.body?.planId || 'YEARLY') as Exclude<PlanId, 'TRIAL_15D'>;
      const providerName = String(req.body?.provider || 'SANDBOX');
      const receiptOrToken = String(req.body?.receiptOrToken || '');
      const nowMs = nowFn();

      let subscription;
      if (providerName === 'APPLE_IAP') {
        subscription = await membership.purchaseWithProvider(caller.uid, planId, appleIap, receiptOrToken, nowMs);
      } else if (providerName === 'WECHAT_PAY') {
        subscription = await membership.purchaseWithProvider(caller.uid, planId, wechatPay, receiptOrToken, nowMs);
      } else {
        subscription = await membership.purchaseWithSandbox(caller.uid, planId, nowMs);
      }
      const entitlement = await membership.evaluateEntitlement(caller.uid, nowMs);
      res.json({ subscription, entitlement });
    } catch (err) {
      res.status(400).json({ error: err instanceof Error ? err.message : 'CHECKOUT_FAILED' });
    }
  });

  app.post('/api/membership/admin-grant', requireAuth, async (req: AuthedRequest, res) => {
    const caller = req.caller!;
    const adminKey = process.env.ADMIN_GRANT_KEY;
    if (adminKey && req.body?.adminKey !== adminKey) {
      res.status(403).json({ error: 'INVALID_ADMIN_GRANT_KEY' });
      return;
    }
    const nowMs = nowFn();
    const subscription = await membership.grantAdminLifetimeVip(caller.uid, nowMs);
    const entitlement = await membership.evaluateEntitlement(caller.uid, nowMs);
    res.json({ subscription, entitlement });
  });

  app.post('/api/simulator/:vehicleId/scenario', requireAuth, async (req: AuthedRequest, res) => {
    const caller = req.caller!;
    const vehicleId = String(req.params.vehicleId);
    let vehicle = await deps.dataStore.getVehicle(vehicleId);
    if (!vehicle || vehicle.ownerId !== caller.uid) {
      res.status(404).json({ error: 'VEHICLE_NOT_FOUND' });
      return;
    }
    const scenario = String(req.body?.scenario || 'start_nav_a') as SimulatorScenario;
    const nowMs = nowFn();
    const profile = await deps.dataStore.getOrCreateUserProfile(caller.uid, caller.email);
    const baseTick = vehicle.latestTick ?? createInitialVehicleTick(vehicle, nowMs);
    const ticks = simulator.buildScenarioTicks(baseTick, scenario, vehicle.coordMode, nowMs);
    for (const tick of ticks) {
      vehicle = await ingestTickForVehicle(vehicle, tick, profile.tariff);
    }
    const eng = getEngine(vehicleId);
    res.json({
      scenario,
      vehicle,
      navSnapshot: eng.navSm.getSnapshot(),
      powerState: eng.powerEval.getState(),
    });
  });

  // Serve built Vite client assets when present
  const clientDistDir = path.resolve(process.cwd(), 'dist', 'client');
  if (fs.existsSync(clientDistDir)) {
    app.use(express.static(clientDistDir));
    app.get('*', (req, res, next) => {
      if (req.path.startsWith('/api/') || req.path.startsWith('/.well-known/')) {
        next();
        return;
      }
      res.sendFile(path.join(clientDistDir, 'index.html'));
    });
  }

  return { app, httpServer, wsHub };
}
