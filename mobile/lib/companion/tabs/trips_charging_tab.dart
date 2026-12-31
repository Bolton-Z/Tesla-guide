import 'package:material_ui/material_ui.dart';
import '../../state/app_mode_controller.dart';

class TripsChargingTab extends StatefulWidget {
  final AppModeController controller;

  const TripsChargingTab({super.key, required this.controller});

  @override
  State<TripsChargingTab> createState() => _TripsChargingTabState();
}

class _TripsChargingTabState extends State<TripsChargingTab> {
  late final TextEditingController _peakCtrl;
  late final TextEditingController _flatCtrl;
  late final TextEditingController _valleyCtrl;

  @override
  void initState() {
    super.initState();
    _peakCtrl = TextEditingController(text: widget.controller.peakTariff.toStringAsFixed(2));
    _flatCtrl = TextEditingController(text: widget.controller.flatTariff.toStringAsFixed(2));
    _valleyCtrl = TextEditingController(text: widget.controller.valleyTariff.toStringAsFixed(2));
  }

  @override
  void dispose() {
    _peakCtrl.dispose();
    _flatCtrl.dispose();
    _valleyCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveTariff() async {
    final peak = double.tryParse(_peakCtrl.text) ?? 1.08;
    final flat = double.tryParse(_flatCtrl.text) ?? 0.68;
    final valley = double.tryParse(_valleyCtrl.text) ?? 0.32;
    try {
      await widget.controller.saveTariffSettings(peak: peak, flat: flat, valley: valley);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('分时电价配置已保存')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存分时电价失败: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalKm = widget.controller.trips.fold<double>(0, (sum, t) => sum + t.distanceKm);
    final totalCost = widget.controller.chargingSessions.fold<double>(0, (sum, c) => sum + c.calculatedCost);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xFF131822),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white10),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              Column(
                children: [
                  const Text('周期累计里程', style: TextStyle(color: Colors.white54, fontSize: 12)),
                  const SizedBox(height: 4),
                  Text('${totalKm.toStringAsFixed(1)} km',
                      style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
                ],
              ),
              Column(
                children: [
                  const Text('周期充电花费', style: TextStyle(color: Colors.white54, fontSize: 12)),
                  const SizedBox(height: 4),
                  Text('¥${totalCost.toStringAsFixed(2)}',
                      style: const TextStyle(color: Color(0xFF34D399), fontSize: 20, fontWeight: FontWeight.w800)),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const Text('行程与动能回收记录', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        ...widget.controller.trips.map(
          (t) => Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF131822),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('→ ${t.endAddress}',
                        style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
                    Text('${t.distanceKm} km',
                        style: const TextStyle(color: Color(0xFF60A5FA), fontSize: 15, fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '净耗电 ${t.energyUsedKwh} kWh · 能耗 ${t.efficiencyWhPerKm} Wh/km · 动能回收 ${t.regenEnergyKwh} kWh (${t.regenRatioPercent}%) · 极速 ${t.maxSpeedKmh} km/h',
                  style: const TextStyle(color: Colors.white60, fontSize: 12),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        const Text('峰谷分时电价与充电账单', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF131822),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white10),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(child: _PriceField(label: '峰时(元/度)', controller: _peakCtrl)),
                  const SizedBox(width: 8),
                  Expanded(child: _PriceField(label: '平时(元/度)', controller: _flatCtrl)),
                  const SizedBox(width: 8),
                  Expanded(child: _PriceField(label: '谷时(元/度)', controller: _valleyCtrl)),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _saveTariff,
                  child: const Text('保存分时电价'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        ...widget.controller.chargingSessions.map(
          (c) => Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF131822),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white10),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${c.chargerType} 充电 +${c.energyAddedKwh} kWh',
                        style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Text('电量 ${c.startSocPercent}% → ${c.endSocPercent}% · 峰值 ${c.peakPowerKw} kW',
                        style: const TextStyle(color: Colors.white54, fontSize: 12)),
                  ],
                ),
                Text('¥${c.calculatedCost.toStringAsFixed(2)}',
                    style: const TextStyle(color: Color(0xFF34D399), fontSize: 16, fontWeight: FontWeight.w800)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _PriceField extends StatelessWidget {
  final String label;
  final TextEditingController controller;

  const _PriceField({required this.label, required this.controller});

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      style: const TextStyle(color: Colors.white, fontSize: 13),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(color: Colors.white54, fontSize: 11),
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
    );
  }
}
