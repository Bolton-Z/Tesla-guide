import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tesla_cockpit/models/cockpit_models.dart';
import 'package:tesla_cockpit/services/api_and_ws_client.dart';
import 'package:tesla_cockpit/state/app_mode_controller.dart';

class FakeCockpitApiClient extends CockpitApiClient {
  FakeCockpitApiClient() : super(baseUrl: 'https://demo.run.app');

  @override
  Future<PairingClaimResult> claimPairingCode({
    required String code,
    required String deviceId,
  }) async {
    if (code != '886622') {
      throw Exception('PAIRING_CODE_NOT_FOUND');
    }
    return const PairingClaimResult(
      customToken: 'firebase_custom_token_spare',
      ownerId: 'owner_1',
      vehicleId: 'veh_1',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('defaults to companionMain mode and persists spareCockpit mode upon 6-digit pairing claim', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = AppModeController(
      prefs: prefs,
      apiClient: FakeCockpitApiClient(),
    );

    expect(controller.mode, DeviceAppMode.companionMain);

    await controller.claimSparePhonePairing('886622');
    expect(controller.mode, DeviceAppMode.spareCockpit);
    expect(controller.pairedVehicleId, 'veh_1');

    // Reload from persisted preferences -> boots straight into spareCockpit Kiosk mode
    final rebooted = AppModeController(
      prefs: prefs,
      apiClient: FakeCockpitApiClient(),
    );
    expect(rebooted.mode, DeviceAppMode.spareCockpit);
    expect(rebooted.pairedVehicleId, 'veh_1');
  });

  test('hydrates SNAPSHOT, auto-reroutes on NAV_REROUTE without modal, clears on NAV_STOP, and locks on ENTITLEMENT_LOCKED', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = AppModeController(
      prefs: prefs,
      apiClient: FakeCockpitApiClient(),
    );

    // 1. Initial SNAPSHOT hydration on reconnect
    controller.handleWsFrame(
      CockpitWsClient.parseFrame(
        jsonEncode({
          'type': 'SNAPSHOT',
          'navMode': 'NAVIGATING',
          'powerState': 'AWAKE',
          'activeDestination': {
            'rawLat': 22.518,
            'rawLng': 113.943,
            'gcjLat': 22.515,
            'gcjLng': 113.948,
            'shifted': true,
            'name': '深圳湾万象城',
            'minutesToArrival': 18,
            'milesToArrival': 6.0,
            'expectedSocAtArrival': 72,
            'updatedAt': 1000,
          },
          'entitlement': {
            'cockpitNavAllowed': true,
            'telemetryStreamEnabled': true,
            'status': 'TRIAL',
            'daysRemaining': 15,
          },
          'vehicle': {
            'vehicleId': 'veh_1',
            'ownerId': 'owner_1',
            'vin': 'LRW3E7FA9PC888888',
            'displayName': '我的 Model Y',
            'modelName': 'Model Y',
            'region': 'cn',
            'coordMode': 'auto_wgs84',
            'telemetryStreamEnabled': true,
          },
          'timestampMs': 1000,
        }),
      ),
    );
    expect(controller.activeDestination?.name, '深圳湾万象城');
    expect(controller.cockpitNavAllowed, isTrue);

    // 2. Mid-trip destination change -> NAV_REROUTE seamless update + sync toast
    controller.handleWsFrame(
      CockpitWsClient.parseFrame(
        jsonEncode({
          'type': 'NAV_REROUTE',
          'event': {
            'type': 'NAV_REROUTE',
            'distanceDeltaMeters': 8400,
            'timestampMs': 2000,
            'destination': {
              'rawLat': 22.609,
              'rawLng': 114.029,
              'gcjLat': 22.607,
              'gcjLng': 114.034,
              'shifted': true,
              'name': '车公庙',
              'minutesToArrival': 25,
              'milesToArrival': 9.4,
              'expectedSocAtArrival': 68,
              'updatedAt': 2000,
            },
          },
          'timestampMs': 2000,
        }),
      ),
    );
    expect(controller.activeDestination?.name, '车公庙');
    expect(controller.syncToastMessage, '已同步新目的地：车公庙');

    // 3. Cancel navigation -> NAV_STOP clears activeDestination
    controller.handleWsFrame(
      CockpitWsClient.parseFrame(
        jsonEncode({
          'type': 'NAV_STOP',
          'event': {
            'type': 'NAV_STOP',
            'destination': null,
            'distanceDeltaMeters': 0,
            'timestampMs': 5000,
          },
          'timestampMs': 5000,
        }),
      ),
    );
    expect(controller.activeDestination, isNull);

    // 4. 15-day trial expired -> ENTITLEMENT_LOCKED locks cockpit nav while keeping vehicle summary readable
    controller.handleWsFrame(
      CockpitWsClient.parseFrame(
        jsonEncode({
          'type': 'ENTITLEMENT_LOCKED',
          'reason': '15 天试用已到期，车载导航已锁定',
          'status': 'EXPIRED',
          'timestampMs': 6000,
        }),
      ),
    );
    expect(controller.cockpitNavAllowed, isFalse);
    expect(controller.entitlementLockReason, contains('已锁定'));
    expect(controller.vehicle?.displayName, '我的 Model Y');
  });
}
