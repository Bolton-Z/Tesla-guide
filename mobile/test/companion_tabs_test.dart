import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tesla_cockpit/companion/companion_shell.dart';
import 'package:tesla_cockpit/services/api_and_ws_client.dart';
import 'package:tesla_cockpit/state/app_mode_controller.dart';

class RecordingCompanionApiClient extends CockpitApiClient {
  final List<String> dispatchedCommands = [];
  double? savedPeak;
  double? savedValley;

  RecordingCompanionApiClient() : super(baseUrl: 'https://demo.run.app');

  @override
  Future<String> sendVehicleCommand({
    required String vehicleId,
    required String command,
    Map<String, dynamic>? payload,
  }) async {
    dispatchedCommands.add(command);
    return '已执行:$command';
  }

  @override
  Future<void> updateTariff({
    required double peakPrice,
    required double flatPrice,
    required double valleyPrice,
  }) async {
    savedPeak = peakPrice;
    savedValley = valleyPrice;
  }

  @override
  Future<String> createPairingCode({required String vehicleId}) async {
    return '654321';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('CompanionShell isolates 4 tabs, dispatches remote controls, edits tariffs, generates 6-digit pairing code, and shows 15-day trial', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = RecordingCompanionApiClient();
    final ctrl = AppModeController(prefs: prefs, apiClient: api);

    await tester.pumpWidget(
      MaterialApp(
        home: CompanionShell(controller: ctrl),
      ),
    );

    // Tab 1: 爱车 (Vehicle & Remote Controls & 24h Timeline)
    expect(find.textContaining('428 km'), findsOneWidget);
    expect(find.textContaining('一键温暖'), findsOneWidget);
    await tester.tap(find.textContaining('一键温暖'));
    await tester.pumpAndSettle();
    expect(api.dispatchedCommands, contains('climate_warm'));

    // Tab 2: 行程与充电 (Trips, Regen & Peak/Valley Tariffs)
    await tester.tap(find.text('行程与充电'));
    await tester.pumpAndSettle();
    expect(find.textContaining('深圳湾万象城'), findsOneWidget);
    await tester.tap(find.text('保存分时电价'));
    await tester.pumpAndSettle();
    expect(api.savedPeak, closeTo(1.08, 0.01));

    // Tab 3: 电池健康 (Battery SOH %)
    await tester.tap(find.text('电池健康'));
    await tester.pumpAndSettle();
    expect(find.textContaining('97.5%'), findsOneWidget);
    expect(find.textContaining('64.35 kWh'), findsOneWidget);

    // Tab 4: 我的 (6-digit Spare-Phone Pairing & 15-Day Trial / VIP)
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    expect(find.textContaining('15 天'), findsWidgets);
    await tester.tap(find.text('生成 6 位配对码'));
    await tester.pumpAndSettle();
    expect(find.text('654321'), findsOneWidget);
  });
}
