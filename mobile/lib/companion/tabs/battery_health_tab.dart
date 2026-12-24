import 'package:material_ui/material_ui.dart';
import '../../models/cockpit_models.dart';
import '../../state/app_mode_controller.dart';

class BatteryHealthTab extends StatelessWidget {
  final AppModeController controller;

  const BatteryHealthTab({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final points = controller.batterySnapshots;
    final latest = points.isNotEmpty
        ? points.last
        : const BatterySohPoint(
            sohPercent: 97.5,
            nominalFullPackKwh: 64.35,
            originalPackKwh: 66.0,
            equivalentCycles: 47.3,
            odometerKm: 18420,
          );

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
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
              const Text('当前电池健康度 (SOH)', style: TextStyle(color: Colors.white60, fontSize: 13)),
              const SizedBox(height: 6),
              Text(
                '${latest.sohPercent.toStringAsFixed(1)}%',
                style: const TextStyle(color: Color(0xFF10B981), fontSize: 42, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  _MetricTile(label: '当前满电容量', value: '${latest.nominalFullPackKwh.toStringAsFixed(2)} kWh'),
                  const SizedBox(width: 10),
                  _MetricTile(label: '新车出厂容量', value: '${latest.originalPackKwh.toStringAsFixed(1)} kWh'),
                  const SizedBox(width: 10),
                  _MetricTile(label: '等效循环次数', value: '${latest.equivalentCycles.toStringAsFixed(1)} 次'),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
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
              const Text('健康度历史衰减趋势曲线', style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
              const SizedBox(height: 14),
              SizedBox(
                height: 150,
                width: double.infinity,
                child: CustomPaint(
                  painter: _SohChartPainter(points: points),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _MetricTile extends StatelessWidget {
  final String label;
  final String value;

  const _MetricTile({required this.label, required this.value});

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
            Text(value, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }
}

class _SohChartPainter extends CustomPainter {
  final List<BatterySohPoint> points;

  _SohChartPainter({required this.points});

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = Colors.white12
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, size.height * 0.2), Offset(size.width, size.height * 0.2), gridPaint);
    canvas.drawLine(Offset(0, size.height * 0.8), Offset(size.width, size.height * 0.8), gridPaint);

    if (points.isEmpty) return;
    final linePaint = Paint()
      ..color = const Color(0xFF10B981)
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke;

    final path = Path();
    for (var i = 0; i < points.length; i++) {
      final x = points.length == 1 ? size.width / 2 : (i / (points.length - 1)) * size.width;
      final normalized = ((points[i].sohPercent - 85.0) / 15.0).clamp(0.0, 1.0);
      final y = size.height - (normalized * (size.height * 0.75) + size.height * 0.1);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(path, linePaint);
  }

  @override
  bool shouldRepaint(covariant _SohChartPainter oldDelegate) => oldDelegate.points != points;
}
