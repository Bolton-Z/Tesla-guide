import type { ActiveNavDestination, CoordMode, NavSyncEvent } from '../shared/types.js';
import { haversineMeters, toAmapDestination } from './geo.js';

export const REROUTE_DISTANCE_THRESHOLD_M = 50;
export const NAME_CHANGE_DISTANCE_THRESHOLD_M = 15;
export const NAV_CANCEL_DEBOUNCE_MS = 2000;

export interface NavTickInput {
  destinationLat: number | null;
  destinationLng: number | null;
  destinationName: string | null;
  routeLine?: string | null;
  minutesToArrival?: number | null;
  milesToArrival?: number | null;
  expectedSocAtArrival?: number | null;
  coordMode: CoordMode;
  nowMs: number;
}

export class NavigationSyncStateMachine {
  private mode: 'IDLE_CRUISE' | 'NAVIGATING' = 'IDLE_CRUISE';
  private active: ActiveNavDestination | null = null;
  private pendingStopSinceMs: number | null = null;

  public ingest(tick: NavTickInput): NavSyncEvent | null {
    const hasValidCoords =
      tick.destinationLat !== null &&
      tick.destinationLng !== null &&
      Number.isFinite(tick.destinationLat) &&
      Number.isFinite(tick.destinationLng);

    if (!hasValidCoords) {
      if (this.mode === 'NAVIGATING') {
        if (this.pendingStopSinceMs === null) {
          this.pendingStopSinceMs = tick.nowMs;
          return null;
        }
        return this.flushDueTimers(tick.nowMs);
      }
      return null;
    }

    // Valid coordinates arrived: cancel any pending tunnel-flicker NAV_STOP timer
    this.pendingStopSinceMs = null;

    const rawLat = tick.destinationLat as number;
    const rawLng = tick.destinationLng as number;
    const { gcjLat, gcjLng, shifted } = toAmapDestination(rawLat, rawLng, tick.coordMode);
    const cleanName = (tick.destinationName ?? '').trim() || `${gcjLat.toFixed(4)},${gcjLng.toFixed(4)}`;

    const nextDest: ActiveNavDestination = {
      rawLat,
      rawLng,
      gcjLat,
      gcjLng,
      shifted,
      name: cleanName,
      routeLine: tick.routeLine ?? null,
      minutesToArrival: tick.minutesToArrival ?? null,
      milesToArrival: tick.milesToArrival ?? null,
      expectedSocAtArrival: tick.expectedSocAtArrival ?? null,
      updatedAt: tick.nowMs,
    };

    if (this.mode === 'IDLE_CRUISE' || !this.active) {
      this.mode = 'NAVIGATING';
      this.active = nextDest;
      return {
        type: 'NAV_START',
        destination: nextDest,
        previousDestination: null,
        distanceDeltaMeters: 0,
        timestampMs: tick.nowMs,
      };
    }

    const deltaMeters = haversineMeters(
      { lat: this.active.gcjLat, lng: this.active.gcjLng },
      { lat: nextDest.gcjLat, lng: nextDest.gcjLng },
    );

    const hasExplicitNewName =
      Boolean(tick.destinationName && tick.destinationName.trim()) &&
      nextDest.name !== this.active.name;

    if (
      deltaMeters > REROUTE_DISTANCE_THRESHOLD_M ||
      (deltaMeters > NAME_CHANGE_DISTANCE_THRESHOLD_M && hasExplicitNewName)
    ) {
      const previous = this.active;
      this.active = nextDest;
      return {
        type: 'NAV_REROUTE',
        destination: nextDest,
        previousDestination: previous,
        distanceDeltaMeters: Math.round(deltaMeters),
        timestampMs: tick.nowMs,
      };
    }

    // Same destination: refresh dynamic ETA / arrival SOC / polyline without restarting guidance
    this.active = {
      ...this.active,
      routeLine: nextDest.routeLine ?? this.active.routeLine,
      minutesToArrival: nextDest.minutesToArrival ?? this.active.minutesToArrival,
      milesToArrival: nextDest.milesToArrival ?? this.active.milesToArrival,
      expectedSocAtArrival: nextDest.expectedSocAtArrival ?? this.active.expectedSocAtArrival,
      updatedAt: tick.nowMs,
    };
    return null;
  }

  public flushDueTimers(nowMs: number): NavSyncEvent | null {
    if (
      this.mode === 'NAVIGATING' &&
      this.pendingStopSinceMs !== null &&
      nowMs - this.pendingStopSinceMs >= NAV_CANCEL_DEBOUNCE_MS
    ) {
      const previous = this.active;
      this.mode = 'IDLE_CRUISE';
      this.active = null;
      this.pendingStopSinceMs = null;
      return {
        type: 'NAV_STOP',
        destination: null,
        previousDestination: previous,
        distanceDeltaMeters: 0,
        timestampMs: nowMs,
      };
    }
    return null;
  }

  public seedActiveDestination(dest: ActiveNavDestination | null): void {
    if (dest) {
      this.mode = 'NAVIGATING';
      this.active = { ...dest };
      this.pendingStopSinceMs = null;
    } else {
      this.mode = 'IDLE_CRUISE';
      this.active = null;
      this.pendingStopSinceMs = null;
    }
  }

  public getSnapshot(): { mode: 'IDLE_CRUISE' | 'NAVIGATING'; active: ActiveNavDestination | null } {
    return {
      mode: this.mode,
      active: this.active ? { ...this.active } : null,
    };
  }
}
