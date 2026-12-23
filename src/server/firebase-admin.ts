import { getApps, initializeApp, type App } from 'firebase-admin/app';
import { getAuth } from 'firebase-admin/auth';
import { getFirestore, type Firestore } from 'firebase-admin/firestore';
import { loadFirebaseAppletConfig } from './runtime-config.js';
import type { DeviceRole } from '../shared/types.js';

export interface VerifiedCaller {
  uid: string;
  email: string | null;
  displayName?: string | null;
  deviceRole?: DeviceRole;
  vehicleId?: string;
}

let cachedAdminApp: App | null = null;
let cachedFirestore: Firestore | null = null;

export function getFirebaseAdminApp(): App {
  if (cachedAdminApp) return cachedAdminApp;
  const existing = getApps();
  if (existing.length > 0) {
    cachedAdminApp = existing[0]!;
    return cachedAdminApp;
  }
  const cfg = loadFirebaseAppletConfig();
  cachedAdminApp = initializeApp({ projectId: cfg.projectId });
  return cachedAdminApp;
}

export function getNamedFirestoreAdmin(): Firestore {
  if (cachedFirestore) return cachedFirestore;
  const cfg = loadFirebaseAppletConfig();
  const app = getFirebaseAdminApp();
  cachedFirestore = getFirestore(app, cfg.firestoreDatabaseId);
  return cachedFirestore;
}

export async function verifyFirebaseIdToken(idToken: string): Promise<VerifiedCaller> {
  const app = getFirebaseAdminApp();
  const decoded = await getAuth(app).verifyIdToken(idToken);
  return {
    uid: decoded.uid,
    email: decoded.email ?? null,
    displayName: decoded.name ?? null,
    deviceRole: (decoded.deviceRole as DeviceRole | undefined) ?? undefined,
    vehicleId: (decoded.vehicleId as string | undefined) ?? undefined,
  };
}

export async function mintSpareCockpitCustomToken(
  ownerUid: string,
  claims: { deviceRole: DeviceRole; deviceId: string; vehicleId: string },
): Promise<string> {
  const app = getFirebaseAdminApp();
  return getAuth(app).createCustomToken(ownerUid, claims);
}
