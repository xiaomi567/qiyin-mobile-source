import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart';

import '../core/exception_reporter.dart';
import '../services/log_service.dart';

/// 安装包自检 + 解锁门。
///
/// 软件被 MT 管理器 / 逆向工具「二次打包 + 重签名」后，安装包签名指纹会变，
/// 这时启动不再直接进主界面，而是先要输入解锁密码，验证通过才放行。
///
/// v3 加固（抵御 MT 篡改 / 抓包 / 注入）：
///  · **挑战应答**：每次自检带随机 nonce，原生用「真实签名 + nonce」算
///    HASH 返回，Dart 侧用官方签名独立复算比对。只把校验函数改成恒
///    `ok=true` 的破解方式答不出正确 token，一样被判篡改 —— 提高改 smali
///    的门槛，正常用户零感知。
///  · **环境信号**：代理 / VPN / Frida / Xposed / 抓包 App / ptrace 等只
///    上报到日志与遥测，**绝不拦截启动**，避免误伤开 VPN、装 Magisk 却
///    没针对本 App 的正常用户。
///  · 硬拦截只保留确定性证据：签名不符 / debuggable / 挂调试器。
///
/// 说明：这只提高逆向门槛（重打包、改 smali、挂调试器都会被拦），
/// 不是不可破解的加密——真要彻底挡住需要商业加固壳，成本会更高。
class AppGuard {
  AppGuard._();

  static const MethodChannel _channel = MethodChannel(
    'com.miumusic.miu_music/native',
  );

  /// 解锁密码的 SHA-256：包里只留哈希，不出现明文。
  static const String _passHash =
      '9906d9da59fb551b59824eddb1c36dff0fd8d8d7e32de828bbb27f7a926301fe';

  /// 官方签名证书 SHA-256（用于独立复算挑战应答，与原生侧同一份）。
  static const String _officialSigning =
      '929a56a8d084adfa99751d22b0025f76d18dcd959c7e7f739cd0b6d9a509f376';

  /// 最近一次自检发现的软风险信号（仅展示 / 上报，不拦截）。
  static List<String> lastRisks = const <String>[];

  static final Random _rng = Random.secure();

  /// 返回空列表 = 安装包正常；有内容 = 说明被改过（原因仅用于排查）。
  static Future<List<String>> check() async {
    try {
      // 每次生成随机 nonce：防止把上一次的应答录下来重放。
      final nonce =
          '${DateTime.now().microsecondsSinceEpoch}_${_rng.nextInt(1 << 31)}';
      final r = await _channel.invokeMapMethod<String, dynamic>(
        'appIntegrity',
        <String, dynamic>{'nonce': nonce},
      );
      if (r == null) return const <String>[];

      // 软风险信号：只记录 / 上报，不参与拦截判定。
      final risks = ((r['risks'] as List?) ?? const <dynamic>[])
          .map((e) => '$e')
          .toList(growable: false);
      lastRisks = risks;
      if (risks.isNotEmpty) {
        unawaited(() async {
          try {
            LogService.instance.write(
              'info',
              '[加固] 检测到环境信号：${risks.join(', ')}（仅记录，不影响使用）',
            );
          } catch (_) {}
          try {
            ExceptionReporter.instance.report(
              'other',
              '完整性·环境信号：${risks.join(', ')}',
              extra: 'pkg=${r['package'] ?? ''}',
            );
          } catch (_) {}
        }());
      }

      final out = <String>[];
      final list = (r['reasons'] as List?) ?? const <dynamic>[];
      out.addAll(list.map((e) => '$e'));

      // 挑战应答：原生返回的 token 必须与官方签名 + 本次 nonce 独立复算一致。
      // 老版本原生没有 token 字段时跳过（兼容，不误锁）。
      final token = '${r['token'] ?? ''}';
      if (token.isNotEmpty) {
        final expect = sha256
            .convert(utf8.encode('$_officialSigning|$nonce|miu.guard.v3'))
            .toString();
        if (!token.equalsIgnoreCase(expect)) {
          out.add('integrity_token');
        }
      }
      return out;
    } catch (_) {
      // 通道不可用（老版本原生 / 其他平台）时按正常处理，避免误锁。
      return const <String>[];
    }
  }

  static bool matches(String input) {
    final hash = sha256.convert(utf8.encode(input.trim())).toString();
    return hash == _passHash;
  }
}

extension _CiEq on String {
  bool equalsIgnoreCase(String other) =>
      toLowerCase() == other.toLowerCase();
}

/// 包在 App 最外层的门：自检不通过时先要求解锁。
class GuardGate extends StatefulWidget {
  const GuardGate({super.key, required this.child});

  final Widget child;

  @override
  State<GuardGate> createState() => _GuardGateState();
}

class _GuardGateState extends State<GuardGate> {
  // 1.51e：**默认放行**。首帧直接渲染首页（child），彻底去掉「先白屏、
  // 自检完才进首页」的中间页。完整性自检改到后台异步跑：
  //   · 正常包：check() 返回空 → 什么都不做，用户从头到尾只看到首页，
  //     退出重进也是一瞬间回到首页，不再有白屏那一下。
  //   · 被篡改包：check() 返回原因 → 这时才压上解锁页（极少数情况）。
  // 这样把「进入软件出现两个页面（白屏→首页）」从根上消除，且不影响加固。
  bool _locked = false;
  List<String> _reasons = const <String>[];

  @override
  void initState() {
    super.initState();
    unawaited(_boot());
  }

  Future<void> _boot() async {
    // 后台自检：延迟到首帧稳定之后再跑，绝不与首页首帧解码抢主线程。
    // 1.2s 硬超时——个别机型首次签名校验会卡好几秒，超时按「正常包」放行。
    List<String> reasons;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      reasons = await AppGuard.check().timeout(
        const Duration(milliseconds: 1200),
        onTimeout: () => const <String>[],
      );
    } catch (_) {
      reasons = const <String>[];
    }
    // 正常包（reasons 为空）不触碰界面：首帧已是首页，无需 setState。
    if (!mounted || reasons.isEmpty) return;
    setState(() {
      _reasons = reasons;
      _locked = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_locked) {
      return _UnlockPage(
        reasons: _reasons,
        onUnlocked: () => setState(() => _locked = false),
      );
    }
    // 首帧直接是首页，无任何中间白屏 / 纯色块。
    return widget.child;
  }
}

class _UnlockPage extends StatefulWidget {
  const _UnlockPage({required this.reasons, required this.onUnlocked});

  final List<String> reasons;
  final VoidCallback onUnlocked;

  @override
  State<_UnlockPage> createState() => _UnlockPageState();
}

class _UnlockPageState extends State<_UnlockPage> {
  final TextEditingController _ctrl = TextEditingController();
  String _error = '';
  int _fails = 0;
  bool _busy = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    if (_busy) return;
    setState(() => _busy = true);
    if (AppGuard.matches(_ctrl.text)) {
      widget.onUnlocked();
      return;
    }
    _fails += 1;
    setState(() {
      _busy = false;
      _error = _fails >= 5 ? '密码错误次数过多，请确认是从官方渠道安装' : '密码不正确';
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Icon(
                    Icons.lock_rounded,
                    size: 30,
                    color: colors.primary,
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  '软件需要解锁',
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '检测到当前安装包被修改或重新签名。\n'
                  '请输入解锁密码继续使用。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 13,
                    height: 1.6,
                  ),
                ),
                const SizedBox(height: 22),
                TextField(
                  controller: _ctrl,
                  obscureText: true,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                  style: TextStyle(color: colors.onSurface, fontSize: 15),
                  decoration: InputDecoration(
                    hintText: '解锁密码',
                    hintStyle: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 14,
                    ),
                    errorText: _error.isEmpty ? null : _error,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: const Text('解锁'),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  '提示：从官方渠道下载的安装包不会出现此页面。',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
