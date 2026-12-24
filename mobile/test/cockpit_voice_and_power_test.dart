import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tesla_cockpit/cockpit/amap_lane_navi_bridge.dart';
import 'package:tesla_cockpit/cockpit/cockpit_kiosk_screen.dart';
import 'package:tesla_cockpit/cockpit/device_power_controller.dart';
import 'package:tesla_cockpit/cockpit/offline_voice_controller.dart';
import 'package:tesla_cockpit/models/cockpit_models.dart';
import 'package:tesla_cockpit/services/api_and_ws_client.dart';
import 'package:tesla_cockpit/state/app_mode_controller.dart';

class RecordingAmapBridge extends AmapLaneNaviBridge {
  final List<String> calls = [];

  @override
  Future<void> startLaneNavigation({
    required double gcjLat,
    required double gcjLng,
    required String name,
  }) async {
    calls.add('start:$name:$gcjLat,$gcjLng');
  }

  @override
  Future<void> stopToCruise() async {
    calls.add('stopToCruise');
  }

  @override
  Future<void> setShowMode(String mode) async {
    calls.add('showMode:$mode');
  }

  @override
  Future<void> setBroadcastMuted(bool muted) async {
    calls.add('muted:$muted');
  }

  @override
  Future<void> recalculateRoute() async {
    calls.add('recalculateRoute');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('OfflineVoiceController maps all 5 Chinese command groups and auto-returns from overview after 10s', (tester) async {
    final bridge = RecordingAmapBridge();
    final voice = OfflineVoiceController(amapBridge: bridge);

    await voice.onRecognizedPhrase('请帮我看全程');
    expect(bridge.calls.last, 'showMode:overview');

    // Advance 10 seconds -> automatically reverts to 3D lane follow mode
    await tester.pump(const Duration(seconds: 10));
    expect(bridge.calls.last, 'showMode:follow');

    await voice.onRecognizedPhrase('查看全程');
    expect(bridge.calls.last, 'showMode:overview');
    await voice.onRecognizedPhrase('继续导航');
    expect(bridge.calls.last, 'showMode:follow');

    await voice.onRecognizedPhrase('静音播报');
    expect(bridge.calls.last, 'muted:true');

    await voice.onRecognizedPhrase('开启播报');
    expect(bridge.calls.last, 'muted:false');

    await voice.onRecognizedPhrase('刷新路线');
    expect(bridge.calls.last, 'recalculateRoute');

    voice.dispose();
  });

  testWidgets('DevicePowerController sleeps after 10s locked+P+unoccupied despite Sentry USB power, and wakes on door/BLE (Review Focus #3)', (tester) async {
    final powerChannelCalls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.twanjia.teslacockpit/power'),
      (call) async {
        powerChannelCalls.add(call.method);
        return true;
      },
    );

    final power = DevicePowerController();

    // Driver seated in P gear -> never sleeps even after 15s
    power.evaluateVehicleSignal(
      const VehicleTelemetryTick(
        gear: 'P',
        locked: false,
        doorOpen: false,
        driverSeatOccupied: true,
        bleConnected: true,
        usbCharging: true,
      ),
    );
    await tester.pump(const Duration(seconds: 15));
    expect(power.isSleeping, isFalse);

    // Driver leaves and locks car while Sentry Mode keeps usbCharging = true
    power.evaluateVehicleSignal(
      const VehicleTelemetryTick(
        gear: 'P',
        locked: true,
        doorOpen: false,
        driverSeatOccupied: false,
        bleConnected: false,
        usbCharging: true,
      ),
    );
    await tester.pump(const Duration(seconds: 9));
    expect(power.isSleeping, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(power.isSleeping, isTrue);
    expect(powerChannelCalls, contains('lockOrDimScreen'));

    // Door opens -> instant wake
    power.evaluateVehicleSignal(
      const VehicleTelemetryTick(
        gear: 'P',
        locked: false,
        doorOpen: true,
        driverSeatOccupied: false,
        bleConnected: false,
        usbCharging: true,
      ),
    );
    await tester.pump();
    expect(power.isSleeping, isFalse);
    expect(powerChannelCalls, contains('wakeScreen'));

    power.dispose();
  });

  testWidgets('CockpitKioskScreen renders 100% pure navigation with zero gauge clutter, shows reroute toast, and locks on trial expiry', (tester) async {
    SharedPreferences.setMockInitialValues({'device_app_mode': 'spareCockpit'});
    final prefs = await SharedPreferences.getInstance();
    final modeCtrl = AppModeController(
      prefs: prefs,
      apiClient: CockpitApiClient(baseUrl: 'https://demo.run.app'),
    );
    final bridge = RecordingAmapBridge();
    final voice = OfflineVoiceController(amapBridge: bridge);
    final power = DevicePowerController();

    await tester.pumpWidget(
      MaterialApp(
        home: CockpitKioskScreen(
          controller: modeCtrl,
          amapBridge: bridge,
          voiceController: voice,
          powerController: power,
        ),
      ),
    );

    // Anti-Goal enforcement: zero tire pressure, battery SOC gauge, or media widgets in cockpit
    expect(find.textContaining('胎压'), findsNothing);
    expect(find.textContaining('表显续航'), findsNothing);
    expect(find.textContaining('前备厢'), findsNothing);

    // Simulate mid-trip destination change -> reroutes native Amap SDK + displays toast pill
    modeCtrl.handleWsFrame(
      CockpitWsClient.parseFrame(
        jsonEncode({
          'type': 'NAV_REROUTE',
          'event': {
            'type': 'NAV_REROUTE',
            'distanceDeltaMeters': 5200,
            'timestampMs': 2000,
            'destination': {
              'rawLat': 22.535,
              'rawLng': 114.026,
              'gcjLat': 22.532,
              'gcjLng': 114.031,
              'shifted': true,
              'name': '车公庙',
              'minutesToArrival': 14,
              'milesToArrival': 5.1,
              'expectedSocAtArrival': 74,
              'updatedAt': 2000,
            },
          },
          'timestampMs': 2000,
        }),
      ),
    );
    await tester.pump();
    expect(find.text('已同步新目的地：车公庙'), findsOneWidget);
    expect(bridge.calls.any((c) => c.startsWith('start:车公庙:')), isTrue);

    // Simulate 15-day trial expiry -> locks cockpit navigation
    modeCtrl.handleWsFrame(
      CockpitWsClient.parseFrame(
        jsonEncode({
          'type': 'ENTITLEMENT_LOCKED',
          'reason': '15 天试用已到期，车载全屏同步导航已锁定',
          'status': 'EXPIRED',
          'timestampMs': 3000,
        }),
      ),
    );
    await tester.pump();
    expect(find.textContaining('车载全屏同步导航已锁定'), findsOneWidget);

    voice.dispose();
    power.dispose();
  });
}
