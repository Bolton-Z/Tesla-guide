import 'package:material_ui/material_ui.dart';
import '../cockpit/amap_lane_navi_bridge.dart';
import '../cockpit/bluetooth_car_controller.dart';
import '../models/cockpit_models.dart';
import '../state/app_mode_controller.dart';
import 'tabs/navigation_hub_tab.dart';
import 'tabs/profile_vip_tab.dart';
import 'tabs/trips_charging_tab.dart';
import 'tabs/vehicle_home_tab.dart';

class CompanionShell extends StatefulWidget {
  final AppModeController controller;
  final AmapLaneNaviBridge? amapBridge;
  final BluetoothCarController? bluetoothController;

  const CompanionShell({
    super.key,
    required this.controller,
    this.amapBridge,
    this.bluetoothController,
  });

  @override
  State<CompanionShell> createState() => _CompanionShellState();
}

class _CompanionShellState extends State<CompanionShell> {
  int _selectedIndex = 0;
  late final AmapLaneNaviBridge _bridge;
  late final BluetoothCarController _btController;
  late final bool _ownsBtController;

  @override
  void initState() {
    super.initState();
    _bridge = widget.amapBridge ?? AmapLaneNaviBridge();
    if (widget.bluetoothController != null) {
      _btController = widget.bluetoothController!;
      _ownsBtController = false;
    } else {
      _btController = BluetoothCarController();
      _ownsBtController = true;
    }
    widget.controller.addListener(_onStateChanged);
    _btController.addListener(_onStateChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onStateChanged);
    _btController.removeListener(_onStateChanged);
    if (_ownsBtController) {
      _btController.dispose();
    }
    super.dispose();
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      NavigationHubTab(
        controller: widget.controller,
        amapBridge: _bridge,
        bluetoothController: _btController,
      ),
      VehicleHomeTab(controller: widget.controller),
      TripsChargingTab(controller: widget.controller),
      ProfileVipTab(
        controller: widget.controller,
        amapBridge: _bridge,
      ),
    ];

    return Scaffold(
      backgroundColor: const Color(0xFF0B0E14),
      appBar: AppBar(
        backgroundColor: const Color(0xFF131822),
        title: Row(
          children: [
            const Text(
              '特玩智驾',
              style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: _btController.connected
                    ? const Color(0x2610B981)
                    : Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.bluetooth,
                    size: 12,
                    color: _btController.connected ? const Color(0xFF6EE7B7) : Colors.white54,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    _btController.connected ? '车机已连' : '蓝牙未连',
                    style: TextStyle(
                      color: _btController.connected ? const Color(0xFF6EE7B7) : Colors.white60,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: TextButton.icon(
              style: TextButton.styleFrom(
                backgroundColor: const Color(0x333B82F6),
                foregroundColor: const Color(0xFF93C5FD),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              ),
              onPressed: () => widget.controller.setMode(DeviceAppMode.spareCockpit),
              icon: const Icon(Icons.navigation, size: 16),
              label: const Text('全屏导航', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      ),
      body: pages[_selectedIndex],
      bottomNavigationBar: NavigationBar(
        backgroundColor: const Color(0xFF131822),
        indicatorColor: const Color(0x333B82F6),
        selectedIndex: _selectedIndex,
        onDestinationSelected: (idx) => setState(() => _selectedIndex = idx),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.navigation_outlined, color: Colors.white70),
            selectedIcon: Icon(Icons.navigation, color: Color(0xFF60A5FA)),
            label: '导航',
          ),
          NavigationDestination(
            icon: Icon(Icons.directions_car_outlined, color: Colors.white70),
            selectedIcon: Icon(Icons.directions_car, color: Color(0xFF60A5FA)),
            label: '爱车',
          ),
          NavigationDestination(
            icon: Icon(Icons.route_outlined, color: Colors.white70),
            selectedIcon: Icon(Icons.route, color: Color(0xFF60A5FA)),
            label: '行程与充电',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline, color: Colors.white70),
            selectedIcon: Icon(Icons.person, color: Color(0xFF60A5FA)),
            label: '我的',
          ),
        ],
      ),
    );
  }
}
