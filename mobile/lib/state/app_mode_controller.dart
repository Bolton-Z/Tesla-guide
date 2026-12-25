import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/cockpit_models.dart';
import '../services/api_and_ws_client.dart';

typedef WsConnectOverride = void Function({
  required String wsBaseUrl,
  required String token,
  required String vehicleId,
  required DeviceAppMode mode,
});

class AppModeController extends ChangeNotifier {
  static const _prefModeKey = 'device_app_mode';
  static const _prefVehicleIdKey = 'paired_vehicle_id';
  static const _prefAuthTokenKey = 'paired_auth_token';
  static const _prefRefreshTokenKey = 'paired_refresh_token';

  final SharedPreferences prefs;
  final CockpitApiClient apiClient;
  final bool autoConnectWs;
  final WsConnectOverride? onWsConnectOverride;
  final CockpitWsClient _wsClient = CockpitWsClient();

  DeviceAppMode _mode = DeviceAppMode.companionMain;
  CockpitPowerState _powerState = CockpitPowerState.awake;
  String? _pairedVehicleId;
  VehicleSummary? _vehicle;
  ActiveNavDestination? _activeDestination;
  EntitlementState _entitlement = const EntitlementState(
    cockpitNavAllowed: true,
    telemetryStreamEnabled: true,
    status: 'TRIAL',
    daysRemaining: 15,
  );
  String? _entitlementLockReason;
  String? _syncToastMessage;
  String? _lastGeneratedPairingCode;

  List<TimelineSegmentItem> timeline24h = const [
    TimelineSegmentItem(state: 'Asleep', startMs: 0, endMs: 40),
    TimelineSegmentItem(state: 'Driving', startMs: 40, endMs: 58),
    TimelineSegmentItem(state: 'Parked', startMs: 58, endMs: 82),
    TimelineSegmentItem(state: 'Charging', startMs: 82, endMs: 100),
  ];

  List<TripSummaryItem> trips = const [
    TripSummaryItem(
      tripId: 'trip_demo_1',
      endAddress: '深圳湾万象城',
      distanceKm: 18.6,
      energyUsedKwh: 2.58,
      regenEnergyKwh: 0.64,
      regenRatioPercent: 19.9,
      efficiencyWhPerKm: 139,
      maxSpeedKmh: 96,
    ),
  ];

  List<ChargingSessionItem> chargingSessions = const [
    ChargingSessionItem(
      sessionId: 'chg_demo_1',
      chargerType: 'AC',
      energyAddedKwh: 32.5,
      peakPowerKw: 11.0,
      calculatedCost: 10.40,
      startSocPercent: 35,
      endSocPercent: 85,
    ),
  ];

  List<BatterySohPoint> batterySnapshots = const [
    BatterySohPoint(
      sohPercent: 99.2,
      nominalFullPackKwh: 65.47,
      originalPackKwh: 66.0,
      equivalentCycles: 12.0,
      odometerKm: 4200,
    ),
    BatterySohPoint(
      sohPercent: 98.3,
      nominalFullPackKwh: 64.88,
      originalPackKwh: 66.0,
      equivalentCycles: 29.5,
      odometerKm: 11200,
    ),
    BatterySohPoint(
      sohPercent: 97.5,
      nominalFullPackKwh: 64.35,
      originalPackKwh: 66.0,
      equivalentCycles: 47.3,
      odometerKm: 18420,
    ),
  ];

  double peakTariff = 1.08;
  double flatTariff = 0.68;
  double valleyTariff = 0.32;

  AppModeController({
    required this.prefs,
    required this.apiClient,
    bool? autoConnectWs,
    this.onWsConnectOverride,
  }) : autoConnectWs = autoConnectWs ??
            !WidgetsBinding.instance.runtimeType.toString().contains('TestWidgetsFlutterBinding') {
    final savedMode = prefs.getString(_prefModeKey);
    if (savedMode == 'spareCockpit') {
      _mode = DeviceAppMode.spareCockpit;
    }
    _pairedVehicleId = prefs.getString(_prefVehicleIdKey);
    final savedToken = prefs.getString(_prefAuthTokenKey);
    if (savedToken != null && savedToken.isNotEmpty) {
      apiClient.authToken = savedToken;
    }
    final savedRefresh = prefs.getString(_prefRefreshTokenKey);
    if (savedRefresh != null && savedRefresh.isNotEmpty) {
      apiClient.refreshToken = savedRefresh;
    }
    _vehicle = VehicleSummary(
      vehicleId: _pairedVehicleId ?? 'veh_default',
      ownerId: 'owner_1',
      vin: 'LRW3E7FA9PC888888',
      displayName: '我的 Model Y',
      modelName: 'Model Y',
      region: 'cn',
      coordMode: 'auto_wgs84',
      virtualKeyPaired: true,
      teslaAuthorized: true,
      telemetryStreamEnabled: true,
      latestTick: const VehicleTelemetryTick(),
    );
    if (savedToken != null && savedToken.isNotEmpty && _pairedVehicleId != null) {
      connectLiveWs();
    }
  }

  DeviceAppMode get mode => _mode;
  CockpitPowerState get powerState => _powerState;
  String? get pairedVehicleId => _pairedVehicleId;
  VehicleSummary? get vehicle => _vehicle;
  ActiveNavDestination? get activeDestination => _activeDestination;
  EntitlementState get entitlement => _entitlement;
  bool get cockpitNavAllowed => _entitlement.cockpitNavAllowed && _entitlementLockReason == null;
  String? get entitlementLockReason => _entitlementLockReason;
  String? get syncToastMessage => _syncToastMessage;
  String? get lastGeneratedPairingCode => _lastGeneratedPairingCode;

  String _wsBaseUrl() {
    final base = apiClient.baseUrl;
    if (base.startsWith('https://')) return base.replaceFirst('https://', 'wss://');
    if (base.startsWith('http://')) return base.replaceFirst('http://', 'ws://');
    return base;
  }

  void connectLiveWs() {
    final token = apiClient.authToken;
    final vehicleId = _pairedVehicleId ?? _vehicle?.vehicleId;
    if (token == null || token.isEmpty || vehicleId == null || vehicleId.isEmpty) return;

    if (onWsConnectOverride != null) {
      onWsConnectOverride!(
        wsBaseUrl: _wsBaseUrl(),
        token: token,
        vehicleId: vehicleId,
        mode: _mode,
      );
      return;
    }
    if (!autoConnectWs) return;

    _wsClient.connect(
      wsBaseUrl: _wsBaseUrl(),
      token: token,
      vehicleId: vehicleId,
      mode: _mode,
      onFrame: handleWsFrame,
      onRefreshToken: () => apiClient.refreshIdToken(),
    );
  }

  Future<void> setMode(DeviceAppMode nextMode) async {
    _mode = nextMode;
    await prefs.setString(
      _prefModeKey,
      nextMode == DeviceAppMode.spareCockpit ? 'spareCockpit' : 'companionMain',
    );
    notifyListeners();
  }

  Future<void> claimSparePhonePairing(String code) async {
    final result = await apiClient.claimPairingCode(
      code: code,
      deviceId: 'flutter_spare_cockpit',
    );
    final exchanged = await apiClient.exchangeCustomTokenForIdToken(result.customToken);
    _pairedVehicleId = result.vehicleId;
    apiClient.authToken = exchanged.idToken;
    await prefs.setString(_prefVehicleIdKey, result.vehicleId);
    await prefs.setString(_prefAuthTokenKey, exchanged.idToken);
    if (exchanged.refreshToken != null && exchanged.refreshToken!.isNotEmpty) {
      await prefs.setString(_prefRefreshTokenKey, exchanged.refreshToken!);
    }
    if (_vehicle != null) {
      _vehicle = VehicleSummary(
        vehicleId: result.vehicleId,
        ownerId: result.ownerId,
        vin: _vehicle!.vin,
        displayName: _vehicle!.displayName,
        modelName: _vehicle!.modelName,
        region: _vehicle!.region,
        coordMode: _vehicle!.coordMode,
        virtualKeyPaired: true,
        teslaAuthorized: true,
        telemetryStreamEnabled: _vehicle!.telemetryStreamEnabled,
        latestTick: _vehicle!.latestTick,
      );
    }
    await setMode(DeviceAppMode.spareCockpit);
    connectLiveWs();
  }

  Future<void> unbindCurrentVehicle() async {
    final vid = _pairedVehicleId ?? _vehicle?.vehicleId ?? 'veh_default';
    await apiClient.unbindVehicle(vehicleId: vid);
    _pairedVehicleId = null;
    _activeDestination = null;
    await prefs.remove(_prefVehicleIdKey);
    notifyListeners();
  }

  Future<void> updateCoordMode(String coordMode) async {
    final vid = _pairedVehicleId ?? _vehicle?.vehicleId ?? 'veh_default';
    await apiClient.updateVehicleSettings(vehicleId: vid, coordMode: coordMode);
    if (_vehicle != null) {
      _vehicle = VehicleSummary(
        vehicleId: _vehicle!.vehicleId,
        ownerId: _vehicle!.ownerId,
        vin: _vehicle!.vin,
        displayName: _vehicle!.displayName,
        modelName: _vehicle!.modelName,
        region: _vehicle!.region,
        coordMode: coordMode,
        virtualKeyPaired: _vehicle!.virtualKeyPaired,
        teslaAuthorized: _vehicle!.teslaAuthorized,
        telemetryStreamEnabled: _vehicle!.telemetryStreamEnabled,
        latestTick: _vehicle!.latestTick,
      );
    }
    notifyListeners();
  }

  Future<String> generateSparePairingCode() async {
    final vehicleId = _vehicle?.vehicleId ?? 'veh_default';
    final code = await apiClient.createPairingCode(vehicleId: vehicleId);
    _lastGeneratedPairingCode = code;
    notifyListeners();
    return code;
  }

  Future<String> dispatchRemoteCommand(String command, [Map<String, dynamic>? payload]) async {
    final vehicleId = _vehicle?.vehicleId ?? 'veh_default';
    final msg = await apiClient.sendVehicleCommand(
      vehicleId: vehicleId,
      command: command,
      payload: payload,
    );
    notifyListeners();
    return msg;
  }

  Future<void> saveTariffSettings({
    required double peak,
    required double flat,
    required double valley,
  }) async {
    peakTariff = peak;
    flatTariff = flat;
    valleyTariff = valley;
    await apiClient.updateTariff(
      peakPrice: peak,
      flatPrice: flat,
      valleyPrice: valley,
    );
    notifyListeners();
  }

  Future<void> purchaseVip(String planId) async {
    _entitlement = await apiClient.checkoutVipPlan(planId: planId);
    if (_entitlement.cockpitNavAllowed) {
      _entitlementLockReason = null;
    }
    notifyListeners();
  }

  void clearSyncToast() {
    _syncToastMessage = null;
    notifyListeners();
  }

  void handleWsFrame(WsFrame frame) {
    final raw = frame.raw;
    switch (frame.type) {
      case 'SNAPSHOT':
        final vehMap = raw['vehicle'] as Map<String, dynamic>?;
        if (vehMap != null) {
          _vehicle = VehicleSummary.fromJson(vehMap);
        }
        final entMap = raw['entitlement'] as Map<String, dynamic>?;
        if (entMap != null) {
          _entitlement = EntitlementState.fromJson(entMap);
          if (!_entitlement.cockpitNavAllowed) {
            _entitlementLockReason = '15 天免费试用或 VIP 会员已到期，车载全屏同步导航已锁定';
          } else {
            _entitlementLockReason = null;
          }
        }
        final destMap = raw['activeDestination'] as Map<String, dynamic>?;
        _activeDestination =
            (destMap != null && _entitlement.cockpitNavAllowed) ? ActiveNavDestination.fromJson(destMap) : null;
        _powerState = raw['powerState'] == 'SLEEPING' ? CockpitPowerState.sleeping : CockpitPowerState.awake;
        break;

      case 'NAV_START':
        final evt = raw['event'] as Map<String, dynamic>?;
        final dest = evt?['destination'] as Map<String, dynamic>?;
        if (dest != null) {
          _entitlementLockReason = null;
          _activeDestination = ActiveNavDestination.fromJson(dest);
          _syncToastMessage = '已同步车机导航：${_activeDestination!.name}';
        }
        break;

      case 'NAV_REROUTE':
        final evt = raw['event'] as Map<String, dynamic>?;
        final dest = evt?['destination'] as Map<String, dynamic>?;
        if (dest != null) {
          _entitlementLockReason = null;
          _activeDestination = ActiveNavDestination.fromJson(dest);
          _syncToastMessage = '已同步新目的地：${_activeDestination!.name}';
        }
        break;

      case 'NAV_STOP':
        _activeDestination = null;
        _syncToastMessage = '车机导航已结束，已切回电子眼巡航';
        break;

      case 'WAKE_COCKPIT':
        _powerState = CockpitPowerState.awake;
        _syncToastMessage = '车门解锁已唤醒驾驶舱';
        break;

      case 'SLEEP_COCKPIT':
        _powerState = CockpitPowerState.sleeping;
        break;

      case 'ENTITLEMENT_LOCKED':
        _entitlement = EntitlementState(
          cockpitNavAllowed: false,
          telemetryStreamEnabled: false,
          status: (raw['status'] as String?) ?? 'EXPIRED',
          daysRemaining: 0,
        );
        _entitlementLockReason = (raw['reason'] as String?) ?? '车载同步导航已到期锁定';
        _activeDestination = null;
        break;

      case 'VEHICLE_STATE':
        final tickMap = raw['tick'] as Map<String, dynamic>?;
        if (tickMap != null && _vehicle != null) {
          _vehicle = VehicleSummary(
            vehicleId: _vehicle!.vehicleId,
            ownerId: _vehicle!.ownerId,
            vin: _vehicle!.vin,
            displayName: _vehicle!.displayName,
            modelName: _vehicle!.modelName,
            region: _vehicle!.region,
            coordMode: _vehicle!.coordMode,
            virtualKeyPaired: _vehicle!.virtualKeyPaired,
            teslaAuthorized: _vehicle!.teslaAuthorized,
            telemetryStreamEnabled: _vehicle!.telemetryStreamEnabled,
            latestTick: VehicleTelemetryTick.fromJson(tickMap),
          );
        }
        final tlList = raw['timeline24h'] as List<dynamic>?;
        if (tlList != null && tlList.isNotEmpty) {
          timeline24h = tlList
              .whereType<Map<String, dynamic>>()
              .map(TimelineSegmentItem.fromJson)
              .toList();
        }
        break;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _wsClient.dispose();
    super.dispose();
  }
}
