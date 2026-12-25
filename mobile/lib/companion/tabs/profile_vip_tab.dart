import 'package:material_ui/material_ui.dart';
import '../../models/cockpit_models.dart';
import '../../state/app_mode_controller.dart';

class ProfileVipTab extends StatefulWidget {
  final AppModeController controller;

  const ProfileVipTab({super.key, required this.controller});

  @override
  State<ProfileVipTab> createState() => _ProfileVipTabState();
}

class _ProfileVipTabState extends State<ProfileVipTab> {
  final TextEditingController _claimCodeCtrl = TextEditingController();

  @override
  void dispose() {
    _claimCodeCtrl.dispose();
    super.dispose();
  }

  Future<void> _generateCode() async {
    await widget.controller.generateSparePairingCode();
  }

  Future<void> _claimAsSparePhone() async {
    final code = _claimCodeCtrl.text.trim();
    if (code.length != 6) return;
    try {
      await widget.controller.claimSparePhonePairing(code);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('配对码核销失败: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ent = widget.controller.entitlement;
    final pairingCode = widget.controller.lastGeneratedPairingCode;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // 15-Day Trial & VIP Membership Card
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: const Color(0xFF131822),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0x55EAB308)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('VIP 会员与 15 天全功能试用',
                      style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: ent.cockpitNavAllowed ? const Color(0x33EAB308) : const Color(0x33EF4444),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      ent.status == 'TRIAL'
                          ? '15 天试用中 (剩 ${ent.daysRemaining} 天)'
                          : ent.status == 'VIP_ACTIVE'
                              ? 'VIP 生效中'
                              : '已到期 (车载导航已锁定)',
                      style: TextStyle(
                        color: ent.cockpitNavAllowed ? const Color(0xFFFDE047) : const Color(0xFFFCA5A5),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                '首次绑车自动享 15 天全功能 VIP 免费试用；到期后车载全屏同步导航锁定不可用，开通 VIP 立即恢复毫秒级导航同步。',
                style: TextStyle(color: Colors.white60, fontSize: 12),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  _VipPlanButton(
                    title: '月度 VIP',
                    price: '¥12 / 月',
                    onTap: () => widget.controller.purchaseVip('MONTHLY'),
                  ),
                  _VipPlanButton(
                    title: '季度 VIP',
                    price: '¥28 / 季',
                    onTap: () => widget.controller.purchaseVip('QUARTERLY'),
                  ),
                  _VipPlanButton(
                    title: '年度 VIP',
                    price: '¥98 / 年',
                    highlighted: true,
                    onTap: () => widget.controller.purchaseVip('YEARLY'),
                  ),
                  _VipPlanButton(
                    title: '终身 VIP',
                    price: '¥298 买断',
                    onTap: () => widget.controller.purchaseVip('LIFETIME'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // 6-Digit Spare Phone Pairing Card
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
              const Text('车载常驻备用机一键配对',
                  style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              const Text(
                '在本主力机生成 6 位配对码（5 分钟单次有效），在车内安卓或 iPhone 备用机输入即可锁定为 100% 全屏车道级导航专机。',
                style: TextStyle(color: Colors.white60, fontSize: 12),
              ),
              if (pairingCode != null) ...[
                const SizedBox(height: 12),
                Center(
                  child: Text(
                    pairingCode,
                    style: const TextStyle(
                      color: Color(0xFF60A5FA),
                      fontSize: 34,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 6,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _generateCode,
                  child: const Text('生成 6 位配对码'),
                ),
              ),
              const Divider(color: Colors.white12, height: 26),
              const Text('如果当前这台手机就是要留在车里的备用机：',
                  style: TextStyle(color: Colors.white70, fontSize: 12)),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _claimCodeCtrl,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: '输入 6 位配对码',
                        hintStyle: const TextStyle(color: Colors.white38),
                        isDense: true,
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: const BorderSide(color: Colors.white24),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: _claimAsSparePhone,
                    child: const Text('配对为专机'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () => widget.controller.setMode(DeviceAppMode.spareCockpit),
                icon: const Icon(Icons.navigation_outlined, size: 18),
                label: const Text('直接预览车载全屏导航专机模式'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Vehicle Connection Status, Coordinate Calibration & Unbind Card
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
              const Text(
                '车辆连接状态与导航坐标设置',
                style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0x2610B981),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  '特斯拉官方授权已连接 · 虚拟钥匙已配对',
                  style: TextStyle(
                    color: Color(0xFF6EE7B7),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Material(
                color: Colors.transparent,
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: (widget.controller.vehicle?.coordMode ?? 'auto_wgs84') == 'auto_wgs84',
                  activeThumbColor: const Color(0xFF3B82F6),
                  title: const Text(
                    '自动 WGS-84 → GCJ-02 坐标纠偏',
                    style: TextStyle(color: Colors.white, fontSize: 13),
                  ),
                  subtitle: const Text(
                    '关闭后将直通车机 GCJ-02 坐标',
                    style: TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  onChanged: (enabled) {
                    widget.controller.updateCoordMode(enabled ? 'auto_wgs84' : 'gcj02');
                  },
                ),
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFFCA5A5),
                    side: const BorderSide(color: Color(0x88EF4444)),
                  ),
                  onPressed: () async {
                    await widget.controller.unbindCurrentVehicle();
                  },
                  child: const Text('解绑当前车辆'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _VipPlanButton extends StatelessWidget {
  final String title;
  final String price;
  final bool highlighted;
  final VoidCallback onTap;

  const _VipPlanButton({
    required this.title,
    required this.price,
    this.highlighted = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        width: 148,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: highlighted ? const Color(0x333B82F6) : Colors.white.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: highlighted ? const Color(0xFF3B82F6) : Colors.white12,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(price, style: const TextStyle(color: Color(0xFFFDE047), fontSize: 13, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }
}
