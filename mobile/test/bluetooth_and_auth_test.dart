import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tesla_cockpit/cockpit/amap_lane_navi_bridge.dart';
import 'package:tesla_cockpit/cockpit/bluetooth_car_controller.dart';
import 'package:tesla_cockpit/models/cockpit_models.dart';
import 'package:tesla_cockpit/services/api_and_ws_client.dart';
import 'package:tesla_cockpit/state/app_mode_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('BluetoothCarController refreshes state, starts scan, and connects to Tesla Bluetooth device', () async {
    final recorded = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.twanjia.teslacockpit/bluetooth'),
      (call) async {
        recorded.add(call.method);
        if (call.method == 'getBluetoothState') {
          return {
            'supported': true,
            'enabled': true,
            'hasPermission': true,
            'scanning': false,
            'connected': false,
            'boundAddress': 'AA:BB:CC:DD:EE:FF',
            'pairedDevices': [
              {
                'name': 'Tesla Model Y',
                'address': 'AA:BB:CC:DD:EE:FF',
                'bonded': true,
                'connected': false,
                'type': 'classic',
                'isTeslaLike': true,
                'isBound': true,
              },
            ],
            'discoveredDevices': <dynamic>[],
          };
        }
        if (call.method == 'startScan') {
          return {'ok': true, 'scanning': true};
        }
        if (call.method == 'connectDevice') {
          final args = call.arguments as Map;
          return {
            'ok': true,
            'status': 'connected',
            'address': args['address'],
            'name': args['name'],
            'message': '已连接到 Tesla Model Y',
          };
        }
        return true;
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('com.twanjia.teslacockpit/bluetooth'),
        null,
      );
    });

    final bt = BluetoothCarController();
    await bt.refreshState();
    expect(bt.supported, isTrue);
    expect(bt.enabled, isTrue);
    expect(bt.pairedDevices.length, 1);
    expect(bt.pairedDevices.first.name, 'Tesla Model Y');

    final scanMsg = await bt.startScan();
    expect(scanMsg, contains('扫描'));

    final result = await bt.connectDevice(bt.pairedDevices.first);
    expect(result.ok, isTrue);
    expect(result.status, 'connected');
    expect(recorded, containsAll(['getBluetoothState', 'startScan', 'connectDevice']));
    bt.dispose();
  });

  test('AmapLaneNaviBridge.searchDestination parses native POI tips cleanly', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.twanjia.teslacockpit/amap_navi'),
      (call) async {
        if (call.method == 'searchDestination') {
          return [
            {
              'name': '深圳湾万象城',
              'address': '南山区科苑南路2888号',
              'district': '深圳市南山区',
              'lat': 22.5176,
              'lng': 113.9472,
            },
          ];
        }
        return true;
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('com.twanjia.teslacockpit/amap_navi'),
        null,
      );
    });

    final bridge = AmapLaneNaviBridge();
    final items = await bridge.searchDestination('深圳湾万象城');
    expect(items.length, 1);
    expect(items.first.name, '深圳湾万象城');
    expect(items.first.lat, closeTo(22.5176, 0.0001));
  });

  test('AppModeController.quickStartSignIn authenticates via server proxy, hydrates vehicle, and starts direct destination', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    String? wsToken;

    final mockHttp = MockClient((req) async {
      if (req.url.path == '/api/auth/quick-start') {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'idToken': 'proxied_id_token_123',
              'refreshToken': 'proxied_refresh_456',
              'uid': 'uid_quick_1',
              'vehicles': [
                {
                  'vehicleId': 'veh_quick_1',
                  'ownerId': 'uid_quick_1',
                  'vin': 'LRW3E7FA9PC999999',
                  'displayName': '我的 Model Y',
                  'modelName': 'Model Y',
                  'region': 'cn',
                  'coordMode': 'auto_wgs84',
                  'virtualKeyPaired': true,
                  'teslaAuthorized': true,
                  'telemetryStreamEnabled': true,
                },
              ],
              'entitlement': {
                'cockpitNavAllowed': true,
                'telemetryStreamEnabled': true,
                'status': 'TRIAL',
                'daysRemaining': 15,
              },
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (req.url.path == '/api/me') {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'vehicles': [
                {
                  'vehicleId': 'veh_quick_1',
                  'ownerId': 'uid_quick_1',
                  'vin': 'LRW3E7FA9PC999999',
                  'displayName': '我的 Model Y',
                  'modelName': 'Model Y',
                  'region': 'cn',
                  'coordMode': 'auto_wgs84',
                  'virtualKeyPaired': true,
                  'teslaAuthorized': true,
                  'telemetryStreamEnabled': true,
                }
              ],
              'entitlement': {
                'cockpitNavAllowed': true,
                'telemetryStreamEnabled': true,
                'status': 'TRIAL',
                'daysRemaining': 15,
              },
              'teslaConnect': {
                'oauthUrl': 'https://auth.tesla.cn/oauth2/v3/authorize?client_id=test',
                'virtualKeyUrl': 'https://tesla.cn/_ak/twanjia-cockpit.cloud.run',
              },
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return http.Response(jsonEncode({'ok': true}), 200);
    });

    final api = CockpitApiClient(baseUrl: 'https://demo.run.app', httpClient: mockHttp);
    final ctrl = AppModeController(
      prefs: prefs,
      apiClient: api,
      autoConnectWs: false,
      onWsConnectOverride: ({
        required String wsBaseUrl,
        required String token,
        required String vehicleId,
        required DeviceAppMode mode,
      }) {
        wsToken = token;
      },
    );

    await ctrl.quickStartSignIn();
    expect(ctrl.isSignedIn, isTrue);
    expect(api.authToken, 'proxied_id_token_123');
    expect(wsToken, 'proxied_id_token_123');
    expect(ctrl.pairedVehicleId, 'veh_quick_1');
    expect(ctrl.teslaOAuthUrl, contains('auth.tesla.cn'));

    await ctrl.startDirectDestination(
      name: '上海虹桥国际机场',
      gcjLat: 31.1979,
      gcjLng: 121.3363,
    );
    expect(ctrl.mode, DeviceAppMode.spareCockpit);
    expect(ctrl.activeDestination?.name, '上海虹桥国际机场');
  });
}
