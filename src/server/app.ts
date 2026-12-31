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
import { loadFirebaseAppletConfig } from './runtime-config.js';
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

export interface FirebaseAuthSession {
  uid: string;
  email: string | null;
  idToken: string;
  refreshToken: string;
  expiresIn: number;
}

export interface FirebaseAuthProxy {
  signInAnonymously: () => Promise<FirebaseAuthSession>;
  signUpWithEmail: (email: string, password: string) => Promise<FirebaseAuthSession>;
  signInWithEmail: (email: string, password: string) => Promise<FirebaseAuthSession>;
  exchangeCustomToken: (customToken: string) => Promise<{ idToken: string; refreshToken: string; expiresIn: number }>;
  refreshIdToken: (refreshToken: string) => Promise<{ idToken: string; refreshToken: string; expiresIn: number }>;
}

export interface AppDependencies {
  dataStore: AppDataStore;
  nowFn?: () => number;
  timerFlushIntervalMs?: number;
  verifyToken?: (token: string) => Promise<VerifiedCaller>;
  mintCustomToken?: (
    uid: string,
    claims: { deviceRole: DeviceRole; deviceId: string; vehicleId: string },
  ) => Promise<string>;
  authProxy?: FirebaseAuthProxy;
}

interface VehicleRuntimeEngine {
  navSm: NavigationSyncStateMachine;
  powerEval: PresencePowerEvaluator;
  analytics: TelemetrySessionAggregator;
}

function asyncRoute(
  handler: (req: Request, res: Response, next: NextFunction) => Promise<unknown>,
): (req: Request, res: Response, next: NextFunction) => void {
  return (req, res, next) => {
    Promise.resolve(handler(req, res, next)).catch(next);
  };
}

function timingSafeKeyEquals(provided: string, expected: string): boolean {
  const hashA = crypto.createHash('sha256').update(provided, 'utf8').digest();
  const hashB = crypto.createHash('sha256').update(expected, 'utf8').digest();
  return crypto.timingSafeEqual(hashA, hashB);
}

function escapeHtml(raw: string): string {
  return raw
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');
}

function createDefaultFirebaseAuthProxy(): FirebaseAuthProxy {
  function getApiKey(): string {
    return loadFirebaseAppletConfig().apiKey;
  }

  async function postIdentityToolkit(
    endpoint: string,
    payload: Record<string, unknown>,
  ): Promise<Record<string, unknown>> {
    const apiKey = getApiKey();
    const res = await fetch(
      `https://identitytoolkit.googleapis.com/v1/${endpoint}?key=${encodeURIComponent(apiKey)}`,
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload),
      },
    );
    const data = (await res.json()) as Record<string, unknown>;
    if (!res.ok) {
      const errObj = data.error as { message?: string } | undefined;
      throw new Error(errObj?.message || `FIREBASE_AUTH_HTTP_${res.status}`);
    }
    return data;
  }

  return {
    async signInAnonymously() {
      const data = await postIdentityToolkit('accounts:signUp', { returnSecureToken: true });
      return {
        uid: String(data.localId || ''),
        email: (data.email as string | null) ?? null,
        idToken: String(data.idToken || ''),
        refreshToken: String(data.refreshToken || ''),
        expiresIn: Number(data.expiresIn || 3600),
      };
    },
    async signUpWithEmail(email: string, password: string) {
      const data = await postIdentityToolkit('accounts:signUp', {
        email,
        password,
        returnSecureToken: true,
      });
      return {
        uid: String(data.localId || ''),
        email: String(data.email || email),
        idToken: String(data.idToken || ''),
        refreshToken: String(data.refreshToken || ''),
        expiresIn: Number(data.expiresIn || 3600),
      };
    },
    async signInWithEmail(email: string, password: string) {
      const data = await postIdentityToolkit('accounts:signInWithPassword', {
        email,
        password,
        returnSecureToken: true,
      });
      return {
        uid: String(data.localId || ''),
        email: String(data.email || email),
        idToken: String(data.idToken || ''),
        refreshToken: String(data.refreshToken || ''),
        expiresIn: Number(data.expiresIn || 3600),
      };
    },
    async exchangeCustomToken(customToken: string) {
      const data = await postIdentityToolkit('accounts:signInWithCustomToken', {
        token: customToken,
        returnSecureToken: true,
      });
      return {
        idToken: String(data.idToken || ''),
        refreshToken: String(data.refreshToken || ''),
        expiresIn: Number(data.expiresIn || 3600),
      };
    },
    async refreshIdToken(refreshToken: string) {
      const apiKey = getApiKey();
      const res = await fetch(
        `https://securetoken.googleapis.com/v1/token?key=${encodeURIComponent(apiKey)}`,
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
          body: `grant_type=refresh_token&refresh_token=${encodeURIComponent(refreshToken)}`,
        },
      );
      const data = (await res.json()) as Record<string, unknown>;
      if (!res.ok) {
        const errObj = data.error as { message?: string } | undefined;
        throw new Error(errObj?.message || `FIREBASE_REFRESH_HTTP_${res.status}`);
      }
      return {
        idToken: String(data.id_token || ''),
        refreshToken: String(data.refresh_token || refreshToken),
        expiresIn: Number(data.expires_in || 3600),
      };
    },
  };
}

export function createServerApp(deps: AppDependencies): {
  app: Express;
  httpServer: http.Server;
  wsHub: CockpitWsHub;
} {
  const nowFn = deps.nowFn ?? (() => Date.now());
  const verifyToken = deps.verifyToken ?? verifyFirebaseIdToken;
  const mintToken = deps.mintCustomToken ?? mintSpareCockpitCustomToken;
  const authProxy = deps.authProxy ?? createDefaultFirebaseAuthProxy();
  const membership = new MembershipService(deps.dataStore);
  const simulator = new VehicleTelemetrySimulator();
  const appleIap = new AppleIapVerifyAdapter();
  const wechatPay = new WeChatPayV3Adapter();

  const engines = new Map<string, VehicleRuntimeEngine>();
  const pairingAttemptsByIp = new Map<string, number[]>();
  const authAttemptsByIp = new Map<string, number[]>();

  function getOrHydrateEngine(vehicle: VehicleRecord): VehicleRuntimeEngine {
    let eng = engines.get(vehicle.vehicleId);
    if (!eng) {
      const navSm = new NavigationSyncStateMachine();
      navSm.seedActiveDestination(vehicle.activeNav);
      const powerEval = new PresencePowerEvaluator();
      powerEval.seedFromTick(vehicle.latestTick);
      eng = {
        navSm,
        powerEval,
        analytics: new TelemetrySessionAggregator(),
      };
      engines.set(vehicle.vehicleId, eng);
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
      const eng = getOrHydrateEngine(vehicle);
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
      if (!entitlement.cockpitNavAllowed && role === 'spare_cockpit') {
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

  let flushingTimers = false;
  async function flushAllDueTimers(): Promise<void> {
    if (flushingTimers) return;
    flushingTimers = true;
    try {
      const nowMs = nowFn();
      for (const [vehicleId, eng] of Array.from(engines.entries())) {
        const powerEvt = eng.powerEval.flushDueTimers(nowMs);
        if (powerEvt) {
          wsHub.broadcastToVehicle(vehicleId, {
            type: powerEvt.action,
            power: powerEvt,
            timestampMs: nowMs,
          });
        }
        const navEvt = eng.navSm.flushDueTimers(nowMs);
        if (navEvt) {
          const vehicle = await deps.dataStore.getVehicle(vehicleId);
          if (vehicle) {
            const entitlement = await membership.evaluateEntitlement(vehicle.ownerId, nowMs);
            await deps.dataStore.saveVehicle({
              ...vehicle,
              activeNav: eng.navSm.getSnapshot().active,
              updatedAt: nowMs,
            });
            wsHub.broadcastToVehicle(
              vehicleId,
              {
                type: navEvt.type,
                event: navEvt,
                timestampMs: nowMs,
              },
              { entitlement },
            );
          }
        }
      }
    } catch {
      // Keep periodic flusher resilient against transient store hiccups
    } finally {
      flushingTimers = false;
    }
  }

  const flushIntervalMs = Math.max(15, deps.timerFlushIntervalMs ?? 500);
  const flushTimer = setInterval(() => {
    void flushAllDueTimers();
  }, flushIntervalMs);
  flushTimer.unref();

  const origClose = httpServer.close.bind(httpServer);
  httpServer.close = ((cb?: (err?: Error) => void) => {
    clearInterval(flushTimer);
    wsHub.close();
    if (typeof httpServer.closeAllConnections === 'function') {
      httpServer.closeAllConnections();
    }
    return origClose(cb);
  }) as typeof httpServer.close;

  async function ingestTickForVehicle(
    vehicle: VehicleRecord,
    tick: TelemetryTick,
    tariff: TariffConfig,
  ): Promise<VehicleRecord> {
    const eng = getOrHydrateEngine(vehicle);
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

  function checkAuthRateLimit(req: Request, res: Response): boolean {
    const ip = String(req.ip || req.socket.remoteAddress || 'local');
    const nowMs = nowFn();
    const recent = (authAttemptsByIp.get(ip) ?? []).filter((ts) => nowMs - ts < 60_000);
    if (recent.length >= 20) {
      res.status(429).json({ error: 'AUTH_RATE_LIMITED' });
      return false;
    }
    recent.push(nowMs);
    authAttemptsByIp.set(ip, recent);
    return true;
  }

  async function ensureStarterVehicleForOwner(
    uid: string,
    email: string | null,
    nowMs: number,
  ): Promise<{ vehicles: VehicleRecord[]; entitlement: Awaited<ReturnType<MembershipService['evaluateEntitlement']>> }> {
    const profile = await deps.dataStore.getOrCreateUserProfile(uid, email, null);
    let vehicles = await deps.dataStore.listVehiclesByOwner(uid);
    if (vehicles.length === 0) {
      const vin = 'LRW3E7FA9PC680001';
      const ownerHash = crypto
        .createHash('sha256')
        .update(`${uid}:${vin}`)
        .digest('hex')
        .slice(0, 10);
      const vehicleId = `veh_${vin.slice(-6).toLowerCase()}_${ownerHash}`;
      const trialResult = await membership.activateTrialOnFirstBind(uid, vehicleId, nowMs);
      let vehicle: VehicleRecord = {
        vehicleId,
        ownerId: uid,
        vin,
        displayName: '我的 Model Y',
        modelName: 'Model Y',
        region: 'cn',
        coordMode: 'auto_wgs84',
        virtualKeyPaired: false,
        telemetryStreamEnabled: trialResult.telemetryStreamEnabled,
        teslaAuthorized: false,
        originalPackKwh: 66.0,
        latestTick: null,
        activeNav: null,
        updatedAt: nowMs,
      };
      const initialTick = createInitialVehicleTick(vehicle, nowMs);
      vehicle = await ingestTickForVehicle(vehicle, initialTick, profile.tariff);
      vehicles = [vehicle];
    }
    const entitlement = await membership.evaluateEntitlement(uid, nowMs);
    return { vehicles, entitlement };
  }

  // Mobile-friendly Firebase Auth proxy endpoints (work in Mainland China without direct googleapis.com access)
  app.post(
    '/api/auth/quick-start',
    asyncRoute(async (req, res) => {
      if (!checkAuthRateLimit(req, res)) return;
      try {
        const session = await authProxy.signInAnonymously();
        const nowMs = nowFn();
        const { vehicles, entitlement } = await ensureStarterVehicleForOwner(
          session.uid,
          session.email,
          nowMs,
        );
        res.json({
          ...session,
          vehicles,
          entitlement,
        });
      } catch (err) {
        const msg = err instanceof Error ? err.message : 'QUICK_START_FAILED';
        res.status(400).json({ error: msg });
      }
    }),
  );

  app.post(
    '/api/auth/email-signup',
    asyncRoute(async (req, res) => {
      if (!checkAuthRateLimit(req, res)) return;
      const email = String(req.body?.email ?? '').trim().toLowerCase();
      const password = String(req.body?.password ?? '');
      if (!email || !email.includes('@') || password.length < 6) {
        res.status(400).json({ error: 'INVALID_EMAIL_OR_PASSWORD' });
        return;
      }
      try {
        const session = await authProxy.signUpWithEmail(email, password);
        const nowMs = nowFn();
        const { vehicles, entitlement } = await ensureStarterVehicleForOwner(
          session.uid,
          session.email,
          nowMs,
        );
        res.json({
          ...session,
          vehicles,
          entitlement,
        });
      } catch (err) {
        const msg = err instanceof Error ? err.message : 'EMAIL_SIGNUP_FAILED';
        res.status(400).json({ error: msg });
      }
    }),
  );

  app.post(
    '/api/auth/email-signin',
    asyncRoute(async (req, res) => {
      if (!checkAuthRateLimit(req, res)) return;
      const email = String(req.body?.email ?? '').trim().toLowerCase();
      const password = String(req.body?.password ?? '');
      if (!email || !email.includes('@') || password.length < 6) {
        res.status(400).json({ error: 'INVALID_EMAIL_OR_PASSWORD' });
        return;
      }
      try {
        const session = await authProxy.signInWithEmail(email, password);
        const nowMs = nowFn();
        const { vehicles, entitlement } = await ensureStarterVehicleForOwner(
          session.uid,
          session.email,
          nowMs,
        );
        res.json({
          ...session,
          vehicles,
          entitlement,
        });
      } catch (err) {
        const msg = err instanceof Error ? err.message : 'EMAIL_SIGNIN_FAILED';
        res.status(401).json({ error: msg });
      }
    }),
  );

  app.post(
    '/api/auth/refresh',
    asyncRoute(async (req, res) => {
      if (!checkAuthRateLimit(req, res)) return;
      const refreshToken = String(req.body?.refreshToken ?? '').trim();
      if (!refreshToken) {
        res.status(400).json({ error: 'MISSING_REFRESH_TOKEN' });
        return;
      }
      try {
        const refreshed = await authProxy.refreshIdToken(refreshToken);
        res.json(refreshed);
      } catch (err) {
        const msg = err instanceof Error ? err.message : 'TOKEN_REFRESH_FAILED';
        res.status(401).json({ error: msg });
      }
    }),
  );

  // Unauthenticated pairing code claim endpoint for dedicated car spare phone (IP rate-limited)
  app.post(
    '/api/pairing/claim',
    asyncRoute(async (req, res) => {
      const ip = String(req.ip || req.socket.remoteAddress || 'local');
      const nowMs = nowFn();
      const recent = (pairingAttemptsByIp.get(ip) ?? []).filter((ts) => nowMs - ts < 60_000);
      if (recent.length >= 12) {
        res.status(429).json({ error: 'PAIRING_RATE_LIMITED' });
        return;
      }
      recent.push(nowMs);
      pairingAttemptsByIp.set(ip, recent);

      try {
        const code = String(req.body?.code ?? '');
        const deviceId = String(req.body?.deviceId ?? `spare_${crypto.randomUUID().slice(0, 6)}`);
        const claimed = await membership.claimPairingCode(code, deviceId, nowMs);
        const customToken = await mintToken(claimed.ownerId, {
          deviceRole: 'spare_cockpit',
          deviceId,
          vehicleId: claimed.vehicleId,
        });
        let idToken: string | undefined;
        let refreshToken: string | undefined;
        const looksLikeJwt = customToken.split('.').length === 3;
        if (deps.authProxy || looksLikeJwt) {
          try {
            const exchanged = await authProxy.exchangeCustomToken(customToken);
            if (exchanged.idToken) {
              idToken = exchanged.idToken;
              refreshToken = exchanged.refreshToken;
            }
          } catch {
            // Keep customToken response so clients with direct exchange fallback still work
          }
        }
        res.json({
          customToken,
          ...(idToken ? { idToken } : {}),
          ...(refreshToken ? { refreshToken } : {}),
          ownerId: claimed.ownerId,
          vehicleId: claimed.vehicleId,
          deviceRole: 'spare_cockpit',
        });
      } catch (err) {
        const msg = err instanceof Error ? err.message : 'PAIRING_CLAIM_FAILED';
        const status =
          msg.includes('EXPIRED') || msg.includes('USED') || msg.includes('NOT_FOUND') ? 400 : 500;
        res.status(status).json({ error: msg });
      }
    }),
  );

  // Tesla OAuth callback confirmation route
  app.get(
    '/api/tesla/oauth/callback',
    asyncRoute(async (req, res) => {
      const code = typeof req.query.code === 'string' ? req.query.code.trim() : '';
      const state = typeof req.query.state === 'string' ? req.query.state.trim() : '';
      let linkedLabel = '待关联车辆';
      if (code && state) {
        const vehicle = await deps.dataStore.getVehicle(state);
        if (vehicle) {
          await deps.dataStore.saveVehicle({
            ...vehicle,
            teslaAuthorized: true,
            updatedAt: nowFn(),
          });
          linkedLabel = `${vehicle.displayName} (${vehicle.vin.slice(-6)})`;
        } else {
          linkedLabel = state;
        }
      }
      const safeLabel = escapeHtml(linkedLabel);
      res
        .status(200)
        .type('text/html; charset=utf-8')
        .send(
          `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"/><meta name="viewport" content="width=device-width,initial-scale=1"/><title>特斯拉授权完成</title><style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#0b0e14;color:#f8fafc;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}.card{max-width:420px;padding:32px;border-radius:18px;background:#131822;border:1px solid rgba(255,255,255,.1);text-align:center}a{display:inline-block;margin-top:20px;padding:10px 20px;border-radius:10px;background:#3b82f6;color:#fff;text-decoration:none;font-weight:700}</style></head><body><div class="card"><h2>特斯拉账号授权已收到</h2><p>车辆：${safeLabel}</p><p>${code ? '授权状态已同步，请返回「特玩智驾」继续使用。' : '未检测到授权码，请重试授权流程。'}</p><a href="/">返回特玩智驾控制台</a></div></body></html>`,
        );
    }),
  );

  // Auth middleware for protected routes
  interface AuthedRequest extends Request {
    caller?: VerifiedCaller;
  }

  function requireAuth(req: AuthedRequest, res: Response, next: NextFunction): void {
    const header = req.headers.authorization || '';
    const token = header.startsWith('Bearer ') ? header.slice(7).trim() : '';
    if (!token) {
      res.status(401).json({ error: 'MISSING_AUTH_TOKEN' });
      return;
    }
    verifyToken(token)
      .then((caller) => {
        req.caller = caller;
        next();
      })
      .catch(() => {
        res.status(401).json({ error: 'INVALID_AUTH_TOKEN' });
      });
  }

  function resolveTeslaPublicHost(req: Request): string {
    return (process.env.TESLA_PUBLIC_HOST || req.get('host') || 'localhost:8080')
      .replace(/^https?:\/\//, '')
      .replace(/\/.*$/, '');
  }

  function requireCompanionOwner(req: AuthedRequest, res: Response, next: NextFunction): void {
    if (req.caller?.deviceRole === 'spare_cockpit') {
      res.status(403).json({ error: 'SPARE_COCKPIT_FORBIDDEN' });
      return;
    }
    next();
  }

  app.get(
    '/api/me',
    requireAuth,
    asyncRoute(async (req: AuthedRequest, res) => {
      const caller = req.caller!;
      const nowMs = nowFn();
      const profile = await deps.dataStore.getOrCreateUserProfile(
        caller.uid,
        caller.email,
        caller.displayName ?? null,
      );
      const allVehicles = await deps.dataStore.listVehiclesByOwner(caller.uid);
      const vehicles =
        caller.deviceRole === 'spare_cockpit' && caller.vehicleId
          ? allVehicles.filter((v) => v.vehicleId === caller.vehicleId)
          : allVehicles;
      const subscription = await deps.dataStore.getSubscription(caller.uid);
      const entitlement = await membership.evaluateEntitlement(caller.uid, nowMs);
      const orders = await deps.dataStore.listOrders(caller.uid);

      const primaryVehicle = vehicles[0];
      const connectRegion: TeslaRegion = primaryVehicle?.region ?? 'cn';
      const connectState = primaryVehicle?.vehicleId ?? 'pending';
      const publicHost = resolveTeslaPublicHost(req);
      const teslaConnect = {
        clientConfigured: Boolean(process.env.TESLA_CLIENT_ID),
        publicHost,
        oauthUrl: buildTeslaOAuthAuthorizeUrl({
          region: connectRegion,
          clientId: process.env.TESLA_CLIENT_ID || 'tesla_3p_client_configured_in_env',
          redirectUri: `https://${publicHost}/api/tesla/oauth/callback`,
          state: connectState,
        }),
        virtualKeyUrl: buildVirtualKeyPairingUrl(connectRegion, publicHost),
      };

      res.json({
        profile,
        vehicles,
        subscription,
        entitlement,
        orders,
        plans: MEMBERSHIP_PLANS,
        teslaConnect,
      });
    }),
  );

  app.post(
    '/api/vehicles/bind',
    requireAuth,
    requireCompanionOwner,
    asyncRoute(async (req: AuthedRequest, res) => {
      const caller = req.caller!;
      const nowMs = nowFn();
      const profile = await deps.dataStore.getOrCreateUserProfile(
        caller.uid,
        caller.email,
        caller.displayName ?? null,
      );

      const vin = String(req.body?.vin || 'LRW3E7FA9PC680001').toUpperCase().trim();
      const region: TeslaRegion = req.body?.region === 'global' ? 'global' : 'cn';
      const coordMode: CoordMode = req.body?.coordMode === 'gcj02' ? 'gcj02' : 'auto_wgs84';
      const originalPackKwh =
        req.body?.originalPackKwh === undefined ? 66.0 : Number(req.body.originalPackKwh);
      if (!Number.isFinite(originalPackKwh) || originalPackKwh < 20 || originalPackKwh > 250) {
        res.status(400).json({ error: 'INVALID_ORIGINAL_PACK_KWH' });
        return;
      }

      const ownerHash = crypto
        .createHash('sha256')
        .update(`${caller.uid}:${vin}`)
        .digest('hex')
        .slice(0, 10);
      const vehicleId = `veh_${vin.slice(-6).toLowerCase()}_${ownerHash}`;
      const existingVehicle = await deps.dataStore.getVehicle(vehicleId);
      if (existingVehicle && existingVehicle.ownerId !== caller.uid) {
        res.status(409).json({ error: 'VEHICLE_ID_CONFLICT' });
        return;
      }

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

      const publicHost = resolveTeslaPublicHost(req);
      const oauthUrl = buildTeslaOAuthAuthorizeUrl({
        region,
        clientId: process.env.TESLA_CLIENT_ID || 'tesla_3p_client_configured_in_env',
        redirectUri: `https://${publicHost}/api/tesla/oauth/callback`,
        state: vehicleId,
      });
      const virtualKeyUrl = buildVirtualKeyPairingUrl(region, publicHost);

      res.json({
        vehicle,
        subscription: trialResult.subscription,
        oauthUrl,
        virtualKeyUrl,
      });
    }),
  );

  app.put(
    '/api/vehicles/:vehicleId/settings',
    requireAuth,
    requireCompanionOwner,
    asyncRoute(async (req: AuthedRequest, res) => {
      const caller = req.caller!;
      const vehicleId = String(req.params.vehicleId);
      const vehicle = await deps.dataStore.getVehicle(vehicleId);
      if (!vehicle || vehicle.ownerId !== caller.uid) {
        res.status(404).json({ error: 'VEHICLE_NOT_FOUND' });
        return;
      }

      let nextCoordMode: CoordMode = vehicle.coordMode;
      if (req.body?.coordMode !== undefined) {
        if (req.body.coordMode !== 'auto_wgs84' && req.body.coordMode !== 'gcj02') {
          res.status(400).json({ error: 'INVALID_COORD_MODE' });
          return;
        }
        nextCoordMode = req.body.coordMode;
      }

      const nextDisplayName =
        typeof req.body?.displayName === 'string' && req.body.displayName.trim()
          ? req.body.displayName.trim()
          : vehicle.displayName;

      const updated: VehicleRecord = {
        ...vehicle,
        coordMode: nextCoordMode,
        displayName: nextDisplayName,
        updatedAt: nowFn(),
      };
      await deps.dataStore.saveVehicle(updated);
      getOrHydrateEngine(updated);
      res.json({ ok: true, vehicle: updated });
    }),
  );

  app.delete(
    '/api/vehicles/:vehicleId',
    requireAuth,
    requireCompanionOwner,
    asyncRoute(async (req: AuthedRequest, res) => {
      const caller = req.caller!;
      const vehicleId = String(req.params.vehicleId);
      const ok = await deps.dataStore.deleteVehicle(vehicleId, caller.uid);
      if (!ok) {
        res.status(404).json({ error: 'VEHICLE_NOT_FOUND' });
        return;
      }
      engines.delete(vehicleId);
      res.json({ deleted: true });
    }),
  );

  app.get(
    '/api/vehicles/:vehicleId/dashboard',
    requireAuth,
    asyncRoute(async (req: AuthedRequest, res) => {
      const caller = req.caller!;
      const vehicleId = String(req.params.vehicleId);
      if (caller.deviceRole === 'spare_cockpit' && caller.vehicleId && caller.vehicleId !== vehicleId) {
        res.status(403).json({ error: 'SPARE_COCKPIT_VEHICLE_MISMATCH' });
        return;
      }
      const vehicle = await deps.dataStore.getVehicle(vehicleId);
      if (!vehicle || vehicle.ownerId !== caller.uid) {
        res.status(404).json({ error: 'VEHICLE_NOT_FOUND' });
        return;
      }
      const nowMs = nowFn();
      const entitlement = await membership.evaluateEntitlement(caller.uid, nowMs);
      const eng = getOrHydrateEngine(vehicle);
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
    }),
  );

  app.post(
    '/api/telemetry/ingest',
    requireAuth,
    asyncRoute(async (req: AuthedRequest, res) => {
      const caller = req.caller!;
      const vehicleId = String(req.body?.vehicleId || '');
      if (caller.deviceRole === 'spare_cockpit' && caller.vehicleId && caller.vehicleId !== vehicleId) {
        res.status(403).json({ error: 'SPARE_COCKPIT_VEHICLE_MISMATCH' });
        return;
      }
      const vehicle = await deps.dataStore.getVehicle(vehicleId);
      if (!vehicle || vehicle.ownerId !== caller.uid) {
        res.status(404).json({ error: 'VEHICLE_NOT_FOUND' });
        return;
      }
      const incoming = (req.body?.tick as Partial<TelemetryTick> | undefined) ?? {};
      const nowMs = nowFn();
      const profile = await deps.dataStore.getOrCreateUserProfile(caller.uid, caller.email);
      const baseTick = vehicle.latestTick ?? createInitialVehicleTick(vehicle, nowMs);
      const mergedTick: TelemetryTick = {
        ...baseTick,
        ...incoming,
        vehicleId: vehicle.vehicleId,
        ownerId: vehicle.ownerId,
        coordMode: vehicle.coordMode,
        timestampMs:
          typeof incoming.timestampMs === 'number' && Number.isFinite(incoming.timestampMs)
            ? incoming.timestampMs
            : nowMs,
      };
      const updatedVehicle = await ingestTickForVehicle(vehicle, mergedTick, profile.tariff);
      res.json({ ok: true, vehicle: updatedVehicle });
    }),
  );

  app.post(
    '/api/vehicles/:vehicleId/command',
    requireAuth,
    requireCompanionOwner,
    asyncRoute(async (req: AuthedRequest, res) => {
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
    }),
  );

  app.get(
    '/api/vehicles/:vehicleId/reports',
    requireAuth,
    asyncRoute(async (req: AuthedRequest, res) => {
      const caller = req.caller!;
      const vehicleId = String(req.params.vehicleId);
      if (caller.deviceRole === 'spare_cockpit' && caller.vehicleId && caller.vehicleId !== vehicleId) {
        res.status(403).json({ error: 'SPARE_COCKPIT_VEHICLE_MISMATCH' });
        return;
      }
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
    }),
  );

  app.put(
    '/api/settings/tariff',
    requireAuth,
    requireCompanionOwner,
    asyncRoute(async (req: AuthedRequest, res) => {
      const caller = req.caller!;
      const incoming = req.body as Partial<TariffConfig>;
      const current = (await deps.dataStore.getOrCreateUserProfile(caller.uid, caller.email)).tariff;

      const peakPricePerKwh =
        incoming.peakPricePerKwh === undefined
          ? current.peakPricePerKwh
          : Number(incoming.peakPricePerKwh);
      const flatPricePerKwh =
        incoming.flatPricePerKwh === undefined
          ? current.flatPricePerKwh
          : Number(incoming.flatPricePerKwh);
      const valleyPricePerKwh =
        incoming.valleyPricePerKwh === undefined
          ? current.valleyPricePerKwh
          : Number(incoming.valleyPricePerKwh);

      for (const val of [peakPricePerKwh, flatPricePerKwh, valleyPricePerKwh]) {
        if (!Number.isFinite(val) || val < 0 || val > 50) {
          res.status(400).json({ error: 'INVALID_TARIFF_PRICE' });
          return;
        }
      }

      const nextTariff: TariffConfig = {
        currency: incoming.currency || current.currency,
        peakPricePerKwh,
        flatPricePerKwh,
        valleyPricePerKwh,
        peakWindows: Array.isArray(incoming.peakWindows) ? incoming.peakWindows : current.peakWindows,
        valleyWindows: Array.isArray(incoming.valleyWindows) ? incoming.valleyWindows : current.valleyWindows,
      };
      const updated = await deps.dataStore.updateUserTariff(caller.uid, nextTariff);
      res.json({ tariff: updated.tariff });
    }),
  );

  app.post(
    '/api/pairing/create',
    requireAuth,
    requireCompanionOwner,
    asyncRoute(async (req: AuthedRequest, res) => {
      const caller = req.caller!;
      const vehicleId = String(req.body?.vehicleId || '');
      const vehicle = await deps.dataStore.getVehicle(vehicleId);
      if (!vehicle || vehicle.ownerId !== caller.uid) {
        res.status(404).json({ error: 'VEHICLE_NOT_FOUND' });
        return;
      }
      const pairing = await membership.createPairingCode(caller.uid, vehicleId, nowFn());
      res.json(pairing);
    }),
  );

  app.post(
    '/api/membership/checkout',
    requireAuth,
    requireCompanionOwner,
    asyncRoute(async (req: AuthedRequest, res) => {
      try {
        const caller = req.caller!;
        const planId = String(req.body?.planId || 'YEARLY') as Exclude<PlanId, 'TRIAL_15D'>;
        const providerName = String(req.body?.provider || 'SANDBOX');
        const receiptOrToken = String(req.body?.receiptOrToken || '');
        const nowMs = nowFn();

        let subscription;
        if (providerName === 'APPLE_IAP') {
          subscription = await membership.purchaseWithProvider(
            caller.uid,
            planId,
            appleIap,
            receiptOrToken,
            nowMs,
          );
        } else if (providerName === 'WECHAT_PAY') {
          subscription = await membership.purchaseWithProvider(
            caller.uid,
            planId,
            wechatPay,
            receiptOrToken,
            nowMs,
          );
        } else {
          subscription = await membership.purchaseWithSandbox(caller.uid, planId, nowMs);
        }
        const entitlement = await membership.evaluateEntitlement(caller.uid, nowMs);
        res.json({ subscription, entitlement });
      } catch (err) {
        res.status(400).json({ error: err instanceof Error ? err.message : 'CHECKOUT_FAILED' });
      }
    }),
  );

  app.post(
    '/api/membership/admin-grant',
    requireAuth,
    requireCompanionOwner,
    asyncRoute(async (req: AuthedRequest, res) => {
      const caller = req.caller!;
      const expected = (process.env.ADMIN_GRANT_KEY ?? '').trim();
      if (!expected) {
        res.status(503).json({ error: 'ADMIN_GRANT_NOT_CONFIGURED' });
        return;
      }
      const provided = typeof req.body?.adminKey === 'string' ? req.body.adminKey : '';
      if (!provided || !timingSafeKeyEquals(provided, expected)) {
        res.status(403).json({ error: 'INVALID_ADMIN_GRANT_KEY' });
        return;
      }
      const nowMs = nowFn();
      const subscription = await membership.grantAdminLifetimeVip(caller.uid, nowMs);
      const entitlement = await membership.evaluateEntitlement(caller.uid, nowMs);
      res.json({ subscription, entitlement });
    }),
  );

  app.post(
    '/api/simulator/:vehicleId/scenario',
    requireAuth,
    asyncRoute(async (req: AuthedRequest, res) => {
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
      const eng = getOrHydrateEngine(vehicle);
      res.json({
        scenario,
        vehicle,
        navSnapshot: eng.navSm.getSnapshot(),
        powerState: eng.powerEval.getState(),
      });
    }),
  );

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

  // Final Express error middleware to handle forwarded async rejections cleanly
  app.use((err: unknown, _req: Request, res: Response, _next: NextFunction) => {
    console.error('[server-error]', err);
    if (res.headersSent) return;
    res.status(500).json({ error: 'INTERNAL_SERVER_ERROR' });
  });

  return { app, httpServer, wsHub };
}
