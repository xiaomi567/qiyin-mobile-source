import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../core/guazi_tone.dart';
import '../../services/account_service.dart';
import '../../services/license_service.dart';
import '../../services/listen_time.dart';
import '../widgets/member_badge.dart';
import 'sponsor_page.dart';

/// 账号页：QQ 邮箱注册 / 登录、绑定状态、注册时间、陪伴天数。
/// 邮箱采用「只绑定不验证」策略，注册完成即视为已绑定。
class AccountPage extends StatefulWidget {
  const AccountPage({super.key});

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  final _email = TextEditingController();
  final _pwd = TextEditingController();
  final _nick = TextEditingController();

  bool _registerMode = true;
  bool _busy = false;
  String _err = '';

  @override
  void initState() {
    super.initState();
    final a = AccountService.instance;
    if (!a.loaded) a.load();
    if (a.loggedIn) _email.text = a.email;
  }

  @override
  void dispose() {
    _email.dispose();
    _pwd.dispose();
    _nick.dispose();
    super.dispose();
  }

  Future<void> _run(Future<String?> Function() fn) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _err = '';
    });
    final err = await fn();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (err != null) _err = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = MiuixTheme.of(context).colors;
    return Scaffold(
      backgroundColor: dark ? GuaziTone.darkBg : GuaziTone.lightBg,
      appBar: AppBar(
        backgroundColor: dark ? GuaziTone.darkBg : GuaziTone.lightBg,
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded, color: colors.onSurface),
        ),
        title: Text(
          '账号',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: AnimatedBuilder(
        animation: Listenable.merge([
          AccountService.instance,
          LicenseService.instance,
        ]),
        builder: (context, _) {
          final a = AccountService.instance;
          return ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              6,
              16,
              MediaQuery.paddingOf(context).bottom + 30,
            ),
            children: [
              if (a.loggedIn) _profile(a, dark) else _auth(dark),
              // 栖音赞助版入口：从设置页移到这里；已激活会员不再显示。
              if (!LicenseService.instance.premium) ...[
                const SizedBox(height: 14),
                _sponsorEntry(context, dark),
              ],
            ],
          );
        },
      ),
    );
  }


  /// 栖音赞助版入口（金色卡片）：只给未激活会员显示，
  /// 已激活的设备在账号页不再出现这个入口。
  Widget _sponsorEntry(BuildContext context, bool dark) {
    final lic = LicenseService.instance;
    final String sub = lic.expired
        ? '体验已到期 · 赞助后继续使用全部权益'
        : '一次赞助，永久解锁全部播放权益';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.lightImpact();
          Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const SponsorPage()),
          );
        },
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: dark
                  ? const [Color(0xFF2C2216), Color(0xFF1D1A1C)]
                  : const [Color(0xFFFFF7E6), Color(0xFFFFEECB)],
            ),
            border: Border.all(
              color: const Color(0xFFFFB020).withValues(alpha: 0.38),
              width: 1,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(13),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFFFFD36E), Color(0xFFFFA51F)],
                  ),
                ),
                child: const Icon(
                  Icons.workspace_premium_rounded,
                  size: 23,
                  color: Color(0xFF5A2A00),
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '栖音赞助版',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: dark
                            ? const Color(0xFFFFE3A8)
                            : const Color(0xFF8A5A00),
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.1,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: dark
                            ? Colors.white.withValues(alpha: 0.55)
                            : const Color(0xFF9A7B45),
                        fontSize: 11.5,
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  gradient: const LinearGradient(
                    colors: [Color(0xFFFFD36E), Color(0xFFFFA51F)],
                  ),
                ),
                child: const Text(
                  '去解锁',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF5A2A00),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- 已登录

  Widget _profile(AccountService a, bool dark) {
    final license = LicenseService.instance;
    final tier = license.tier;
    final premium = license.premium;
    final created = a.createdAt;
    final createdText = created == null
        ? '—'
        : '${created.year}-${created.month.toString().padLeft(2, '0')}-${created.day.toString().padLeft(2, '0')}';

    return Column(
      children: [
        _headCard(a, dark, premium),
        const SizedBox(height: 14),
        _memberCard(dark, tier: tier, premium: premium),
        const SizedBox(height: 14),
        _tileRow(dark, [
          ('注册时间', createdText),
          ('陪伴天数', '${a.companionDays} 天'),
          ('绑定邮箱', a.email.isEmpty ? '—' : a.email),
        ]),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          height: 46,
          child: TextButton(
            onPressed: () async {
              await AccountService.instance.logout();
              // 换账号后不能把上一个人的时长记到新账号名下
              await ListenTime.instance.reset();
              if (mounted) {
                setState(() {
                  _email.clear();
                  _pwd.clear();
                  _nick.clear();
                  _registerMode = false;
                });
              }
            },
            style: TextButton.styleFrom(
              backgroundColor: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(
                  color: GuaziTone.line(Theme.of(context).brightness),
                ),
              ),
            ),
            child: const Text(
              '退出登录',
              style: TextStyle(color: Color(0xFFF2555A), fontSize: 14),
            ),
          ),
        ),
      ],
    );
  }

  /// 头部：左侧头像（顶级会员带皇冠角标），右侧昵称 / 徽章 / 邮箱。
  Widget _headCard(AccountService a, bool dark, bool premium) {
    final colors = MiuixTheme.of(context).colors;
    final avatar = a.avatarUrl;
    final top = LicenseService.instance.tier == 'top';
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 18, 14, 18),
      decoration: BoxDecoration(
        color: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: GuaziTone.line(Theme.of(context).brightness)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.24 : 0.05),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 74,
                height: 74,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: dark
                      ? GuaziTone.darkContainer
                      : GuaziTone.lightContainer,
                  border: Border.all(
                    color: premium
                        ? const Color(0xFFD9A441).withValues(alpha: 0.85)
                        : Colors.transparent,
                    width: 1.6,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: avatar == null
                    ? Icon(
                        Icons.person_rounded,
                        size: 40,
                        color: colors.onSurfaceVariantSummary,
                      )
                    : Image.network(
                        avatar,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Icon(
                          Icons.person_rounded,
                          size: 40,
                          color: colors.onSurfaceVariantSummary,
                        ),
                      ),
              ),
              if (top)
                Positioned(
                  right: -3,
                  bottom: -3,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFFFFE9A8), Color(0xFFFFB020)],
                      ),
                      border: Border.all(
                        color: dark ? GuaziTone.darkCard : Colors.white,
                        width: 2,
                      ),
                    ),
                    child: const Icon(
                      Icons.workspace_premium_rounded,
                      size: 13,
                      color: Color(0xFF5A2A00),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        a.nick.isEmpty ? '未命名' : a.nick,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 21,
                          height: 1.15,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                    if (LicenseService.instance.member) ...[
                      const SizedBox(width: 7),
                      MemberBadge(tier: LicenseService.instance.tier),
                    ],
                  ],
                ),
                const SizedBox(height: 7),
                Text(
                  a.email.isEmpty ? '未绑定邮箱' : a.email,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 13,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 9),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: a.verified
                            ? const Color(0xFF2E9E6B).withValues(alpha: 0.13)
                            : const Color(0xFFFF8A3D).withValues(alpha: 0.13),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            a.verified
                                ? Icons.verified_rounded
                                : Icons.error_outline_rounded,
                            size: 11,
                            color: a.verified
                                ? const Color(0xFF2E9E6B)
                                : const Color(0xFFFF8A3D),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            a.verified ? '邮箱已绑定' : '邮箱未绑定',
                            style: TextStyle(
                              fontSize: 11,
                              height: 1.15,
                              fontWeight: FontWeight.w600,
                              color: a.verified
                                  ? const Color(0xFF2E9E6B)
                                  : const Color(0xFFFF8A3D),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '陪伴 ${a.companionDays} 天',
                      style: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_right_rounded,
            size: 20,
            color: colors.onSurfaceVariantSummary,
          ),
        ],
      ),
    );
  }

  /// 会员卡：金色渐变描边 + 同心弧水印，右上角「权益详情」。
  ///
  /// 版式借鉴常见的「黑金会员卡」，但视觉全部重画：
  /// 不用大星星水印（容易撞脸），改用三道同心弧 + 左上角双环徽记。
  Widget _memberCard(bool dark, {required String tier, required bool premium}) {
    final top = tier == 'top';
    final forever = tier == 'forever';
    // 免激活版本：不再显示「永久会员 / 顶级永久会员」身份字样，
    // 只保留中性的开通状态，权益本身不受影响。
    final title = !premium
        ? '未激活会员'
        : (top || forever ? '会员已开通' : '体验会员');
    final sub = !premium
        ? '激活后解锁全部音源与播放能力'
        : (top || forever ? '全部权益已解锁' : '有效期 · 体验中');
    final accent = premium
        ? (top ? const Color(0xFFE08B00) : const Color(0xFFC8952E))
        : (dark ? const Color(0xFF9A9AA0) : const Color(0xFF9AA0A6));
    final cardBg = premium
        ? (dark
              ? const [Color(0xFF2B2318), Color(0xFF1E1A13)]
              : const [Color(0xFFFFFBF1), Color(0xFFFDF3DF)])
        : (dark
              ? const [Color(0xFF202124), Color(0xFF1A1B1E)]
              : const [Color(0xFFFAFAFB), Color(0xFFF2F3F5)]);
    final titleColor = premium
        ? (dark ? const Color(0xFFF6D68C) : const Color(0xFF8A5A00))
        : (dark ? const Color(0xFFDDDDE2) : const Color(0xFF4C4F55));
    final bodyColor = dark ? const Color(0xFFB9B9C0) : const Color(0xFF7A7D84);

    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: Stack(
        children: [
          // 背景 + 水印
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: cardBg,
                ),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: accent.withValues(alpha: premium ? 0.42 : 0.28),
                  width: 1.1,
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _ArcWatermark(color: accent, strong: premium),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 14, 16),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: accent.withValues(alpha: 0.7),
                      width: 1.4,
                    ),
                  ),
                  child: Icon(
                    top
                        ? Icons.workspace_premium_rounded
                        : (premium
                              ? Icons.auto_awesome_rounded
                              : Icons.lock_outline_rounded),
                    size: 15,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        top ? '栖音 · 顶级会员' : '栖音会员',
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.2,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.4,
                          color: accent,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 19,
                          height: 1.15,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                          color: titleColor,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.2,
                          color: bodyColor,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(30),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const SponsorPage(),
                    ),
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(30),
                      gradient: premium
                          ? LinearGradient(
                              colors: [
                                accent.withValues(alpha: 0.16),
                                accent.withValues(alpha: 0.09),
                              ],
                            )
                          : null,
                      color: premium ? null : accent.withValues(alpha: 0.10),
                      border: Border.all(
                        color: accent.withValues(alpha: 0.32),
                        width: 0.9,
                      ),
                    ),
                    child: Text(
                      premium ? '权益详情' : '去激活',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tileRow(bool dark, List<(String, String)> rows) {
    final colors = MiuixTheme.of(context).colors;
    return Container(
      decoration: BoxDecoration(
        color: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: GuaziTone.line(Theme.of(context).brightness)),
      ),
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  Text(
                    rows[i].$1,
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 13,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    rows[i].$2,
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            if (i != rows.length - 1)
              Divider(
                height: 1,
                thickness: 1,
                color: GuaziTone.line(Theme.of(context).brightness),
              ),
          ],
        ],
      ),
    );
  }

  // -------------------------------------------------------------- 未登录

  Widget _auth(bool dark) {
    final colors = MiuixTheme.of(context).colors;
    return Column(
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(18, 22, 18, 22),
          decoration: BoxDecoration(
            color: dark ? GuaziTone.darkCard : GuaziTone.lightCard,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: GuaziTone.line(Theme.of(context).brightness),
            ),
          ),
          child: Column(
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF3B7BFF), Color(0xFF7C6CFF)],
                  ),
                ),
                child: const Icon(
                  Icons.person_rounded,
                  color: Colors.white,
                  size: 34,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                _registerMode ? '注册账号' : '登录账号',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '使用 QQ 邮箱注册，注册后即绑定该邮箱',
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 18),
              if (_registerMode) ...[
                _field(controller: _nick, hint: '昵称（可留空）', dark: dark),
                const SizedBox(height: 10),
              ],
              _field(
                controller: _email,
                hint: 'QQ 邮箱，如 123456@qq.com',
                dark: dark,
                keyboardType: TextInputType.emailAddress,
              ),
              const SizedBox(height: 10),
              _field(
                controller: _pwd,
                hint: '密码（至少 6 位）',
                dark: dark,
                obscure: true,
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: FilledButton(
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                          final a = AccountService.instance;
                          final err = _registerMode
                              ? await a.register(
                                  email: _email.text.trim(),
                                  password: _pwd.text,
                                  nick: _nick.text.trim(),
                                )
                              : await a.login(
                                  email: _email.text.trim(),
                                  password: _pwd.text,
                                );
                          // 登录成功后立即按「账号」维度重新校验会员：
                          // 同一账号在任何设备登录都直接沿用已绑定的卡密，
                          // 不用再解绑、重新输一次激活码。
                          if (err == null) {
                            unawaited(
                              LicenseService.instance.check(silent: true),
                            );
                          }
                          return err;
                        }),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF3B7BFF),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(13),
                    ),
                  ),
                  child: Text(
                    _busy ? '请稍候…' : (_registerMode ? '注册' : '登录'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              if (_err.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  _err,
                  style: const TextStyle(
                    color: Color(0xFFF2555A),
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 6),
              TextButton(
                onPressed: () => setState(() {
                  _registerMode = !_registerMode;
                  _err = '';
                }),
                child: Text(
                  _registerMode ? '已有账号？去登录' : '还没有账号？去注册',
                  style: const TextStyle(
                    color: Color(0xFF3B7BFF),
                    fontSize: 12.5,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Text(
          '注册即表示同意仅将邮箱用于账号识别与头像展示。',
          style: TextStyle(
            color: colors.onSurfaceVariantSummary.withValues(alpha: 0.8),
            fontSize: 11,
          ),
        ),
      ],
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String hint,
    required bool dark,
    bool obscure = false,
    TextInputType? keyboardType,
  }) {
    final colors = MiuixTheme.of(context).colors;
    return TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: keyboardType,
      inputFormatters: keyboardType == TextInputType.number
          ? [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(6),
            ]
          : null,
      style: TextStyle(color: colors.onSurface, fontSize: 14),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(
          color: colors.onSurfaceVariantSummary,
          fontSize: 13,
        ),
        filled: true,
        fillColor: dark ? GuaziTone.darkContainer : GuaziTone.lightContainer,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 13,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}

/// 会员卡背景水印：三道同心弧 + 一点柔光，替代常见的星形水印。
class _ArcWatermark extends CustomPainter {
  const _ArcWatermark({required this.color, required this.strong});

  final Color color;
  final bool strong;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true
      ..strokeWidth = 1.1;
    final center = Offset(size.width * 0.92, size.height * 0.96);
    for (var i = 0; i < 3; i++) {
      paint.color = color.withValues(alpha: (strong ? 0.16 : 0.10) - i * 0.03);
      canvas.drawCircle(center, size.height * (0.62 + i * 0.30), paint);
    }
    // 右上角柔光
    final glow = Paint()
      ..shader =
          RadialGradient(
            colors: [
              color.withValues(alpha: strong ? 0.13 : 0.07),
              color.withValues(alpha: 0),
            ],
          ).createShader(
            Rect.fromCircle(
              center: Offset(size.width * 0.86, size.height * 0.12),
              radius: size.width * 0.42,
            ),
          );
    canvas.drawCircle(
      Offset(size.width * 0.86, size.height * 0.12),
      size.width * 0.42,
      glow,
    );
  }

  @override
  bool shouldRepaint(_ArcWatermark oldDelegate) =>
      oldDelegate.color != color || oldDelegate.strong != strong;
}
