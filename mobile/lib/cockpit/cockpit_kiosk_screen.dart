import 'dart:async';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../models/cockpit_models.dart';
import '../state/app_mode_controller.dart';
import 'amap_lane_navi_bridge.dart';
import 'bluetooth_car_controller.dart';
import 'device_power_controller.dart';
import 'offline_voice_controller.dart';

class CockpitKioskScreen extends StatefulWidget {
  final AppModeController controller;
  final AmapLaneNaviBridge amapBridge;
  final OfflineVoiceController voiceController;
  final DevicePowerController powerController;
  final BluetoothCarController? bluetoothController;
  final bool useNativePlatformView;

  const CockpitKioskScreen({
    super.key,
    required this.controller,
    required this.amapBridge,
    required this.voiceController,
    required this.powerController,
    this.bluetoothController,
    this.useNativePlatformView = false,
  });

  @override
  State<CockpitKioskScreen> createState() => _CockpitKioskScreenState();
}

class _CockpitKioskScreenState extends State<CockpitKioskScreen>
    with WidgetsBindingObserver {
  String? _appliedDestKey;
  Timer? _toastClearTimer;
  Timer? _voicePillTimer;
  String? _activeVoicePill;
  int _lastSeenCommandSeq = 0;
  bool _launchExternalAmapFallback = false;

  static const _quickPresets = <DestinationSearchItem>[
    DestinationSearchItem(
      name: '深圳湾万象城',
      address: '广东省深圳市南山区科苑南路2888号',
      district: '深圳市南山区',
      lat: 22.5176,
      lng: 113.9472,
    ),
    DestinationSearchItem(
      name: '上海虹桥国际机场',
      address: '上海市长宁区虹桥路2550号',
      district: '上海市长宁区',
      lat: 31.1979,
      lng: 121.3363,
    ),
    DestinationSearchItem(
      name: '北京首都国际机场 T3',
      address: '北京市顺义区首都机场路',
      district: '北京市顺义区',
      lat: 40.0799,
      lng: 116.6031,
    ),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lastSeenCommandSeq = widget.voiceController.commandSeq;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);

    widget.controller.addListener(_onAppStateChanged);
    widget.voiceController.addListener(_onVoiceControllerChanged);
    widget.powerController.addListener(_onSubControllerChanged);
    widget.bluetoothController?.addListener(_onSubControllerChanged);

    // Sync initial sleep state BEFORE opening microphone so sleeping spare phones never listen
    if (widget.controller.powerState == CockpitPowerState.sleeping ||
        widget.powerController.isSleeping) {
      widget.powerController.sleepNow();
      widget.voiceController.stopListening();
      widget.amapBridge.onHostLifecycle('paused');
    } else {
      widget.amapBridge.onHostLifecycle('resumed');
      widget.voiceController.startListening();
    }
    _syncNavigationWithState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _toastClearTimer?.cancel();
    _voicePillTimer?.cancel();
    widget.controller.removeListener(_onAppStateChanged);
    widget.voiceController.removeListener(_onVoiceControllerChanged);
    widget.powerController.removeListener(_onSubControllerChanged);
    widget.bluetoothController?.removeListener(_onSubControllerChanged);
    widget.amapBridge.onHostLifecycle('paused');
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (!widget.powerController.isSleeping) {
        widget.amapBridge.onHostLifecycle('resumed');
        widget.voiceController.startListening();
      }
    } else if (state == AppLifecycleState.paused) {
      widget.amapBridge.onHostLifecycle('paused');
      widget.voiceController.stopListening();
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      widget.amapBridge.onHostLifecycle('paused');
    }
  }

  void _onSubControllerChanged() {
    if (mounted) setState(() {});
  }

  void _onVoiceControllerChanged() {
    if (!mounted) return;
    if (widget.voiceController.commandSeq != _lastSeenCommandSeq) {
      _lastSeenCommandSeq = widget.voiceController.commandSeq;
      final feedback = widget.voiceController.lastCommandFeedback;
      if (feedback != null && feedback.isNotEmpty) {
        _activeVoicePill = feedback;
        _voicePillTimer?.cancel();
        _voicePillTimer = Timer(const Duration(milliseconds: 1500), () {
          if (mounted) {
            setState(() => _activeVoicePill = null);
          }
        });
      }
    }
    setState(() {});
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
      widget.amapBridge.onHostLifecycle('paused');
    } else if (widget.powerController.isSleeping &&
        widget.controller.powerState == CockpitPowerState.awake) {
      widget.powerController.wakeNow();
      widget.amapBridge.onHostLifecycle('resumed');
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

  void _openDestinationSearchSheet() {
    final queryCtrl = TextEditingController();
    List<DestinationSearchItem> results = const [];
    bool searching = false;
    String? searchHint;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF131822),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            Future<void> runSearch() async {
              final q = queryCtrl.text.trim();
              if (q.isEmpty) return;
              setSheetState(() {
                searching = true;
                searchHint = null;
              });
              try {
                final found = await widget.amapBridge.searchDestination(q);
                setSheetState(() {
                  searching = false;
                  results = found;
                  if (found.isEmpty) {
                    searchHint = '未找到匹配地点，可尝试更具体的城市或地标名';
                  }
                });
              } catch (_) {
                setSheetState(() {
                  searching = false;
                  searchHint = '搜索服务暂不可用，请检查网络与定位权限';
                });
              }
            }

            void pick(DestinationSearchItem item) {
              Navigator.of(ctx).pop();
              widget.controller.startDirectDestination(
                name: item.name,
                gcjLat: item.lat,
                gcjLng: item.lng,
              );
            }

            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 16,
                  bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '全屏导航目的地搜索',
                      style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: queryCtrl,
                            autofocus: true,
                            textInputAction: TextInputAction.search,
                            onSubmitted: (_) => runSearch(),
                            style: const TextStyle(color: Colors.white, fontSize: 14),
                            decoration: InputDecoration(
                              hintText: '输入目的地名称（如：机场、超充站）',
                              hintStyle: const TextStyle(color: Colors.white38),
                              isDense: true,
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: const BorderSide(color: Colors.white24),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: const BorderSide(color: Color(0xFF3B82F6)),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: searching ? null : runSearch,
                          child: Text(searching ? '搜索中' : '搜索'),
                        ),
                      ],
                    ),
                    if (searchHint != null) ...[
                      const SizedBox(height: 8),
                      Text(searchHint!, style: const TextStyle(color: Color(0xFFFCD34D), fontSize: 12)),
                    ],
                    const SizedBox(height: 10),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 220),
                      child: ListView(
                        shrinkWrap: true,
                        children: (results.isNotEmpty ? results : _quickPresets)
                            .map(
                              (item) => ListTile(
                                dense: true,
                                leading: const Icon(Icons.place_outlined, color: Color(0xFF60A5FA)),
                                title: Text(item.name, style: const TextStyle(color: Colors.white, fontSize: 13)),
                                subtitle: item.address.isNotEmpty
                                    ? Text(
                                        item.address,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(color: Colors.white54, fontSize: 11),
                                      )
                                    : null,
                                trailing: const Text('出发', style: TextStyle(color: Color(0xFF60A5FA), fontSize: 12)),
                                onTap: () => pick(item),
                              ),
                            )
                            .toList(),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(queryCtrl.dispose);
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
                  leading: const Icon(Icons.screen_lock_portrait, color: Colors.white70),
                  title: const Text('授权安卓设备管理器锁屏权限 (锁车彻底息屏)', style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    widget.powerController.requestDeviceAdmin();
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
      return Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          key: const Key('oled_blackout_wake_target'),
          behavior: HitTestBehavior.opaque,
          onDoubleTap: () {
            widget.powerController.wakeNow();
            widget.amapBridge.onHostLifecycle('resumed');
            widget.voiceController.startListening();
          },
          child: const SizedBox.expand(),
        ),
      );
    }

    final dest = widget.controller.activeDestination;
    final speedKmh = widget.controller.vehicle?.latestTick?.speedKmh.round() ?? 0;
    final toast = widget.controller.syncToastMessage;
    final lockedReason = widget.controller.entitlementLockReason;
    final btConnected = widget.bluetoothController?.connected ?? false;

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
            useNativePlatformView: widget.useNativePlatformView,
          ),

          // Compact top-right floating navigation quick actions
          Positioned(
            top: 16,
            right: 16,
            child: SafeArea(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xC80D131F),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: Colors.white12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      key: const Key('kiosk_search_btn'),
                      tooltip: '搜索目的地',
                      visualDensity: VisualDensity.compact,
                      onPressed: _openDestinationSearchSheet,
                      icon: const Icon(Icons.search, color: Colors.white, size: 19),
                    ),
                    IconButton(
                      key: const Key('kiosk_overview_btn'),
                      tooltip: widget.voiceController.inOverview ? '继续导航' : '查看全程',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        widget.voiceController.onRecognizedPhrase(
                          widget.voiceController.inOverview ? '继续导航' : '查看全程',
                        );
                      },
                      icon: Icon(
                        widget.voiceController.inOverview ? Icons.navigation : Icons.map_outlined,
                        color: widget.voiceController.inOverview
                            ? const Color(0xFF60A5FA)
                            : Colors.white,
                        size: 19,
                      ),
                    ),
                    IconButton(
                      key: const Key('kiosk_mute_btn'),
                      tooltip: widget.voiceController.isMuted ? '打开播报' : '关闭播报',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        widget.voiceController.onRecognizedPhrase(
                          widget.voiceController.isMuted ? '打开播报' : '关闭播报',
                        );
                      },
                      icon: Icon(
                        widget.voiceController.isMuted ? Icons.volume_off : Icons.volume_up,
                        color: Colors.white,
                        size: 19,
                      ),
                    ),
                    IconButton(
                      key: const Key('kiosk_exit_btn'),
                      tooltip: '返回导航首页',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => widget.controller.setMode(DeviceAppMode.companionMain),
                      icon: const Icon(Icons.close, color: Colors.white70, size: 19),
                    ),
                  ],
                ),
              ),
            ),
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

          // Transient 1.5-second offline voice command confirmation pill
          if (_activeVoicePill != null)
            Positioned(
              bottom: 62,
              left: 24,
              right: 24,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                  decoration: BoxDecoration(
                    color: const Color(0xE61E3A8A),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: const Color(0xFF60A5FA)),
                  ),
                  child: Text(
                    _activeVoicePill!,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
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
                      decoration: BoxDecoration(
                        color: btConnected ? const Color(0xFF10B981) : const Color(0xFF3B82F6),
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
                    Text(
                      btConnected ? '车机蓝牙已连 · 语音口令就绪' : '车机同步在线 · 语音口令就绪',
                      style: const TextStyle(color: Colors.white70, fontSize: 11),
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
