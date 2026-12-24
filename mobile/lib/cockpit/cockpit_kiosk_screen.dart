import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../models/cockpit_models.dart';
import '../state/app_mode_controller.dart';
import 'amap_lane_navi_bridge.dart';
import 'device_power_controller.dart';
import 'offline_voice_controller.dart';

class CockpitKioskScreen extends StatefulWidget {
  final AppModeController controller;
  final AmapLaneNaviBridge amapBridge;
  final OfflineVoiceController voiceController;
  final DevicePowerController powerController;

  const CockpitKioskScreen({
    super.key,
    required this.controller,
    required this.amapBridge,
    required this.voiceController,
    required this.powerController,
  });

  @override
  State<CockpitKioskScreen> createState() => _CockpitKioskScreenState();
}

class _CockpitKioskScreenState extends State<CockpitKioskScreen> {
  String? _appliedDestKey;
  Timer? _toastClearTimer;
  bool _launchExternalAmapFallback = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onAppStateChanged);
    widget.voiceController.addListener(_onSubControllerChanged);
    widget.powerController.addListener(_onSubControllerChanged);
    widget.voiceController.startListening();
    _syncNavigationWithState();
  }

  @override
  void dispose() {
    _toastClearTimer?.cancel();
    widget.controller.removeListener(_onAppStateChanged);
    widget.voiceController.removeListener(_onSubControllerChanged);
    widget.powerController.removeListener(_onSubControllerChanged);
    super.dispose();
  }

  void _onSubControllerChanged() {
    if (mounted) setState(() {});
  }

  void _onAppStateChanged() {
    if (!mounted) return;
    _syncNavigationWithState();

    final tick = widget.controller.vehicle?.latestTick;
    if (tick != null) {
      widget.powerController.evaluateVehicleSignal(tick);
    }
    if (widget.controller.powerState == CockpitPowerState.sleeping) {
      widget.powerController.sleepNow();
      widget.voiceController.stopListening();
    } else if (widget.powerController.isSleeping &&
        widget.controller.powerState == CockpitPowerState.awake) {
      widget.powerController.wakeNow();
      widget.voiceController.startListening();
    }

    if (widget.controller.syncToastMessage != null) {
      _toastClearTimer?.cancel();
      _toastClearTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) {
          widget.controller.clearSyncToast();
        }
      });
    }
    setState(() {});
  }

  void _syncNavigationWithState() {
    if (!widget.controller.cockpitNavAllowed) {
      if (_appliedDestKey != null) {
        _appliedDestKey = null;
        widget.amapBridge.stopToCruise();
      }
      return;
    }

    final dest = widget.controller.activeDestination;
    if (dest == null) {
      if (_appliedDestKey != null) {
        _appliedDestKey = null;
        widget.amapBridge.stopToCruise();
      }
      return;
    }

    final nextKey = '${dest.name}:${dest.gcjLat.toStringAsFixed(5)},${dest.gcjLng.toStringAsFixed(5)}';
    if (nextKey != _appliedDestKey) {
      _appliedDestKey = nextKey;
      if (_launchExternalAmapFallback) {
        widget.amapBridge.openOfficialAmapUriFallback(
          gcjLat: dest.gcjLat,
          gcjLng: dest.gcjLng,
          name: dest.name,
        );
      } else {
        widget.amapBridge.startLaneNavigation(
          gcjLat: dest.gcjLat,
          gcjLng: dest.gcjLng,
          name: dest.name,
        );
      }
    }
  }

  void _showHiddenKioskSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF131822),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '车载导航专机设置',
                  style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  value: _launchExternalAmapFallback,
                  activeThumbColor: const Color(0xFF3B82F6),
                  title: const Text('同步目的地时自动拉起手机内高德官方 App', style: TextStyle(color: Colors.white)),
                  onChanged: (val) {
                    setState(() => _launchExternalAmapFallback = val);
                    Navigator.of(ctx).pop();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.phone_iphone, color: Colors.white70),
                  title: const Text('退出专机模式，切回随身主力机管家', style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    widget.controller.setMode(DeviceAppMode.companionMain);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // Full OLED #000000 0-pixel-power standby overlay when vehicle is locked & unoccupied
    if (widget.powerController.isSleeping) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: SizedBox.expand(),
      );
    }

    final dest = widget.controller.activeDestination;
    final speedKmh = widget.controller.vehicle?.latestTick?.speedKmh.round() ?? 0;
    final toast = widget.controller.syncToastMessage;
    final lockedReason = widget.controller.entitlementLockReason;

    return Scaffold(
      backgroundColor: const Color(0xFF05080F),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 100% Full-Screen Lane-Level Navigation (NO left-panel tire pressure, battery, or media clutter!)
          AmapLanePlatformSurface(
            destinationName: dest?.name,
            speedKmh: speedKmh,
            overviewMode: widget.voiceController.inOverview,
          ),

          // Transient 3-second destination sync toast pill
          if (toast != null)
            Positioned(
              top: 20,
              left: 24,
              right: 24,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xF210B981),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    toast,
                    style: const TextStyle(
                      color: Color(0xFF04130D),
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ),

          // Minimal bottom-left status dot (<5% footprint; double-tap opens hidden Kiosk settings)
          Positioned(
            left: 20,
            bottom: 18,
            child: GestureDetector(
              onDoubleTap: _showHiddenKioskSheet,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xB80D131F),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: Colors.white12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        color: Color(0xFF10B981),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      widget.voiceController.isMuted ? Icons.volume_off : Icons.mic,
                      size: 14,
                      color: Colors.white70,
                    ),
                    const SizedBox(width: 4),
                    const Text(
                      '车机同步在线 · 语音口令就绪',
                      style: TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // 15-day VIP trial or membership expired lock overlay
          if (!widget.controller.cockpitNavAllowed || lockedReason != null)
            Container(
              color: const Color(0xEB070A10),
              padding: const EdgeInsets.all(28),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.lock_outline, color: Color(0xFFF59E0B), size: 44),
                    const SizedBox(height: 14),
                    Text(
                      lockedReason ?? '15 天免费试用或 VIP 会员已到期，车载全屏同步导航已锁定',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      '请在随身主力机打开管家「配对与 VIP」页完成续费，续费后本专机将自动恢复车机导航实时同步。',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white60, fontSize: 14),
                    ),
                    const SizedBox(height: 20),
                    OutlinedButton(
                      onPressed: () => widget.controller.setMode(DeviceAppMode.companionMain),
                      child: const Text('切回随身主力机续费 VIP'),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
