import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'cockpit/amap_lane_navi_bridge.dart';
import 'cockpit/cockpit_kiosk_screen.dart';
import 'cockpit/device_power_controller.dart';
import 'cockpit/offline_voice_controller.dart';
import 'companion/companion_shell.dart';
import 'models/cockpit_models.dart';
import 'services/api_and_ws_client.dart';
import 'state/app_mode_controller.dart';

const String kDefaultCloudBaseUrl = String.fromEnvironment(
  'TESLA_COCKPIT_API_URL',
  defaultValue: 'https://twanjia-cockpit.cloud.run',
);

const bool kUseNativeAmapPlatformView = bool.fromEnvironment(
  'USE_NATIVE_AMAP_VIEW',
  defaultValue: true,
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final apiClient = CockpitApiClient(baseUrl: kDefaultCloudBaseUrl);
  final modeController = AppModeController(prefs: prefs, apiClient: apiClient);
  runApp(TeslaCockpitApp(controller: modeController));
}

class TeslaCockpitApp extends StatefulWidget {
  final AppModeController controller;

  const TeslaCockpitApp({super.key, required this.controller});

  @override
  State<TeslaCockpitApp> createState() => _TeslaCockpitAppState();
}

class _TeslaCockpitAppState extends State<TeslaCockpitApp> {
  late final AmapLaneNaviBridge _amapBridge;
  late final OfflineVoiceController _voiceController;
  late final DevicePowerController _powerController;

  @override
  void initState() {
    super.initState();
    _amapBridge = AmapLaneNaviBridge();
    _voiceController = OfflineVoiceController(amapBridge: _amapBridge);
    _powerController = DevicePowerController();
    widget.controller.addListener(_onModeChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onModeChanged);
    _voiceController.dispose();
    _powerController.dispose();
    super.dispose();
  }

  void _onModeChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '特玩智驾',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF3B82F6),
          brightness: Brightness.dark,
        ),
      ),
      home: widget.controller.mode == DeviceAppMode.spareCockpit
          ? CockpitKioskScreen(
              controller: widget.controller,
              amapBridge: _amapBridge,
              voiceController: _voiceController,
              powerController: _powerController,
              useNativePlatformView: kUseNativeAmapPlatformView,
            )
          : CompanionShell(controller: widget.controller),
    );
  }
}
