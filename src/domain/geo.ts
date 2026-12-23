import type { CoordMode } from '../shared/types.js';

const EARTH_RADIUS_M = 6_371_000;
const KRASOVSKY_A = 6378245.0;
const KRASOVSKY_EE = 0.00669342162296594323;

function toRad(deg: number): number {
  return (deg * Math.PI) / 180;
}

export function haversineMeters(
  a: { lat: number; lng: number },
  b: { lat: number; lng: number },
): number {
  const dLat = toRad(b.lat - a.lat);
  const dLng = toRad(b.lng - a.lng);
  const lat1 = toRad(a.lat);
  const lat2 = toRad(b.lat);
  const sinDLat = Math.sin(dLat / 2);
  const sinDLng = Math.sin(dLng / 2);
  const h = sinDLat * sinDLat + Math.cos(lat1) * Math.cos(lat2) * sinDLng * sinDLng;
  return 2 * EARTH_RADIUS_M * Math.asin(Math.min(1, Math.sqrt(h)));
}

export function isInsideMainlandChina(lat: number, lng: number): boolean {
  if (lng < 73.66 || lng > 135.05 || lat < 18.15 || lat > 53.56) {
    return false;
  }
  // Exclude Hong Kong SAR (south of Shenzhen River boundary ~22.515N)
  if (lat >= 22.13 && lat < 22.515 && lng >= 113.82 && lng <= 114.45) {
    return false;
  }
  // Exclude Macau SAR
  if (lat >= 22.10 && lat <= 22.217 && lng >= 113.52 && lng <= 113.60) {
    return false;
  }
  // Exclude Taiwan
  if (lat >= 21.85 && lat <= 25.35 && lng >= 119.9 && lng <= 122.1) {
    return false;
  }
  return true;
}

function transformLat(x: number, y: number): number {
  let ret =
    -100.0 +
    2.0 * x +
    3.0 * y +
    0.2 * y * y +
    0.1 * x * y +
    0.2 * Math.sqrt(Math.abs(x));
  ret += ((20.0 * Math.sin(6.0 * x * Math.PI) + 20.0 * Math.sin(2.0 * x * Math.PI)) * 2.0) / 3.0;
  ret += ((20.0 * Math.sin(y * Math.PI) + 40.0 * Math.sin((y / 3.0) * Math.PI)) * 2.0) / 3.0;
  ret +=
    ((160.0 * Math.sin((y / 12.0) * Math.PI) + 320 * Math.sin((y * Math.PI) / 30.0)) * 2.0) / 3.0;
  return ret;
}

function transformLng(x: number, y: number): number {
  let ret =
    300.0 +
    x +
    2.0 * y +
    0.1 * x * x +
    0.1 * x * y +
    0.1 * Math.sqrt(Math.abs(x));
  ret += ((20.0 * Math.sin(6.0 * x * Math.PI) + 20.0 * Math.sin(2.0 * x * Math.PI)) * 2.0) / 3.0;
  ret += ((20.0 * Math.sin(x * Math.PI) + 40.0 * Math.sin((x / 3.0) * Math.PI)) * 2.0) / 3.0;
  ret +=
    ((150.0 * Math.sin((x / 12.0) * Math.PI) + 300.0 * Math.sin((x / 30.0) * Math.PI)) * 2.0) / 3.0;
  return ret;
}

export function wgs84ToGcj02(lat: number, lng: number): { gcjLat: number; gcjLng: number } {
  let dLat = transformLat(lng - 105.0, lat - 35.0);
  let dLng = transformLng(lng - 105.0, lat - 35.0);
  const radLat = (lat / 180.0) * Math.PI;
  let magic = Math.sin(radLat);
  magic = 1 - KRASOVSKY_EE * magic * magic;
  const sqrtMagic = Math.sqrt(magic);
  dLat = (dLat * 180.0) / (((KRASOVSKY_A * (1 - KRASOVSKY_EE)) / (magic * sqrtMagic)) * Math.PI);
  dLng = (dLng * 180.0) / ((KRASOVSKY_A / sqrtMagic) * Math.cos(radLat) * Math.PI);
  return {
    gcjLat: Number((lat + dLat).toFixed(6)),
    gcjLng: Number((lng + dLng).toFixed(6)),
  };
}

export function toAmapDestination(
  lat: number,
  lng: number,
  mode: CoordMode,
): { gcjLat: number; gcjLng: number; shifted: boolean } {
  if (mode === 'gcj02' || !isInsideMainlandChina(lat, lng)) {
    return { gcjLat: lat, gcjLng: lng, shifted: false };
  }
  const { gcjLat, gcjLng } = wgs84ToGcj02(lat, lng);
  return { gcjLat, gcjLng, shifted: true };
}
