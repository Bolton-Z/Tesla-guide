import { describe, expect, it } from 'vitest';
import { haversineMeters, isInsideMainlandChina, toAmapDestination } from '../src/domain/geo.js';
import { NavigationSyncStateMachine } from '../src/domain/nav-state-machine.js';

describe('toAmapDestination & NavigationSyncStateMachine', () => {
  it('shifts WGS-84 inside Shenzhen Mainland but leaves Hong Kong, Macau, Taiwan, overseas, and gcj02 mode unshifted (Review Focus #1)', () => {
    const sz = toAmapDestination(22.543096, 114.057865, 'auto_wgs84');
    expect(isInsideMainlandChina(22.543096, 114.057865)).toBe(true);
    expect(sz.shifted).toBe(true);
    expect(haversineMeters({ lat: 22.543096, lng: 114.057865 }, { lat: sz.gcjLat, lng: sz.gcjLng })).toBeGreaterThan(200);

    // Hong Kong Central
    const hk = toAmapDestination(22.2819, 114.1581, 'auto_wgs84');
    expect(hk.shifted).toBe(false);
    expect(hk.gcjLat).toBe(22.2819);
    expect(hk.gcjLng).toBe(114.1581);

    // Macau
    const mo = toAmapDestination(22.1987, 113.5439, 'auto_wgs84');
    expect(mo.shifted).toBe(false);

    // Taipei
    const tw = toAmapDestination(25.033, 121.5654, 'auto_wgs84');
    expect(tw.shifted).toBe(false);

    // Pre-shifted gcj02 mode in Shenzhen
    const preShifted = toAmapDestination(22.543096, 114.057865, 'gcj02');
    expect(preShifted.shifted).toBe(false);
    expect(preShifted.gcjLat).toBe(22.543096);
  });

  it('handles NAV_START, suppresses GPS jitter, triggers NAV_REROUTE (>50m or >15m+name), and ignores <2s tunnel dropout (Review Focus #2)', () => {
    const sm = new NavigationSyncStateMachine();
    const start = sm.ingest({
      destinationLat: 22.518,
      destinationLng: 113.943,
      destinationName: '深圳湾万象城',
      routeLine: 'encoded_poly_1',
      minutesToArrival: 18,
      expectedSocAtArrival: 64,
      coordMode: 'gcj02',
      nowMs: 1000,
    });
    expect(start?.type).toBe('NAV_START');
    expect(sm.getSnapshot().mode).toBe('NAVIGATING');

    // Tiny <5m jitter with same name -> no event
    expect(
      sm.ingest({
        destinationLat: 22.51801,
        destinationLng: 113.94301,
        destinationName: '深圳湾万象城',
        coordMode: 'gcj02',
        nowMs: 1500,
      }),
    ).toBeNull();

    // Tunnel flicker: Invalid at t=2000ms, recovers same destination at t=3200ms (< 2000ms debounce)
    expect(
      sm.ingest({
        destinationLat: null,
        destinationLng: null,
        destinationName: null,
        coordMode: 'gcj02',
        nowMs: 2000,
      }),
    ).toBeNull();
    expect(sm.flushDueTimers(3000)).toBeNull();
    expect(
      sm.ingest({
        destinationLat: 22.518,
        destinationLng: 113.943,
        destinationName: '深圳湾万象城',
        coordMode: 'gcj02',
        nowMs: 3200,
      }),
    ).toBeNull();
    expect(sm.flushDueTimers(5000)).toBeNull();

    // >15m (~28m) shift WITH destination name change (e.g. North Gate -> South Parking) -> immediate NAV_REROUTE
    const gateChange = sm.ingest({
      destinationLat: 22.51825,
      destinationLng: 113.943,
      destinationName: '深圳湾万象城地下停车场',
      coordMode: 'gcj02',
      nowMs: 5500,
    });
    expect(gateChange?.type).toBe('NAV_REROUTE');
    expect(gateChange?.destination?.name).toBe('深圳湾万象城地下停车场');

    // Mid-trip destination change (>50m) -> immediate NAV_REROUTE
    const reroute = sm.ingest({
      destinationLat: 22.535,
      destinationLng: 114.026,
      destinationName: '车公庙',
      coordMode: 'gcj02',
      nowMs: 6000,
    });
    expect(reroute?.type).toBe('NAV_REROUTE');
    expect(reroute?.destination?.name).toBe('车公庙');

    // Real cancel: Invalid persists >= 2000ms -> NAV_STOP
    expect(
      sm.ingest({
        destinationLat: null,
        destinationLng: null,
        destinationName: null,
        coordMode: 'gcj02',
        nowMs: 7000,
      }),
    ).toBeNull();
    const stop = sm.flushDueTimers(9001);
    expect(stop?.type).toBe('NAV_STOP');
    expect(sm.getSnapshot().mode).toBe('IDLE_CRUISE');
    expect(sm.getSnapshot().active).toBeNull();
  });
});
