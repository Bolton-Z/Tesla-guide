import { afterEach, describe, expect, it } from 'vitest';
import fs from 'node:fs';
import path from 'node:path';
import WebSocket from 'ws';
import type http from 'node:http';
import type { AddressInfo } from 'node:net';
import { createServerApp, InMemoryAppDataStore } from '../src/server/app.js';
import { TelemetrySessionAggregator } from '../src/domain/analytics-engine.js';
import { DEFAULT_TARIFF_CONFIG } from '../src/server/runtime-config.js';
import { TRIAL_DURATION_MS } from '../src/domain/membership-service.js';
import type { TelemetryTick, WsServerFrame } from '../src/shared/types.js';

function collectFrames(ws: WebSocket): WsServerFrame[] {
  const frames: WsServerFrame[] = [];
  ws.on('message', (raw) => {
    frames.push(JSON.parse(raw.toString()) as WsServerFrame);
  });
  return frames;
}

describe('Whole-Branch Review Regression Suite (Findings #1, #4, #5, #6, #7, #8, #9)', () => {
  let activeServer: http.Server | null = null;
  const origAdminKey = process.env.ADMIN_GRANT_KEY;

  afterEach(async () => {
    if (origAdminKey === undefined) delete process.env.ADMIN_GRANT_KEY;
    else process.env.ADMIN_GRANT_KEY = origAdminKey;

    if (activeServer) {
      await new Promise<void>((r) => activeServer!.close(() => r()));
      activeServer = null;
    }
  });

  it('Finding #1: fails closed on /api/membership/admin-grant when ADMIN_GRANT_KEY is unset or wrong', async () => {
    delete process.env.ADMIN_GRANT_KEY;
    const { httpServer } = createServerApp({
      dataStore: new InMemoryAppDataStore(),
      verifyToken: async (t) => ({ uid: t, email: `${t}@test.com` }),
    });
    activeServer = httpServer;
    await new Promise<void>((r) => httpServer.listen(0, '127.0.0.1', () => r()));
    const port = (httpServer.address() as AddressInfo).port;

    const unsetRes = await fetch(`http://127.0.0.1:${port}/api/membership/admin-grant`, {
      method: 'POST',
      headers: { Authorization: 'Bearer user_a', 'Content-Type': 'application/json' },
      body: JSON.stringify({}),
    });
    expect(unsetRes.status).toBe(503);

    process.env.ADMIN_GRANT_KEY = 'super_secret_founder_key_2026';
    const wrongRes = await fetch(`http://127.0.0.1:${port}/api/membership/admin-grant`, {
      method: 'POST',
      headers: { Authorization: 'Bearer user_a', 'Content-Type': 'application/json' },
      body: JSON.stringify({ adminKey: 'wrong' }),
    });
    expect(wrongRes.status).toBe(403);

    const rightRes = await fetch(`http://127.0.0.1:${port}/api/membership/admin-grant`, {
      method: 'POST',
      headers: { Authorization: 'Bearer user_a', 'Content-Type': 'application/json' },
      body: JSON.stringify({ adminKey: 'super_secret_founder_key_2026' }),
    });
    expect(rightRes.status).toBe(200);
  });

  it('Finding #4 & #5: flushes due 2s NAV_STOP and 10s SLEEP_COCKPIT timers automatically without extra ticks, and hydrates activeNav across cold-start server restart', async () => {
    let clockMs = 1_736_000_000_000;
    const sharedStore = new InMemoryAppDataStore();

    const srv1 = createServerApp({
      dataStore: sharedStore,
      nowFn: () => clockMs,
      timerFlushIntervalMs: 30,
      verifyToken: async (t) => ({ uid: t, email: `${t}@test.com` }),
    });
    activeServer = srv1.httpServer;
    await new Promise<void>((r) => srv1.httpServer.listen(0, '127.0.0.1', () => r()));
    const port1 = (srv1.httpServer.address() as AddressInfo).port;
    const headers = { Authorization: 'Bearer owner_cold', 'Content-Type': 'application/json' };

    const bindRes = await fetch(`http://127.0.0.1:${port1}/api/vehicles/bind`, {
      method: 'POST',
      headers,
      body: JSON.stringify({ vin: 'LRW3E7FA9PC123456', displayName: 'Model 3' }),
    });
    const { vehicle } = (await bindRes.json()) as { vehicle: { vehicleId: string } };
    const vehicleId = vehicle.vehicleId;

    // Start navigation to Destination A
    await fetch(`http://127.0.0.1:${port1}/api/simulator/${vehicleId}/scenario`, {
      method: 'POST',
      headers,
      body: JSON.stringify({ scenario: 'start_nav_a' }),
    });

    // Simulate Cloud Run cold start: close srv1 and create fresh srv2 over same persistent store!
    await new Promise<void>((r) => srv1.httpServer.close(() => r()));
    activeServer = null;

    const srv2 = createServerApp({
      dataStore: sharedStore,
      nowFn: () => clockMs,
      timerFlushIntervalMs: 30,
      verifyToken: async (t) => ({ uid: t, email: `${t}@test.com` }),
    });
    activeServer = srv2.httpServer;
    await new Promise<void>((r) => srv2.httpServer.listen(0, '127.0.0.1', () => r()));
    const port2 = (srv2.httpServer.address() as AddressInfo).port;

    const ws = new WebSocket(
      `ws://127.0.0.1:${port2}/ws?token=owner_cold&vehicleId=${encodeURIComponent(vehicleId)}&role=spare_cockpit`,
    );
    const frames = collectFrames(ws);
    await new Promise<void>((r) => ws.once('open', () => r()));
    await new Promise((r) => setTimeout(r, 60));

    // Hydrated SNAPSHOT after cold start MUST still contain activeDestination!
    const snap = frames.find((f) => f.type === 'SNAPSHOT');
    expect(snap && snap.type === 'SNAPSHOT' ? snap.activeDestination?.name : null).toBe('深圳湾万象城');

    // Ingest a SINGLE tick that clears destination and locks car in P gear (no follow-up tick!)
    clockMs += 1000;
    const ingestRes = await fetch(`http://127.0.0.1:${port2}/api/telemetry/ingest`, {
      method: 'POST',
      headers,
      body: JSON.stringify({
        vehicleId,
        tick: {
          gear: 'P',
          speedKmh: 0,
          locked: true,
          doorOpen: false,
          driverSeatOccupied: false,
          bleConnected: false,
          usbCharging: true,
          destinationLat: null,
          destinationLng: null,
          destinationName: null,
        },
      }),
    });
    expect(ingestRes.status).toBe(200);

    // Advance virtual clock by 11 seconds WITHOUT sending any new telemetry tick -> periodic flusher must emit NAV_STOP & SLEEP_COCKPIT!
    clockMs += 11_000;
    await new Promise((r) => setTimeout(r, 120));

    expect(frames.some((f) => f.type === 'NAV_STOP')).toBe(true);
    expect(frames.some((f) => f.type === 'SLEEP_COCKPIT')).toBe(true);
    ws.close();
  });

  it('Finding #6, #7 & #8: blocks spare_cockpit from remote commands/unbind, prevents WS role spoofing on expired trial, avoids UID prefix collision, validates NaN tariffs, and handles OAuth callback', async () => {
    let clockMs = 1_736_000_000_000;
    const store = new InMemoryAppDataStore();
    const { httpServer } = createServerApp({
      dataStore: store,
      nowFn: () => clockMs,
      verifyToken: async (token) => {
        if (token.startsWith('spare:')) {
          const [, uid, vehId] = token.split(':');
          return { uid, email: null, deviceRole: 'spare_cockpit', vehicleId: vehId };
        }
        return { uid: token, email: `${token}@test.com` };
      },
      mintCustomToken: async (uid, claims) => `spare:${uid}:${claims.vehicleId}`,
    });
    activeServer = httpServer;
    await new Promise<void>((r) => httpServer.listen(0, '127.0.0.1', () => r()));
    const port = (httpServer.address() as AddressInfo).port;
    const base = `http://127.0.0.1:${port}`;

    // Finding #8: Two users sharing the same first 6 UID chars ('abcdef_user1' vs 'abcdef_user2') binding the same VIN pattern MUST NOT collide!
    const b1 = await fetch(`${base}/api/vehicles/bind`, {
      method: 'POST',
      headers: { Authorization: 'Bearer abcdef_user1', 'Content-Type': 'application/json' },
      body: JSON.stringify({ vin: 'LRW3E7FA9PC888888' }),
    });
    const b2 = await fetch(`${base}/api/vehicles/bind`, {
      method: 'POST',
      headers: { Authorization: 'Bearer abcdef_user2', 'Content-Type': 'application/json' },
      body: JSON.stringify({ vin: 'LRW3E7FA9PC888888' }),
    });
    const v1 = ((await b1.json()) as { vehicle: { vehicleId: string } }).vehicle.vehicleId;
    const v2 = ((await b2.json()) as { vehicle: { vehicleId: string } }).vehicle.vehicleId;
    expect(v1).not.toBe(v2);

    // Finding #8: NaN or negative tariff is rejected with 400
    const badTariff = await fetch(`${base}/api/settings/tariff`, {
      method: 'PUT',
      headers: { Authorization: 'Bearer abcdef_user1', 'Content-Type': 'application/json' },
      body: JSON.stringify({ peakPricePerKwh: 'not-a-number', valleyPricePerKwh: -2 }),
    });
    expect(badTariff.status).toBe(400);

    // Finding #8: OAuth callback route returns 200 HTML confirmation instead of 404
    const oauthCb = await fetch(`${base}/api/tesla/oauth/callback?code=demo_code&state=${encodeURIComponent(v1)}`);
    expect(oauthCb.status).toBe(200);

    // Finding #8: Update coordMode setting
    const settingsRes = await fetch(`${base}/api/vehicles/${v1}/settings`, {
      method: 'PUT',
      headers: { Authorization: 'Bearer abcdef_user1', 'Content-Type': 'application/json' },
      body: JSON.stringify({ coordMode: 'gcj02', displayName: 'Model Y 校准版' }),
    });
    expect(settingsRes.status).toBe(200);

    // Finding #7: Spare cockpit token MUST receive 403 on remote vehicle commands (unlock_doors / frunk_open) and DELETE vehicle!
    const spareToken = `spare:abcdef_user1:${v1}`;
    const cmdAttempt = await fetch(`${base}/api/vehicles/${v1}/command`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${spareToken}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ command: 'unlock_doors' }),
    });
    expect(cmdAttempt.status).toBe(403);

    const delAttempt = await fetch(`${base}/api/vehicles/${v1}`, {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${spareToken}` },
    });
    expect(delAttempt.status).toBe(403);

    // Finding #7: Expire 15-day trial -> even if WS passes ?role=companion_main, NAV_START is suppressed!
    clockMs += TRIAL_DURATION_MS + 10_000;
    const spoofWs = new WebSocket(
      `ws://127.0.0.1:${port}/ws?token=${encodeURIComponent(spareToken)}&vehicleId=${encodeURIComponent(v1)}&role=companion_main`,
    );
    const spoofFrames = collectFrames(spoofWs);
    await new Promise<void>((r) => spoofWs.once('open', () => r()));
    await fetch(`${base}/api/simulator/${v1}/scenario`, {
      method: 'POST',
      headers: { Authorization: 'Bearer abcdef_user1', 'Content-Type': 'application/json' },
      body: JSON.stringify({ scenario: 'start_nav_a' }),
    });
    await new Promise((r) => setTimeout(r, 60));
    expect(spoofFrames.some((f) => f.type === 'NAV_START')).toBe(false);
    expect(spoofFrames.some((f) => f.type === 'ENTITLEMENT_LOCKED')).toBe(true);
    spoofWs.close();
  });

  it('Finding #9 & #11: caps 3-hour 500ms routePoints under 1500 entries and ignores transient null gear while moving', () => {
    const agg = new TelemetrySessionAggregator();
    const t0 = 1_736_000_000_000;
    const baseTick: TelemetryTick = {
      vehicleId: 'v1',
      ownerId: 'u1',
      timestampMs: t0,
      coordMode: 'gcj02',
      lat: 22.5,
      lng: 113.9,
      speedKmh: 100,
      heading: 0,
      gear: 'D',
      locked: false,
      doorOpen: false,
      driverSeatOccupied: true,
      sentryMode: false,
      climateOn: true,
      insideTempC: 22,
      outsideTempC: 20,
      socPercent: 90,
      ratedRangeKm: 450,
      chargeLimitSoc: 90,
      chargeState: 'Disconnected',
      chargerType: null,
      chargerPowerKw: 0,
      energyRemainingKwh: 62,
      nominalFullPackKwh: 65,
      originalPackKwh: 66,
      odometerKm: 1000,
      destinationLat: null,
      destinationLng: null,
      destinationName: null,
    };

    // 4,000 ticks at 500ms intervals (incl. a transient gear: null glitch at i=500 while speedKmh=100)
    for (let i = 0; i < 4000; i++) {
      const out = agg.processTick(
        {
          ...baseTick,
          timestampMs: t0 + i * 500,
          gear: i === 500 ? null : 'D',
          speedKmh: 100,
          lat: 22.5 + i * 0.0001,
          odometerKm: 1000 + i * 0.015,
          energyRemainingKwh: 62 - i * 0.002,
        },
        DEFAULT_TARIFF_CONFIG,
      );
      expect(out.completedTrip).toBeUndefined();
    }

    const done = agg.processTick(
      {
        ...baseTick,
        timestampMs: t0 + 4001 * 500,
        gear: 'P',
        speedKmh: 0,
        lat: 22.9,
        odometerKm: 1060,
        energyRemainingKwh: 54,
      },
      DEFAULT_TARIFF_CONFIG,
    );
    expect(done.completedTrip).toBeDefined();
    expect(done.completedTrip!.routePoints.length).toBeLessThanOrEqual(1500);
    expect(done.completedTrip!.distanceKm).toBeCloseTo(60, 0);
  });

  it('pins EC P-256 public key PEM from config/tesla-3p-public-key.pem and honors TESLA_CLIENT_ID / TESLA_PUBLIC_HOST', async () => {
    const origClientId = process.env.TESLA_CLIENT_ID;
    const origPublicHost = process.env.TESLA_PUBLIC_HOST;
    const origPem = process.env.TESLA_PUBLIC_KEY_PEM;
    delete process.env.TESLA_PUBLIC_KEY_PEM;
    process.env.TESLA_CLIENT_ID = '007e3ab2-d1a6-49ca-a92b-c3af80a70190';
    process.env.TESLA_PUBLIC_HOST = 'twanjia-cockpit.cloud.run';

    try {
      const { httpServer } = createServerApp({
        dataStore: new InMemoryAppDataStore(),
        verifyToken: async (t) => ({ uid: t, email: `${t}@test.com` }),
      });
      activeServer = httpServer;
      await new Promise<void>((r) => httpServer.listen(0, '127.0.0.1', () => r()));
      const port = (httpServer.address() as AddressInfo).port;
      const base = `http://127.0.0.1:${port}`;

      const pemRes = await fetch(`${base}/.well-known/appspecific/com.tesla.3p.public-key.pem`);
      expect(pemRes.status).toBe(200);
      const servedPem = await pemRes.text();
      const expectedPem = fs.readFileSync(
        path.resolve(process.cwd(), 'config', 'tesla-3p-public-key.pem'),
        'utf8',
      );
      expect(servedPem).toBe(expectedPem);

      const bindRes = await fetch(`${base}/api/vehicles/bind`, {
        method: 'POST',
        headers: { Authorization: 'Bearer owner_cn', 'Content-Type': 'application/json' },
        body: JSON.stringify({ vin: 'LRW3E7FA9PC999999', region: 'cn', displayName: 'Model Y' }),
      });
      expect(bindRes.status).toBe(200);
      const body = (await bindRes.json()) as { oauthUrl: string; virtualKeyUrl: string };
      expect(body.oauthUrl).toContain('client_id=007e3ab2-d1a6-49ca-a92b-c3af80a70190');
      expect(body.oauthUrl).toContain(
        'redirect_uri=https%3A%2F%2Ftwanjia-cockpit.cloud.run%2Fapi%2Ftesla%2Foauth%2Fcallback',
      );
      expect(body.virtualKeyUrl).toBe('https://tesla.cn/_ak/twanjia-cockpit.cloud.run');
    } finally {
      if (origClientId === undefined) delete process.env.TESLA_CLIENT_ID;
      else process.env.TESLA_CLIENT_ID = origClientId;
      if (origPublicHost === undefined) delete process.env.TESLA_PUBLIC_HOST;
      else process.env.TESLA_PUBLIC_HOST = origPublicHost;
      if (origPem === undefined) delete process.env.TESLA_PUBLIC_KEY_PEM;
      else process.env.TESLA_PUBLIC_KEY_PEM = origPem;
    }
  });
});
