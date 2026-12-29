import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import type { CoordMode, TelemetryTick, TeslaRegion, VehicleRecord } from '../shared/types.js';

let generatedKeyPem: string | null = null;
let cachedFileKeyPem: string | null = null;

export function resolveTeslaRegionEndpoints(region: TeslaRegion): {
  authBaseUrl: string;
  fleetApiBaseUrl: string;
} {
  if (region === 'cn') {
    return {
      authBaseUrl: 'https://auth.tesla.cn',
      fleetApiBaseUrl: 'https://fleet-api.prd.cn.vn.cloud.tesla.cn',
    };
  }
  return {
    authBaseUrl: 'https://auth.tesla.com',
    fleetApiBaseUrl: 'https://fleet-api.prd.na.vn.cloud.tesla.com',
  };
}

export function buildTeslaOAuthAuthorizeUrl(params: {
  region: TeslaRegion;
  clientId: string;
  redirectUri: string;
  state: string;
}): string {
  const { authBaseUrl } = resolveTeslaRegionEndpoints(params.region);
  const query = new URLSearchParams({
    response_type: 'code',
    client_id: params.clientId,
    redirect_uri: params.redirectUri,
    scope: 'openid offline_access vehicle_device_data vehicle_cmds vehicle_charging_cmds vehicle_location',
    state: params.state,
  });
  return `${authBaseUrl}/oauth2/v3/authorize?${query.toString()}`;
}

export function buildVirtualKeyPairingUrl(region: TeslaRegion, publicHost: string): string {
  const cleanHost = publicHost.replace(/^https?:\/\//, '').replace(/\/.*$/, '');
  const base = region === 'cn' ? 'https://tesla.cn/_ak' : 'https://tesla.com/_ak';
  return `${base}/${cleanHost}`;
}

export function getTeslaPublicKeyPem(): string {
  if (process.env.TESLA_PUBLIC_KEY_PEM) {
    return process.env.TESLA_PUBLIC_KEY_PEM.replace(/\\n/g, '\n');
  }
  const pinnedKeyPath = path.resolve(process.cwd(), 'config', 'tesla-3p-public-key.pem');
  if (fs.existsSync(pinnedKeyPath)) {
    if (!cachedFileKeyPem) {
      cachedFileKeyPem = fs.readFileSync(pinnedKeyPath, 'utf8');
    }
    return cachedFileKeyPem;
  }
  if (!generatedKeyPem) {
    const { publicKey } = crypto.generateKeyPairSync('ec', {
      namedCurve: 'prime256v1',
      publicKeyEncoding: { type: 'spki', format: 'pem' },
      privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
    });
    generatedKeyPem = publicKey;
  }
  return generatedKeyPem;
}

export function createInitialVehicleTick(vehicle: VehicleRecord, nowMs: number): TelemetryTick {
  return {
    vehicleId: vehicle.vehicleId,
    ownerId: vehicle.ownerId,
    timestampMs: nowMs,
    coordMode: vehicle.coordMode,
    lat: 22.5285,
    lng: 113.9412,
    speedKmh: 0,
    heading: 90,
    gear: 'P',
    locked: true,
    doorOpen: false,
    driverSeatOccupied: false,
    sentryMode: true,
    climateOn: false,
    insideTempC: 24.5,
    outsideTempC: 22.0,
    steeringWheelHeaterOn: false,
    seatHeaterDriverLevel: 0,
    frunkOpen: false,
    trunkOpen: false,
    windowsVenting: false,
    chargePortOpen: false,
    socPercent: 82,
    ratedRangeKm: 428,
    chargeLimitSoc: 90,
    chargeState: 'Disconnected',
    chargerType: null,
    chargerPowerKw: 0,
    energyRemainingKwh: Number((vehicle.originalPackKwh * 0.975 * 0.82).toFixed(2)),
    nominalFullPackKwh: Number((vehicle.originalPackKwh * 0.975).toFixed(2)),
    originalPackKwh: vehicle.originalPackKwh,
    odometerKm: 18420,
    lifetimeEnergyChargedKwh: 3120,
    regenPowerKw: 0,
    bleConnected: false,
    usbCharging: true,
    destinationLat: null,
    destinationLng: null,
    destinationName: null,
    routeLine: null,
    minutesToArrival: null,
    milesToArrival: null,
    expectedSocAtArrival: null,
  };
}

export type RemoteVehicleCommand =
  | 'lock_doors'
  | 'unlock_doors'
  | 'climate_on'
  | 'climate_off'
  | 'climate_warm'
  | 'climate_cool'
  | 'climate_set_temp'
  | 'sentry_toggle'
  | 'frunk_open'
  | 'trunk_toggle'
  | 'windows_vent_toggle'
  | 'charge_port_toggle'
  | 'set_charge_limit'
  | 'flash_lights'
  | 'honk_horn';

export function applyRemoteVehicleCommand(
  prev: TelemetryTick,
  command: RemoteVehicleCommand | string,
  payload: Record<string, unknown> = {},
  nowMs: number = Date.now(),
): { nextTick: TelemetryTick; message: string } {
  const next: TelemetryTick = { ...prev, timestampMs: nowMs };
  let message = '指令已下发至车辆';

  switch (command) {
    case 'lock_doors':
      next.locked = true;
      next.doorOpen = false;
      message = '车辆已落锁';
      break;
    case 'unlock_doors':
      next.locked = false;
      message = '车辆已解锁';
      break;
    case 'climate_on':
      next.climateOn = true;
      message = '空调已开启';
      break;
    case 'climate_off':
      next.climateOn = false;
      next.steeringWheelHeaterOn = false;
      next.seatHeaterDriverLevel = 0;
      message = '空调已关闭';
      break;
    case 'climate_warm':
      next.climateOn = true;
      next.insideTempC = 24.0;
      next.steeringWheelHeaterOn = true;
      next.seatHeaterDriverLevel = 3;
      message = '一键温暖已开启（空调 24°C + 方向盘/座椅加热）';
      break;
    case 'climate_cool':
      next.climateOn = true;
      next.insideTempC = 19.5;
      next.steeringWheelHeaterOn = false;
      next.seatHeaterDriverLevel = 0;
      message = '急速降温已开启（19.5°C）';
      break;
    case 'climate_set_temp': {
      const temp = Number(payload.tempC ?? 22);
      next.climateOn = true;
      next.insideTempC = Math.max(16, Math.min(28, temp));
      message = `车内温度已设为 ${next.insideTempC}°C`;
      break;
    }
    case 'sentry_toggle':
      next.sentryMode = !next.sentryMode;
      message = next.sentryMode ? '哨兵模式已开启' : '哨兵模式已关闭';
      break;
    case 'frunk_open':
      next.frunkOpen = true;
      message = '前备厢已解锁弹开';
      break;
    case 'trunk_toggle':
      next.trunkOpen = !next.trunkOpen;
      message = next.trunkOpen ? '后备厢已开启' : '后备厢已关闭';
      break;
    case 'windows_vent_toggle':
      next.windowsVenting = !next.windowsVenting;
      message = next.windowsVenting ? '车窗已开启通风缝隙' : '车窗已全部升起关闭';
      break;
    case 'charge_port_toggle':
      next.chargePortOpen = !next.chargePortOpen;
      message = next.chargePortOpen ? '充电口盖已打开' : '充电口盖已关闭';
      break;
    case 'set_charge_limit': {
      const limit = Number(payload.limitSoc ?? 90);
      next.chargeLimitSoc = Math.max(50, Math.min(100, Math.round(limit)));
      message = `充电上限已设为 ${next.chargeLimitSoc}%`;
      break;
    }
    case 'flash_lights':
      message = '双闪寻车灯已闪烁';
      break;
    case 'honk_horn':
      message = '寻车鸣笛已触发';
      break;
    default:
      message = `指令 ${command} 已执行`;
  }
  return { nextTick: next, message };
}

export type SimulatorScenario =
  | 'door_unlock'
  | 'start_nav_a'
  | 'tunnel_flicker'
  | 'reroute_nav_b'
  | 'cancel_nav'
  | 'complete_trip_and_lock'
  | 'fast_charge_session';

export class VehicleTelemetrySimulator {
  public buildScenarioTicks(
    baseTick: TelemetryTick,
    scenario: SimulatorScenario,
    coordMode: CoordMode,
    nowMs: number,
  ): TelemetryTick[] {
    const base: TelemetryTick = { ...baseTick, coordMode, timestampMs: nowMs };

    switch (scenario) {
      case 'door_unlock':
        return [
          {
            ...base,
            locked: false,
            doorOpen: true,
            driverSeatOccupied: true,
            bleConnected: true,
            gear: 'P',
            timestampMs: nowMs,
          },
        ];

      case 'start_nav_a':
        return [
          {
            ...base,
            locked: false,
            doorOpen: false,
            driverSeatOccupied: true,
            bleConnected: true,
            gear: 'D',
            speedKmh: 58,
            lat: 22.5285,
            lng: 113.9412,
            destinationLat: 22.5181,
            destinationLng: 113.9436,
            destinationName: '深圳湾万象城',
            minutesToArrival: 16,
            milesToArrival: 5.4,
            expectedSocAtArrival: Math.max(10, base.socPercent - 3),
            timestampMs: nowMs,
          },
        ];

      case 'tunnel_flicker':
        return [
          {
            ...base,
            gear: 'D',
            speedKmh: 76,
            locked: false,
            driverSeatOccupied: true,
            destinationLat: null,
            destinationLng: null,
            destinationName: null,
            timestampMs: nowMs,
          },
          {
            ...base,
            gear: 'D',
            speedKmh: 78,
            locked: false,
            driverSeatOccupied: true,
            destinationLat: 22.5181,
            destinationLng: 113.9436,
            destinationName: '深圳湾万象城',
            minutesToArrival: 14,
            expectedSocAtArrival: Math.max(10, base.socPercent - 3),
            timestampMs: nowMs + 1100, // < 2000ms debounce -> must NOT drop nav!
          },
        ];

      case 'reroute_nav_b':
        return [
          {
            ...base,
            gear: 'D',
            speedKmh: 84,
            lat: 22.541,
            lng: 113.978,
            locked: false,
            driverSeatOccupied: true,
            odometerKm: base.odometerKm + 4.8,
            energyRemainingKwh: Math.max(5, base.energyRemainingKwh - 0.72),
            regenPowerKw: 14,
            destinationLat: 22.6097,
            destinationLng: 114.0291,
            destinationName: '深圳北站东广场',
            minutesToArrival: 24,
            milesToArrival: 9.2,
            expectedSocAtArrival: Math.max(10, base.socPercent - 6),
            timestampMs: nowMs,
          },
        ];

      case 'cancel_nav':
        return [
          {
            ...base,
            gear: 'D',
            speedKmh: 62,
            locked: false,
            driverSeatOccupied: true,
            destinationLat: null,
            destinationLng: null,
            destinationName: null,
            timestampMs: nowMs,
          },
          {
            ...base,
            gear: 'D',
            speedKmh: 60,
            locked: false,
            driverSeatOccupied: true,
            destinationLat: null,
            destinationLng: null,
            destinationName: null,
            timestampMs: nowMs + 2200, // >= 2000ms debounce -> triggers NAV_STOP!
          },
        ];

      case 'complete_trip_and_lock': {
        const startOdo = base.odometerKm;
        const startEnergy = base.energyRemainingKwh;
        return [
          {
            ...base,
            gear: 'D',
            speedKmh: 88,
            lat: 22.565,
            lng: 114.005,
            locked: false,
            driverSeatOccupied: true,
            odometerKm: startOdo + 6.5,
            energyRemainingKwh: Math.max(5, startEnergy - 0.95),
            regenPowerKw: 22,
            timestampMs: nowMs,
          },
          {
            ...base,
            gear: 'P',
            speedKmh: 0,
            lat: 22.6097,
            lng: 114.0291,
            locked: true,
            doorOpen: false,
            driverSeatOccupied: false,
            bleConnected: false,
            sentryMode: true,
            usbCharging: true, // Sentry Mode keeps USB powered!
            socPercent: Math.max(10, base.socPercent - 3),
            odometerKm: startOdo + 12.6,
            energyRemainingKwh: Math.max(5, startEnergy - 1.88),
            destinationLat: null,
            destinationLng: null,
            destinationName: '深圳北站东广场',
            timestampMs: nowMs + 600_000,
          },
          {
            ...base,
            gear: 'P',
            speedKmh: 0,
            lat: 22.6097,
            lng: 114.0291,
            locked: true,
            doorOpen: false,
            driverSeatOccupied: false,
            bleConnected: false,
            sentryMode: true,
            usbCharging: true,
            socPercent: Math.max(10, base.socPercent - 3),
            odometerKm: startOdo + 12.6,
            energyRemainingKwh: Math.max(5, startEnergy - 1.88),
            destinationLat: null,
            destinationLng: null,
            destinationName: null,
            timestampMs: nowMs + 610_500, // +10.5s locked & unoccupied -> triggers SLEEP_COCKPIT!
          },
        ];
      }

      case 'fast_charge_session': {
        const valleyStart = Date.UTC(2026, 11, 22, 18, 10, 0); // 02:10 UTC+8 valley window
        return [
          {
            ...base,
            gear: 'P',
            speedKmh: 0,
            chargeState: 'Charging',
            chargerType: 'DC',
            chargerPowerKw: 145,
            socPercent: 45,
            energyRemainingKwh: 30.0,
            timestampMs: valleyStart,
          },
          {
            ...base,
            gear: 'P',
            speedKmh: 0,
            chargeState: 'Charging',
            chargerPowerKw: 98,
            chargerType: 'DC',
            socPercent: 78,
            energyRemainingKwh: 51.5,
            lifetimeEnergyChargedKwh: (base.lifetimeEnergyChargedKwh ?? 3120) + 21.5,
            timestampMs: valleyStart + 1_200_000,
          },
          {
            ...base,
            gear: 'P',
            speedKmh: 0,
            chargeState: 'Complete',
            chargerType: 'DC',
            chargerPowerKw: 0,
            socPercent: 85,
            energyRemainingKwh: 56.0,
            lifetimeEnergyChargedKwh: (base.lifetimeEnergyChargedKwh ?? 3120) + 26.0,
            timestampMs: valleyStart + 1_500_000,
          },
        ];
      }
    }
  }
}
