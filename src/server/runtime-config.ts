import fs from 'node:fs';
import path from 'node:path';
import type { FirebaseAppletConfig, TariffConfig } from '../shared/types.js';

export function resolveListenTarget(env: NodeJS.ProcessEnv): {
  host: '0.0.0.0' | '127.0.0.1';
  port: number;
  publicLogUrl: string;
} {
  const parsedPort = Number(env.PORT || 8080);
  const port = Number.isFinite(parsedPort) && parsedPort > 0 ? parsedPort : 8080;
  const host: '0.0.0.0' | '127.0.0.1' = env.K_SERVICE ? '0.0.0.0' : '127.0.0.1';
  return {
    host,
    port,
    publicLogUrl: `http://localhost:${port}`,
  };
}

export function loadFirebaseAppletConfig(
  configPath: string = path.resolve(process.cwd(), 'firebase-applet-config.json'),
): FirebaseAppletConfig {
  const raw = fs.readFileSync(configPath, 'utf-8');
  const parsed = JSON.parse(raw) as Partial<FirebaseAppletConfig>;
  if (!parsed.projectId || !parsed.apiKey || !parsed.appId) {
    throw new Error(`Invalid firebase-applet-config.json at ${configPath}: missing projectId, apiKey, or appId`);
  }
  const firestoreDatabaseId = parsed.firestoreDatabaseId || 'tesla-cockpit-db';
  if (firestoreDatabaseId === '(default)') {
    throw new Error('Named Firestore Enterprise database required; (default) is not permitted');
  }
  return {
    projectId: parsed.projectId,
    appId: parsed.appId,
    apiKey: parsed.apiKey,
    authDomain: parsed.authDomain || `${parsed.projectId}.firebaseapp.com`,
    firestoreDatabaseId,
    storageBucket: parsed.storageBucket,
    messagingSenderId: parsed.messagingSenderId,
  };
}

export const DEFAULT_TARIFF_CONFIG: TariffConfig = {
  currency: 'CNY',
  peakPricePerKwh: 1.08,
  flatPricePerKwh: 0.68,
  valleyPricePerKwh: 0.32,
  peakWindows: [
    { startHour: 10, endHour: 12 },
    { startHour: 14, endHour: 19 },
  ],
  valleyWindows: [{ startHour: 0, endHour: 8 }],
};
