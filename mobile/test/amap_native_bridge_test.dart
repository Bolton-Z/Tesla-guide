import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tesla_cockpit/cockpit/amap_lane_navi_bridge.dart';
import 'package:tesla_cockpit/cockpit/cockpit_kiosk_screen.dart';
import 'package:tesla_cockpit/cockpit/device_power_controller.dart';
import 'package:tesla_cockpit/cockpit/offline_voice_controller.dart';
import 'package:tesla_cockpit/main.dart' as app;
import 'package:tesla_cockpit/services/api_and_ws_client.dart';
import 'package:tesla_cockpit/state/app_mode_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('kUseNativeAmapPlatformView defaults to true', () {
    expect(app.kUseNativeAmapPlatformView, isTrue);
  });

  testWidgets('AmapLanePlatformSurface renders Hybrid Composition PlatformViewLink on Android and UiKitView on iOS', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
      if (call.method == 'create') return 1;
      return null;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform_views, null);
    });

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AmapLanePlatformSurface(
            destinationName: '深圳湾万象城',
            speedKmh: 62,
            overviewMode: false,
            useNativePlatformView: true,
          ),
        ),
      ),
    );
    await tester.pump();
    final linkFinder = find.byType(PlatformViewLink);
    expect(linkFinder, findsOneWidget);
    final link = tester.widget<PlatformViewLink>(linkFinder);
    expect(link.viewType, 'com.twanjia.teslacockpit/amap_navi_view');

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AmapLanePlatformSurface(
            destinationName: '深圳湾万象城',
            speedKmh: 62,
            overviewMode: true,
            useNativePlatformView: true,
          ),
        ),
      ),
    );
    await tester.pump();
    final uiKitFinder = find.byType(UiKitView);
    expect(uiKitFinder, findsOneWidget);
    final uiKit = tester.widget<UiKitView>(uiKitFinder);
    expect(uiKit.viewType, 'com.twanjia.teslacockpit/amap_navi_view');
    expect(uiKit.creationParams, {'destinationName': '深圳湾万象城', 'overviewMode': true});

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('CockpitKioskScreen syncs host lifecycle and forwards all 5 voice commands to native amap_navi channel', (tester) async {
    final recordedCalls = <Map<String, dynamic>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.twanjia.teslacockpit/amap_navi'),
      (call) async {
        recordedCalls.add({
          'method': call.method,
          'args': call.arguments,
        });
        return true;
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.twanjia.teslacockpit/power'),
      (call) async => true,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.twanjia.teslacockpit/sherpa_kws'),
      (call) async => true,
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('com.twanjia.teslacockpit/amap_navi'),
        null,
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('com.twanjia.teslacockpit/power'),
        null,
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('com.twanjia.teslacockpit/sherpa_kws'),
        null,
      );
    });

    SharedPreferences.setMockInitialValues({'device_app_mode': 'spareCockpit'});
    final prefs = await SharedPreferences.getInstance();
    final ctrl = AppModeController(
      prefs: prefs,
      apiClient: CockpitApiClient(baseUrl: 'https://demo.run.app'),
      autoConnectWs: false,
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
    await tester.pump();

    // 1. Mounted awake -> onHostLifecycle('resumed')
    expect(
      recordedCalls.any((c) => c['method'] == 'onHostLifecycle' && (c['args'] as Map)['state'] == 'resumed'),
      isTrue,
    );

    // 2. All 5 voice commands dispatched to native amap_navi channel
    await voice.onRecognizedPhrase('查看全程');
    await voice.onRecognizedPhrase('继续导航');
    await voice.onRecognizedPhrase('静音播报');
    await voice.onRecognizedPhrase('开启播报');
    await voice.onRecognizedPhrase('刷新路线');

    expect(
      recordedCalls.any((c) => c['method'] == 'setShowMode' && (c['args'] as Map)['mode'] == 'overview'),
      isTrue,
    );
    expect(
      recordedCalls.any((c) => c['method'] == 'setShowMode' && (c['args'] as Map)['mode'] == 'follow'),
      isTrue,
    );
    expect(
      recordedCalls.any((c) => c['method'] == 'setBroadcastMuted' && (c['args'] as Map)['muted'] == true),
      isTrue,
    );
    expect(
      recordedCalls.any((c) => c['method'] == 'setBroadcastMuted' && (c['args'] as Map)['muted'] == false),
      isTrue,
    );
    expect(
      recordedCalls.any((c) => c['method'] == 'recalculateRoute'),
      isTrue,
    );

    // 3. SLEEP_COCKPIT -> onHostLifecycle('paused')
    recordedCalls.clear();
    ctrl.handleWsFrame(
      CockpitWsClient.parseFrame(
        jsonEncode({'type': 'SLEEP_COCKPIT', 'timestampMs': 1000}),
      ),
    );
    await tester.pump();
    expect(
      recordedCalls.any((c) => c['method'] == 'onHostLifecycle' && (c['args'] as Map)['state'] == 'paused'),
      isTrue,
    );

    // 4. Double-tap blackout overlay -> onHostLifecycle('resumed')
    recordedCalls.clear();
    final wakeTarget = find.byKey(const Key('oled_blackout_wake_target'));
    expect(wakeTarget, findsOneWidget);
    await tester.tap(wakeTarget);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(wakeTarget);
    await tester.pumpAndSettle();
    expect(
      recordedCalls.any((c) => c['method'] == 'onHostLifecycle' && (c['args'] as Map)['state'] == 'resumed'),
      isTrue,
    );

    voice.dispose();
    power.dispose();
  });
}
