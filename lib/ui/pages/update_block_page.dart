import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_config.dart';
import '../../core/theme_palette.dart';
import '../../platform/app_form.dart';
import '../../services/platform_service.dart';
import '../../services/update_service.dart';

/// 强制更新蒙层：盖在**已经正常加载**的界面上，唯一出口是「更新」。
///
/// 与旧的整页拦截不同：旧方案在拿到停用状态后直接把业务界面换成一张
/// 停用页，用户会觉得「打开就进不去」；这里首页先正常渲染，
/// 再压一层无法关闭的卡片——点背景、返回键、侧滑都关不掉。
///
/// 版式沿用早期那版「大图标 + 居中标题」的样子：一眼看清
/// 「当前版本已停用 → 装新版」，比左边小图标那种更像公告。
class ForceUpdateGate extends StatefulWidget {
  const ForceUpdateGate({
    super.key,
    required this.info,
    required this.onRecheck,
    this.rechecking = false,
  });

  final UpdateInfo info;
  final Future<void> Function() onRecheck;
  final bool rechecking;

  @override
  State<ForceUpdateGate> createState() => _ForceUpdateGateState();
}

class _ForceUpdateGateState extends State<ForceUpdateGate> {
  bool _opening = false;

  /// 下载地址：服务端没下发时退到发布页，避免「按钮点了没反应」。
  String get _url {
    final u = widget.info.url.trim();
    return u.isEmpty ? AppConfig.releasePageUrl : u;
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 4)),
    );
  }

  /// 点「更新」：先把链接放进剪贴板，再拉起浏览器。
  ///
  /// 部分国产 ROM（MIUI / HyperOS 等）会静默拦截 startActivity 跳转，
  /// 表现为「点了没反应」。所以这里的顺序改成：复制 → 跳转 → 提示。
  /// 即使系统拦截，用户手里也有链接，可以自己粘到浏览器。
  Future<void> _open() async {
    if (_opening) return;
    final url = _url;
    setState(() => _opening = true);
    try {
      await Clipboard.setData(ClipboardData(text: url));
    } catch (_) {}
    var ok = false;
    try {
      ok = await PlatformService.openUrl(url);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _opening = false);
    _toast(
      ok
          ? '已复制下载链接。若没有自动打开浏览器，请手动粘贴访问'
          : '无法唤起浏览器，下载链接已复制，请手动粘贴到浏览器打开',
    );
  }

  /// 只复制，不跳转（被 ROM 拦截时的兜底入口）。
  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: _url));
      _toast('下载链接已复制');
    } catch (_) {
      _toast('复制失败，请手动输入：$_url');
    }
  }

  @override
  Widget build(BuildContext context) {
    final seed = ThemePalette.instance.seed;
    // 跟播放页弹层同一套取色：封面主色的暗版本，而不是一块死黑。
    final card = Color.lerp(seed, const Color(0xFF0B0B12), 0.84)!;
    final accent = Color.lerp(seed, Colors.white, 0.42)!;
    final glow = Color.lerp(seed, Colors.white, 0.12)!;
    final info = widget.info;

    final notice = info.notice.isNotEmpty
        ? info.notice
        : '栖音音乐 ${info.versionName} 已发布，'
            '旧版本无法继续使用。安装新版后即可正常播放，'
            '收藏、歌单、下载记录都会保留。';

    return PopScope(
      canPop: false,
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          children: [
            // 遮罩：吞掉所有点击 / 滚动，底下界面看得见但碰不到
            const Positioned.fill(
              child: AbsorbPointer(
                child: ColoredBox(color: Color(0xEC000000)),
              ),
            ),
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 22,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 430),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(22, 26, 22, 18),
                    decoration: BoxDecoration(
                      color: card,
                      borderRadius: BorderRadius.circular(26),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.09),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.55),
                          blurRadius: 40,
                          offset: const Offset(0, 18),
                        ),
                        BoxShadow(
                          color: glow.withValues(alpha: 0.10),
                          blurRadius: 60,
                          spreadRadius: -10,
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 顶部大圆标：旧版那个板样的主角
                        Center(
                          child: Container(
                            width: 74,
                            height: 74,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  accent.withValues(alpha: 0.26),
                                  accent.withValues(alpha: 0.06),
                                ],
                              ),
                              border: Border.all(
                                color: accent.withValues(alpha: 0.22),
                              ),
                            ),
                            child: Icon(
                              Icons.system_update_alt_rounded,
                              size: 34,
                              color: accent,
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        const Text(
                          '当前版本已停用',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.4,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${AppConfig.versionName}  →  ${info.versionName}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.6,
                            color: accent.withValues(alpha: 0.86),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          notice,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.7,
                            color: Colors.white.withValues(alpha: 0.72),
                          ),
                        ),
                        if (info.notes.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.fromLTRB(15, 13, 15, 13),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.055),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.05),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      Icons.auto_awesome_rounded,
                                      size: 14,
                                      color: accent.withValues(alpha: 0.9),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      '新版本 ${info.versionName}',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white.withValues(
                                          alpha: 0.92,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 9),
                                for (final note in info.notes.take(8)) ...[
                                  Text(
                                    '· $note',
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 1.6,
                                      color: Colors.white.withValues(
                                        alpha: 0.66,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                ],
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        SizedBox(
                          height: 52,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(16),
                              gradient: LinearGradient(
                                colors: [
                                  accent,
                                  Color.lerp(accent, seed, 0.34)!,
                                ],
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: accent.withValues(alpha: 0.28),
                                  blurRadius: 18,
                                  offset: const Offset(0, 8),
                                ),
                              ],
                            ),
                            child: FilledButton(
                              autofocus: DeviceForm.usesFocusNav,
                              onPressed: _opening ? null : _open,
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.transparent,
                                shadowColor: Colors.transparent,
                                foregroundColor: const Color(0xFF101014),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                ),
                              ),
                              child: Text(
                                _opening
                                    ? '正在打开…'
                                    : '更新到 ${info.versionName}',
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.3,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        // 浏览器被系统拦下时的兜底出口：只复制，不跳转。
                        TextButton.icon(
                          onPressed: _opening ? null : _copy,
                          icon: Icon(
                            Icons.link_rounded,
                            size: 16,
                            color: accent.withValues(alpha: 0.9),
                          ),
                          label: Text(
                            '复制下载链接',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: accent.withValues(alpha: 0.9),
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '更新后才能继续使用 · 当前 ${AppConfig.versionName}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.white.withValues(alpha: 0.34),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
