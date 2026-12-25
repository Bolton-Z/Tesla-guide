import crypto from 'node:crypto';
import type {
  BatteryHealthSnapshot,
  ChargingSessionRecord,
  TariffConfig,
  TariffWindow,
  TelemetryTick,
  TimelineSegment24h,
  TripRecord,
} from '../shared/types.js';
import { haversineMeters } from './geo.js';

function isHourInWindows(hour: number, windows: TariffWindow[]): boolean {
  for (const w of windows) {
    if (w.startHour <= w.endHour) {
      if (hour >= w.startHour && hour < w.endHour) return true;
    } else {
      // Overnight wrap, e.g. 23 -> 7
      if (hour >= w.startHour || hour < w.endHour) return true;
    }
  }
  return false;
}

export function calculateTariffCost(
  samples: Array<{ timestampMs: number; deltaKwh: number }>,
  tariff: TariffConfig,
  utcOffsetMinutes: number = 480, // Default UTC+8 (Mainland China / Hong Kong)
): { totalCost: number; peakKwh: number; flatKwh: number; valleyKwh: number } {
  let peakKwh = 0;
  let flatKwh = 0;
  let valleyKwh = 0;

  for (const sample of samples) {
    if (sample.deltaKwh <= 0) continue;
    const localHour = new Date(sample.timestampMs + utcOffsetMinutes * 60_000).getUTCHours();
    if (isHourInWindows(localHour, tariff.peakWindows)) {
      peakKwh += sample.deltaKwh;
    } else if (isHourInWindows(localHour, tariff.valleyWindows)) {
      valleyKwh += sample.deltaKwh;
    } else {
      flatKwh += sample.deltaKwh;
    }
  }

  const totalCost =
    peakKwh * tariff.peakPricePerKwh +
    flatKwh * tariff.flatPricePerKwh +
    valleyKwh * tariff.valleyPricePerKwh;

  return {
    totalCost: Number(totalCost.toFixed(2)),
    peakKwh: Number(peakKwh.toFixed(3)),
    flatKwh: Number(flatKwh.toFixed(3)),
    valleyKwh: Number(valleyKwh.toFixed(3)),
  };
}

export function reverseTimestampId(prefix: string, timestampMs: number): string {
  const rev = String(Math.max(0, 9_999_999_999_999 - Math.trunc(timestampMs))).padStart(13, '0');
  return `${prefix}_${rev}_${crypto.randomUUID().slice(0, 6)}`;
}

export function computeBatteryHealthSnapshot(input: {
  ownerId: string;
  vehicleId: string;
  recordedAt: number;
  odometerKm: number;
  nominalFullPackKwh: number;
  originalPackKwh: number;
  lifetimeEnergyChargedKwh?: number;
}): BatteryHealthSnapshot {
  const safeOriginal = input.originalPackKwh > 0 ? input.originalPackKwh : 75.0;
  const rawSoh = (input.nominalFullPackKwh / safeOriginal) * 100;
  const sohPercent = Number(Math.max(50, Math.min(102, rawSoh)).toFixed(1));
  const totalCharged =
    input.lifetimeEnergyChargedKwh !== undefined && input.lifetimeEnergyChargedKwh > 0
      ? input.lifetimeEnergyChargedKwh
      : input.odometerKm * 0.152;
  const equivalentCycles = Number((totalCharged / safeOriginal).toFixed(1));

  return {
    snapshotId: reverseTimestampId('soh', input.recordedAt),
    ownerId: input.ownerId,
    vehicleId: input.vehicleId,
    recordedAt: input.recordedAt,
    odometerKm: Number(input.odometerKm.toFixed(1)),
    nominalFullPackKwh: Number(input.nominalFullPackKwh.toFixed(2)),
    originalPackKwh: Number(safeOriginal.toFixed(2)),
    sohPercent,
    equivalentCycles,
  };
}

interface ActiveDriveBuffer {
  startTick: TelemetryTick;
  lastTick: TelemetryTick;
  regenEnergyKwh: number;
  maxSpeedKmh: number;
  routePoints: Array<{ lat: number; lng: number; speedKmh: number; powerKw: number; t: number }>;
}

interface ActiveChargeBuffer {
  startTick: TelemetryTick;
  lastTick: TelemetryTick;
  chargerType: 'AC' | 'DC';
  peakPowerKw: number;
  samples: Array<{ timestampMs: number; deltaKwh: number }>;
  powerCurve: Array<{ t: number; kw: number; soc: number }>;
}

export class TelemetrySessionAggregator {
  private driveBuf: ActiveDriveBuffer | null = null;
  private chargeBuf: ActiveChargeBuffer | null = null;
  private timeline: TimelineSegment24h[] = [];

  private classifyTimelineState(tick: TelemetryTick): TimelineSegment24h['state'] {
    if (tick.gear === 'D' || tick.gear === 'R' || tick.speedKmh > 1) return 'Driving';
    if (tick.chargeState === 'Charging') return 'Charging';
    if (tick.locked && !tick.sentryMode && !tick.climateOn) return 'Asleep';
    return 'Parked';
  }

  private recordTimelineTick(tick: TelemetryTick): void {
    const state = this.classifyTimelineState(tick);
    const last = this.timeline[this.timeline.length - 1];
    if (last && last.state === state) {
      last.endMs = Math.max(last.endMs, tick.timestampMs);
    } else {
      if (last && last.endMs < tick.timestampMs) {
        last.endMs = tick.timestampMs;
      }
      this.timeline.push({
        state,
        startMs: tick.timestampMs,
        endMs: tick.timestampMs + 1000,
      });
    }
    const cutoff = tick.timestampMs - 48 * 3600_000;
    if (this.timeline.length > 200) {
      this.timeline = this.timeline.filter((s) => s.endMs >= cutoff);
    }
  }

  public processTick(
    tick: TelemetryTick,
    tariff: TariffConfig,
    utcOffsetMinutes: number = 480,
  ): {
    completedTrip?: TripRecord;
    completedCharge?: ChargingSessionRecord;
    batterySnapshot?: BatteryHealthSnapshot;
  } {
    this.recordTimelineTick(tick);
    const out: {
      completedTrip?: TripRecord;
      completedCharge?: ChargingSessionRecord;
      batterySnapshot?: BatteryHealthSnapshot;
    } = {};

    const isDriving =
      tick.gear === 'D' ||
      tick.gear === 'R' ||
      (this.driveBuf !== null && (tick.gear === null || tick.gear === 'N') && tick.speedKmh > 1);
    if (isDriving) {
      if (!this.driveBuf) {
        this.driveBuf = {
          startTick: tick,
          lastTick: tick,
          regenEnergyKwh: 0,
          maxSpeedKmh: tick.speedKmh,
          routePoints: [
            {
              lat: tick.lat,
              lng: tick.lng,
              speedKmh: tick.speedKmh,
              powerKw: -(tick.regenPowerKw ?? 0),
              t: tick.timestampMs,
            },
          ],
        };
      } else {
        const dtHours = Math.max(0, (tick.timestampMs - this.driveBuf.lastTick.timestampMs) / 3_600_000);
        if ((tick.regenPowerKw ?? 0) > 0 && dtHours > 0 && dtHours < 0.5) {
          this.driveBuf.regenEnergyKwh += (tick.regenPowerKw ?? 0) * dtHours;
        }
        this.driveBuf.maxSpeedKmh = Math.max(this.driveBuf.maxSpeedKmh, tick.speedKmh);
        const lastPt = this.driveBuf.routePoints[this.driveBuf.routePoints.length - 1];
        const shouldAppend =
          !lastPt ||
          tick.timestampMs - lastPt.t >= 3000 ||
          haversineMeters({ lat: lastPt.lat, lng: lastPt.lng }, { lat: tick.lat, lng: tick.lng }) >= 25;
        if (shouldAppend) {
          this.driveBuf.routePoints.push({
            lat: tick.lat,
            lng: tick.lng,
            speedKmh: tick.speedKmh,
            powerKw: -(tick.regenPowerKw ?? 0),
            t: tick.timestampMs,
          });
          if (this.driveBuf.routePoints.length >= 1400) {
            this.driveBuf.routePoints = this.driveBuf.routePoints.filter(
              (_pt, idx) => idx === 0 || idx % 2 === 0,
            );
          }
        }
        this.driveBuf.lastTick = tick;
      }
    } else if (this.driveBuf) {
      // Finalize driving session on shift to P / stopped null
      const start = this.driveBuf.startTick;
      const odoDiff = tick.odometerKm - start.odometerKm;
      const geoDiffKm =
        haversineMeters({ lat: start.lat, lng: start.lng }, { lat: tick.lat, lng: tick.lng }) / 1000;
      const rawDistKm = Math.max(odoDiff, geoDiffKm);
      const rawDurationSec = (tick.timestampMs - start.timestampMs) / 1000;

      if (rawDistKm < 0.05 && rawDurationSec < 30) {
        this.driveBuf = null;
      } else {
        const distanceKm = Number(Math.max(rawDistKm, 0.1).toFixed(2));
        const durationSec = Math.max(1, Math.round(rawDurationSec));
        const netEnergyUsed = Math.max(0.05, start.energyRemainingKwh - tick.energyRemainingKwh);
        const regenKwh = Number(this.driveBuf.regenEnergyKwh.toFixed(3));
        const grossEnergy = netEnergyUsed + regenKwh;
        const regenRatioPercent = Number(
          (grossEnergy > 0 ? (regenKwh / grossEnergy) * 100 : 0).toFixed(1),
        );
        const efficiencyWhPerKm = Math.round((netEnergyUsed * 1000) / distanceKm);

        this.driveBuf.routePoints.push({
          lat: tick.lat,
          lng: tick.lng,
          speedKmh: tick.speedKmh,
          powerKw: 0,
          t: tick.timestampMs,
        });

        out.completedTrip = {
          tripId: reverseTimestampId('trip', tick.timestampMs),
          ownerId: tick.ownerId,
          vehicleId: tick.vehicleId,
          startedAt: start.timestampMs,
          endedAt: tick.timestampMs,
          startLat: start.lat,
          startLng: start.lng,
          endLat: tick.lat,
          endLng: tick.lng,
          startAddress: `${start.lat.toFixed(3)}, ${start.lng.toFixed(3)}`,
          endAddress: tick.destinationName || `${tick.lat.toFixed(3)}, ${tick.lng.toFixed(3)}`,
          distanceKm,
          durationSec,
          startSocPercent: start.socPercent,
          endSocPercent: tick.socPercent,
          energyUsedKwh: Number(netEnergyUsed.toFixed(2)),
          regenEnergyKwh: regenKwh,
          regenRatioPercent,
          efficiencyWhPerKm,
          maxSpeedKmh: Math.round(Math.max(this.driveBuf.maxSpeedKmh, tick.speedKmh)),
          routePoints: this.driveBuf.routePoints,
        };
        this.driveBuf = null;
      }
    }

    if (tick.chargeState === 'Charging') {
      if (!this.chargeBuf) {
        this.chargeBuf = {
          startTick: tick,
          lastTick: tick,
          chargerType: tick.chargerType ?? 'AC',
          peakPowerKw: tick.chargerPowerKw,
          samples: [],
          powerCurve: [{ t: tick.timestampMs, kw: tick.chargerPowerKw, soc: tick.socPercent }],
        };
      } else {
        const deltaKwh = Math.max(0, tick.energyRemainingKwh - this.chargeBuf.lastTick.energyRemainingKwh);
        if (deltaKwh > 0) {
          this.chargeBuf.samples.push({ timestampMs: tick.timestampMs, deltaKwh });
        }
        this.chargeBuf.peakPowerKw = Math.max(this.chargeBuf.peakPowerKw, tick.chargerPowerKw);
        const lastCurve = this.chargeBuf.powerCurve[this.chargeBuf.powerCurve.length - 1];
        if (!lastCurve || tick.timestampMs - lastCurve.t >= 10_000 || tick.socPercent !== lastCurve.soc) {
          this.chargeBuf.powerCurve.push({
            t: tick.timestampMs,
            kw: tick.chargerPowerKw,
            soc: tick.socPercent,
          });
          if (this.chargeBuf.powerCurve.length >= 480) {
            this.chargeBuf.powerCurve = this.chargeBuf.powerCurve.filter(
              (_pt, idx) => idx === 0 || idx % 2 === 0,
            );
          }
        }
        this.chargeBuf.lastTick = tick;
      }
    } else if (this.chargeBuf) {
      const start = this.chargeBuf.startTick;
      const finalDelta = Math.max(0, tick.energyRemainingKwh - this.chargeBuf.lastTick.energyRemainingKwh);
      if (finalDelta > 0) {
        this.chargeBuf.samples.push({ timestampMs: tick.timestampMs, deltaKwh: finalDelta });
      }
      const totalAdded = Number(
        Math.max(
          0.1,
          tick.energyRemainingKwh - start.energyRemainingKwh,
          this.chargeBuf.samples.reduce((acc, s) => acc + s.deltaKwh, 0),
        ).toFixed(2),
      );
      if (this.chargeBuf.samples.length === 0) {
        this.chargeBuf.samples.push({ timestampMs: tick.timestampMs, deltaKwh: totalAdded });
      }
      const costBreakdown = calculateTariffCost(this.chargeBuf.samples, tariff, utcOffsetMinutes);

      out.completedCharge = {
        sessionId: reverseTimestampId('chg', tick.timestampMs),
        ownerId: tick.ownerId,
        vehicleId: tick.vehicleId,
        chargerType: this.chargeBuf.chargerType,
        startedAt: start.timestampMs,
        endedAt: tick.timestampMs,
        startSocPercent: start.socPercent,
        endSocPercent: tick.socPercent,
        energyAddedKwh: totalAdded,
        peakPowerKw: Number(this.chargeBuf.peakPowerKw.toFixed(1)),
        peakKwh: costBreakdown.peakKwh,
        flatKwh: costBreakdown.flatKwh,
        valleyKwh: costBreakdown.valleyKwh,
        calculatedCost: costBreakdown.totalCost,
        currency: tariff.currency,
        powerCurve: this.chargeBuf.powerCurve,
      };
      out.batterySnapshot = computeBatteryHealthSnapshot({
        ownerId: tick.ownerId,
        vehicleId: tick.vehicleId,
        recordedAt: tick.timestampMs,
        odometerKm: tick.odometerKm,
        nominalFullPackKwh: tick.nominalFullPackKwh,
        originalPackKwh: tick.originalPackKwh,
        lifetimeEnergyChargedKwh: tick.lifetimeEnergyChargedKwh,
      });
      this.chargeBuf = null;
    }

    return out;
  }

  public get24hTimeline(nowMs: number): TimelineSegment24h[] {
    const windowStart = nowMs - 24 * 3600_000;
    return this.timeline
      .filter((s) => s.endMs > windowStart && s.startMs <= nowMs)
      .map((s) => ({
        state: s.state,
        startMs: Math.max(windowStart, s.startMs),
        endMs: Math.min(nowMs, s.endMs),
      }));
  }
}
