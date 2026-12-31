import { afterEach, describe, expect, it } from 'vitest';
import type http from 'node:http';
import type { AddressInfo } from 'node:net';
import {
  createServerApp,
  InMemoryAppDataStore,
  type FirebaseAuthProxy,
} from '../src/server/app.js';

function createMockAuthProxy(): FirebaseAuthProxy {
  return {
    async signInAnonymously() {
      return {
        idToken: 'mock_anon_id_token',
        refreshToken: 'mock_anon_refresh_token',
        uid: 'uid_anon_001',
        expiresIn: 3600,
      };
    },
    async signUpWithEmail(email: string) {
      return {
        idToken: `mock_signup_token_${email}`,
        refreshToken: 'mock_signup_refresh',
        uid: 'uid_email_001',
        email,
        expiresIn: 3600,
      };
    },
    async signInWithEmail(email: string) {
      return {
        idToken: `mock_signin_token_${email}`,
        refreshToken: 'mock_signin_refresh',
        uid: 'uid_email_001',
        email,
        expiresIn: 3600,
      };
    },
    async exchangeCustomToken(customToken: string) {
      return {
        idToken: `exchanged_for_${customToken}`,
        refreshToken: 'mock_spare_refresh',
        uid: 'uid_owner_001',
        expiresIn: 3600,
      };
    },
    async refreshIdToken(refreshToken: string) {
      return {
        idToken: `refreshed_from_${refreshToken}`,
        refreshToken: `${refreshToken}_next`,
        uid: 'uid_anon_001',
        expiresIn: 3600,
      };
    },
  };
}

describe('China-Friendly Server-Proxied Auth & Pairing Exchange', () => {
  let activeServer: http.Server | null = null;

  afterEach(async () => {
    if (activeServer) {
      await new Promise<void>((r) => activeServer!.close(() => r()));
      activeServer = null;
    }
  });

  it('provisions quick-start anonymous session with auto-bound starter vehicle and 15-day trial', async () => {
    const store = new InMemoryAppDataStore();
    const { httpServer } = createServerApp({
      dataStore: store,
      authProxy: createMockAuthProxy(),
      verifyToken: async (token) => {
        if (token === 'mock_anon_id_token') {
          return { uid: 'uid_anon_001', email: 'anon@local.test' };
        }
        throw new Error('INVALID_TOKEN');
      },
    });
    activeServer = httpServer;
    await new Promise<void>((r) => httpServer.listen(0, '127.0.0.1', () => r()));
    const port = (httpServer.address() as AddressInfo).port;

    const quickRes = await fetch(`http://127.0.0.1:${port}/api/auth/quick-start`, {
      method: 'POST',
    });
    expect(quickRes.status).toBe(200);
    const quickBody = (await quickRes.json()) as {
      idToken: string;
      refreshToken: string;
      uid: string;
      vehicles: Array<{ vehicleId: string }>;
      entitlement: { status: string; daysRemaining: number };
    };
    expect(quickBody.idToken).toBe('mock_anon_id_token');
    expect(quickBody.refreshToken).toBe('mock_anon_refresh_token');
    expect(quickBody.vehicles.length).toBeGreaterThan(0);
    expect(quickBody.vehicles[0].vehicleId).toBeTruthy();
    expect(quickBody.entitlement.status).toBe('TRIAL');
    expect(quickBody.entitlement.daysRemaining).toBe(15);

    const meRes = await fetch(`http://127.0.0.1:${port}/api/me`, {
      headers: { Authorization: `Bearer ${quickBody.idToken}` },
    });
    expect(meRes.status).toBe(200);
    const meBody = (await meRes.json()) as { vehicles: unknown[] };
    expect(meBody.vehicles.length).toBe(1);
  });

  it('supports email signup, email signin, token refresh, and server-side customToken exchange on /api/pairing/claim', async () => {
    const store = new InMemoryAppDataStore();
    const { httpServer } = createServerApp({
      dataStore: store,
      authProxy: createMockAuthProxy(),
      verifyToken: async (token) => ({ uid: 'uid_email_001', email: token }),
      mintCustomToken: async () => 'signed.custom.jwt',
    });
    activeServer = httpServer;
    await new Promise<void>((r) => httpServer.listen(0, '127.0.0.1', () => r()));
    const port = (httpServer.address() as AddressInfo).port;

    const signupRes = await fetch(`http://127.0.0.1:${port}/api/auth/email-signup`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: 'driver@tesla.cn', password: 'password123' }),
    });
    expect(signupRes.status).toBe(200);
    const signupBody = (await signupRes.json()) as {
      idToken: string;
      vehicles: Array<{ vehicleId: string }>;
    };
    expect(signupBody.idToken).toBe('mock_signup_token_driver@tesla.cn');

    const signinRes = await fetch(`http://127.0.0.1:${port}/api/auth/email-signin`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: 'driver@tesla.cn', password: 'password123' }),
    });
    expect(signinRes.status).toBe(200);

    const refreshRes = await fetch(`http://127.0.0.1:${port}/api/auth/refresh`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ refreshToken: 'mock_signup_refresh' }),
    });
    expect(refreshRes.status).toBe(200);
    const refreshBody = (await refreshRes.json()) as { idToken: string };
    expect(refreshBody.idToken).toBe('refreshed_from_mock_signup_refresh');

    const codeRes = await fetch(`http://127.0.0.1:${port}/api/pairing/create`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${signupBody.idToken}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ vehicleId: signupBody.vehicles[0].vehicleId }),
    });
    expect(codeRes.status).toBe(200);
    const { code } = (await codeRes.json()) as { code: string };

    const claimRes = await fetch(`http://127.0.0.1:${port}/api/pairing/claim`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ code }),
    });
    expect(claimRes.status).toBe(200);
    const claimBody = (await claimRes.json()) as { idToken?: string; refreshToken?: string };
    expect(claimBody.idToken).toBe('exchanged_for_signed.custom.jwt');
    expect(claimBody.refreshToken).toBe('mock_spare_refresh');
  });
});
