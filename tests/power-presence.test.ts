import { describe, expect, it } from 'vitest';
import { PresencePowerEvaluator } from '../src/domain/power-presence.js';

describe('PresencePowerEvaluator (Review Focus #3)', () => {
  it('never sleeps at traffic lights or while occupied, sleeps after 10s locked+P+unoccupied even with Sentry USB power, and wakes on door/BLE/power transition', () => {
    const pm = new PresencePowerEvaluator();

    // Parked briefly with driver still seated -> stay AWAKE past 15s
    pm.ingest({
      gear: 'P',
      locked: false,
      doorOpen: false,
      driverSeatOccupied: true,
      bleConnected: true,
      usbCharging: true,
      nowMs: 1000,
    });
    expect(pm.flushDueTimers(20_000)).toBeNull();
    expect(pm.getState()).toBe('AWAKE');

    // Driver leaves and locks car, Sentry Mode keeps usbCharging = true
    pm.ingest({
      gear: 'P',
      locked: true,
      doorOpen: false,
      driverSeatOccupied: false,
      bleConnected: false,
      usbCharging: true,
      nowMs: 25_000,
    });
    expect(pm.flushDueTimers(34_999)).toBeNull();
    const sleepEvt = pm.flushDueTimers(35_000);
    expect(sleepEvt?.action).toBe('SLEEP_COCKPIT');
    expect(pm.getState()).toBe('SLEEPING');

    // Door opens -> instant WAKE_COCKPIT
    const wake = pm.ingest({
      gear: 'P',
      locked: false,
      doorOpen: true,
      driverSeatOccupied: false,
      bleConnected: false,
      usbCharging: true,
      nowMs: 50_000,
    });
    expect(wake?.action).toBe('WAKE_COCKPIT');
    expect(pm.getState()).toBe('AWAKE');
  });

  it('wakes on local BLE reconnection even before cloud door telemetry arrives, and supports 3-minute offline BLE-disconnect fallback sleep', () => {
    const pm = new PresencePowerEvaluator();
    pm.ingest({
      gear: 'P',
      locked: true,
      doorOpen: false,
      driverSeatOccupied: false,
      bleConnected: false,
      usbCharging: false,
      nowMs: 0,
    });
    expect(pm.flushDueTimers(10_000)?.action).toBe('SLEEP_COCKPIT');

    // Local BLE connects while cloud still says locked -> instant wake!
    const bleWake = pm.ingest({
      gear: 'P',
      locked: true,
      doorOpen: false,
      driverSeatOccupied: false,
      bleConnected: true,
      usbCharging: false,
      nowMs: 15_000,
    });
    expect(bleWake?.action).toBe('WAKE_COCKPIT');

    // Offline BLE disconnect fallback: car unlocked in garage without cell signal, BLE disconnects for 180s at speed 0
    pm.ingest({
      gear: null,
      locked: false,
      doorOpen: false,
      driverSeatOccupied: false,
      bleConnected: false,
      usbCharging: false,
      speedKmh: 0,
      vehicleOffline: true,
      nowMs: 20_000,
    });
    expect(pm.flushDueTimers(199_999)).toBeNull();
    expect(pm.flushDueTimers(200_000)?.action).toBe('SLEEP_COCKPIT');
  });
});
