import { afterEach, describe, expect, it } from 'vitest';
import WebSocket from 'ws';
import type http from 'node:http';
import type { AddressInfo } from 'node:net';
import { createServerApp, InMemoryAppDataStore } from '../src/server/app.js';
import { resolveTeslaRegionEndpoints } from '../src/server/tesla-fleet-adapter.js';
import { TRIAL_DURATION_MS } from '../src/domain/membership-service.js';
import type { WsServerFrame } from '../src/shared/types.js';

function waitForFrames(
  ws: WebSocket,
  predicate: (frames: WsServerFrame[]) => boolean,
  timeoutMs = 3000,
): Promise<WsServerFrame[]> {
  return new Promise((resolve, reject) => {
    const collected: WsServerFrame[] = [];
    const timer = setTimeout(() => {
      reject(new Error(`Timed out waiting for WS frames. Got: ${collected.map((f) => f.type).join(',')}`));
    }, timeoutMs);
    ws.on('message', (raw) => {
      const parsed = JSON.parse(raw.toString()) as WsServerFrame;
      collected.push(parsed);
      if (predicate(collected)) {
        clearTimeout(timer);
        resolve(collected);
      }
    });
  });
}

describe('Express + WebSocket Server, Tesla Fleet Adapter & Simulator', () => {
  let activeServer: http.Server | null = null;

  afterEach(async () => {
    if (activeServer) {
      await new Promise<void>((resolve) => activeServer!.close(() => resolve()));
      activeServer = null;
    }
  });

  it('routes Tesla CN vs Global endpoints and serves valid ECDSA P-256 public key PEM', async () => {
    expect(resolveTeslaRegionEndpoints('cn')).toEqual({
      authBaseUrl: 'https://auth.tesla.cn',
      fleetApiBaseUrl: 'https://fleet-api.prd.cn.vn.cloud.tesla.cn',
    });
    expect(resolveTeslaRegionEndpoints('global')).toEqual({
      authBaseUrl: 'https://auth.tesla.com',
      fleetApiBaseUrl: 'https://fleet-api.prd.na.vn.cloud.tesla.com',
    });

    const { httpServer } = createServerApp({
      dataStore: new InMemoryAppDataStore(),
      verifyToken: async (t) => ({ uid: t, email: `${t}@test.local` }),
      mintCustomToken: async (uid, claims) => `custom_${uid}_${claims.deviceRole}`,
    });
    activeServer = httpServer;
    await new Promise<void>((r) => httpServer.listen(0, '127.0.0.1', () => r()));
    const port = (httpServer.address() as AddressInfo).port;

    const pemRes = await fetch(`http://127.0.0.1:${port}/.well-known/appspecific/com.tesla.3p.public-key.pem`);
    expect(pemRes.status).toBe(200);
    const pemText = await pemRes.text();
    expect(pemText).toContain('-----BEGIN PUBLIC KEY-----');
    expect(pemText).toContain('-----END PUBLIC KEY-----');
  });

  it('streams full driving lifecycle over WebSocket, archives trips/charges, pairs spare phone, and enforces 15-day expiry cockpit lock', async () => {
    let clockMs = 1_735_000_000_000;
    const dataStore = new InMemoryAppDataStore();
    const { httpServer } = createServerApp({
      dataStore,
      nowFn: () => clockMs,
      verifyToken: async (token) => {
        if (token.startsWith('custom:')) {
          const [, uid] = token.split(':');
          return { uid, email: null, deviceRole: 'spare_cockpit' };
        }
        return { uid: token, email: `${token}@owner.com` };
      },
      mintCustomToken: async (uid, claims) => `custom:${uid}:${claims.deviceRole}`,
    });
    activeServer = httpServer;
    await new Promise<void>((r) => httpServer.listen(0, '127.0.0.1', () => r()));
    const port = (httpServer.address() as AddressInfo).port;
    const baseUrl = `http://127.0.0.1:${port}`;
    const authHeaders = {
      Authorization: 'Bearer owner_1',
      'Content-Type': 'application/json',
    };

    // 1. Bind Tesla vehicle -> starts 15-day VIP trial
    const bindRes = await fetch(`${baseUrl}/api/vehicles/bind`, {
      method: 'POST',
      headers: authHeaders,
      body: JSON.stringify({
        vin: 'LRW3E7FA9PC888888',
        displayName: '我的 Model 3 焕新版',
        modelName: 'Model 3',
        region: 'cn',
        coordMode: 'auto_wgs84',
        originalPackKwh: 66.0,
      }),
    });
    expect(bindRes.status).toBe(200);
    const bindBody = (await bindRes.json()) as { vehicle: { vehicleId: string }; subscription: { status: string } };
    expect(bindBody.subscription.status).toBe('TRIAL');
    const vehicleId = bindBody.vehicle.vehicleId;

    // 2. Create 6-digit pairing code on main phone & claim on spare phone
    const pairCreateRes = await fetch(`${baseUrl}/api/pairing/create`, {
      method: 'POST',
      headers: authHeaders,
      body: JSON.stringify({ vehicleId }),
    });
    const { code } = (await pairCreateRes.json()) as { code: string };
    expect(code).toMatch(/^\d{6}$/);

    const pairClaimRes = await fetch(`${baseUrl}/api/pairing/claim`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ code, deviceId: 'xiaomi_spare_pad' }),
    });
    expect(pairClaimRes.status).toBe(200);
    const claimBody = (await pairClaimRes.json()) as { customToken: string; vehicleId: string };
    expect(claimBody.vehicleId).toBe(vehicleId);

    // 3. Connect spare_cockpit WebSocket using minted custom token
    const ws = new WebSocket(
      `ws://127.0.0.1:${port}/ws?token=${encodeURIComponent(claimBody.customToken)}&vehicleId=${vehicleId}&role=spare_cockpit`,
    );
    const initialFramesPromise = waitForFrames(ws, (f) => f.some((x) => x.type === 'SNAPSHOT'));
    await new Promise<void>((r) => ws.once('open', () => r()));
    const initialFrames = await initialFramesPromise;
    expect(initialFrames[0]?.type).toBe('SNAPSHOT');

    // 4. Drive lifecycle scenarios: start_nav_a -> reroute_nav_b -> cancel_nav -> complete_trip_and_lock -> door_unlock
    const lifecycleFramesPromise = waitForFrames(
      ws,
      (f) =>
        f.some((x) => x.type === 'NAV_START') &&
        f.some((x) => x.type === 'NAV_REROUTE') &&
        f.some((x) => x.type === 'NAV_STOP') &&
        f.some((x) => x.type === 'SLEEP_COCKPIT') &&
        f.some((x) => x.type === 'WAKE_COCKPIT'),
    );

    for (const scenario of [
      'start_nav_a',
      'tunnel_flicker',
      'reroute_nav_b',
      'cancel_nav',
      'complete_trip_and_lock',
      'door_unlock',
      'fast_charge_session',
    ]) {
      clockMs += 15_000;
      const simRes = await fetch(`${baseUrl}/api/simulator/${vehicleId}/scenario`, {
        method: 'POST',
        headers: authHeaders,
        body: JSON.stringify({ scenario }),
      });
      expect(simRes.status).toBe(200);
    }

    const lifecycleFrames = await lifecycleFramesPromise;
    const navReroute = lifecycleFrames.find((f) => f.type === 'NAV_REROUTE');
    expect(navReroute && navReroute.type === 'NAV_REROUTE' ? navReroute.event.destination?.name : '').toContain('深圳北站');

    // 5. Verify remote command & archived trip + charging + SOH reports
    const cmdRes = await fetch(`${baseUrl}/api/vehicles/${vehicleId}/command`, {
      method: 'POST',
      headers: authHeaders,
      body: JSON.stringify({ command: 'climate_warm' }),
    });
    expect(cmdRes.status).toBe(200);

    const reportsRes = await fetch(`${baseUrl}/api/vehicles/${vehicleId}/reports`, {
      headers: authHeaders,
    });
    const reports = (await reportsRes.json()) as {
      trips: unknown[];
      chargingSessions: unknown[];
      batterySnapshots: unknown[];
    };
    expect(reports.trips.length).toBeGreaterThanOrEqual(1);
    expect(reports.chargingSessions.length).toBeGreaterThanOrEqual(1);
    expect(reports.batterySnapshots.length).toBeGreaterThanOrEqual(1);

    // 6. Advance clock past 15-day trial -> cockpit nav locks with ENTITLEMENT_LOCKED, while companion dashboard still works!
    clockMs += TRIAL_DURATION_MS + 60_000;
    const lockedPromise = waitForFrames(ws, (f) => f.some((x) => x.type === 'ENTITLEMENT_LOCKED'));
    await fetch(`${baseUrl}/api/simulator/${vehicleId}/scenario`, {
      method: 'POST',
      headers: authHeaders,
      body: JSON.stringify({ scenario: 'start_nav_a' }),
    });
    const lockedFrames = await lockedPromise;
    expect(lockedFrames.some((f) => f.type === 'NAV_START')).toBe(false);
    expect(lockedFrames.some((f) => f.type === 'ENTITLEMENT_LOCKED')).toBe(true);

    const dashAfterExpiry = await fetch(`${baseUrl}/api/vehicles/${vehicleId}/dashboard`, {
      headers: authHeaders,
    });
    expect(dashAfterExpiry.status).toBe(200);

    ws.close();
  });
});
