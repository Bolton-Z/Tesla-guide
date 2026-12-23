import { describe, expect, it } from 'vitest';
import {
  TelemetrySessionAggregator,
  calculateTariffCost,
  computeBatteryHealthSnapshot,
} from '../src/domain/analytics-engine.js';
import type { TariffConfig, TelemetryTick } from '../src/shared/types.js';

const TEST_TARIFF: TariffConfig = {
  currency: 'CNY',
  peakPricePerKwh: 1.1,
  flatPricePerKwh: 0.7,
  valleyPricePerKwh: 0.35,
  peakWindows: [{ startHour: 14, endHour: 17 }],
  valleyWindows: [{ startHour: 0, endHour: 8 }],
};

function makeTick(overrides: Partial<TelemetryTick>): TelemetryTick {
  return {
    vehicleId: 'veh_1',
    ownerId: 'user_1',
    timestampMs: Date.UTC(2026, 11, 23, 2, 0, 0),
    coordMode: 'gcj02',
    lat: 22.518,
    lng: 113.943,
    speedKmh: 0,
    heading: 90,
    gear: 'P',
    locked: false,
    doorOpen: false,
    driverSeatOccupied: true,
    sentryMode: false,
    climateOn: true,
    insideTempC: 22,
    outsideTempC: 19,
    socPercent: 80,
    ratedRangeKm: 410,
    chargeLimitSoc: 90,
    chargeState: 'Disconnected',
    chargerType: null,
    chargerPowerKw: 0,
    energyRemainingKwh: 60,
    nominalFullPackKwh: 72.4,
    originalPackKwh: 75.0,
    odometerKm: 28500,
    lifetimeEnergyChargedKwh: 4950,
    destinationLat: null,
    destinationLng: null,
    destinationName: null,
    ...overrides,
  };
}

describe('Analytics Engine: Trips, Time-of-Use Tariffs, SOH & 24h Timeline', () => {
  it('calculates peak, flat, and valley charging costs accurately (including UTC+8 local hour alignment)', () => {
    // UTC+8: 2026-12-23 02:30 CST (valley @ 0.35), 09:30 CST (flat @ 0.70), 15:30 CST (peak @ 1.10)
    const valleyUtc = Date.UTC(2026, 11, 22, 18, 30, 0); // 02:30 UTC+8
    const flatUtc = Date.UTC(2026, 11, 23, 1, 30, 0);    // 09:30 UTC+8
    const peakUtc = Date.UTC(2026, 11, 23, 7, 30, 0);    // 15:30 UTC+8

    const res = calculateTariffCost(
      [
        { timestampMs: valleyUtc, deltaKwh: 10 },
        { timestampMs: flatUtc, deltaKwh: 5 },
        { timestampMs: peakUtc, deltaKwh: 10 },
      ],
      TEST_TARIFF,
    );
    expect(res.valleyKwh).toBe(10);
    expect(res.flatKwh).toBe(5);
    expect(res.peakKwh).toBe(10);
    // 10*0.35 + 5*0.70 + 10*1.10 = 3.5 + 3.5 + 11.0 = 18.0
    expect(res.totalCost).toBeCloseTo(18.0, 2);
  });

  it('computes battery health snapshot SOH percentage and equivalent cycles', () => {
    const snap = computeBatteryHealthSnapshot({
      ownerId: 'user_1',
      vehicleId: 'veh_1',
      recordedAt: 1_700_000_000_000,
      odometerKm: 28500,
      nominalFullPackKwh: 72.4,
      originalPackKwh: 75.0,
      lifetimeEnergyChargedKwh: 4950,
    });
    expect(snap.sohPercent).toBeCloseTo(96.5, 1);
    expect(snap.equivalentCycles).toBeCloseTo(66.0, 1);
  });

  it('aggregates D->P driving trip, Charging->Complete session, and 24h timeline segments', () => {
    const agg = new TelemetrySessionAggregator();
    const baseTime = Date.UTC(2026, 11, 22, 18, 0, 0); // 02:00 UTC+8 (valley)

    // 1. Parked initially
    agg.processTick(makeTick({ timestampMs: baseTime, gear: 'P', odometerKm: 1000, energyRemainingKwh: 60.0 }), TEST_TARIFF);

    // 2. Shift to D and drive 15 km consuming 2.25 kWh net + 0.45 kWh regen
    agg.processTick(
      makeTick({
        timestampMs: baseTime + 60_000,
        gear: 'D',
        speedKmh: 72,
        lat: 22.518,
        lng: 113.943,
        odometerKm: 1001,
        energyRemainingKwh: 59.8,
        regenPowerKw: 0,
      }),
      TEST_TARIFF,
    );
    agg.processTick(
      makeTick({
        timestampMs: baseTime + 600_000,
        gear: 'D',
        speedKmh: 96,
        lat: 22.535,
        lng: 114.026,
        odometerKm: 1010,
        energyRemainingKwh: 58.5,
        regenPowerKw: 18, // regenerating for interval
      }),
      TEST_TARIFF,
    );
    const driveEnd = agg.processTick(
      makeTick({
        timestampMs: baseTime + 900_000,
        gear: 'P',
        speedKmh: 0,
        lat: 22.543,
        lng: 114.057,
        odometerKm: 1016,
        socPercent: 77,
        energyRemainingKwh: 57.55,
        destinationName: '市民中心',
      }),
      TEST_TARIFF,
    );

    expect(driveEnd.completedTrip).toBeDefined();
    expect(driveEnd.completedTrip!.distanceKm).toBeCloseTo(15, 0);
    expect(driveEnd.completedTrip!.maxSpeedKmh).toBe(96);
    expect(driveEnd.completedTrip!.energyUsedKwh).toBeGreaterThan(2.0);
    expect(driveEnd.completedTrip!.regenEnergyKwh).toBeGreaterThan(0);
    expect(driveEnd.completedTrip!.efficiencyWhPerKm).toBeGreaterThan(100);

    // 3. Start valley AC charging (+10 kWh) then complete
    agg.processTick(
      makeTick({
        timestampMs: baseTime + 1_200_000,
        gear: 'P',
        chargeState: 'Charging',
        chargerType: 'AC',
        chargerPowerKw: 11,
        socPercent: 77,
        energyRemainingKwh: 57.55,
      }),
      TEST_TARIFF,
    );
    agg.processTick(
      makeTick({
        timestampMs: baseTime + 3_000_000,
        gear: 'P',
        chargeState: 'Charging',
        chargerType: 'AC',
        chargerPowerKw: 11,
        socPercent: 90,
        energyRemainingKwh: 67.55,
      }),
      TEST_TARIFF,
    );
    const chargeEnd = agg.processTick(
      makeTick({
        timestampMs: baseTime + 3_100_000,
        gear: 'P',
        chargeState: 'Complete',
        chargerType: 'AC',
        chargerPowerKw: 0,
        socPercent: 90,
        energyRemainingKwh: 67.55,
      }),
      TEST_TARIFF,
    );

    expect(chargeEnd.completedCharge).toBeDefined();
    expect(chargeEnd.completedCharge!.energyAddedKwh).toBeCloseTo(10, 1);
    expect(chargeEnd.completedCharge!.calculatedCost).toBeCloseTo(3.5, 1);
    expect(chargeEnd.batterySnapshot).toBeDefined();

    const timeline = agg.get24hTimeline(baseTime + 3_200_000);
    const states = timeline.map((s) => s.state);
    expect(states).toContain('Driving');
    expect(states).toContain('Charging');
    expect(states).toContain('Parked');
  });
});
