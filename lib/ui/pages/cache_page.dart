import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../services/cache_service.dart';
import '../../services/song_cache.dart';
import '../widgets/page_bg.dart';

/// 存储与缓存（对应设计稿：占用统计 + 上限/有效期 + 分项清理）。
class CachePage extends StatefulWidget {
  const CachePage({super.key});

  @override
  State<CachePage> createState() => _CachePageState();
}

class _CachePageState extends State<CachePage> {
  int _total = 0;
  int _image = 0;
  int _song = 0;
  int _limitMb = 256;
  int _days = 7;
  bool _busy = false;

  /// 上限文案：1024 以上按 GB 显示（1GB / 2GB）。
  String get _limitLabel =>
      _limitMb >= 1024 ? '${_limitMb ~/ 1024} GB' : '$_limitMb MB';

  @override
  void initState() {
    super.initState();
    _refresh();
    _loadSettings();
  }

  Future<void> _refresh() async {
    final total = await CacheService.totalSize();
    final image = await CacheService.imageSize();
    final song = await SongCache.instance.totalSize();
    if (!mounted) return;
    setState(() {
      _total = total + song;
      _image = image;
      _song = song;
    });
  }

  Future<void> _loadSettings() async {
    final limit = await CacheService.songLimitMb();
    final days = await CacheService.songDays();
    if (!mounted) return;
    setState(() {
      _limitMb = limit;
      _days = days;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final text = MiuixTheme.of(context).textStyles;

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        centerTitle: true,
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(
            Icons.arrow_back_ios_new_rounded,
            size: 18,
            color: colors.onSurface,
          ),
        ),
        title: Text(
          '缓存',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
            decoration: BoxDecoration(
              color: colors.surfaceContainer,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF5C5C).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.inbox_rounded,
                    color: Color(0xFFFF5C5C),
                    size: 24,
                  ),
                ),
                const SizedBox(width: 14),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      CacheService.format(_total),
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        height: 1.1,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '缓存占用',
                      style: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(
              '缓存',
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 13,
              ),
            ),
          ),
          _card(
            colors,
            children: [
              _row(
                colors,
                text,
                '歌曲缓存上限',
                _limitLabel,
                icon: Icons.unfold_more_rounded,
                onTap: () => _pickLimit(context),
              ),
              _divider(colors),
              _row(
                colors,
                text,
                '歌曲缓存有效期',
                '$_days 天',
                icon: Icons.unfold_more_rounded,
                onTap: () => _pickDays(context),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 16),
            child: Text(
              '达到上限（$_limitLabel / 已用 ${CacheService.format(_song)}）或超过有效期时，'
              '按最久未播放优先自动清理，无需手动操作。',
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 12,
              ),
            ),
          ),
          _card(
            colors,
            children: [
              _row(
                colors,
                text,
                '歌曲缓存',
                CacheService.format(_song),
                trailing: _trash(colors, onTap: () => _clearSongs()),
              ),
              _divider(colors),
              _row(
                colors,
                text,
                '图片缓存',
                CacheService.format(_image),
                trailing: _trash(colors, onTap: () => _clearImages()),
              ),
              _divider(colors),
              _row(
                colors,
                text,
                '歌词缓存',
                '0 B',
                trailing: _trash(
                  colors,
                  onTap: () => _notify('歌词为实时拉取，暂无本地缓存'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          InkWell(
            onTap: _busy ? null : () => _clearAll(),
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Center(
                child: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        '清除全部缓存',
                        style: TextStyle(
                          color: const Color(0xFFFF5C5C),
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(MiuixColors colors, {required List<Widget> children}) {
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(children: children),
    );
  }

  Widget _divider(MiuixColors colors) => Divider(
    height: 1,
    thickness: 0.6,
    indent: 16,
    endIndent: 16,
    color: colors.dividerLine,
  );

  Widget _row(
    MiuixColors colors,
    dynamic text,
    String title,
    String value, {
    IconData? icon,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyle(color: colors.onSurface, fontSize: 15),
              ),
            ),
            Text(
              value,
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 14,
              ),
            ),
            if (icon != null) ...[
              const SizedBox(width: 4),
              Icon(icon, size: 16, color: colors.onSurfaceVariantSummary),
            ],
            if (trailing != null) ...[const SizedBox(width: 10), trailing],
          ],
        ),
      ),
    );
  }

  Widget _trash(MiuixColors colors, {required VoidCallback onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Icon(
          Icons.delete_outline_rounded,
          size: 19,
          color: const Color(0xFFFF5C5C).withValues(alpha: 0.85),
        ),
      ),
    );
  }

  Future<void> _pickLimit(BuildContext context) async {
    const options = [256, 512, 1024, 2048];
    final value = await _pick<int>(
      context,
      title: '歌曲缓存上限',
      options: options,
      selected: _limitMb,
      label: (v) => v >= 1024 ? '${v ~/ 1024} GB' : '$v MB',
    );
    if (value == null) return;
    await CacheService.setSongLimitMb(value);
    if (!mounted) return;
    setState(() {
      _limitMb = value;
      _busy = true;
    });
    // 改小上限后立刻按新上限淘汰一次（原来要等下一次缓存写入才生效，
    // 用户会觉得「调了 256MB 但占用还是 800MB」）。
    await SongCache.instance.sweep();
    await _refresh();
    if (!mounted) return;
    setState(() => _busy = false);
    _notify('歌曲缓存上限已改为 $_limitLabel，超出部分已自动清理', success: true);
  }

  Future<void> _pickDays(BuildContext context) async {
    const options = [3, 7, 15, 30];
    final value = await _pick<int>(
      context,
      title: '歌曲缓存有效期',
      options: options,
      selected: _days,
      label: (v) => '$v 天',
    );
    if (value == null) return;
    await CacheService.setSongDays(value);
    if (!mounted) return;
    setState(() => _days = value);
    _notify('歌曲缓存有效期已更新', success: true);
  }

  Future<T?> _pick<T>(
    BuildContext context, {
    required String title,
    required List<T> options,
    required T selected,
    required String Function(T) label,
  }) {
    final colors = MiuixTheme.of(context).colors;
    return showModalBottomSheet<T>(
      context: context,
      backgroundColor: colors.surfaceContainer,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  title,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            ...options.map(
              (option) => ListTile(
                title: Text(
                  label(option),
                  style: TextStyle(color: colors.onSurface, fontSize: 14),
                ),
                trailing: option == selected
                    ? const Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: Color(0xFF31C27C),
                      )
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(option),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _clearImages() async {
    setState(() => _busy = true);
    await CacheService.clearImages();
    await _refresh();
    if (!mounted) return;
    setState(() => _busy = false);
    _notify('图片缓存已清理', success: true);
  }

  Future<void> _clearSongs() async {
    setState(() => _busy = true);
    await SongCache.instance.clear();
    await _refresh();
    if (!mounted) return;
    setState(() => _busy = false);
    _notify('歌曲缓存已清理', success: true);
  }

  Future<void> _clearAll() async {
    setState(() => _busy = true);
    await SongCache.instance.clear();
    await CacheService.clearAll();
    await _refresh();
    if (!mounted) return;
    setState(() => _busy = false);
    _notify('已清除全部缓存', success: true);
  }

  void _notify(String message, {bool success = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Row(
            children: [
              if (success) ...[
                const Icon(
                  Icons.check_circle_rounded,
                  color: Color(0xFF31C27C),
                  size: 18,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(child: Text(message)),
            ],
          ),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }
}
