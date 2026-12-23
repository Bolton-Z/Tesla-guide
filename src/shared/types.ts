export type CoordMode = 'auto_wgs84' | 'gcj02';
export type TeslaRegion = 'cn' | 'global';
export type ShiftGear = 'P' | 'D' | 'R' | 'N';
export type DeviceRole = 'companion_main' | 'spare_cockpit';
export type SubscriptionStatus = 'TRIAL' | 'VIP_ACTIVE' | 'EXPIRED';
export type PlanId = 'TRIAL_15D' | 'MONTHLY' | 'QUARTERLY' | 'YEARLY' | 'LIFETIME';
export type PaymentProviderId = 'SANDBOX' | 'APPLE_IAP' | 'WECHAT_PAY' | 'ADMIN_GRANT';

export interface FirebaseAppletConfig {
  projectId: string;
  appId: string;
  apiKey: string;
  authDomain: string;
  firestoreDatabaseId: string;
  storageBucket?: string;
  messagingSenderId?: string;
}

export interface ActiveNavDestination {
  rawLat: number;
  rawLng: number;
  gcjLat: number;
  gcjLng: number;
  shifted: boolean;
  name: string;
  routeLine: string | null;
  minutesToArrival: number | null;
  milesToArrival: number | null;
  expectedSocAtArrival: number | null;
  updatedAt: number;
}

export interface NavSyncEvent {
  type: 'NAV_START' | 'NAV_REROUTE' | 'NAV_STOP';
  destination: ActiveNavDestination | null;
  previousDestination: ActiveNavDestination | null;
  distanceDeltaMeters: number;
  timestampMs: number;
}

export interface CockpitPowerAction {
  action: 'WAKE_COCKPIT' | 'SLEEP_COCKPIT';
  reason: string;
  timestampMs: number;
}

export interface TelemetryTick {
  vehicleId: string;
  ownerId: string;
  timestampMs: number;
  coordMode: CoordMode;
  lat: number;
  lng: number;
  speedKmh: number;
  heading: number;
  gear: ShiftGear | null;
  locked: boolean;
  doorOpen: boolean;
  driverSeatOccupied: boolean;
  sentryMode: boolean;
  climateOn: boolean;
  insideTempC: number;
  outsideTempC: number;
  steeringWheelHeaterOn?: boolean;
  seatHeaterDriverLevel?: number;
  frunkOpen?: boolean;
  trunkOpen?: boolean;
  windowsVenting?: boolean;
  chargePortOpen?: boolean;
  socPercent: number;
  ratedRangeKm: number;
  chargeLimitSoc: number;
  chargeState: 'Disconnected' | 'Charging' | 'Complete' | 'Stopped';
  chargerType: 'AC' | 'DC' | null;
  chargerPowerKw: number;
  chargerVoltage?: number;
  chargerAmps?: number;
  minutesToFullCharge?: number | null;
  energyRemainingKwh: number;
  nominalFullPackKwh: number;
  originalPackKwh: number;
  odometerKm: number;
  lifetimeEnergyChargedKwh?: number;
  regenPowerKw?: number;
  bleConnected?: boolean;
  usbCharging?: boolean;
  destinationLat: number | null;
  destinationLng: number | null;
  destinationName: string | null;
  routeLine?: string | null;
  minutesToArrival?: number | null;
  milesToArrival?: number | null;
  expectedSocAtArrival?: number | null;
}

export interface TariffWindow {
  startHour: number; // 0-23 inclusive
  endHour: number;   // 1-24 exclusive (supports overnight wrap when startHour > endHour)
}

export interface TariffConfig {
  currency: string;
  peakPricePerKwh: number;
  flatPricePerKwh: number;
  valleyPricePerKwh: number;
  peakWindows: TariffWindow[];
  valleyWindows: TariffWindow[];
}

export interface TripRecord {
  tripId: string;
  ownerId: string;
  vehicleId: string;
  startedAt: number;
  endedAt: number;
  startLat: number;
  startLng: number;
  endLat: number;
  endLng: number;
  startAddress: string;
  endAddress: string;
  distanceKm: number;
  durationSec: number;
  startSocPercent: number;
  endSocPercent: number;
  energyUsedKwh: number;
  regenEnergyKwh: number;
  regenRatioPercent: number;
  efficiencyWhPerKm: number;
  maxSpeedKmh: number;
  routePoints: Array<{ lat: number; lng: number; speedKmh: number; powerKw: number; t: number }>;
}

export interface ChargingSessionRecord {
  sessionId: string;
  ownerId: string;
  vehicleId: string;
  chargerType: 'AC' | 'DC';
  startedAt: number;
  endedAt: number;
  startSocPercent: number;
  endSocPercent: number;
  energyAddedKwh: number;
  peakPowerKw: number;
  peakKwh: number;
  flatKwh: number;
  valleyKwh: number;
  calculatedCost: number;
  currency: string;
  powerCurve: Array<{ t: number; kw: number; soc: number }>;
}

export interface BatteryHealthSnapshot {
  snapshotId: string;
  ownerId: string;
  vehicleId: string;
  recordedAt: number;
  odometerKm: number;
  nominalFullPackKwh: number;
  originalPackKwh: number;
  sohPercent: number;
  equivalentCycles: number;
}

export interface TimelineSegment24h {
  state: 'Driving' | 'Charging' | 'Parked' | 'Asleep';
  startMs: number;
  endMs: number;
  summary?: string;
}

export interface SubscriptionRecord {
  ownerId: string;
  status: SubscriptionStatus;
  planId: PlanId;
  trialStartedAt: number;
  expiresAt: number | null; // null for LIFETIME
  cockpitNavAllowed: boolean;
  telemetryStreamEnabled: boolean;
  updatedAt: number;
}

export interface OrderRecord {
  orderId: string;
  ownerId: string;
  planId: Exclude<PlanId, 'TRIAL_15D'>;
  provider: PaymentProviderId;
  amountCents: number;
  currency: string;
  status: 'SUCCEEDED' | 'PENDING' | 'FAILED';
  externalTxId: string;
  createdAt: number;
}

export interface DevicePairingRecord {
  code: string;
  ownerId: string;
  vehicleId: string;
  status: 'PENDING' | 'CLAIMED';
  createdAt: number;
  expiresAt: number;
  claimedDeviceId: string | null;
  claimedAt: number | null;
}

export interface VehicleRecord {
  vehicleId: string;
  ownerId: string;
  vin: string;
  displayName: string;
  modelName: string;
  region: TeslaRegion;
  coordMode: CoordMode;
  virtualKeyPaired: boolean;
  telemetryStreamEnabled: boolean;
  teslaAuthorized: boolean;
  originalPackKwh: number;
  latestTick: TelemetryTick | null;
  activeNav: ActiveNavDestination | null;
  updatedAt: number;
}

export interface UserProfileRecord {
  ownerId: string;
  email: string | null;
  displayName: string | null;
  phone: string | null;
  wechatUnionId: string | null;
  appleSub: string | null;
  tariff: TariffConfig;
  createdAt: number;
  updatedAt: number;
}

export type WsServerFrame =
  | {
      type: 'SNAPSHOT';
      vehicle: VehicleRecord | null;
      navMode: 'IDLE_CRUISE' | 'NAVIGATING';
      activeDestination: ActiveNavDestination | null;
      powerState: 'AWAKE' | 'SLEEPING';
      entitlement: {
        cockpitNavAllowed: boolean;
        telemetryStreamEnabled: boolean;
        status: SubscriptionStatus;
        daysRemaining: number;
      };
      timestampMs: number;
    }
  | {
      type: 'NAV_START' | 'NAV_REROUTE' | 'NAV_STOP';
      event: NavSyncEvent;
      timestampMs: number;
    }
  | {
      type: 'WAKE_COCKPIT' | 'SLEEP_COCKPIT';
      power: CockpitPowerAction;
      timestampMs: number;
    }
  | {
      type: 'ENTITLEMENT_LOCKED';
      reason: string;
      status: SubscriptionStatus;
      timestampMs: number;
    }
  | {
      type: 'VEHICLE_STATE';
      tick: TelemetryTick;
      timeline24h: TimelineSegment24h[];
      timestampMs: number;
    };
