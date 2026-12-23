# Tesla Full-Screen Sync Navigation Cockpit & Companion Manager Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build and deploy the Phase 1 Tesla full-screen lane-level sync navigation cockpit and companion manager system: a live Google Cloud Run + Firebase Auth + Firestore Enterprise backend (with Web Companion/Simulator Console and Tesla Virtual Key endpoint) paired with a dual-mode Flutter Android/iOS app bridging native Amap lane-level navigation, `sherpa-onnx` offline Chinese voice commands, and spare-phone auto wake/sleep.

**Architecture:** A single Node.js 22 TypeScript server (`src/server.ts`, deployed source-first to Cloud Run on `$PORT` without a `Dockerfile`) authenticates callers via Firebase Admin `verifyIdToken`, persists multi-tenant records in a named Firestore Enterprise database, runs the stateful Tesla navigation sync & trip/charging/SOH analytics engines, streams millisecond events over WebSocket (`/ws`), and serves both the Tesla public key (`/.well-known/appspecific/com.tesla.3p.public-key.pem`) and a live Web Companion/Simulator Console. A Flutter app in `mobile/` isolates **Cockpit Kiosk Mode** (100% full-screen native Amap `AMapNaviDriveView` PlatformView, offline KWS voice control, OS power automation) from **Companion Manager Mode** (4 tabs for vehicle controls, trips/charging tariffs, battery SOH, and 6-digit spare-phone pairing / 15-day trial & VIP membership).

**Tech Stack:** Node.js 22, TypeScript, Express, `ws`, `firebase` Web SDK, `firebase-admin`, Vite + React (Web Console), Vitest, Google Cloud Run (`nodejs22`), Firestore Enterprise, Firebase Authentication (Google Sign-In + Custom Tokens), Flutter 3.50 / Dart 3.14, Kotlin (Android PlatformView / `WakeLock` / `DevicePolicyManager`), Swift (iOS `FlutterPlatformView` / OLED zero-brightness sleep), Amap Navi SDK v10+, `sherpa-onnx` FFI KWS.

**Spec:** `docs/superpowers/specs/2026-12-23-tesla-cockpit-companion-design.md`

## Global Constraints

- **No Dockerfile on Cloud Run Starter Tier:** Deploy source directly with `gcloud alpha run deploy` (`--no-build --base-image=nodejs22 --run-upload --max=1 --no-cpu-boost` on Starter Tier); `package.json` `"scripts.start"` MUST execute `"node dist/server.js"`.
- **Port & Host Binding:** Listen on `Number(process.env.PORT || 8080)` bound to `process.env.K_SERVICE ? '0.0.0.0' : '127.0.0.1'`; log `http://localhost:${PORT}`.
- **Authentication:** Use Firebase Authentication (Google Sign-In on Web/Main Phone; Firebase Admin `createCustomToken(ownerUid, { deviceRole: 'spare_cockpit', deviceId })` for 6-digit spare-phone pairing). Never implement custom password/bcrypt/JWT auth.
- **Named Firestore Database:** Use a named Firestore Enterprise database (`tesla-cockpit-db`, `--free-tier-limited` on Starter Tier) stored in `firebase-applet-config.json` (`firestoreDatabaseId`), never `(default)`.
- **100% Pure Navigation Cockpit:** Cockpit Kiosk Mode MUST give 100% screen area to navigation; NEVER render tire pressure, battery gauges, media cards, or remote control buttons inside Cockpit Kiosk Mode.
- **Navigation Sync Thresholds:** Emit `NAV_START` on `Invalid -> Valid`; emit `NAV_REROUTE` immediately when Haversine distance > `50` meters OR (distance > `15` meters AND `destinationName` changed); emit `NAV_STOP` only after `Invalid` persists for `2000` ms debounce.
- **Spare-Phone Auto-Sleep Threshold:** Enter sleep only when `gear === 'P' && locked === true && driverSeatOccupied === false` continuously for `10000` ms (ignoring `usbCharging` so Tesla Sentry Mode never blocks sleep).
- **15-Day Trial & Expiry Lock:** First vehicle bind grants `15` days (`1_296_000_000` ms) full VIP trial idempotently per `uid`; upon expiry, lock Cockpit navigation (`ENTITLEMENT_LOCKED`) and set `telemetryStreamEnabled = false` while keeping Companion Manager on-demand status and historical reports accessible.
- **Domain-Focused UI Copy:** User-facing UI copy MUST focus strictly on Tesla owner features and never mention underlying cloud/database stack names (except standard "Sign in with Google" and map attributions).

## Review Focus

1. **Out-of-Mainland coordinates or pre-shifted GCJ-02 coordinates:** `toAmapDestination(lat, lng, coordMode)` must NOT apply WGS-84 → GCJ-02 offset when coordinates fall outside Mainland China (e.g., Hong Kong / overseas) or when `coordMode === 'gcj02'`, preventing 500m destination shifts near borders. (Pinned in Task 2)
2. **Tunnel signal flicker (< 2000 ms `Invalid` destination) returning to the same destination:** `NavigationSyncStateMachine` must cancel the pending `NAV_STOP` timer and emit zero `NAV_STOP` / `NAV_START` events so navigation does not restart under overpasses. (Pinned in Task 2)
3. **Traffic-light stop in `P`/`D` while occupied vs. Sentry Mode keeping USB power on after lock:** Power evaluator must never sleep while `locked === false` or `driverSeatOccupied === true`, and MUST sleep after `10000` ms when `gear === 'P' && locked === true && !driverSeatOccupied` even when `usbCharging === true`. (Pinned in Task 2 & Task 8)
4. **Unbinding and re-binding a vehicle to reset the 15-day free trial:** `MembershipService.activateTrialOnFirstBind(uid, nowMs)` must record `trialStartedAt` permanently on `subscriptions/{uid}` so re-binding never extends or resets an existing/expired trial. (Pinned in Task 4)
5. **Expired (> 5 min) or already-claimed 6-digit spare-phone pairing code:** `MembershipService.claimPairingCode(code, deviceId, nowMs)` must throw `PAIRING_CODE_EXPIRED` after `300_000` ms and `PAIRING_CODE_USED` on second claim attempt. (Pinned in Task 4)

---

### Task 1: Google Cloud Starter Tier Provisioning, Workspace Scaffolding & Shared Domain Contracts

**Files:**
- Create: `.firebaserc`
- Create: `firebase-applet-config.json`
- Create: `.gitignore`
- Create: `.gcloudignore`
- Create: `package.json`
- Create: `tsconfig.json`
- Create: `tsconfig.server.json`
- Create: `vitest.config.ts`
- Create: `src/shared/types.ts`
- Create: `src/server/runtime-config.ts`
- Test: `tests/runtime-config.test.ts`

**Interfaces:**
- Consumes: Google Cloud Starter Tier project & Firebase Web App SDK config (`firebase-applet-config.json`).
- Produces:
  - `src/shared/types.ts`: `CoordMode = 'auto_wgs84' | 'gcj02'`, `TeslaRegion = 'cn' | 'global'`, `ShiftGear = 'P' | 'D' | 'R' | 'N'`, `TelemetryTick`, `ActiveNavDestination`, `NavSyncEvent` (`'NAV_START' | 'NAV_REROUTE' | 'NAV_STOP'`), `CockpitPowerAction` (`'WAKE_COCKPIT' | 'SLEEP_COCKPIT'`), `SubscriptionRecord`, `SubscriptionStatus` (`'TRIAL' | 'VIP_ACTIVE' | 'EXPIRED'`), `PlanId` (`'TRIAL_15D' | 'MONTHLY' | 'QUARTERLY' | 'YEARLY' | 'LIFETIME'`), `TripRecord`, `ChargingSessionRecord`, `BatteryHealthSnapshot`, `TariffConfig`, `WsServerFrame`.
  - `src/server/runtime-config.ts`: `resolveListenTarget(env: NodeJS.ProcessEnv): { host: '0.0.0.0' | '127.0.0.1'; port: number; publicLogUrl: string }`, `loadFirebaseAppletConfig(path?: string): FirebaseAppletConfig`.

- [ ] **Step 1: Provision Google Cloud Starter Tier project, Firebase Web App, named Firestore Enterprise DB (`tesla-cockpit-db`), and Google Sign-In provider**

Run (after user confirms Starter Tier ToS):
```bash
gcloud alpha express projects create --no-write-metadata --auto-accept-tos-ids=cloud,starter-tier-additional-terms-of-service,pantheon,gmp-demo-api-key,firebase,universal,firebase_b2b --set-default-project --quiet
```
Verify effective Starter Tier tag `google/system:managedBy/GCP-SaaS`, sync `.firebaserc` & `gcloud config set project`, resolve canonical `REGION`, create/fetch Firebase Web App into `firebase-applet-config.json`, create named Firestore Enterprise DB `tesla-cockpit-db` with `--edition=enterprise --enable-firestore-data-access --enable-realtime-updates --free-tier-limited`, write `"firestoreDatabaseId": "tesla-cockpit-db"` into `firebase-applet-config.json`, and enable Firebase Auth Google provider with `--redirect-uris="http://localhost"`.

- [ ] **Step 2: Scaffold `package.json`, TypeScript configs, `.gitignore`, `.gcloudignore`, and write failing test `tests/runtime-config.test.ts`**

Configure `.gcloudignore` to exclude `.git/`, `.env*`, `mobile/`, `tests/`, `.cache/`, `node_modules/.cache/`, `coverage/`, `*.map`, `*.d.ts`, `*.tsbuildinfo` while keeping `node_modules/` and `dist/` unignored. Install dependencies with `bun install` (`express`, `ws`, `firebase`, `firebase-admin`, `react`, `react-dom`, `lucide-react`; dev: `typescript`, `vite`, `@vitejs/plugin-react`, `vitest`, `@types/express`, `@types/ws`, `@types/node`, `@types/react`, `@types/react-dom`).

```typescript
// tests/runtime-config.test.ts
import { describe, expect, it } from 'vitest';
import { resolveListenTarget } from '../src/server/runtime-config.js';

describe('resolveListenTarget', () => {
  it('binds 127.0.0.1:8080 locally and logs localhost', () => {
    expect(resolveListenTarget({})).toEqual({
      host: '127.0.0.1',
      port: 8080,
      publicLogUrl: 'http://localhost:8080',
    });
  });

  it('binds 0.0.0.0:$PORT in Cloud Run when K_SERVICE is set', () => {
    expect(resolveListenTarget({ K_SERVICE: 'tesla-cockpit', PORT: '9090' })).toEqual({
      host: '0.0.0.0',
      port: 9090,
      publicLogUrl: 'http://localhost:9090',
    });
  });
});
```

- [ ] **Step 3: Run test to verify it fails**

Run: `bun run test tests/runtime-config.test.ts`
Expected: FAIL with module `../src/server/runtime-config.js` not found.

- [ ] **Step 4: Implement `src/shared/types.ts` and `src/server/runtime-config.ts`**

Define all shared TypeScript domain types and implement `resolveListenTarget` and `loadFirebaseAppletConfig`.

- [ ] **Step 5: Run test to verify it passes and commit**

Run: `bun run test tests/runtime-config.test.ts`
Expected: PASS (2 passed).

```bash
git add .gitignore .gcloudignore package.json bun.lock tsconfig.json tsconfig.server.json vitest.config.ts src/shared/types.ts src/server/runtime-config.ts tests/runtime-config.test.ts
git commit -m "feat(core): scaffold Cloud Run project and shared domain contracts"
```

---

### Task 2: Coordinate Converter, Navigation Sync State Machine & Presence Power Evaluator

**Files:**
- Create: `src/domain/geo.ts`
- Create: `src/domain/nav-state-machine.ts`
- Create: `src/domain/power-presence.ts`
- Test: `tests/nav-state-machine.test.ts`
- Test: `tests/power-presence.test.ts`

**Interfaces:**
- Consumes: `CoordMode`, `TelemetryTick`, `ActiveNavDestination`, `NavSyncEvent`, `CockpitPowerAction` from `src/shared/types.ts`.
- Produces:
  - `src/domain/geo.ts`: `haversineMeters(a: { lat: number; lng: number }, b: { lat: number; lng: number }): number`, `isInsideMainlandChina(lat: number, lng: number): boolean`, `toAmapDestination(lat: number, lng: number, mode: CoordMode): { gcjLat: number; gcjLng: number; shifted: boolean }`.
  - `src/domain/nav-state-machine.ts`: `class NavigationSyncStateMachine` with `ingest(tick: { destinationLat: number | null; destinationLng: number | null; destinationName: string | null; routeLine?: string | null; minutesToArrival?: number | null; expectedSocAtArrival?: number | null; coordMode: CoordMode; nowMs: number }): NavSyncEvent | null`, `flushDueTimers(nowMs: number): NavSyncEvent | null`, `getSnapshot(): { mode: 'IDLE_CRUISE' | 'NAVIGATING'; active: ActiveNavDestination | null }`.
  - `src/domain/power-presence.ts`: `class PresencePowerEvaluator` with `ingest(signal: { gear: ShiftGear | null; locked: boolean; doorOpen: boolean; driverSeatOccupied: boolean; bleConnected: boolean; usbCharging: boolean; nowMs: number }): CockpitPowerAction | null`, `flushDueTimers(nowMs: number): CockpitPowerAction | null`, `getState(): 'AWAKE' | 'SLEEPING'`.

- [ ] **Step 1: Write failing tests in `tests/nav-state-machine.test.ts` and `tests/power-presence.test.ts` (including Review Focus #1, #2, #3)**

```typescript
// tests/nav-state-machine.test.ts
import { describe, expect, it } from 'vitest';
import { toAmapDestination } from '../src/domain/geo.js';
import { NavigationSyncStateMachine } from '../src/domain/nav-state-machine.js';

describe('toAmapDestination & NavigationSyncStateMachine', () => {
  it('shifts WGS-84 inside Shenzhen Mainland but leaves Hong Kong and gcj02 mode unshifted (Review Focus #1)', () => {
    const sz = toAmapDestination(22.543096, 114.057865, 'auto_wgs84');
    expect(sz.shifted).toBe(true);
    expect(sz.gcjLat).not.toBeCloseTo(22.543096, 4);

    const hk = toAmapDestination(22.2819, 114.1581, 'auto_wgs84');
    expect(hk.shifted).toBe(false);
    expect(hk.gcjLat).toBe(22.2819);

    const preShifted = toAmapDestination(22.543096, 114.057865, 'gcj02');
    expect(preShifted.shifted).toBe(false);
  });

  it('handles NAV_START, immediate NAV_REROUTE (>50m or >15m+name), and ignores <2s tunnel dropout (Review Focus #2)', () => {
    const sm = new NavigationSyncStateMachine();
    const start = sm.ingest({
      destinationLat: 22.518, destinationLng: 113.943, destinationName: '深圳湾万象城',
      coordMode: 'gcj02', nowMs: 1000,
    });
    expect(start?.type).toBe('NAV_START');

    // Tunnel flicker: Invalid at t=2000ms, recovers same destination at t=3200ms (< 2000ms debounce)
    expect(sm.ingest({ destinationLat: null, destinationLng: null, destinationName: null, coordMode: 'gcj02', nowMs: 2000 })).toBeNull();
    expect(sm.flushDueTimers(3000)).toBeNull();
    expect(sm.ingest({
      destinationLat: 22.518, destinationLng: 113.943, destinationName: '深圳湾万象城',
      coordMode: 'gcj02', nowMs: 3200,
    })).toBeNull();
    expect(sm.flushDueTimers(5000)).toBeNull();

    // Mid-trip destination change (>50m) -> immediate NAV_REROUTE
    const reroute = sm.ingest({
      destinationLat: 22.535, destinationLng: 114.026, destinationName: '车公庙',
      coordMode: 'gcj02', nowMs: 6000,
    });
    expect(reroute?.type).toBe('NAV_REROUTE');
    expect(reroute?.destination?.name).toBe('车公庙');

    // Real cancel: Invalid persists >= 2000ms -> NAV_STOP
    expect(sm.ingest({ destinationLat: null, destinationLng: null, destinationName: null, coordMode: 'gcj02', nowMs: 7000 })).toBeNull();
    expect(sm.flushDueTimers(9001)?.type).toBe('NAV_STOP');
    expect(sm.getSnapshot().mode).toBe('IDLE_CRUISE');
  });
});
```

```typescript
// tests/power-presence.test.ts
import { describe, expect, it } from 'vitest';
import { PresencePowerEvaluator } from '../src/domain/power-presence.js';

describe('PresencePowerEvaluator (Review Focus #3)', () => {
  it('never sleeps at traffic lights or while occupied, sleeps after 10s locked+P+unoccupied even with Sentry USB power, and wakes on door/BLE', () => {
    const pm = new PresencePowerEvaluator();
    // Parked briefly with driver still seated -> stay AWAKE past 15s
    pm.ingest({ gear: 'P', locked: false, doorOpen: false, driverSeatOccupied: true, bleConnected: true, usbCharging: true, nowMs: 1000 });
    expect(pm.flushDueTimers(20_000)).toBeNull();
    expect(pm.getState()).toBe('AWAKE');

    // Driver leaves and locks car, Sentry Mode keeps usbCharging = true
    pm.ingest({ gear: 'P', locked: true, doorOpen: false, driverSeatOccupied: false, bleConnected: false, usbCharging: true, nowMs: 25_000 });
    expect(pm.flushDueTimers(34_000)).toBeNull();
    expect(pm.flushDueTimers(35_001)?.action).toBe('SLEEP_COCKPIT');
    expect(pm.getState()).toBe('SLEEPING');

    // Door opens -> instant WAKE_COCKPIT
    const wake = pm.ingest({ gear: 'P', locked: false, doorOpen: true, driverSeatOccupied: false, bleConnected: false, usbCharging: true, nowMs: 50_000 });
    expect(wake?.action).toBe('WAKE_COCKPIT');
    expect(pm.getState()).toBe('AWAKE');
  });
});
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `bun run test tests/nav-state-machine.test.ts tests/power-presence.test.ts`
Expected: FAIL with missing modules.

- [ ] **Step 3: Implement `src/domain/geo.ts`, `src/domain/nav-state-machine.ts`, and `src/domain/power-presence.ts`**

Use standard Krasovsky 1940 ellipsoid WGS-84 → GCJ-02 transform with explicit HK/Macau/Taiwan exclusion bounding polygons so HK (`22.15..22.56, 113.83..114.45`, below Shenzhen river `lat < 22.515`) stays unshifted, 50m / 15m+name reroute rules, 2000ms cancel debounce, and 10000ms lock+P+unoccupied sleep rule.

- [ ] **Step 4: Run tests to verify they pass and commit**

Run: `bun run test tests/nav-state-machine.test.ts tests/power-presence.test.ts`
Expected: PASS.

```bash
git add src/domain/geo.ts src/domain/nav-state-machine.ts src/domain/power-presence.ts tests/nav-state-machine.test.ts tests/power-presence.test.ts
git commit -m "feat(domain): implement nav sync state machine, GCJ-02 converter, and power evaluator"
```

---

### Task 3: Trip, Charging Tariff & Battery Health (SOH) Analytics Engine

**Files:**
- Create: `src/domain/analytics-engine.ts`
- Test: `tests/analytics-engine.test.ts`

**Interfaces:**
- Consumes: `TelemetryTick`, `TripRecord`, `ChargingSessionRecord`, `BatteryHealthSnapshot`, `TariffConfig` from `src/shared/types.ts`; `haversineMeters` from `src/domain/geo.ts`.
- Produces:
  - `calculateTariffCost(samples: Array<{ timestampMs: number; deltaKwh: number }>, tariff: TariffConfig): { totalCost: number; peakKwh: number; flatKwh: number; valleyKwh: number }`
  - `computeBatteryHealthSnapshot(input: { ownerId: string; vehicleId: string; recordedAt: number; odometerKm: number; nominalFullPackKwh: number; originalPackKwh: number; lifetimeEnergyChargedKwh?: number }): BatteryHealthSnapshot`
  - `class TelemetrySessionAggregator` with `processTick(tick: TelemetryTick, tariff: TariffConfig): { completedTrip?: TripRecord; completedCharge?: ChargingSessionRecord; batterySnapshot?: BatteryHealthSnapshot }`, `get24hTimeline(nowMs: number): Array<{ state: 'Driving' | 'Charging' | 'Parked' | 'Asleep'; startMs: number; endMs: number }>`

- [ ] **Step 1: Write failing test `tests/analytics-engine.test.ts`**

Test D->P trip completion (distance, Wh/km efficiency, regen energy ratio), AC/DC charging session completion spanning valley (`00:00-08:00` @ ¥0.35) and peak (`14:00-17:00` @ ¥1.10) windows, SOH % & equivalent cycle calculation (`72.4 / 75.0 = 96.5%`), and 24h timeline segment generation.

- [ ] **Step 2: Run test to verify it fails**

Run: `bun run test tests/analytics-engine.test.ts`
Expected: FAIL with module not found.

- [ ] **Step 3: Implement `src/domain/analytics-engine.ts`**

Implement stateful `D/R -> P` trip segmentation, `Charging -> Complete/Disconnected` session archiving, time-of-use tariff calculator, SOH calculator, and 24h timeline window clipping.

- [ ] **Step 4: Run test to verify it passes and commit**

Run: `bun run test tests/analytics-engine.test.ts`
Expected: PASS.

```bash
git add src/domain/analytics-engine.ts tests/analytics-engine.test.ts
git commit -m "feat(analytics): add trip, time-of-use charging cost, 24h timeline, and SOH engine"
```

---

### Task 4: 15-Day VIP Trial, Entitlement Cost-Guard, Payment Adapters & 6-Digit Spare-Phone Pairing

**Files:**
- Create: `src/domain/membership-service.ts`
- Test: `tests/membership.test.ts`

**Interfaces:**
- Consumes: `SubscriptionRecord`, `PlanId` from `src/shared/types.ts`.
- Produces:
  - `TRIAL_DURATION_MS = 15 * 24 * 60 * 60 * 1000` (`1_296_000_000`), `PAIRING_TTL_MS = 5 * 60 * 1000` (`300_000`).
  - `interface MembershipStore` + `class InMemoryMembershipStore`
  - `interface PaymentProvider` + `class SandboxPaymentProvider` + `class AppleIapVerifyAdapter` + `class WeChatPayV3Adapter`
  - `class MembershipService` with:
    - `activateTrialOnFirstBind(uid: string, vehicleId: string, nowMs: number): Promise<{ subscription: SubscriptionRecord; telemetryStreamEnabled: boolean }>`
    - `evaluateEntitlement(uid: string, nowMs: number): Promise<{ cockpitNavAllowed: boolean; telemetryStreamEnabled: boolean; status: SubscriptionStatus; daysRemaining: number }>`
    - `purchaseWithSandbox(uid: string, planId: Exclude<PlanId, 'TRIAL_15D'>, nowMs: number): Promise<SubscriptionRecord>`
    - `grantAdminLifetimeVip(uid: string, nowMs: number): Promise<SubscriptionRecord>`
    - `createPairingCode(uid: string, vehicleId: string, nowMs: number): Promise<{ code: string; expiresAt: number }>`
    - `claimPairingCode(code: string, deviceId: string, nowMs: number): Promise<{ ownerId: string; vehicleId: string }>`

- [ ] **Step 1: Write failing test `tests/membership.test.ts` (including Review Focus #4 & #5)**

```typescript
// tests/membership.test.ts
import { describe, expect, it } from 'vitest';
import { InMemoryMembershipStore, MembershipService, TRIAL_DURATION_MS } from '../src/domain/membership-service.js';

describe('MembershipService (Review Focus #4 & #5)', () => {
  it('grants 15-day trial once per uid, locks cockpit nav + disables 500ms telemetry after 15 days, and blocks re-bind reset', async () => {
    const svc = new MembershipService(new InMemoryMembershipStore());
    const t0 = 1_700_000_000_000;
    const first = await svc.activateTrialOnFirstBind('user_1', 'veh_1', t0);
    expect(first.subscription.status).toBe('TRIAL');
    expect(first.telemetryStreamEnabled).toBe(true);

    // Day 16: expired -> cockpit nav locked, high-freq telemetry stream auto-disabled
    const expired = await svc.evaluateEntitlement('user_1', t0 + TRIAL_DURATION_MS + 1000);
    expect(expired.cockpitNavAllowed).toBe(false);
    expect(expired.telemetryStreamEnabled).toBe(false);
    expect(expired.status).toBe('EXPIRED');

    // Unbind & re-bind on Day 16 MUST NOT reset trial (Review Focus #4)
    const rebind = await svc.activateTrialOnFirstBind('user_1', 'veh_2', t0 + TRIAL_DURATION_MS + 5000);
    expect(rebind.subscription.status).toBe('EXPIRED');
    expect(rebind.telemetryStreamEnabled).toBe(false);

    // Sandbox VIP renewal immediately restores cockpit nav & telemetry stream
    await svc.purchaseWithSandbox('user_1', 'YEARLY', t0 + TRIAL_DURATION_MS + 6000);
    const renewed = await svc.evaluateEntitlement('user_1', t0 + TRIAL_DURATION_MS + 7000);
    expect(renewed.cockpitNavAllowed).toBe(true);
    expect(renewed.telemetryStreamEnabled).toBe(true);
  });

  it('rejects expired (>5 min) and already-used 6-digit pairing codes (Review Focus #5)', async () => {
    const svc = new MembershipService(new InMemoryMembershipStore());
    const p1 = await svc.createPairingCode('user_1', 'veh_1', 1000);
    expect(p1.code).toMatch(/^\d{6}$/);

    const claimed = await svc.claimPairingCode(p1.code, 'android_spare_1', 50_000);
    expect(claimed).toEqual({ ownerId: 'user_1', vehicleId: 'veh_1' });
    await expect(svc.claimPairingCode(p1.code, 'attacker', 51_000)).rejects.toThrow('PAIRING_CODE_USED');

    const p2 = await svc.createPairingCode('user_1', 'veh_1', 1000);
    await expect(svc.claimPairingCode(p2.code, 'android_spare_2', 302_000)).rejects.toThrow('PAIRING_CODE_EXPIRED');
  });
});
```

- [ ] **Step 2: Run test to verify it fails**

Run: `bun run test tests/membership.test.ts`
Expected: FAIL with module not found.

- [ ] **Step 3: Implement `src/domain/membership-service.ts`**

Implement 15-day idempotent trial, expiry telemetry downgrade, sandbox/IAP/WeChat payment adapters, admin lifetime grant, and 6-digit single-use 5-minute pairing codes.

- [ ] **Step 4: Run test to verify it passes and commit**

Run: `bun run test tests/membership.test.ts`
Expected: PASS.

```bash
git add src/domain/membership-service.ts tests/membership.test.ts
git commit -m "feat(membership): add 15-day trial, expiry nav lock, payment adapters, and 6-digit pairing"
```

---

### Task 5: Firestore Adapter, Tesla Fleet API / Simulator, WebSocket Gateway & Express Server

**Files:**
- Create: `src/server/firebase-admin.ts`
- Create: `src/server/firestore-store.ts`
- Create: `src/server/tesla-fleet-adapter.ts`
- Create: `src/server/ws-hub.ts`
- Create: `src/server/app.ts`
- Create: `src/server.ts`
- Test: `tests/server-api-ws.test.ts`

**Interfaces:**
- Consumes: Tasks 1–4 domain services & types.
- Produces:
  - `src/server/tesla-fleet-adapter.ts`: `resolveTeslaRegionEndpoints(region: TeslaRegion): { authBaseUrl: string; fleetApiBaseUrl: string }`, `getTeslaPublicKeyPem(): string`, `class VehicleTelemetrySimulator` (scenarios: `'door_unlock'`, `'start_nav_a'`, `'reroute_nav_b'`, `'tunnel_flicker'`, `'cancel_nav'`, `'complete_trip_and_lock'`, `'fast_charge_session'`), `executeVehicleCommand(vehicleId: string, command: string, payload?: Record<string, unknown>)`.
  - `src/server/app.ts`: `createServerApp(deps: AppDependencies): { app: Express; httpServer: http.Server; wsHub: CockpitWsHub }` serving:
    - `GET /.well-known/appspecific/com.tesla.3p.public-key.pem`
    - `GET /api/health`
    - `POST /api/vehicles/bind` & `DELETE /api/vehicles/:vehicleId`
    - `GET /api/vehicles/:vehicleId/dashboard` (vehicle snapshot + 24h timeline + entitlement)
    - `POST /api/vehicles/:vehicleId/command` (11 remote controls)
    - `GET /api/vehicles/:vehicleId/reports` & `PUT /api/settings/tariff`
    - `POST /api/pairing/create` & `POST /api/pairing/claim` (mints Firebase Custom Token via `admin.auth().createCustomToken` in prod, testable verifier injection in tests)
    - `POST /api/membership/checkout` & `POST /api/membership/admin-grant`
    - `POST /api/simulator/:vehicleId/scenario`
    - `WS /ws?token=<idToken>&vehicleId=<id>&role=spare_cockpit|companion_main`

- [ ] **Step 1: Write failing end-to-end HTTP + WebSocket test `tests/server-api-ws.test.ts`**

Verify:
1. `GET /.well-known/appspecific/com.tesla.3p.public-key.pem` returns valid `-----BEGIN PUBLIC KEY-----` ECDSA P-256 PEM.
2. `resolveTeslaRegionEndpoints('cn')` targets `auth.tesla.cn` / `fleet-api.prd.cn.vn.cloud.tesla.cn` and `'global'` targets `auth.tesla.com` / `fleet-api.prd.na.vn.cloud.tesla.com`.
3. Connecting a `spare_cockpit` WebSocket client and stepping simulator scenarios emits `WAKE_COCKPIT` -> `NAV_START` -> `NAV_REROUTE` -> `NAV_STOP` -> `SLEEP_COCKPIT`, archives the completed `TripRecord`, and when the 15-day trial is expired, blocks `NAV_START` on `spare_cockpit` and sends `ENTITLEMENT_LOCKED` instead while `GET /api/vehicles/:id/dashboard` on `companion_main` still succeeds.

- [ ] **Step 2: Run test to verify it fails**

Run: `bun run test tests/server-api-ws.test.ts`
Expected: FAIL with missing server modules.

- [ ] **Step 3: Implement `firebase-admin.ts`, `firestore-store.ts`, `tesla-fleet-adapter.ts`, `ws-hub.ts`, `app.ts`, and `src/server.ts`**

Bind Firestore Admin to `firebaseConfig.firestoreDatabaseId` (`tesla-cockpit-db`), verify Firebase ID tokens via `admin.auth().verifyIdToken`, persist all 7 collections (`userProfiles`, `vehicles`, `trips`, `chargingSessions`, `batterySnapshots`, `subscriptions`, `orders`, `devicePairings`) in Firestore in production, and serve built Vite assets from `dist/client` with SPA fallback.

- [ ] **Step 4: Run full backend test suite and commit**

Run: `bun run test`
Expected: PASS across all 5 test files.

```bash
git add src/server/ src/server.ts tests/server-api-ws.test.ts
git commit -m "feat(server): implement Firestore store, Tesla Fleet adapter, simulator, and WebSocket gateway"
```

---

### Task 6: Web Companion & Live Cockpit Console, Firestore Rules Audit & Cloud Run Live Deployment

**Files:**
- Create: `firebase-blueprint.json`
- Create: `firestore.rules`
- Create: `index.html`
- Create: `vite.config.ts`
- Create: `src/web/firebase-client.ts`
- Create: `src/web/styles.css`
- Create: `src/web/App.tsx`
- Create: `src/web/main.tsx`

**Interfaces:**
- Consumes: `firebase-applet-config.json`, REST endpoints `/api/*`, WebSocket `/ws`, and client Firestore collections (`vehicles`, `trips`, `chargingSessions`, `batterySnapshots`, `subscriptions`, `orders`).
- Produces:
  - Audited & deployed `firestore.rules` (>= 4/5 score via `firebase-score-rules` subagent).
  - Production Web SPA (`dist/client/`) deployed live on Google Cloud Run with authorized Firebase Auth Google Sign-In domain.

- [ ] **Step 1: Build Vite + React Web Companion & Full-Screen Cockpit Preview Console (`src/web/*`)**

Follow `build-application` & `firebase_integration/references/web.md`:
- Render interactive screen immediately without a login wall; prompt Google Sign-In (`signInWithPopup(auth, new GoogleAuthProvider())`, with `127.0.0.1 -> localhost` guard) when binding a vehicle or saving tariff/VIP changes.
- Attach Firestore `onSnapshot` queries (`where('ownerId', '==', user.uid)`) only inside `onAuthStateChanged` when `user` is non-null, with structured JSON `FirestoreErrorInfo` error reporting.
- Include mode toggle between **随身主力机管家** (4 tabs: 爱车与远程控车 + 24h 时间轴、行程与分时电费、电池健康 SOH、我的/6位备用机配对码/15天试用与VIP订阅 + 实时车机模拟器按钮) and **车载全屏导航驾驶舱预览** (100% full-screen lane-level map preview reacting live over WebSocket to `NAV_START` / `NAV_REROUTE` / `NAV_STOP` / `WAKE_COCKPIT` / `SLEEP_COCKPIT` / `ENTITLEMENT_LOCKED` + voice command test buttons). Keep all UI copy strictly domain-focused (no cloud/DB stack names).

- [ ] **Step 2: Author `firebase-blueprint.json` and `firestore.rules`, audit to >= 4/5, and release rules**

Read `firebase_write_rules/SKILL.md`, write `./firestore.rules` starting with `rules_version = '2';` (strict `request.auth != null && resource.data.ownerId == request.auth.uid` ownership + field validation, `allow write: if false;` on server-managed `subscriptions`, `orders`, `devicePairings`), dispatch a read-only subagent with `firebase_score_rules/SKILL.md` until score >= 4/5, then release via `gcloud alpha firebase security-rules release "cloud.firestore/tesla-cockpit-db" --source=firestore.rules --project="${PROJECT_ID}" --quiet`.

- [ ] **Step 3: Build TypeScript + Vite bundle and verify clean build & tests**

Run: `bun run build && bun run test && node --check dist/server.js`
Expected: Exit code `0`, `dist/server.js` and `dist/client/index.html` generated, all Vitest suites PASS.

- [ ] **Step 4: Deploy to Google Cloud Run and authorize Firebase Auth domains**

Follow `cloud-run-deploy` (`gcloud alpha run deploy tesla-cockpit --project="${PROJECT_ID}" --source . --no-build --base-image=nodejs22 --run-upload --region="${REGION}" --allow-unauthenticated --max=1 --no-cpu-boost --labels=managed-by=antigravity --quiet`), verify `Ready: True`, authorize all Cloud Run URLs + `http://localhost` via `gcloud alpha firebase auth providers enable`, and commit workspace files.

```bash
git add firebase-blueprint.json firestore.rules index.html vite.config.ts src/web/
git commit -m "feat(web-cloud): add Web Companion/Cockpit console, audited Firestore rules, and Cloud Run config"
```

---

### Task 7: Flutter Dual-Mode App Shell, Shared Models, WebSocket Sync Client & Mode Switcher (`mobile/`)

**Files:**
- Create: `mobile/pubspec.yaml`
- Create: `mobile/analysis_options.yaml`
- Create: `mobile/lib/models/cockpit_models.dart`
- Create: `mobile/lib/services/api_and_ws_client.dart`
- Create: `mobile/lib/state/app_mode_controller.dart`
- Create: `mobile/lib/main.dart`
- Test: `mobile/test/app_mode_and_ws_test.dart`

**Interfaces:**
- Consumes: Cloud Run `/api/*` and `/ws` JSON frame schema from `src/shared/types.ts`.
- Produces:
  - `enum DeviceAppMode { companionMain, spareCockpit }`
  - `class CockpitApiClient` wrapping `/api/vehicles/*`, `/api/settings/tariff`, `/api/pairing/*`, `/api/membership/*`, and `/api/simulator/*`.
  - `class CockpitWsClient` parsing `SNAPSHOT`, `NAV_START`, `NAV_REROUTE`, `NAV_STOP`, `WAKE_COCKPIT`, `SLEEP_COCKPIT`, `ENTITLEMENT_LOCKED`, `VEHICLE_STATE`.
  - `class AppModeController extends ChangeNotifier` managing mode persistence, 6-digit pairing claim (`claimSparePhonePairing(String code)`), and live vehicle/navigation/subscription state.

- [ ] **Step 1: Scaffold `mobile/` Flutter package and write failing test `mobile/test/app_mode_and_ws_test.dart`**

Test:
1. Default boot enters `DeviceAppMode.companionMain`; claiming a 6-digit pairing code switches and persists `DeviceAppMode.spareCockpit`.
2. Hydrating `SNAPSHOT` on WebSocket connect immediately sets active navigation destination; incoming `NAV_REROUTE` replaces destination without confirmation modal; `NAV_STOP` clears destination to cruise; `ENTITLEMENT_LOCKED` locks cockpit navigation while keeping vehicle summary readable.

- [ ] **Step 2: Run `flutter test` to verify failure**

Run: `flutter test test/app_mode_and_ws_test.dart` (in `/home/antigravity/Bolton-Z/Tesla-guide/mobile`)
Expected: FAIL with missing library files.

- [ ] **Step 3: Implement `cockpit_models.dart`, `api_and_ws_client.dart`, `app_mode_controller.dart`, and `main.dart`**

Implement pure Dart models, exponential-backoff WebSocket client, mode controller, and root `TeslaCockpitApp` routing cleanly between `CockpitKioskScreen` and `CompanionShell`.

- [ ] **Step 4: Run `flutter test` and commit**

Run: `flutter test test/app_mode_and_ws_test.dart` (in `mobile/`)
Expected: PASS.

```bash
git add mobile/pubspec.yaml mobile/analysis_options.yaml mobile/lib/models/ mobile/lib/services/ mobile/lib/state/ mobile/lib/main.dart mobile/test/app_mode_and_ws_test.dart
git commit -m "feat(mobile): add Flutter dual-mode shell, models, and WebSocket sync controller"
```

---

### Task 8: Flutter Cockpit Kiosk Mode — 100% Full-Screen Amap Lane-Level PlatformView, `sherpa-onnx` Voice Commands & Power Manager

**Files:**
- Create: `mobile/lib/cockpit/amap_lane_navi_bridge.dart`
- Create: `mobile/lib/cockpit/offline_voice_controller.dart`
- Create: `mobile/lib/cockpit/device_power_controller.dart`
- Create: `mobile/lib/cockpit/cockpit_kiosk_screen.dart`
- Create: `mobile/android/app/src/main/kotlin/com/twanjia/teslacockpit/CockpitNativePlugin.kt`
- Create: `mobile/android/app/src/main/kotlin/com/twanjia/teslacockpit/BootAndBluetoothReceiver.kt`
- Create: `mobile/ios/Runner/CockpitNativePlugin.swift`
- Test: `mobile/test/cockpit_voice_and_power_test.dart`

**Interfaces:**
- Consumes: `AppModeController` from Task 7.
- Produces:
  - `enum VoiceNavCommand { overviewRoute, resumeFollow, muteTts, unmuteTts, refreshRoute }`
  - `class OfflineVoiceController` matching `sherpa-onnx` recognized phrases (`查看全程/全览路线/看全程`, `继续导航/退出全览/回到当前`, `静音播报/关闭声音/静音`, `开启播报/恢复声音`, `刷新路线/重新规划`) and starting a `10` second auto-return timer on `overviewRoute`.
  - `class DevicePowerController` enforcing `10` second `P + locked + !driverSeatOccupied` sleep (ignoring Sentry USB power) and instant wake via MethodChannel `com.twanjia.teslacockpit/power` (`wakeScreen` / `lockOrDimScreen`) + iOS `#000000` full-screen blackout overlay.
  - `class AmapLaneNaviBridge` wrapping `AndroidView` / `UiKitView` (`com.twanjia.teslacockpit/amap_navi_view`) with `startLaneNavigation(gcjLat, gcjLng, name)`, `stopToCruise()`, `setShowMode(overview|follow)`, `setBroadcastMuted(bool)`, `recalculateRoute()`, and `openOfficialAmapUriFallback(gcjLat, gcjLng, name)`.

- [ ] **Step 1: Write failing test `mobile/test/cockpit_voice_and_power_test.dart` (including Review Focus #3)**

Test:
1. All 5 Chinese command synonym phrases dispatch the exact `AmapLaneNaviBridge` call, and `查看全程` automatically reverts to `resumeFollow` after `10` seconds if untouched.
2. `CockpitKioskScreen` widget test verifies 100% full-screen navigation surface, zero tire-pressure/battery/media gauge widgets in the widget tree, 3-second destination reroute toast pill (`已同步新目的地：车公庙`), and expired-trial lock overlay when `cockpitNavAllowed == false`.
3. `DevicePowerController` test verifies Sentry USB power (`usbCharging: true`) still enters sleep after `10` seconds when `P + locked + !occupied`, and wakes immediately + renders `#000000` overlay removal on door open or BLE connect.

- [ ] **Step 2: Run `flutter test` to verify failure**

Run: `flutter test test/cockpit_voice_and_power_test.dart` (in `mobile/`)
Expected: FAIL.

- [ ] **Step 3: Implement Dart cockpit controllers, `CockpitKioskScreen`, and Android Kotlin / iOS Swift native bridge plugins**

Wire `CockpitNativePlugin.kt` (`AMapNaviDriveView` lane-level config, `WakeLock`/`setTurnScreenOn(true)`/`setShowWhenLocked(true)`/`DevicePolicyManager.lockNow()`, `BootAndBluetoothReceiver`) and `CockpitNativePlugin.swift` (`AMapNaviDriveView` `FlutterPlatformView`, `UIScreen.main.brightness = 0.0` save/restore, `UIApplication.shared.isIdleTimerDisabled`).

- [ ] **Step 4: Run `flutter test` and commit**

Run: `flutter test test/cockpit_voice_and_power_test.dart` (in `mobile/`)
Expected: PASS.

```bash
git add mobile/lib/cockpit/ mobile/android/ mobile/ios/ mobile/test/cockpit_voice_and_power_test.dart
git commit -m "feat(cockpit): add 100% full-screen Amap lane-level bridge, sherpa-onnx voice control, and power automation"
```

---

### Task 9: Flutter Companion Manager Mode (4 Tabs) & GitHub Actions macOS/Linux CI Verification

**Files:**
- Create: `mobile/lib/companion/companion_shell.dart`
- Create: `mobile/lib/companion/tabs/vehicle_home_tab.dart`
- Create: `mobile/lib/companion/tabs/trips_charging_tab.dart`
- Create: `mobile/lib/companion/tabs/battery_health_tab.dart`
- Create: `mobile/lib/companion/tabs/profile_vip_tab.dart`
- Create: `.github/workflows/mobile-ci.yml`
- Test: `mobile/test/companion_tabs_test.dart`

**Interfaces:**
- Consumes: `AppModeController`, `CockpitApiClient` from Task 7.
- Produces:
  - `CompanionShell` with 4 isolated tabs:
    1. `VehicleHomeTab` (SOC/range/temps/closures, 11 remote vehicle controls including 一键温暖 / 哨兵模式 / 前后备厢 / 车窗通风, and 24h status timeline bar).
    2. `TripsChargingTab` (trip list & speed/regen detail card, charging sessions & peak/flat/valley tariff configuration form, weekly/monthly summary card).
    3. `BatteryHealthTab` (current SOH %, usable vs original kWh, historical SOH trend curve painter, odometer & equivalent cycles).
    4. `ProfileVipTab` (account status, Tesla CN/Global OAuth & Virtual Key status + unbind, 6-digit spare-phone pairing code generator & "将本机设为车载导航专机" switch, 15-day trial countdown & VIP plan checkout).
  - `.github/workflows/mobile-ci.yml` running `bun run test`, `flutter analyze`, `flutter test`, and `macos-latest` `flutter build ios --no-codesign`.

- [ ] **Step 1: Write failing widget test `mobile/test/companion_tabs_test.dart`**

Verify switching across all 4 tabs (`爱车`, `行程与充电`, `电池健康`, `我的`), dispatching remote control (`lock_doors`, `climate_warm`), editing peak/valley electricity tariffs, generating a 6-digit spare-phone pairing code, and displaying the 15-day VIP trial badge.

- [ ] **Step 2: Run `flutter test` to verify failure**

Run: `flutter test test/companion_tabs_test.dart` (in `mobile/`)
Expected: FAIL.

- [ ] **Step 3: Implement `CompanionShell`, all 4 tabs, and `.github/workflows/mobile-ci.yml`**

Ensure Flutter Android/iOS project directories (`flutter create --platforms=android,ios .` if base runner files are not yet initialized, keeping our custom `CockpitNativePlugin.kt` & `CockpitNativePlugin.swift` registered in `MainActivity.kt` / `AppDelegate.swift`) pass `flutter analyze` with zero issues.

- [ ] **Step 4: Run full verification across backend and mobile (`bun run test`, `flutter analyze`, `flutter test`) and commit**

Run: `bun run test && (cd mobile && flutter analyze && flutter test)`
Expected: 100% PASS, `No issues found!` in `flutter analyze`.

```bash
git add mobile/ .github/workflows/mobile-ci.yml
git commit -m "feat(companion): add 4-tab Companion Manager UI and macOS/Linux CI workflow"
```
