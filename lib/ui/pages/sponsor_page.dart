import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/guazi_tone.dart';
import '../../services/license_service.dart';
import '../widgets/activate_success.dart';
import '../widgets/member_badge.dart';
import '../widgets/page_bg.dart';
import 'sponsor_shop_page.dart';

/// 赞助版解锁页：设置页「参加解锁赞助版」入口进入。
///
/// 结构：金色主视觉 → 立即赞助（App 内嵌赞助页）→ 兑换码激活 → 七项权益
/// → 免费试用一天 → 为什么需要赞助支持。
///
/// 「立即赞助」不再唤起系统浏览器，而是 push 一个内嵌 WebView 页：两档
/// 永久赞助商品、赞赏码、支付登记与「加 QQ 领取激活卡密」引导全在软件内
/// 完成，赞赏码还能直接存相册供扫码。
class SponsorPage extends StatefulWidget {
  const SponsorPage({super.key});

  @override
  State<SponsorPage> createState() => _SponsorPageState();
}

class _SponsorPageState extends State<SponsorPage> {
  final _codeCtrl = TextEditingController();
  bool _busy = false;
  String? _error;

  static const List<_Benefit> _benefits = <_Benefit>[
    _Benefit(
      no: '01',
      title: '六大播放页皮肤',
      desc: '六套完整播放界面，流光、玻璃、极简随心换，每天都是新播放器',
      icon: Icons.palette_rounded,
      tint: Color(0xFFFF7A59),
    ),
    _Benefit(
      no: '02',
      title: '四大横屏播放皮肤',
      desc: '横屏专属版式，平板横放、车机大屏都好看，大屏观感更沉浸',
      icon: Icons.crop_landscape_rounded,
      tint: Color(0xFF3B82F6),
    ),
    _Benefit(
      no: '03',
      title: '歌单云同步',
      desc: '收藏、歌单、播放进度跨设备实时同步，换手机也不丢歌',
      icon: Icons.cloud_sync_rounded,
      tint: Color(0xFF22B07D),
    ),
    _Benefit(
      no: '04',
      title: '调音 Pro',
      desc: '十段均衡器与专业音效链，低频更沉、人声更近，调出你的声音',
      icon: Icons.graphic_eq_rounded,
      tint: Color(0xFF9B6BFF),
    ),
    _Benefit(
      no: '05',
      title: '音频输出',
      desc: 'USB、蓝牙、车机多路输出，接什么设备都能稳稳推流',
      icon: Icons.speaker_rounded,
      tint: Color(0xFFFF6900),
    ),
    _Benefit(
      no: '06',
      title: '云盘歌单',
      desc: '云端曲库一键接入，想听的歌随时进歌单、随时开播',
      icon: Icons.cloud_queue_rounded,
      tint: Color(0xFF0EA5E9),
    ),
    _Benefit(
      no: '07',
      title: '网盘歌单',
      desc: '挂载网盘音乐当本地曲库，海量文件秒变可搜索的歌单',
      icon: Icons.folder_special_rounded,
      tint: Color(0xFFE0A11B),
    ),
  ];

  @override
  void dispose() {
    _codeCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg, {int seconds = 3}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: Duration(seconds: seconds)),
    );
  }

  /// 打开 App 内嵌的赞助商品页，不跳系统浏览器。
  Future<void> _openSponsor() async {
    HapticFeedback.mediumImpact();
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const SponsorShopPage()),
    );
  }

  Future<void> _activate() async {
    final text = _codeCtrl.text.trim();
    if (text.isEmpty) {
      setState(() => _error = '请输入兑换码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    // 走服务端校验：后台可见激活记录、可自动备注、到期可续
    final ok = await LicenseService.instance.activate(text);
    if (!mounted) return;
    if (ok) {
      _codeCtrl.clear();
      setState(() => _busy = false);
      await showActivateSuccess(context);
      return;
    }
    setState(() {
      _busy = false;
      _error = LicenseService.instance.error ?? '激活失败，请核对兑换码';
    });
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(
            Icons.arrow_back_rounded,
            color: colors.onSurface,
          ),
        ),
        title: Text(
          '赞助版',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        centerTitle: true,
      ),
      body: AnimatedBuilder(
        animation: LicenseService.instance,
        builder: (context, _) {
          final lic = LicenseService.instance;
          return ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              4,
              16,
              MediaQuery.paddingOf(context).bottom + 36,
            ),
            children: [
              _hero(dark, lic),
              const SizedBox(height: 14),
              _sponsorButton(),
              const SizedBox(height: 12),
              _redeemCard(dark, lic),
              const SizedBox(height: 20),
              _benefitsHeader(dark),
              const SizedBox(height: 10),
              for (final b in _benefits) ...[
                _benefitTile(dark, b),
                const SizedBox(height: 8),
              ],
              const SizedBox(height: 22),
              _whyCard(dark),
              const SizedBox(height: 18),
              Center(
                child: Text(
                  '栖音音乐 · 一个人做的播放器',
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.onSurfaceVariant.withValues(alpha: 0.55),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------ 主视觉

  Widget _hero(bool dark, LicenseService lic) {
    final activated = lic.premium;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(22, 24, 22, 22),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1B1B2B), Color(0xFF241A12), Color(0xFF3A2408)],
          stops: [0, 0.55, 1],
        ),
        border: Border.all(
          color: const Color(0xFFFFC24D).withValues(alpha: 0.35),
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFFFFB020).withValues(alpha: 0.14),
            blurRadius: 26,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Stack(
        children: [
          // 右上角光晕
          Positioned(
            top: -46,
            right: -40,
            child: Container(
              width: 150,
              height: 150,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    const Color(0xFFFFC24D).withValues(alpha: 0.30),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      gradient: const LinearGradient(
                        colors: [Color(0xFFFFE1A0), Color(0xFFFFB020)],
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.workspace_premium_rounded,
                          size: 12,
                          color: Color(0xFF5A2A00),
                        ),
                        SizedBox(width: 4),
                        Text(
                          'PRO',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.8,
                            color: Color(0xFF5A2A00),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  if (activated)
                    MemberBadge(tier: lic.tier)
                  else
                    Text(
                      '未解锁',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.white.withValues(alpha: 0.5),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              const Text(
                '栖音赞助版',
                style: TextStyle(
                  fontSize: 30,
                  height: 1.12,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.5,
                  color: Color(0xFFFFF4DC),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                '一次赞助，解锁全部播放权益',
                style: TextStyle(
                  fontSize: 14,
                  height: 1.4,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFFFFD98A).withValues(alpha: 0.95),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '高级播放界面 · 横屏专属皮肤 · 歌单云同步 · 专业调音，'
                '把栖音变成一台真正属于你的播放器。',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.65,
                  color: Colors.white.withValues(alpha: 0.62),
                ),
              ),
              const SizedBox(height: 6),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sponsorButton() {
    return SizedBox(
      height: 52,
      width: double.infinity,
      child: Material(
        borderRadius: BorderRadius.circular(16),
        color: Colors.transparent,
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            gradient: const LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [Color(0xFFFFD36E), Color(0xFFFFA51F)],
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFFFA51F).withValues(alpha: 0.35),
                blurRadius: 18,
                offset: const Offset(0, 7),
              ),
            ],
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: _openSponsor,
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.rocket_launch_rounded,
                    size: 19, color: Color(0xFF4A2A00)),
                SizedBox(width: 8),
                Text(
                  '立即赞助',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1,
                    color: Color(0xFF4A2A00),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------- 兑换码

  Widget _redeemCard(bool dark, LicenseService lic) {
    final colors = Theme.of(context).colorScheme;
    final card = dark ? GuaziTone.darkCard : GuaziTone.lightCard;
    final line = GuaziTone.line(Theme.of(context).brightness);
    if (lic.premium) {
      return Container(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        decoration: BoxDecoration(
          color: card,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: line),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF2E9E6B).withValues(alpha: 0.14),
              ),
              child: const Icon(Icons.verified_rounded,
                  size: 20, color: Color(0xFF2E9E6B)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '已激活',
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '全部播放权益已解锁，感谢你的支持',
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.vpn_key_rounded,
                  size: 17, color: colors.primary),
              const SizedBox(width: 7),
              Text(
                '已赞助？输入兑换码',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '兑换码在管理后台生成，一码一机，输入后立即激活',
            style: TextStyle(
              color: colors.onSurfaceVariant,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _codeCtrl,
                  enabled: !_busy,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(24),
                  ],
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 14,
                    letterSpacing: 1.2,
                  ),
                  decoration: InputDecoration(
                    hintText: '输入卡密 / 兑换码',
                    hintStyle: TextStyle(
                      color: colors.onSurfaceVariant.withValues(alpha: 0.7),
                      fontSize: 12.5,
                      letterSpacing: 0,
                    ),
                    filled: true,
                    fillColor: dark
                        ? GuaziTone.darkContainer
                        : GuaziTone.lightContainer,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onSubmitted: (_) => _activate(),
                ),
              ),
              const SizedBox(width: 9),
              SizedBox(
                height: 45,
                child: FilledButton(
                  onPressed: _busy ? null : _activate,
                  style: FilledButton.styleFrom(
                    backgroundColor: colors.primary,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          '立即激活',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                ),
              ),
            ],
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: const TextStyle(color: Color(0xFFE0353A), fontSize: 11.5),
            ),
          ],
        ],
      ),
    );
  }

  // ------------------------------------------------------------ 权益

  Widget _benefitsHeader(bool dark) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 3,
              height: 15,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(2),
                gradient: const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFFFFD36E), Color(0xFFFFA51F)],
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '赞助解锁全部权益',
              style: TextStyle(
                color: colors.onSurface,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.only(left: 11),
          child: Text(
            '播放皮肤 · 专业调音 · 云盘曲库等 7 项专属特权',
            style: TextStyle(
              color: colors.onSurfaceVariant,
              fontSize: 11.5,
            ),
          ),
        ),
      ],
    );
  }

  Widget _benefitTile(bool dark, _Benefit b) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      decoration: BoxDecoration(
        color: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: GuaziTone.line(Theme.of(context).brightness)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  b.tint.withValues(alpha: 0.20),
                  b.tint.withValues(alpha: 0.08),
                ],
              ),
              border: Border.all(color: b.tint.withValues(alpha: 0.22)),
            ),
            child: Icon(b.icon, size: 19, color: b.tint),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      b.no,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                        color: b.tint.withValues(alpha: 0.85),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        b.title,
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  b.desc,
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 11.5,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------ 为什么赞助

  Widget _whyCard(bool dark) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        color: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
        border: Border.all(color: GuaziTone.line(Theme.of(context).brightness)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '为什么需要赞助支持？',
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 7),
          Text(
            '栖音是一个人独立开发的项目：没有广告、没有开屏，'
            '服务器和音源接口每个月都在花钱。每一份支持，都是更新、'
            '优化和打磨功能的 power。',
            style: TextStyle(
              color: colors.onSurfaceVariant,
              fontSize: 12,
              height: 1.7,
            ),
          ),
          const SizedBox(height: 14),
          const _WhyRow(
            icon: Icons.dns_rounded,
            title: '服务器与带宽',
            desc: '音源网关、歌单同步、账号服务要 7×24 小时在线',
          ),
          const _WhyRow(
            icon: Icons.auto_fix_high_rounded,
            title: '开发与适配成本',
            desc: '持续适配新系统、新车机、新机型，让每台设备都跑得稳',
          ),
          const _WhyRow(
            icon: Icons.favorite_rounded,
            title: '时间与精力',
            desc: '从写代码到回消息，全部由一个人完成',
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              gradient: LinearGradient(
                colors: [
                  const Color(0xFFFFB020).withValues(alpha: 0.12),
                  const Color(0xFFFFB020).withValues(alpha: 0.04),
                ],
              ),
            ),
            child: const Text(
              '感谢每一份支持，你的鼓励就是持续更新的动力。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFFB47A17),
              ),
            ),
          ),
        ],
      ),
    );
  }

}

class _Benefit {
  const _Benefit({
    required this.no,
    required this.title,
    required this.desc,
    required this.icon,
    required this.tint,
  });

  final String no;
  final String title;
  final String desc;
  final IconData icon;
  final Color tint;
}

class _WhyRow extends StatelessWidget {
  const _WhyRow({
    required this.icon,
    required this.title,
    required this.desc,
  });

  final IconData icon;
  final String title;
  final String desc;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: const Color(0xFFFFB020).withValues(alpha: 0.12),
            ),
            child: Icon(icon, size: 14, color: const Color(0xFFB47A17)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  desc,
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 11.5,
                    height: 1.45,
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
