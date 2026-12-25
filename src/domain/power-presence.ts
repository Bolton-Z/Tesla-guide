import type { CockpitPowerAction, ShiftGear } from '../shared/types.js';

export const LOCK_SLEEP_DELAY_MS = 10_000;
export const OFFLINE_BLE_DISCONNECT_SLEEP_MS = 180_000;

export interface PresenceSignalInput {
  gear: ShiftGear | null;
  locked: boolean;
  doorOpen: boolean;
  driverSeatOccupied: boolean;
  bleConnected: boolean;
  usbCharging: boolean;
  speedKmh?: number;
  vehicleOffline?: boolean;
  nowMs: number;
}

export class PresencePowerEvaluator {
  private state: 'AWAKE' | 'SLEEPING' = 'AWAKE';
  private lockCandidateSinceMs: number | null = null;
  private offlineCandidateSinceMs: number | null = null;
  private prevBleConnected = false;
  private prevUsbCharging = false;
  private initialized = false;

  public ingest(signal: PresenceSignalInput): CockpitPowerAction | null {
    const bleRisingEdge = this.initialized && signal.bleConnected && !this.prevBleConnected;
    const usbRisingEdge = this.initialized && signal.usbCharging && !this.prevUsbCharging;
    this.prevBleConnected = signal.bleConnected;
    this.prevUsbCharging = signal.usbCharging;
    this.initialized = true;

    const activeDriveGear = signal.gear === 'D' || signal.gear === 'R' || signal.gear === 'N';

    if (this.state === 'SLEEPING') {
      let wakeReason: string | null = null;
      if (bleRisingEdge) wakeReason = 'ble_reconnected';
      else if (signal.doorOpen) wakeReason = 'door_opened';
      else if (signal.driverSeatOccupied) wakeReason = 'driver_seated';
      else if (activeDriveGear) wakeReason = 'drive_gear_engaged';
      else if (!signal.locked && !signal.vehicleOffline) wakeReason = 'vehicle_unlocked';
      else if (usbRisingEdge) wakeReason = 'usb_power_connected';

      if (wakeReason) {
        this.state = 'AWAKE';
        this.lockCandidateSinceMs = null;
        this.offlineCandidateSinceMs = null;
        return {
          action: 'WAKE_COCKPIT',
          reason: wakeReason,
          timestampMs: signal.nowMs,
        };
      }
      return null;
    }

    // Currently AWAKE: check primary lock-sleep condition (ignores usbCharging so Sentry Mode never blocks sleep)
    const isParkedOrNull = signal.gear === 'P' || signal.gear === null;
    const shouldStartLockSleep =
      isParkedOrNull &&
      signal.locked &&
      !signal.doorOpen &&
      !signal.driverSeatOccupied &&
      !bleRisingEdge;

    if (shouldStartLockSleep) {
      if (this.lockCandidateSinceMs === null) {
        this.lockCandidateSinceMs = signal.nowMs;
      }
    } else {
      this.lockCandidateSinceMs = null;
    }

    // Fallback offline BLE-disconnect sleep (e.g. underground garage with no cloud signal for 3 minutes)
    const shouldStartOfflineSleep =
      Boolean(signal.vehicleOffline) &&
      !signal.bleConnected &&
      (signal.speedKmh ?? 0) === 0 &&
      !signal.driverSeatOccupied &&
      !signal.doorOpen;

    if (shouldStartOfflineSleep) {
      if (this.offlineCandidateSinceMs === null) {
        this.offlineCandidateSinceMs = signal.nowMs;
      }
    } else {
      this.offlineCandidateSinceMs = null;
    }

    return this.flushDueTimers(signal.nowMs);
  }

  public flushDueTimers(nowMs: number): CockpitPowerAction | null {
    if (this.state !== 'AWAKE') {
      return null;
    }
    if (
      this.lockCandidateSinceMs !== null &&
      nowMs - this.lockCandidateSinceMs >= LOCK_SLEEP_DELAY_MS
    ) {
      this.state = 'SLEEPING';
      this.lockCandidateSinceMs = null;
      this.offlineCandidateSinceMs = null;
      return {
        action: 'SLEEP_COCKPIT',
        reason: 'vehicle_locked_unoccupied_10s',
        timestampMs: nowMs,
      };
    }
    if (
      this.offlineCandidateSinceMs !== null &&
      nowMs - this.offlineCandidateSinceMs >= OFFLINE_BLE_DISCONNECT_SLEEP_MS
    ) {
      this.state = 'SLEEPING';
      this.lockCandidateSinceMs = null;
      this.offlineCandidateSinceMs = null;
      return {
        action: 'SLEEP_COCKPIT',
        reason: 'vehicle_offline_ble_disconnected_3m',
        timestampMs: nowMs,
      };
    }
    return null;
  }

  public seedFromTick(
    tick: {
      gear: ShiftGear | null;
      locked: boolean;
      doorOpen: boolean;
      driverSeatOccupied: boolean;
      bleConnected?: boolean;
      usbCharging?: boolean;
    } | null,
  ): void {
    if (!tick || this.initialized) return;
    this.prevBleConnected = Boolean(tick.bleConnected);
    this.prevUsbCharging = Boolean(tick.usbCharging);
    this.initialized = true;
    const isParkedOrNull = tick.gear === 'P' || tick.gear === null;
    this.state =
      isParkedOrNull && tick.locked && !tick.doorOpen && !tick.driverSeatOccupied
        ? 'SLEEPING'
        : 'AWAKE';
  }

  public getState(): 'AWAKE' | 'SLEEPING' {
    return this.state;
  }
}
