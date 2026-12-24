import 'package:material_ui/material_ui.dart';
import '../state/app_mode_controller.dart';
import 'tabs/battery_health_tab.dart';
import 'tabs/profile_vip_tab.dart';
import 'tabs/trips_charging_tab.dart';
import 'tabs/vehicle_home_tab.dart';

class CompanionShell extends StatefulWidget {
  final AppModeController controller;

  const CompanionShell({super.key, required this.controller});

  @override
  State<CompanionShell> createState() => _CompanionShellState();
}

class _CompanionShellState extends State<CompanionShell> {
  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onStateChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      VehicleHomeTab(controller: widget.controller),
      TripsChargingTab(controller: widget.controller),
      BatteryHealthTab(controller: widget.controller),
      ProfileVipTab(controller: widget.controller),
    ];

    return Scaffold(
      backgroundColor: const Color(0xFF0B0E14),
      appBar: AppBar(
        backgroundColor: const Color(0xFF131822),
        title: const Text(
          '特玩智驾 · 车主管家',
          style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700),
        ),
      ),
      body: pages[_selectedIndex],
      bottomNavigationBar: NavigationBar(
        backgroundColor: const Color(0xFF131822),
        indicatorColor: const Color(0x333B82F6),
        selectedIndex: _selectedIndex,
        onDestinationSelected: (idx) => setState(() => _selectedIndex = idx),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.directions_car_outlined, color: Colors.white70),
            label: '爱车',
          ),
          NavigationDestination(
            icon: Icon(Icons.route_outlined, color: Colors.white70),
            label: '行程与充电',
          ),
          NavigationDestination(
            icon: Icon(Icons.battery_charging_full, color: Colors.white70),
            label: '电池健康',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline, color: Colors.white70),
            label: '我的',
          ),
        ],
      ),
    );
  }
}
