import 'dart:async';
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
  static const _prefUserEmailKey = 'signed_in_user_email';

  final SharedPreferences prefs;
  final CockpitApiClient apiClient;
  final bool autoConnectWs;
  final WsConnectOverride? onWsConnectOverride;
  final CockpitWsClient _wsClient = CockpitWsClient();

  DeviceAppMode _mode = DeviceAppMode.companionMain;
  CockpitPowerState _powerState = CockpitPowerState.awake;
  String? _pairedVehicleId;
  String? _userEmail;
  String? _teslaOAuthUrl;
  String? _teslaVirtualKeyUrl;
  bool _authBusy = false;
  String? _authError;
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
    _userEmail = prefs.getString(_prefUserEmailKey);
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
  bool get isSignedIn => apiClient.authToken != null && apiClient.authToken!.isNotEmpty;
  String? get userEmail => _userEmail;
  String? get teslaOAuthUrl => _teslaOAuthUrl;
  String? get teslaVirtualKeyUrl =>
      _teslaVirtualKeyUrl ?? 'https://tesla.cn/_ak/twanjia-cockpit.cloud.run';
  bool get isAuthBusy => _authBusy;
  String? get authError => _authError;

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
      onRefreshToken: () async {
        final next = await apiClient.refreshIdToken();
        if (next != null && next.isNotEmpty) {
          await prefs.setString(_prefAuthTokenKey, next);
        }
        return next;
      },
    );
  }

  Future<void> _persistSession(MobileAuthSession session) async {
    apiClient.authToken = session.idToken;
    await prefs.setString(_prefAuthTokenKey, session.idToken);
    if (session.refreshToken != null && session.refreshToken!.isNotEmpty) {
      apiClient.refreshToken = session.refreshToken;
      await prefs.setString(_prefRefreshTokenKey, session.refreshToken!);
    }
    _userEmail = session.email;
    if (session.email != null && session.email!.isNotEmpty) {
      await prefs.setString(_prefUserEmailKey, session.email!);
    } else {
      await prefs.remove(_prefUserEmailKey);
    }
    if (session.entitlement != null) {
      _entitlement = session.entitlement!;
      _entitlementLockReason = _entitlement.cockpitNavAllowed
          ? null
          : '15 天免费试用或 VIP 会员已到期，车载全屏同步导航已锁定';
    }
    if (session.vehicles.isNotEmpty) {
      _vehicle = session.vehicles.first;
      _pairedVehicleId = _vehicle!.vehicleId;
      await prefs.setString(_prefVehicleIdKey, _vehicle!.vehicleId);
    }
    _authError = null;
    notifyListeners();
  }

  Future<void> bootstrapCloudSession() async {
    if (_authBusy) return;
    _authBusy = true;
    _authError = null;
    notifyListeners();
    try {
      if (isSignedIn) {
        try {
          await hydrateFromCloud();
        } catch (_) {
          // Token may be expired -> refresh once, else fall back to quick-start
          final refreshed = await apiClient.refreshIdToken();
          if (refreshed != null && refreshed.isNotEmpty) {
            await prefs.setString(_prefAuthTokenKey, refreshed);
            await hydrateFromCloud();
          } else {
            final session = await apiClient.quickStartSignIn();
            await _persistSession(session);
            await hydrateFromCloud();
          }
        }
      } else {
        final session = await apiClient.quickStartSignIn();
        await _persistSession(session);
        await hydrateFromCloud();
      }
    } catch (e) {
      _authError = '云端服务连接失败，请检查网络：$e';
    } finally {
      _authBusy = false;
      notifyListeners();
    }
  }

  Future<void> quickStartSignIn() async {
    _authBusy = true;
    _authError = null;
    notifyListeners();
    try {
      final session = await apiClient.quickStartSignIn();
      await _persistSession(session);
      await hydrateFromCloud();
    } catch (e) {
      _authError = '一键连接失败：$e';
      rethrow;
    } finally {
      _authBusy = false;
      notifyListeners();
    }
  }

  Future<void> signUpWithEmail({
    required String email,
    required String password,
  }) async {
    _authBusy = true;
    _authError = null;
    notifyListeners();
    try {
      final session = await apiClient.signUpWithEmail(email: email, password: password);
      await _persistSession(session);
      await hydrateFromCloud();
    } catch (e) {
      _authError = '注册失败：$e';
      rethrow;
    } finally {
      _authBusy = false;
      notifyListeners();
    }
  }

  Future<void> signInWithEmail({
    required String email,
    required String password,
  }) async {
    _authBusy = true;
    _authError = null;
    notifyListeners();
    try {
      final session = await apiClient.signInWithEmail(email: email, password: password);
      await _persistSession(session);
      await hydrateFromCloud();
    } catch (e) {
      _authError = '登录失败：$e';
      rethrow;
    } finally {
      _authBusy = false;
      notifyListeners();
    }
  }

  Future<void> signOut() async {
    _wsClient.dispose();
    apiClient.authToken = null;
    apiClient.refreshToken = null;
    _userEmail = null;
    _pairedVehicleId = null;
    _lastGeneratedPairingCode = null;
    _teslaOAuthUrl = null;
    await prefs.remove(_prefAuthTokenKey);
    await prefs.remove(_prefRefreshTokenKey);
    await prefs.remove(_prefUserEmailKey);
    await prefs.remove(_prefVehicleIdKey);
    notifyListeners();
  }

  Future<void> hydrateFromCloud() async {
    if (!isSignedIn) return;
    final me = await apiClient.fetchMe();
    final profileMap = me['profile'] as Map<String, dynamic>?;
    if (profileMap != null) {
      final email = profileMap['email'] as String?;
      if (email != null && email.isNotEmpty) {
        _userEmail = email;
        await prefs.setString(_prefUserEmailKey, email);
      }
      final tariffMap = profileMap['tariff'] as Map<String, dynamic>?;
      if (tariffMap != null) {
        peakTariff = (tariffMap['peakPricePerKwh'] as num?)?.toDouble() ?? peakTariff;
        flatTariff = (tariffMap['flatPricePerKwh'] as num?)?.toDouble() ?? flatTariff;
        valleyTariff = (tariffMap['valleyPricePerKwh'] as num?)?.toDouble() ?? valleyTariff;
      }
    }

    final entMap = me['entitlement'] as Map<String, dynamic>?;
    if (entMap != null) {
      _entitlement = EntitlementState.fromJson(entMap);
      _entitlementLockReason = _entitlement.cockpitNavAllowed
          ? null
          : '15 天免费试用或 VIP 会员已到期，车载全屏同步导航已锁定';
    }

    final teslaConnect = me['teslaConnect'] as Map<String, dynamic>?;
    if (teslaConnect != null) {
      _teslaOAuthUrl = teslaConnect['oauthUrl'] as String?;
      _teslaVirtualKeyUrl = teslaConnect['virtualKeyUrl'] as String?;
    }

    final rawVehicles = me['vehicles'] as List<dynamic>? ?? const [];
    if (rawVehicles.isNotEmpty && rawVehicles.first is Map<String, dynamic>) {
      _vehicle = VehicleSummary.fromJson(rawVehicles.first as Map<String, dynamic>);
      _pairedVehicleId = _vehicle!.vehicleId;
      await prefs.setString(_prefVehicleIdKey, _vehicle!.vehicleId);
      connectLiveWs();

      try {
        final reports = await apiClient.fetchReports(vehicleId: _vehicle!.vehicleId);
        final rawTrips = reports['trips'] as List<dynamic>? ?? const [];
        if (rawTrips.isNotEmpty) {
          trips = rawTrips.whereType<Map<String, dynamic>>().map(TripSummaryItem.fromJson).toList();
        }
        final rawCharges = reports['chargingSessions'] as List<dynamic>? ?? const [];
        if (rawCharges.isNotEmpty) {
          chargingSessions = rawCharges
              .whereType<Map<String, dynamic>>()
              .map(ChargingSessionItem.fromJson)
              .toList();
        }
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> setMode(DeviceAppMode nextMode) async {
    _mode = nextMode;
    await prefs.setString(
      _prefModeKey,
      nextMode == DeviceAppMode.spareCockpit ? 'spareCockpit' : 'companionMain',
    );
    notifyListeners();
  }

  Future<void> startDirectDestination({
    required String name,
    required double gcjLat,
    required double gcjLng,
  }) async {
    _activeDestination = ActiveNavDestination(
      rawLat: gcjLat,
      rawLng: gcjLng,
      gcjLat: gcjLat,
      gcjLng: gcjLng,
      shifted: false,
      name: name,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _syncToastMessage = '正在开启车道级导航：$name';
    await setMode(DeviceAppMode.spareCockpit);
  }

  Future<void> claimSparePhonePairing(String code) async {
    final result = await apiClient.claimPairingCode(
      code: code,
      deviceId: 'flutter_spare_cockpit',
    );
    String finalIdToken;
    String? finalRefreshToken;
    if (result.idToken != null && result.idToken!.isNotEmpty) {
      finalIdToken = result.idToken!;
      finalRefreshToken = result.refreshToken;
    } else {
      final exchanged = await apiClient.exchangeCustomTokenForIdToken(result.customToken);
      finalIdToken = exchanged.idToken;
      finalRefreshToken = exchanged.refreshToken;
    }
    _pairedVehicleId = result.vehicleId;
    apiClient.authToken = finalIdToken;
    await prefs.setString(_prefVehicleIdKey, result.vehicleId);
    await prefs.setString(_prefAuthTokenKey, finalIdToken);
    if (finalRefreshToken != null && finalRefreshToken.isNotEmpty) {
      apiClient.refreshToken = finalRefreshToken;
      await prefs.setString(_prefRefreshTokenKey, finalRefreshToken);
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

  Future<void> bindMyVehicle({
    required String vin,
    required String displayName,
  }) async {
    final body = await apiClient.bindVehicle(
      vin: vin.trim().toUpperCase(),
      displayName: displayName.trim().isEmpty ? '我的 Model Y' : displayName.trim(),
    );
    final vehMap = body['vehicle'] as Map<String, dynamic>?;
    if (vehMap != null) {
      _vehicle = VehicleSummary.fromJson(vehMap);
      _pairedVehicleId = _vehicle!.vehicleId;
      await prefs.setString(_prefVehicleIdKey, _vehicle!.vehicleId);
    }
    if (body['oauthUrl'] is String) {
      _teslaOAuthUrl = body['oauthUrl'] as String;
    }
    if (body['virtualKeyUrl'] is String) {
      _teslaVirtualKeyUrl = body['virtualKeyUrl'] as String;
    }
    connectLiveWs();
    notifyListeners();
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
    final vehicleId = _pairedVehicleId ?? _vehicle?.vehicleId ?? 'veh_default';
    final code = await apiClient.createPairingCode(vehicleId: vehicleId);
    _lastGeneratedPairingCode = code;
    notifyListeners();
    return code;
  }

  Future<String> dispatchRemoteCommand(String command, [Map<String, dynamic>? payload]) async {
    final vehicleId = _pairedVehicleId ?? _vehicle?.vehicleId ?? 'veh_default';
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
