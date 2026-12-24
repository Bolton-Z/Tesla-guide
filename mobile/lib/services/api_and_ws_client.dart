import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';
import '../models/cockpit_models.dart';

class CockpitApiClient {
  final String baseUrl;
  final http.Client _http;
  String? authToken;

  CockpitApiClient({
    required this.baseUrl,
    http.Client? httpClient,
    this.authToken,
  }) : _http = httpClient ?? http.Client();

  Map<String, String> _headers() {
    return {
      'Content-Type': 'application/json',
      if (authToken != null && authToken!.isNotEmpty) 'Authorization': 'Bearer $authToken',
    };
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
    );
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
      ),
      onError: (_) => _scheduleReconnect(
        wsBaseUrl: wsBaseUrl,
        token: token,
        vehicleId: vehicleId,
        mode: mode,
        onFrame: onFrame,
      ),
    );
  }

  void _scheduleReconnect({
    required String wsBaseUrl,
    required String token,
    required String vehicleId,
    required DeviceAppMode mode,
    required void Function(WsFrame frame) onFrame,
  }) {
    if (_disposed) return;
    _reconnectTimer?.cancel();
    final delaySec = (1 << _retryAttempt).clamp(1, 16);
    _retryAttempt = (_retryAttempt + 1).clamp(0, 5);
    _reconnectTimer = Timer(Duration(seconds: delaySec), () {
      if (!_disposed) {
        connect(
          wsBaseUrl: wsBaseUrl,
          token: token,
          vehicleId: vehicleId,
          mode: mode,
          onFrame: onFrame,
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
