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

  testWidgets('CompanionShell puts Navigation first, removes Battery Health, and verifies Vehicle/Trips/Profile tabs', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = RecordingCompanionApiClient();
    final ctrl = AppModeController(prefs: prefs, apiClient: api);

    await tester.pumpWidget(
      MaterialApp(
        home: CompanionShell(controller: ctrl),
      ),
    );

    // Battery Health tab is completely removed
    expect(find.text('电池健康'), findsNothing);

    // Tab 1 (Default): 导航 (Navigation Hub & Bluetooth direct connect)
    expect(find.text('立即进入全屏车道级导航'), findsOneWidget);
    expect(find.text('扫描并连接车辆蓝牙'), findsOneWidget);

    // Tab 2: 爱车 (Vehicle & Remote Controls & 24h Timeline)
    await tester.tap(find.text('爱车'));
    await tester.pumpAndSettle();
    expect(find.textContaining('428 km'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('一键温暖'), 200);
    expect(find.textContaining('一键温暖'), findsOneWidget);
    await tester.tap(find.textContaining('一键温暖'));
    await tester.pumpAndSettle();
    expect(api.dispatchedCommands, contains('climate_warm'));

    // Tab 3: 行程与充电 (Trips, Regen & Peak/Valley Tariffs)
    await tester.tap(find.text('行程与充电'));
    await tester.pumpAndSettle();
    expect(find.textContaining('深圳湾万象城'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('保存分时电价'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('保存分时电价'));
    await tester.pumpAndSettle();
    expect(api.savedPeak, closeTo(1.08, 0.01));

    // Tab 4: 我的 (Cloud Auth, 6-digit Spare-Phone Pairing & 15-Day Trial / VIP)
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    expect(find.text('云端账号与同步会话'), findsOneWidget);
    await tester.ensureVisible(find.text('生成 6 位配对码'));
    await tester.pumpAndSettle();
    expect(find.textContaining('15 天'), findsWidgets);
    await tester.tap(find.text('生成 6 位配对码'));
    await tester.pumpAndSettle();
    expect(find.text('654321'), findsOneWidget);
  });
}
