import 'package:material_ui/material_ui.dart';
import '../../cockpit/amap_lane_navi_bridge.dart';
import '../../cockpit/bluetooth_car_controller.dart';
import '../../models/cockpit_models.dart';
import '../../state/app_mode_controller.dart';

class NavigationHubTab extends StatefulWidget {
  final AppModeController controller;
  final AmapLaneNaviBridge amapBridge;
  final BluetoothCarController bluetoothController;

  const NavigationHubTab({
    super.key,
    required this.controller,
    required this.amapBridge,
    required this.bluetoothController,
  });

  @override
  State<NavigationHubTab> createState() => _NavigationHubTabState();
}

class _NavigationHubTabState extends State<NavigationHubTab> {
  final TextEditingController _searchCtrl = TextEditingController();
  List<DestinationSearchItem> _searchResults = const [];
  bool _searching = false;
  String? _searchHint;

  static const List<DestinationSearchItem> _quickPresets = [
    DestinationSearchItem(
      name: '深圳湾万象城',
      address: '广东省深圳市南山区科苑南路2888号',
      district: '深圳市南山区',
      lat: 22.5177,
      lng: 113.9478,
    ),
    DestinationSearchItem(
      name: '上海虹桥火车站',
      address: '上海市闵行区申贵路1500号',
      district: '上海市闵行区',
      lat: 31.1941,
      lng: 121.3204,
    ),
    DestinationSearchItem(
      name: '北京国贸中心',
      address: '北京市朝阳区建国门外大街1号',
      district: '北京市朝阳区',
      lat: 39.9092,
      lng: 116.4586,
    ),
  ];

  @override
  void initState() {
    super.initState();
    widget.bluetoothController.addListener(_onBtChanged);
  }

  @override
  void dispose() {
    widget.bluetoothController.removeListener(_onBtChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onBtChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _performSearch() async {
    final keyword = _searchCtrl.text.trim();
    if (keyword.isEmpty) {
      setState(() {
        _searchResults = const [];
        _searchHint = null;
      });
      return;
    }
    setState(() {
      _searching = true;
      _searchHint = null;
    });
    try {
      final results = await widget.amapBridge.searchDestination(keyword);
      if (!mounted) return;
      setState(() {
        _searchResults = results;
        _searchHint = results.isEmpty ? '未搜索到“$keyword”，请尝试更具体的地名或检查网络' : null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searchHint = '搜索失败：$e';
      });
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _launchDestination(DestinationSearchItem item) async {
    await widget.controller.startDirectDestination(
      name: item.name,
      gcjLat: item.lat,
      gcjLng: item.lng,
    );
  }

  void _openBluetoothSheet() {
    widget.bluetoothController.refreshState();
    widget.bluetoothController.startScan();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF131822),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (sheetCtx, _) {
            return AnimatedBuilder(
              animation: widget.bluetoothController,
              builder: (context, child) {
                final bt = widget.bluetoothController;
                return SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 18, 18, 22),
                    child: SizedBox(
                      height: MediaQuery.of(sheetCtx).size.height * 0.68,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                '连接特斯拉车机蓝牙',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              Row(
                                children: [
                                  TextButton.icon(
                                    onPressed: () => bt.startScan(),
                                    icon: bt.scanning
                                        ? const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(strokeWidth: 2),
                                          )
                                        : const Icon(Icons.refresh, size: 16),
                                    label: Text(bt.scanning ? '扫描中' : '重新扫描'),
                                  ),
                                  IconButton(
                                    onPressed: () {
                                      bt.stopScan();
                                      Navigator.of(ctx).pop();
                                    },
                                    icon: const Icon(Icons.close, color: Colors.white70),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          if (bt.statusMessage != null) ...[
                            Container(
                              width: double.infinity,
                              margin: const EdgeInsets.only(bottom: 10),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: const Color(0x263B82F6),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                bt.statusMessage!,
                                style: const TextStyle(color: Color(0xFF93C5FD), fontSize: 12),
                              ),
                            ),
                          ],
                          Expanded(
                            child: ListView(
                              children: [
                                const Text(
                                  '已配对蓝牙设备（优先显示特斯拉）',
                                  style: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700),
                                ),
                                const SizedBox(height: 6),
                                if (bt.pairedDevices.isEmpty)
                                  const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 10),
                                    child: Text(
                                      '暂无已配对蓝牙设备，请先确认已开启手机蓝牙与权限，或点击下方「打开系统蓝牙设置」与特斯拉完成首次配对。',
                                      style: TextStyle(color: Colors.white54, fontSize: 12),
                                    ),
                                  )
                                else
                                  ...bt.pairedDevices.map(
                                    (dev) => _BluetoothDeviceTile(
                                      device: dev,
                                      isBound: bt.boundAddress != null &&
                                          bt.boundAddress!.toLowerCase() == dev.address.toLowerCase(),
                                      onConnect: () async {
                                        final res = await bt.connectDevice(dev);
                                        if (mounted) {
                                          ScaffoldMessenger.of(this.context).showSnackBar(
                                            SnackBar(content: Text(res.message)),
                                          );
                                        }
                                      },
                                    ),
                                  ),
                                const SizedBox(height: 14),
                                Text(
                                  bt.scanning ? '附近扫描到的蓝牙设备（扫描中…）' : '附近扫描到的蓝牙设备',
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                if (bt.discoveredDevices.isEmpty)
                                  const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 10),
                                    child: Text(
                                      '暂未发现附近新设备；在特斯拉车机屏幕点击「蓝牙 → 添加新设备」后点击右上角重新扫描。',
                                      style: TextStyle(color: Colors.white54, fontSize: 12),
                                    ),
                                  )
                                else
                                  ...bt.discoveredDevices.map(
                                    (dev) => _BluetoothDeviceTile(
                                      device: dev,
                                      isBound: bt.boundAddress != null &&
                                          bt.boundAddress!.toLowerCase() == dev.address.toLowerCase(),
                                      onConnect: () async {
                                        final res = await bt.connectDevice(dev);
                                        if (mounted) {
                                          ScaffoldMessenger.of(this.context).showSnackBar(
                                            SnackBar(content: Text(res.message)),
                                          );
                                        }
                                      },
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: () => bt.openBluetoothSettings(),
                                  icon: const Icon(Icons.settings_bluetooth, size: 18),
                                  label: const Text('打开系统蓝牙设置'),
                                ),
                              ),
                              if (bt.boundAddress != null) ...[
                                const SizedBox(width: 10),
                                TextButton(
                                  onPressed: () => bt.unbindDevice(),
                                  child: const Text(
                                    '解绑蓝牙',
                                    style: TextStyle(color: Color(0xFFFCA5A5)),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    ).whenComplete(() {
      widget.bluetoothController.stopScan();
    });
  }

  @override
  Widget build(BuildContext context) {
    final dest = widget.controller.activeDestination;
    final bt = widget.bluetoothController;
    final btConnected = bt.connected;
    final btLabel = btConnected
        ? '已连接：${bt.boundName ?? bt.activeConnectedName ?? "特斯拉车机"}'
        : bt.boundName != null
            ? '已绑定 ${bt.boundName}（待连接）'
            : '未连接车机蓝牙';

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // 1. HERO FULL-SCREEN LANE-LEVEL NAVIGATION CARD (Core Feature!)
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF1D4ED8), Color(0xFF0F172A)],
            ),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: const Color(0x6660A5FA)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.navigation, color: Color(0xFF93C5FD), size: 22),
                      SizedBox(width: 8),
                      Text(
                        '高德车道级 3D 导航',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 19,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0x3310B981),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      dest != null ? '导航同步中' : '电子眼巡航就绪',
                      style: const TextStyle(
                        color: Color(0xFF6EE7B7),
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                dest != null
                    ? '当前目的地：${dest.name}（车机改目的地自动无缝同步）'
                    : '100% 纯净横屏全屏车道级引导 · 中途改目的地自动重算 · 免触控中文语音口令',
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF3B82F6),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: () => widget.controller.setMode(DeviceAppMode.spareCockpit),
                  icon: const Icon(Icons.fullscreen, size: 22),
                  label: Text(
                    dest != null ? '进入全屏车道级导航（${dest.name}）' : '立即进入全屏车道级导航',
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // 2. DIRECT AMAP POI DESTINATION SEARCH CARD
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xFF131822),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white10),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '搜索目的地 · 直接发起车道级导航',
                style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _performSearch(),
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                      decoration: InputDecoration(
                        hintText: '输入地名，如：万象城、虹桥火车站',
                        hintStyle: const TextStyle(color: Colors.white38, fontSize: 13),
                        prefixIcon: const Icon(Icons.search, color: Colors.white54, size: 20),
                        isDense: true,
                        filled: true,
                        fillColor: Colors.white.withValues(alpha: 0.04),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: Colors.white12),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: Colors.white12),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: _searching ? null : _performSearch,
                    child: _searching
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('搜索'),
                  ),
                ],
              ),
              if (_searchHint != null) ...[
                const SizedBox(height: 8),
                Text(_searchHint!, style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 12)),
              ],
              if (_searchResults.isNotEmpty) ...[
                const SizedBox(height: 10),
                ..._searchResults.map(
                  (item) => ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.place_outlined, color: Color(0xFF60A5FA)),
                    title: Text(
                      item.name,
                      style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      item.address.isNotEmpty ? item.address : item.district,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                    trailing: const Text(
                      '去这里',
                      style: TextStyle(color: Color(0xFF60A5FA), fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                    onTap: () => _launchDestination(item),
                  ),
                ),
              ] else ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _quickPresets.map((preset) {
                    return ActionChip(
                      backgroundColor: Colors.white.withValues(alpha: 0.06),
                      side: const BorderSide(color: Colors.white12),
                      avatar: const Icon(Icons.near_me, size: 14, color: Color(0xFF60A5FA)),
                      label: Text(
                        preset.name,
                        style: const TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                      onPressed: () => _launchDestination(preset),
                    );
                  }).toList(),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),

        // 3. TESLA CAR BLUETOOTH CONNECTION CARD
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xFF131822),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: btConnected ? const Color(0x6610B981) : Colors.white10,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.bluetooth, color: Color(0xFF60A5FA), size: 20),
                      SizedBox(width: 6),
                      Text(
                        '特斯拉车载蓝牙直连',
                        style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: btConnected ? const Color(0x2610B981) : const Color(0x26F59E0B),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      btConnected ? '已连接' : '未连接',
                      style: TextStyle(
                        color: btConnected ? const Color(0xFF6EE7B7) : const Color(0xFFFCD34D),
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '$btLabel · 绑定车机蓝牙后，上车自动亮屏唤醒并切入全屏导航',
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _openBluetoothSheet,
                      icon: const Icon(Icons.bluetooth_searching, size: 18),
                      label: const Text('扫描并连接车辆蓝牙'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () => bt.openBluetoothSettings(),
                    child: const Text('系统蓝牙'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // 4. CLOUD CONNECTION BANNER (Only prominent if not signed in or error)
        if (!widget.controller.isSignedIn || widget.controller.authError != null)
          Container(
            margin: const EdgeInsets.only(bottom: 16),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0x26F59E0B),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0x66F59E0B)),
            ),
            child: Row(
              children: [
                const Icon(Icons.cloud_off, color: Color(0xFFFCD34D), size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.controller.authError ?? '云端同步服务未连接，点击一键登录以启用控车、行程与配对功能',
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: widget.controller.isAuthBusy
                      ? null
                      : () async {
                          try {
                            await widget.controller.quickStartSignIn();
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('云端账号已连接，全部功能已就绪')),
                              );
                            }
                          } catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('连接失败：$e')),
                              );
                            }
                          }
                        },
                  child: Text(widget.controller.isAuthBusy ? '连接中…' : '一键连接'),
                ),
              ],
            ),
          ),

        // 5. VOICE COMMAND QUICK REFERENCE
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF131822),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white10),
          ),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '行车免触控语音口令（全屏导航中直接说）',
                style: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700),
              ),
              SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _VoiceChip(label: '“查看全程”'),
                  _VoiceChip(label: '“继续导航”'),
                  _VoiceChip(label: '“静音播报”'),
                  _VoiceChip(label: '“开启播报”'),
                  _VoiceChip(label: '“刷新路线”'),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _BluetoothDeviceTile extends StatelessWidget {
  final BluetoothDeviceItem device;
  final bool isBound;
  final VoidCallback onConnect;

  const _BluetoothDeviceTile({
    required this.device,
    required this.isBound,
    required this.onConnect,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: device.isTeslaLikely
            ? const Color(0x263B82F6)
            : Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: device.connected
              ? const Color(0x8810B981)
              : device.isTeslaLikely
                  ? const Color(0x663B82F6)
                  : Colors.white12,
        ),
      ),
      child: Row(
        children: [
          Icon(
            device.isTeslaLikely ? Icons.directions_car : Icons.bluetooth,
            color: device.connected ? const Color(0xFF34D399) : const Color(0xFF60A5FA),
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        device.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (device.isTeslaLikely) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0x333B82F6),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          '特斯拉',
                          style: TextStyle(color: Color(0xFF93C5FD), fontSize: 10, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${device.address}${isBound ? " · 已绑定车机" : ""}${device.connected ? " · 已连接" : ""}',
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ElevatedButton(
            onPressed: onConnect,
            child: Text(device.connected ? '已连/绑定' : '连接'),
          ),
        ],
      ),
    );
  }
}

class _VoiceChip extends StatelessWidget {
  final String label;

  const _VoiceChip({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11)),
    );
  }
}
