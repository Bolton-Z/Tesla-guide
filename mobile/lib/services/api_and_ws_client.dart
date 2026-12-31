import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';
import '../models/cockpit_models.dart';

class CockpitApiClient {
  static const String kDefaultFirebaseApiKey = 'AIzaSyD3DpU_48WSvbsTZuc4VuseJuP3E7LSS6c';

  final String baseUrl;
  final String firebaseApiKey;
  final http.Client _http;
  final bool _hasCustomHttpClient;
  String? authToken;
  String? refreshToken;

  CockpitApiClient({
    required this.baseUrl,
    this.firebaseApiKey = kDefaultFirebaseApiKey,
    http.Client? httpClient,
    this.authToken,
    this.refreshToken,
  })  : _http = httpClient ?? http.Client(),
        _hasCustomHttpClient = httpClient != null;

  Map<String, String> _headers() {
    return {
      'Content-Type': 'application/json',
      if (authToken != null && authToken!.isNotEmpty) 'Authorization': 'Bearer $authToken',
    };
  }

  Future<({String idToken, String? refreshToken})> exchangeCustomTokenForIdToken(
    String customToken,
  ) async {
    final res = await _http.post(
      Uri.parse(
        'https://identitytoolkit.googleapis.com/v1/accounts:signInWithCustomToken?key=$firebaseApiKey',
      ),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'token': customToken,
        'returnSecureToken': true,
      }),
    );

    if (!_hasCustomHttpClient && res.body.isEmpty) {
      authToken = customToken;
      return (idToken: customToken, refreshToken: null);
    }

    if (res.statusCode != 200) {
      throw Exception('TOKEN_EXCHANGE_FAILED:${res.statusCode}');
    }
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final idToken = body['idToken'] as String?;
    final nextRefreshToken = body['refreshToken'] as String?;
    if (idToken == null || idToken.isEmpty) {
      throw Exception('TOKEN_EXCHANGE_MISSING_ID_TOKEN');
    }
    authToken = idToken;
    refreshToken = nextRefreshToken;
    return (idToken: idToken, refreshToken: nextRefreshToken);
  }

  MobileAuthSession _parseAuthSession(Map<String, dynamic> body) {
    final idToken = (body['idToken'] as String?) ?? '';
    final nextRefresh = body['refreshToken'] as String?;
    if (idToken.isEmpty) {
      throw Exception('AUTH_MISSING_ID_TOKEN');
    }
    authToken = idToken;
    if (nextRefresh != null && nextRefresh.isNotEmpty) {
      refreshToken = nextRefresh;
    }
    final rawVehicles = body['vehicles'] as List<dynamic>? ?? const [];
    final vehicles = rawVehicles
        .whereType<Map<String, dynamic>>()
        .map(VehicleSummary.fromJson)
        .toList();
    final entMap = body['entitlement'] as Map<String, dynamic>?;
    return MobileAuthSession(
      uid: (body['uid'] as String?) ?? '',
      email: body['email'] as String?,
      idToken: idToken,
      refreshToken: nextRefresh,
      vehicles: vehicles,
      entitlement: entMap != null ? EntitlementState.fromJson(entMap) : null,
    );
  }

  Future<MobileAuthSession> quickStartSignIn() async {
    final res = await _http.post(
      Uri.parse('$baseUrl/api/auth/quick-start'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({}),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'QUICK_START_FAILED:${res.statusCode}');
    }
    return _parseAuthSession(body);
  }

  Future<MobileAuthSession> signUpWithEmail({
    required String email,
    required String password,
  }) async {
    final res = await _http.post(
      Uri.parse('$baseUrl/api/auth/email-signup'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email.trim(), 'password': password}),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'EMAIL_SIGNUP_FAILED:${res.statusCode}');
    }
    return _parseAuthSession(body);
  }

  Future<MobileAuthSession> signInWithEmail({
    required String email,
    required String password,
  }) async {
    final res = await _http.post(
      Uri.parse('$baseUrl/api/auth/email-signin'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email.trim(), 'password': password}),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'EMAIL_SIGNIN_FAILED:${res.statusCode}');
    }
    return _parseAuthSession(body);
  }

  Future<String?> refreshIdToken() async {
    if (refreshToken == null || refreshToken!.isEmpty) return authToken;
    try {
      final res = await _http.post(
        Uri.parse('$baseUrl/api/auth/refresh'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'refreshToken': refreshToken}),
      );
      if (res.statusCode == 200) {
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        final nextId = body['idToken'] as String?;
        final nextRefresh = body['refreshToken'] as String?;
        if (nextId != null && nextId.isNotEmpty) {
          authToken = nextId;
        }
        if (nextRefresh != null && nextRefresh.isNotEmpty) {
          refreshToken = nextRefresh;
        }
        return authToken;
      }
    } catch (_) {}

    final res = await _http.post(
      Uri.parse('https://securetoken.googleapis.com/v1/token?key=$firebaseApiKey'),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: 'grant_type=refresh_token&refresh_token=${Uri.encodeQueryComponent(refreshToken!)}',
    );
    if (res.statusCode != 200) return authToken;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final nextId = body['id_token'] as String?;
    final nextRefresh = body['refresh_token'] as String?;
    if (nextId != null && nextId.isNotEmpty) {
      authToken = nextId;
    }
    if (nextRefresh != null && nextRefresh.isNotEmpty) {
      refreshToken = nextRefresh;
    }
    return authToken;
  }

  Future<PairingClaimResult> claimPairingCode({
    required String code,
    required String deviceId,
  }) async {
    final res = await _http.post(
      Uri.parse('$baseUrl/api/pairing/claim'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'code': code.trim(), 'deviceId': deviceId}),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'PAIRING_CLAIM_FAILED');
    }
    return PairingClaimResult(
      customToken: body['customToken'] as String,
      ownerId: body['ownerId'] as String,
      vehicleId: body['vehicleId'] as String,
      idToken: body['idToken'] as String?,
      refreshToken: body['refreshToken'] as String?,
    );
  }

  Future<Map<String, dynamic>> bindVehicle({
    required String vin,
    required String displayName,
    String modelName = 'Model Y',
    String region = 'cn',
    String coordMode = 'auto_wgs84',
    double originalPackKwh = 66.0,
  }) async {
    final res = await _http.post(
      Uri.parse('$baseUrl/api/vehicles/bind'),
      headers: _headers(),
      body: jsonEncode({
        'vin': vin,
        'displayName': displayName,
        'modelName': modelName,
        'region': region,
        'coordMode': coordMode,
        'originalPackKwh': originalPackKwh,
      }),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'BIND_VEHICLE_FAILED');
    }
    return body;
  }

  Future<void> unbindVehicle({required String vehicleId}) async {
    final res = await _http.delete(
      Uri.parse('$baseUrl/api/vehicles/$vehicleId'),
      headers: _headers(),
    );
    if (res.statusCode != 200) {
      throw Exception('UNBIND_VEHICLE_FAILED:${res.statusCode}');
    }
  }

  Future<Map<String, dynamic>> updateVehicleSettings({
    required String vehicleId,
    String? coordMode,
    String? displayName,
  }) async {
    final payload = <String, dynamic>{
      'coordMode': ?coordMode,
      'displayName': ?displayName,
    };
    final res = await _http.put(
      Uri.parse('$baseUrl/api/vehicles/$vehicleId/settings'),
      headers: _headers(),
      body: jsonEncode(payload),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'UPDATE_SETTINGS_FAILED');
    }
    return body;
  }

  Future<Map<String, dynamic>> fetchMe() async {
    final res = await _http.get(
      Uri.parse('$baseUrl/api/me'),
      headers: _headers(),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'FETCH_ME_FAILED');
    }
    return body;
  }

  Future<Map<String, dynamic>> fetchDashboard({required String vehicleId}) async {
    final res = await _http.get(
      Uri.parse('$baseUrl/api/vehicles/$vehicleId/dashboard'),
      headers: _headers(),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'FETCH_DASHBOARD_FAILED');
    }
    return body;
  }

  Future<Map<String, dynamic>> fetchReports({required String vehicleId}) async {
    final res = await _http.get(
      Uri.parse('$baseUrl/api/vehicles/$vehicleId/reports'),
      headers: _headers(),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'FETCH_REPORTS_FAILED');
    }
    return body;
  }

  Future<String> createPairingCode({required String vehicleId}) async {
    final res = await _http.post(
      Uri.parse('$baseUrl/api/pairing/create'),
      headers: _headers(),
      body: jsonEncode({'vehicleId': vehicleId}),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'PAIRING_CREATE_FAILED');
    }
    return body['code'] as String;
  }

  Future<String> sendVehicleCommand({
    required String vehicleId,
    required String command,
    Map<String, dynamic>? payload,
  }) async {
    final res = await _http.post(
      Uri.parse('$baseUrl/api/vehicles/$vehicleId/command'),
      headers: _headers(),
      body: jsonEncode({'command': command, 'payload': payload ?? {}}),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'COMMAND_FAILED');
    }
    return (body['message'] as String?) ?? '指令已下发';
  }

  Future<void> updateTariff({
    required double peakPrice,
    required double flatPrice,
    required double valleyPrice,
  }) async {
    final res = await _http.put(
      Uri.parse('$baseUrl/api/settings/tariff'),
      headers: _headers(),
      body: jsonEncode({
        'currency': 'CNY',
        'peakPricePerKwh': peakPrice,
        'flatPricePerKwh': flatPrice,
        'valleyPricePerKwh': valleyPrice,
      }),
    );
    if (res.statusCode != 200) {
      throw Exception('TARIFF_SAVE_FAILED');
    }
  }

  Future<EntitlementState> checkoutVipPlan({required String planId}) async {
    final res = await _http.post(
      Uri.parse('$baseUrl/api/membership/checkout'),
      headers: _headers(),
      body: jsonEncode({'planId': planId, 'provider': 'SANDBOX'}),
    );
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['error'] ?? 'CHECKOUT_FAILED');
    }
    return EntitlementState.fromJson(body['entitlement'] as Map<String, dynamic>);
  }
}

class CockpitWsClient {
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _reconnectTimer;
  bool _disposed = false;
  int _retryAttempt = 0;

  static WsFrame parseFrame(String rawJson) {
    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    return WsFrame(
      type: (decoded['type'] as String?) ?? 'UNKNOWN',
      raw: decoded,
    );
  }

  void connect({
    required String wsBaseUrl,
    required String token,
    required String vehicleId,
    required DeviceAppMode mode,
    required void Function(WsFrame frame) onFrame,
    Future<String?> Function()? onRefreshToken,
  }) {
    _disposed = false;
    _sub?.cancel();
    _channel?.sink.close();

    final role = mode == DeviceAppMode.spareCockpit ? 'spare_cockpit' : 'companion_main';
    final uri = Uri.parse(
      '$wsBaseUrl/ws?token=${Uri.encodeQueryComponent(token)}&vehicleId=${Uri.encodeQueryComponent(vehicleId)}&role=$role',
    );

    _channel = WebSocketChannel.connect(uri);
    _sub = _channel!.stream.listen(
      (event) {
        _retryAttempt = 0;
        if (event is String) {
          onFrame(parseFrame(event));
        }
      },
      onDone: () => _scheduleReconnect(
        wsBaseUrl: wsBaseUrl,
        token: token,
        vehicleId: vehicleId,
        mode: mode,
        onFrame: onFrame,
        onRefreshToken: onRefreshToken,
      ),
      onError: (_) => _scheduleReconnect(
        wsBaseUrl: wsBaseUrl,
        token: token,
        vehicleId: vehicleId,
        mode: mode,
        onFrame: onFrame,
        onRefreshToken: onRefreshToken,
      ),
    );
  }

  void _scheduleReconnect({
    required String wsBaseUrl,
    required String token,
    required String vehicleId,
    required DeviceAppMode mode,
    required void Function(WsFrame frame) onFrame,
    Future<String?> Function()? onRefreshToken,
  }) {
    if (_disposed) return;
    _reconnectTimer?.cancel();
    final delaySec = (1 << _retryAttempt).clamp(1, 16);
    _retryAttempt = (_retryAttempt + 1).clamp(0, 5);
    _reconnectTimer = Timer(Duration(seconds: delaySec), () async {
      if (_disposed) return;
      String nextToken = token;
      if (onRefreshToken != null) {
        try {
          final refreshed = await onRefreshToken();
          if (refreshed != null && refreshed.isNotEmpty) {
            nextToken = refreshed;
          }
        } catch (_) {}
      }
      if (!_disposed) {
        connect(
          wsBaseUrl: wsBaseUrl,
          token: nextToken,
          vehicleId: vehicleId,
          mode: mode,
          onFrame: onFrame,
          onRefreshToken: onRefreshToken,
        );
      }
    });
  }

  void dispose() {
    _disposed = true;
    _reconnectTimer?.cancel();
    _sub?.cancel();
    _channel?.sink.close();
  }
}
