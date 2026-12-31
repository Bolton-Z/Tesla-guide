import 'package:material_ui/material_ui.dart';
import '../../cockpit/amap_lane_navi_bridge.dart';
import '../../models/cockpit_models.dart';
import '../../state/app_mode_controller.dart';

class ProfileVipTab extends StatefulWidget {
  final AppModeController controller;
  final AmapLaneNaviBridge? amapBridge;

  const ProfileVipTab({
    super.key,
    required this.controller,
    this.amapBridge,
  });

  @override
  State<ProfileVipTab> createState() => _ProfileVipTabState();
}

class _ProfileVipTabState extends State<ProfileVipTab> {
  final TextEditingController _claimCodeCtrl = TextEditingController();
  final TextEditingController _emailCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();
  bool _showEmailForm = false;

  AmapLaneNaviBridge get _bridge => widget.amapBridge ?? AmapLaneNaviBridge();

  @override
  void dispose() {
    _claimCodeCtrl.dispose();
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
    );
  }

  Future<void> _quickStart() async {
    try {
      await widget.controller.quickStartSignIn();
      _snack('已自动连接云端并开启 15 天全功能试用');
    } catch (e) {
      _snack('连接云端失败: $e');
    }
  }

  Future<void> _submitEmailAuth({required bool isSignUp}) async {
    final email = _emailCtrl.text.trim();
    final password = _passwordCtrl.text;
    if (email.isEmpty || !email.contains('@')) {
      _snack('请输入正确的邮箱地址');
      return;
    }
    if (password.length < 6) {
      _snack('密码长度至少 6 位');
      return;
    }
    try {
      if (isSignUp) {
        await widget.controller.signUpWithEmail(email: email, password: password);
        _snack('邮箱注册并登录成功');
      } else {
        await widget.controller.signInWithEmail(email: email, password: password);
        _snack('邮箱登录成功，已同步车辆数据');
      }
      if (mounted) {
        setState(() => _showEmailForm = false);
      }
    } catch (e) {
      _snack('${isSignUp ? "注册" : "登录"}失败: $e');
    }
  }

  Future<void> _signOut() async {
    try {
      await widget.controller.signOut();
      _snack('已退出当前账号');
    } catch (e) {
      _snack('退出失败: $e');
    }
  }

  Future<void> _purchaseVip(String plan) async {
    try {
      await widget.controller.purchaseVip(plan);
      _snack('VIP 权益已刷新生效');
    } catch (e) {
      _snack('开通 VIP 失败，请先连接云端账号: $e');
    }
  }

  Future<void> _generateCode() async {
    try {
      final code = await widget.controller.generateSparePairingCode();
      _snack('已生成 6 位配对码：$code（5 分钟内有效）');
    } catch (e) {
      _snack('生成配对码失败: $e');
    }
  }

  Future<void> _claimAsSparePhone() async {
    final code = _claimCodeCtrl.text.trim();
    if (code.length != 6) {
      _snack('请输入完整的 6 位数字配对码');
      return;
    }
    try {
      await widget.controller.claimSparePhonePairing(code);
      _snack('已核销配对码并切换为车载导航专机');
    } catch (e) {
      _snack('配对码核销失败: $e');
    }
  }

  Future<void> _updateCoordMode(bool enabled) async {
    try {
      await widget.controller.updateCoordMode(enabled ? 'auto_wgs84' : 'gcj02');
      _snack(enabled ? '已开启自动 WGS-84 → GCJ-02 坐标纠偏' : '已切换为直通 GCJ-02 坐标');
    } catch (e) {
      _snack('更新坐标设置失败: $e');
    }
  }

  Future<void> _unbindVehicle() async {
    try {
      await widget.controller.unbindCurrentVehicle();
      _snack('已解绑当前车辆');
    } catch (e) {
      _snack('解绑车辆失败: $e');
    }
  }

  Future<void> _openExternal(String url, String label) async {
    try {
      await _bridge.openExternalUrl(url);
      _snack('正在打开$label...');
    } catch (e) {
      _snack('打开 $label 失败: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final ent = widget.controller.entitlement;
    final pairingCode = widget.controller.lastGeneratedPairingCode;
    final signedIn = widget.controller.isSignedIn;
    final oauthUrl = widget.controller.teslaOAuthUrl ??
        '${widget.controller.apiClient.baseUrl}/';
    final virtualKeyUrl = widget.controller.teslaVirtualKeyUrl ??
        'https://tesla.cn/_ak/twanjia-cockpit.cloud.run';

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
        // Cloud Account Management Card
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: const Color(0xFF131822),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: signedIn ? const Color(0x5510B981) : const Color(0x55F59E0B),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    '云端账号与同步会话',
                    style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: signedIn ? const Color(0x2610B981) : const Color(0x26F59E0B),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      signedIn ? '已连接云端' : '未登录',
                      style: TextStyle(
                        color: signedIn ? const Color(0xFF6EE7B7) : const Color(0xFFFCD34D),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                signedIn
                    ? (widget.controller.userEmail != null && widget.controller.userEmail!.isNotEmpty
                        ? '当前账号：${widget.controller.userEmail}'
                        : '当前账号：快速体验账号 (已自动登录，可随时升级为邮箱账号)')
                    : '无需外部代理，点击下方按钮通过专属通道直连云端，解锁配对码、远程控车与分时电价同步。',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
              if (widget.controller.authError != null) ...[
                const SizedBox(height: 6),
                Text(
                  '提示：${widget.controller.authError}',
                  style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 11),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!signedIn)
                    ElevatedButton.icon(
                      onPressed: widget.controller.isAuthBusy ? null : _quickStart,
                      icon: const Icon(Icons.bolt, size: 16),
                      label: Text(widget.controller.isAuthBusy ? '正在连接...' : '一键连接云端'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _showEmailForm = !_showEmailForm),
                    icon: const Icon(Icons.mail_outline, size: 16),
                    label: Text(_showEmailForm ? '收起邮箱表单' : '邮箱登录 / 注册'),
                  ),
                  if (signedIn)
                    TextButton.icon(
                      onPressed: _signOut,
                      icon: const Icon(Icons.logout, size: 16, color: Color(0xFFFCA5A5)),
                      label: const Text('退出登录', style: TextStyle(color: Color(0xFFFCA5A5))),
                    ),
                ],
              ),
              if (_showEmailForm) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: '邮箱地址（如 owner@example.com）',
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
                const SizedBox(height: 8),
                TextField(
                  controller: _passwordCtrl,
                  obscureText: true,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: '密码（至少 6 位）',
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
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton(
                        onPressed: widget.controller.isAuthBusy
                            ? null
                            : () => _submitEmailAuth(isSignUp: false),
                        child: const Text('邮箱登录'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: widget.controller.isAuthBusy
                            ? null
                            : () => _submitEmailAuth(isSignUp: true),
                        child: const Text('注册新账号'),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),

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
                    onTap: () => _purchaseVip('MONTHLY'),
                  ),
                  _VipPlanButton(
                    title: '季度 VIP',
                    price: '¥28 / 季',
                    onTap: () => _purchaseVip('QUARTERLY'),
                  ),
                  _VipPlanButton(
                    title: '年度 VIP',
                    price: '¥98 / 年',
                    highlighted: true,
                    onTap: () => _purchaseVip('YEARLY'),
                  ),
                  _VipPlanButton(
                    title: '终身 VIP',
                    price: '¥298 买断',
                    onTap: () => _purchaseVip('LIFETIME'),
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
                label: const Text('直接进入车载全屏导航专机模式'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Vehicle Connection Status, Tesla OAuth/Virtual Key & Coordinate Calibration Card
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
                '特斯拉授权与导航坐标设置',
                style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0x2610B981),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  (widget.controller.vehicle?.teslaAuthorized ?? false)
                      ? '特斯拉官方授权已连接 · 虚拟钥匙已配对'
                      : '待完成特斯拉官方授权与虚拟钥匙配对',
                  style: const TextStyle(
                    color: Color(0xFF6EE7B7),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _openExternal(oauthUrl, '特斯拉官方授权'),
                      icon: const Icon(Icons.verified_user_outlined, size: 16),
                      label: const Text('特斯拉授权'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _openExternal(virtualKeyUrl, '特斯拉虚拟钥匙'),
                      icon: const Icon(Icons.vpn_key_outlined, size: 16),
                      label: const Text('虚拟钥匙配对'),
                    ),
                  ),
                ],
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
                  onChanged: _updateCoordMode,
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
                  onPressed: _unbindVehicle,
                  child: const Text('解绑当前车辆'),
                ),
              ),
            ],
          ),
        ),
      ],
      ),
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
