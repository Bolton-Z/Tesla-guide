import 'package:material_ui/material_ui.dart';
import '../../models/cockpit_models.dart';
import '../../state/app_mode_controller.dart';

class VehicleHomeTab extends StatelessWidget {
  final AppModeController controller;

  const VehicleHomeTab({super.key, required this.controller});

  Color _timelineColor(String state) {
    switch (state) {
      case 'Driving':
        return const Color(0xFF3B82F6);
      case 'Charging':
        return const Color(0xFF10B981);
      case 'Parked':
        return const Color(0xFF64748B);
      default:
        return const Color(0xFF1E293B);
    }
  }

  Future<void> _send(BuildContext context, String cmd) async {
    try {
      final msg = await controller.dispatchRemoteCommand(cmd);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('控车失败: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final vehicle = controller.vehicle;
    final tick = vehicle?.latestTick ?? const VehicleTelemetryTick();

    final controls = <(String label, String sub, String cmd, IconData icon)>[
      (tick.locked ? '车门解锁' : '车门落锁', tick.locked ? '已落锁' : '未落锁', tick.locked ? 'unlock_doors' : 'lock_doors', Icons.lock_outline),
      (tick.climateOn ? '关闭空调' : '开启空调', '${tick.insideTempC.toStringAsFixed(1)}°C', tick.climateOn ? 'climate_off' : 'climate_on', Icons.ac_unit),
      ('一键温暖', '空调+方向盘+座椅', 'climate_warm', Icons.local_fire_department_outlined),
      ('急速降温', '19.5°C 强冷', 'climate_cool', Icons.severe_cold),
      ('哨兵模式', tick.sentryMode ? '守护中' : '已关闭', 'sentry_toggle', Icons.visibility_outlined),
      ('开启前备厢', '解锁弹开', 'frunk_open', Icons.directions_car_outlined),
      ('后备厢开关', tick.trunkOpen ? '已开启' : '已关闭', 'trunk_toggle', Icons.luggage_outlined),
      ('车窗通风', tick.windowsVenting ? '通风中' : '已关窗', 'windows_vent_toggle', Icons.air),
      ('充电口盖', tick.chargePortOpen ? '已打开' : '已关闭', 'charge_port_toggle', Icons.ev_station_outlined),
      ('闪灯寻车', '双闪提醒', 'flash_lights', Icons.lightbulb_outline),
      ('鸣笛寻车', '短促鸣笛', 'honk_horn', Icons.campaign_outlined),
    ];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (!controller.isSignedIn) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0x26F59E0B),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0x55F59E0B)),
            ),
            child: Row(
              children: [
                const Icon(Icons.cloud_off, color: Color(0xFFFCD34D), size: 18),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '云端未连接，控车前请先一键连接云端',
                    style: TextStyle(color: Color(0xFFFDE68A), fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: controller.isAuthBusy
                      ? null
                      : () async {
                          try {
                            await controller.quickStartSignIn();
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('云端连接成功，可开始远程控车')),
                              );
                            }
                          } catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('云端连接失败: $e')),
                              );
                            }
                          }
                        },
                  child: Text(controller.isAuthBusy ? '连接中...' : '一键连接'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: const Color(0xFF131822),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white10),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    vehicle?.displayName ?? '我的特斯拉',
                    style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0x263B82F6),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${tick.locked ? "已落锁" : "已解锁"} · ${tick.sentryMode ? "哨兵开启" : "哨兵关闭"}',
                      style: const TextStyle(color: Color(0xFF93C5FD), fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    '${tick.socPercent}%',
                    style: const TextStyle(color: Colors.white, fontSize: 44, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '${tick.ratedRangeKm} km',
                    style: const TextStyle(color: Colors.white60, fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _MiniStat(label: '车内 / 车外', value: '${tick.insideTempC}°C / ${tick.outsideTempC}°C'),
                  const SizedBox(width: 10),
                  _MiniStat(label: '充电上限', value: '${tick.chargeLimitSoc}%'),
                  const SizedBox(width: 10),
                  _MiniStat(label: '车机导航', value: controller.activeDestination?.name ?? '待命巡航'),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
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
                '今日 24 小时用车时间轴',
                style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  height: 20,
                  child: Row(
                    children: controller.timeline24h.map((seg) {
                      final span = (seg.endMs - seg.startMs).clamp(1, 1000000);
                      return Expanded(
                        flex: span,
                        child: Container(color: _timelineColor(seg.state)),
                      );
                    }).toList(),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                '蓝色: 行驶 · 绿色: 充电 · 灰蓝: 驻车 · 深色: 休眠',
                style: TextStyle(color: Colors.white54, fontSize: 11),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          '快捷远程控车',
          style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: controls.map((c) {
            return InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => _send(context, c.$3),
              child: Container(
                width: 156,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF131822),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.white10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(c.$4, color: const Color(0xFF60A5FA), size: 20),
                    const SizedBox(height: 6),
                    Text(c.$1, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(c.$2, style: const TextStyle(color: Colors.white54, fontSize: 11)),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;

  const _MiniStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.03),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(color: Colors.white54, fontSize: 11)),
            const SizedBox(height: 4),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }
}
