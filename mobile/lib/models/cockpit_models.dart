enum DeviceAppMode { companionMain, spareCockpit }

enum CockpitPowerState { awake, sleeping }

class ActiveNavDestination {
  final double rawLat;
  final double rawLng;
  final double gcjLat;
  final double gcjLng;
  final bool shifted;
  final String name;
  final String? routeLine;
  final int? minutesToArrival;
  final double? milesToArrival;
  final int? expectedSocAtArrival;
  final int updatedAt;

  const ActiveNavDestination({
    required this.rawLat,
    required this.rawLng,
    required this.gcjLat,
    required this.gcjLng,
    required this.shifted,
    required this.name,
    this.routeLine,
    this.minutesToArrival,
    this.milesToArrival,
    this.expectedSocAtArrival,
    required this.updatedAt,
  });

  factory ActiveNavDestination.fromJson(Map<String, dynamic> json) {
    return ActiveNavDestination(
      rawLat: (json['rawLat'] as num?)?.toDouble() ?? 0,
      rawLng: (json['rawLng'] as num?)?.toDouble() ?? 0,
      gcjLat: (json['gcjLat'] as num?)?.toDouble() ?? 0,
      gcjLng: (json['gcjLng'] as num?)?.toDouble() ?? 0,
      shifted: json['shifted'] == true,
      name: (json['name'] as String?) ?? '',
      routeLine: json['routeLine'] as String?,
      minutesToArrival: (json['minutesToArrival'] as num?)?.toInt(),
      milesToArrival: (json['milesToArrival'] as num?)?.toDouble(),
      expectedSocAtArrival: (json['expectedSocAtArrival'] as num?)?.toInt(),
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class VehicleTelemetryTick {
  final double speedKmh;
  final String? gear;
  final bool locked;
  final bool doorOpen;
  final bool driverSeatOccupied;
  final bool sentryMode;
  final bool climateOn;
  final double insideTempC;
  final double outsideTempC;
  final int socPercent;
  final int ratedRangeKm;
  final int chargeLimitSoc;
  final String chargeState;
  final double chargerPowerKw;
  final bool bleConnected;
  final bool usbCharging;
  final bool trunkOpen;
  final bool windowsVenting;
  final bool chargePortOpen;

  const VehicleTelemetryTick({
    this.speedKmh = 0,
    this.gear = 'P',
    this.locked = true,
    this.doorOpen = false,
    this.driverSeatOccupied = false,
    this.sentryMode = true,
    this.climateOn = false,
    this.insideTempC = 23.5,
    this.outsideTempC = 21.0,
    this.socPercent = 82,
    this.ratedRangeKm = 428,
    this.chargeLimitSoc = 90,
    this.chargeState = 'Disconnected',
    this.chargerPowerKw = 0,
    this.bleConnected = false,
    this.usbCharging = false,
    this.trunkOpen = false,
    this.windowsVenting = false,
    this.chargePortOpen = false,
  });

  factory VehicleTelemetryTick.fromJson(Map<String, dynamic> json) {
    return VehicleTelemetryTick(
      speedKmh: (json['speedKmh'] as num?)?.toDouble() ?? 0,
      gear: json['gear'] as String?,
      locked: json['locked'] != false,
      doorOpen: json['doorOpen'] == true,
      driverSeatOccupied: json['driverSeatOccupied'] == true,
      sentryMode: json['sentryMode'] == true,
      climateOn: json['climateOn'] == true,
      insideTempC: (json['insideTempC'] as num?)?.toDouble() ?? 23.5,
      outsideTempC: (json['outsideTempC'] as num?)?.toDouble() ?? 21.0,
      socPercent: (json['socPercent'] as num?)?.toInt() ?? 80,
      ratedRangeKm: (json['ratedRangeKm'] as num?)?.toInt() ?? 420,
      chargeLimitSoc: (json['chargeLimitSoc'] as num?)?.toInt() ?? 90,
      chargeState: (json['chargeState'] as String?) ?? 'Disconnected',
      chargerPowerKw: (json['chargerPowerKw'] as num?)?.toDouble() ?? 0,
      bleConnected: json['bleConnected'] == true,
      usbCharging: json['usbCharging'] == true,
      trunkOpen: json['trunkOpen'] == true,
      windowsVenting: json['windowsVenting'] == true,
      chargePortOpen: json['chargePortOpen'] == true,
    );
  }
}

class VehicleSummary {
  final String vehicleId;
  final String ownerId;
  final String vin;
  final String displayName;
  final String modelName;
  final String region;
  final String coordMode;
  final bool virtualKeyPaired;
  final bool teslaAuthorized;
  final bool telemetryStreamEnabled;
  final VehicleTelemetryTick? latestTick;

  const VehicleSummary({
    required this.vehicleId,
    required this.ownerId,
    required this.vin,
    required this.displayName,
    required this.modelName,
    required this.region,
    required this.coordMode,
    this.virtualKeyPaired = true,
    this.teslaAuthorized = true,
    required this.telemetryStreamEnabled,
    this.latestTick,
  });

  factory VehicleSummary.fromJson(Map<String, dynamic> json) {
    final tickMap = json['latestTick'] as Map<String, dynamic>?;
    return VehicleSummary(
      vehicleId: (json['vehicleId'] as String?) ?? '',
      ownerId: (json['ownerId'] as String?) ?? '',
      vin: (json['vin'] as String?) ?? '',
      displayName: (json['displayName'] as String?) ?? '我的特斯拉',
      modelName: (json['modelName'] as String?) ?? 'Model Y',
      region: (json['region'] as String?) ?? 'cn',
      coordMode: (json['coordMode'] as String?) ?? 'auto_wgs84',
      virtualKeyPaired: json['virtualKeyPaired'] != false,
      teslaAuthorized: json['teslaAuthorized'] != false,
      telemetryStreamEnabled: json['telemetryStreamEnabled'] != false,
      latestTick: tickMap != null ? VehicleTelemetryTick.fromJson(tickMap) : null,
    );
  }
}

class EntitlementState {
  final bool cockpitNavAllowed;
  final bool telemetryStreamEnabled;
  final String status; // TRIAL | VIP_ACTIVE | EXPIRED
  final int daysRemaining;

  const EntitlementState({
    required this.cockpitNavAllowed,
    required this.telemetryStreamEnabled,
    required this.status,
    required this.daysRemaining,
  });

  factory EntitlementState.fromJson(Map<String, dynamic> json) {
    return EntitlementState(
      cockpitNavAllowed: json['cockpitNavAllowed'] != false,
      telemetryStreamEnabled: json['telemetryStreamEnabled'] != false,
      status: (json['status'] as String?) ?? 'TRIAL',
      daysRemaining: (json['daysRemaining'] as num?)?.toInt() ?? 15,
    );
  }
}

class TripSummaryItem {
  final String tripId;
  final String endAddress;
  final double distanceKm;
  final double energyUsedKwh;
  final double regenEnergyKwh;
  final double regenRatioPercent;
  final int efficiencyWhPerKm;
  final int maxSpeedKmh;

  const TripSummaryItem({
    required this.tripId,
    required this.endAddress,
    required this.distanceKm,
    required this.energyUsedKwh,
    required this.regenEnergyKwh,
    required this.regenRatioPercent,
    required this.efficiencyWhPerKm,
    required this.maxSpeedKmh,
  });

  factory TripSummaryItem.fromJson(Map<String, dynamic> json) {
    return TripSummaryItem(
      tripId: (json['tripId'] as String?) ?? '',
      endAddress: (json['endAddress'] as String?) ?? '',
      distanceKm: (json['distanceKm'] as num?)?.toDouble() ?? 0,
      energyUsedKwh: (json['energyUsedKwh'] as num?)?.toDouble() ?? 0,
      regenEnergyKwh: (json['regenEnergyKwh'] as num?)?.toDouble() ?? 0,
      regenRatioPercent: (json['regenRatioPercent'] as num?)?.toDouble() ?? 0,
      efficiencyWhPerKm: (json['efficiencyWhPerKm'] as num?)?.toInt() ?? 0,
      maxSpeedKmh: (json['maxSpeedKmh'] as num?)?.toInt() ?? 0,
    );
  }
}

class ChargingSessionItem {
  final String sessionId;
  final String chargerType;
  final double energyAddedKwh;
  final double peakPowerKw;
  final double calculatedCost;
  final int startSocPercent;
  final int endSocPercent;

  const ChargingSessionItem({
    required this.sessionId,
    required this.chargerType,
    required this.energyAddedKwh,
    required this.peakPowerKw,
    required this.calculatedCost,
    required this.startSocPercent,
    required this.endSocPercent,
  });

  factory ChargingSessionItem.fromJson(Map<String, dynamic> json) {
    return ChargingSessionItem(
      sessionId: (json['sessionId'] as String?) ?? '',
      chargerType: (json['chargerType'] as String?) ?? 'DC',
      energyAddedKwh: (json['energyAddedKwh'] as num?)?.toDouble() ?? 0,
      peakPowerKw: (json['peakPowerKw'] as num?)?.toDouble() ?? 0,
      calculatedCost: (json['calculatedCost'] as num?)?.toDouble() ?? 0,
      startSocPercent: (json['startSocPercent'] as num?)?.toInt() ?? 20,
      endSocPercent: (json['endSocPercent'] as num?)?.toInt() ?? 80,
    );
  }
}

class BatterySohPoint {
  final double sohPercent;
  final double nominalFullPackKwh;
  final double originalPackKwh;
  final double equivalentCycles;
  final double odometerKm;

  const BatterySohPoint({
    required this.sohPercent,
    required this.nominalFullPackKwh,
    required this.originalPackKwh,
    required this.equivalentCycles,
    required this.odometerKm,
  });

  factory BatterySohPoint.fromJson(Map<String, dynamic> json) {
    return BatterySohPoint(
      sohPercent: (json['sohPercent'] as num?)?.toDouble() ?? 97.5,
      nominalFullPackKwh: (json['nominalFullPackKwh'] as num?)?.toDouble() ?? 64.35,
      originalPackKwh: (json['originalPackKwh'] as num?)?.toDouble() ?? 66.0,
      equivalentCycles: (json['equivalentCycles'] as num?)?.toDouble() ?? 47.0,
      odometerKm: (json['odometerKm'] as num?)?.toDouble() ?? 18420,
    );
  }
}

class TimelineSegmentItem {
  final String state; // Driving | Charging | Parked | Asleep
  final int startMs;
  final int endMs;

  const TimelineSegmentItem({
    required this.state,
    required this.startMs,
    required this.endMs,
  });

  factory TimelineSegmentItem.fromJson(Map<String, dynamic> json) {
    return TimelineSegmentItem(
      state: (json['state'] as String?) ?? 'Parked',
      startMs: (json['startMs'] as num?)?.toInt() ?? 0,
      endMs: (json['endMs'] as num?)?.toInt() ?? 1,
    );
  }
}

class PairingClaimResult {
  final String customToken;
  final String ownerId;
  final String vehicleId;
  final String? idToken;
  final String? refreshToken;

  const PairingClaimResult({
    required this.customToken,
    required this.ownerId,
    required this.vehicleId,
    this.idToken,
    this.refreshToken,
  });
}

class MobileAuthSession {
  final String uid;
  final String? email;
  final String idToken;
  final String? refreshToken;
  final List<VehicleSummary> vehicles;
  final EntitlementState? entitlement;

  const MobileAuthSession({
    required this.uid,
    required this.email,
    required this.idToken,
    required this.refreshToken,
    this.vehicles = const [],
    this.entitlement,
  });
}

class WsFrame {
  final String type;
  final Map<String, dynamic> raw;

  const WsFrame({required this.type, required this.raw});
}
