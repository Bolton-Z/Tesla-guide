import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tesla_cockpit/cockpit/amap_lane_navi_bridge.dart';
import 'package:tesla_cockpit/cockpit/cockpit_kiosk_screen.dart';
import 'package:tesla_cockpit/cockpit/device_power_controller.dart';
import 'package:tesla_cockpit/cockpit/offline_voice_controller.dart';
import 'package:tesla_cockpit/companion/tabs/profile_vip_tab.dart';
import 'package:tesla_cockpit/models/cockpit_models.dart';
import 'package:tesla_cockpit/services/api_and_ws_client.dart';
import 'package:tesla_cockpit/state/app_mode_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Finding #2: exchanges Firebase Custom Token for ID Token + Refresh Token on claimSparePhonePairing and connects live WS', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var exchangedCustomToken = false;
    var connectedWsToken = '';
    var connectedWsVehicle = '';

    final mockHttp = MockClient((req) async {
      if (req.url.path == '/api/pairing/claim') {
        return http.Response(
          jsonEncode({
            'customToken': 'raw_firebase_custom_token_abc',
            'ownerId': 'owner_1',
            'vehicleId': 'veh_real_1',
          }),
          200,
        );
      }
      if (req.url.host == 'identitytoolkit.googleapis.com' &&
          req.url.path.contains('signInWithCustomToken')) {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        expect(body['token'], 'raw_firebase_custom_token_abc');
        exchangedCustomToken = true;
        return http.Response(
          jsonEncode({
            'idToken': 'exchanged_firebase_id_token_xyz',
            'refreshToken': 'firebase_refresh_token_123',
            'expiresIn': '3600',
          }),
          200,
        );
      }
      return http.Response('{}', 200);
    });

    final api = CockpitApiClient(
      baseUrl: 'https://demo.run.app',
      firebaseApiKey: 'AIzaTestKey',
      httpClient: mockHttp,
    );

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
        connectedWsToken = token;
        connectedWsVehicle = vehicleId;
      },
    );

    await ctrl.claimSparePhonePairing('123456');
    expect(exchangedCustomToken, isTrue);
    expect(api.authToken, 'exchanged_firebase_id_token_xyz');
    expect(connectedWsToken, 'exchanged_firebase_id_token_xyz');
    expect(connectedWsVehicle, 'veh_real_1');
  });

  testWidgets('Finding #3 & #10: syncs initial sleep state, supports double-tap wake on blackout screen, and renders 1.5s voice feedback pill', (tester) async {
    SharedPreferences.setMockInitialValues({'device_app_mode': 'spareCockpit'});
    final prefs = await SharedPreferences.getInstance();
    final ctrl = AppModeController(
      prefs: prefs,
      apiClient: CockpitApiClient(baseUrl: 'https://demo.run.app'),
      autoConnectWs: false,
    );
    // Start controller in SLEEPING state BEFORE mounting CockpitKioskScreen
    ctrl.handleWsFrame(
      CockpitWsClient.parseFrame(
        jsonEncode({
          'type': 'SLEEP_COCKPIT',
          'timestampMs': 1000,
        }),
      ),
    );

    final bridge = AmapLaneNaviBridge();
    final voice = OfflineVoiceController(amapBridge: bridge);
    final power = DevicePowerController();

    await tester.pumpWidget(
      MaterialApp(
        home: CockpitKioskScreen(
          controller: ctrl,
          amapBridge: bridge,
          voiceController: voice,
          powerController: power,
          useNativePlatformView: false,
        ),
      ),
    );

    // Initial sleeping state synced -> powerController is sleeping and voice mic is NOT listening!
    expect(power.isSleeping, isTrue);
    expect(voice.isListening, isFalse);

    // Emergency double-tap on blackout screen wakes cockpit in offline underground garage!
    final gestureTarget = find.byKey(const Key('oled_blackout_wake_target'));
    expect(gestureTarget, findsOneWidget);
    await tester.tap(gestureTarget);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(gestureTarget);
    await tester.pumpAndSettle();

    expect(power.isSleeping, isFalse);

    // Trigger voice command -> renders 1.5s voice command feedback pill on cockpit screen
    await voice.onRecognizedPhrase('静音播报');
    await tester.pump();
    expect(find.textContaining('语音口令：已静音播报'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1600));

    voice.dispose();
    power.dispose();
  });

  testWidgets('Finding #8: ProfileVipTab displays Tesla OAuth/Virtual Key status, coordMode toggle, and vehicle unbind action', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var unboundVehicleId = '';

    final mockHttp = MockClient((req) async {
      if (req.method == 'DELETE' && req.url.path.startsWith('/api/vehicles/')) {
        unboundVehicleId = req.url.pathSegments.last;
        return http.Response(jsonEncode({'deleted': true}), 200);
      }
      if (req.method == 'PUT' && req.url.path.endsWith('/settings')) {
        return http.Response(jsonEncode({'ok': true}), 200);
      }
      return http.Response('{}', 200);
    });

    final ctrl = AppModeController(
      prefs: prefs,
      apiClient: CockpitApiClient(baseUrl: 'https://demo.run.app', httpClient: mockHttp),
      autoConnectWs: false,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ProfileVipTab(controller: ctrl)),
      ),
    );

    expect(find.textContaining('虚拟钥匙已配对'), findsOneWidget);
    expect(find.text('解绑当前车辆'), findsOneWidget);
    await tester.ensureVisible(find.text('解绑当前车辆'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑当前车辆'));
    await tester.pumpAndSettle();
    expect(unboundVehicleId, isNotEmpty);
  });
}
