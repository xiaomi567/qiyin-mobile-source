import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/secret.dart';
import '../widgets/platform_icon.dart';
import 'multi_search_page.dart';

/// 多平台音源（music-lib 直连）。
///
/// 走沙箱网关 /api/ml（music-lib 的 Go 网关）：
/// 搜索与直链取流都是各平台真实接口，不做跨源替代。
class MultiSourcePage extends StatefulWidget {
  const MultiSourcePage({super.key});

  @override
  State<MultiSourcePage> createState() => _MultiSourcePageState();
}

class _MultiSourcePageState extends State<MultiSourcePage> {
  static String get _base => 'https://${Secret.gatewayHost}';
  static String get _share => Secret.shareCode;

  /// 用户要求：多平台音源全部移除，一个都不留。
  /// 页面保留（设置里的入口不变），只作为「已清空」的说明页。
  static const List<List<String>> _list = <List<String>>[];


  final Map<String, bool> _on = {};
  final Map<String, String> _status = {};
  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 12),
    receiveTimeout: const Duration(seconds: 30),
  ));

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    for (final p in _list) {
      // 多平台音源默认关闭：需要时用户自己在这里打开
      _on[p[1]] = prefs.getBool('multi.source.${p[1]}') ?? false;
    }
    if (mounted) setState(() {});
  }

  /// 全部检测：串行 + 间隔，避免瞬间并发把 UI 线程顶住。
  Future<void> _checkAll() async {
    for (final p in _list) {
      if (!mounted) return;
      await _check(p[1]);
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
  }

  Future<void> _toggle(String key, bool v) async {
    setState(() => _on[key] = v);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('multi.source.$key', v);
  }

  Future<void> _check(String key) async {
    setState(() => _status[key] = '检测中…');
    // 汽水车机源：检测自家网关（登录态 + 接口存活）
    if (key == 'qishui_car') {
      try {
        final sw = Stopwatch()..start();
        final r = await _dio.get('$_base/api/qs/health',
            queryParameters: {'sharecode': _share});
        final m = r.data is Map ? r.data as Map : const {};
        final ok = m['ok'] == true;
        final logged = m['loggedIn'] == true;
        if (!mounted) return;
        setState(() => _status[key] = ok
            ? (logged ? '可播 · 已登录 · ${sw.elapsedMilliseconds}ms' : '可播 · 未登录 · ${sw.elapsedMilliseconds}ms')
            : '网关不可达');
      } catch (_) {
        if (mounted) setState(() => _status[key] = '不可达');
      }
      return;
    }
    try {
      final r = await _dio.get('$_base/api/ml/ping', queryParameters: {
        'p': key,
        'sharecode': _share,
      });
      final m = r.data is Map ? r.data as Map : const {};
      final ok = m['ok'] == true;
      final playable = m['playable'] == true;
      final ms = m['ms'];
      final cnt = m['count'];
      final br = m['br'];
      final ext = '${m['ext'] ?? ''}';
      var q = '';
      if (br is num && br > 0) {
        q = br >= 1000
            ? '${(br / 1000).toStringAsFixed(1)}Mbps'
            : '${br.toInt()}k';
        if (ext.isNotEmpty) q = '$q ${ext.toUpperCase()}';
      } else if (ext.isNotEmpty) {
        q = ext.toUpperCase();
      }
      final qs = q.isEmpty ? '' : ' · $q';
      setState(() => _status[key] = ok
          ? (playable ? '可播$qs · $cnt 条 · ${ms}ms' : '仅搜索 · 取流失败')
          : '搜索不可用');
    } catch (_) {
      if (mounted) setState(() => _status[key] = '不可达');
    }
  }

  void _open(List<String> item) {
    if (_on[item[1]] == false) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${item[0]} 已关闭，先打开开关')),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MultiSearchPage(platform: item[1], name: item[0]),
      ),
    );
  }

  Future<void> _showMonitorLinks() async {
    final base = 'https://${Secret.gatewayHost}';
    final share = Secret.shareCode;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF1B1B1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 6),
              child: Text('在线音源监控',
                  style: TextStyle(color: Colors.white70, fontSize: 13)),
            ),
            for (final e in const [
              ['多平台直连（5 个）', 'sources'],
              ['音源（6 个）', 'sources-internal'],
              ['备用音源（10 个）', 'sources-backup'],
            ])
              ListTile(
                leading: const Icon(Icons.public_rounded, color: Colors.white70),
                title: Text(e[0],
                    style: const TextStyle(color: Colors.white, fontSize: 14.5)),
                subtitle: Text('$base/${e[1]}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white38, fontSize: 11)),
                onTap: () =>
                    Navigator.of(ctx).pop('$base/${e[1]}?sharecode=$share'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await Clipboard.setData(ClipboardData(text: picked));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('监控链接已复制')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? const Color(0xFF0F1712) : const Color(0xFFFAFAFA);
    final card = dark ? const Color(0xFF1A211C) : Colors.white;
    final text = dark ? Colors.white : const Color(0xFF1C1C1E);
    final sub = dark ? Colors.white60 : const Color(0xFF8A8A90);

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        title: const Text('多平台音源'),
        backgroundColor: bg,
        elevation: 0,
        foregroundColor: text,
        actions: [
          IconButton(
            tooltip: '在线音源监控',
            onPressed: _showMonitorLinks,
            icon: const Icon(Icons.language_rounded, size: 20),
          ),
          TextButton(
            onPressed: _checkAll,
            child: const Text('全部检测', style: TextStyle(fontSize: 13)),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
              child: Text(
                _list.isEmpty
                    ? '多平台音源已按设置全部移除。音源统一由「音源配置」里导入的脚本（em 等）提供。'
                    : '接入 music-lib 直连：搜索与播放都是平台真实接口，不做跨源替代。'
                        '点行进入搜索，选中即播。',
                style: TextStyle(fontSize: 12, height: 1.6, color: sub),
              ),
            ),
            Container(
              decoration: BoxDecoration(
                color: card,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < _list.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        indent: 16,
                        endIndent: 16,
                        color: sub.withValues(alpha: 0.15),
                      ),
                    _row(_list[i], text, sub),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(List<String> item, Color text, Color sub) {
    final key = item[1];
    final on = _on[key] ?? true;
    final st = _status[key] ?? '';
    final ok = st.startsWith('可播');
    final onlySearch = st.contains('仅搜索');
    final bad = st.contains('不可用') || st.contains('不可达');
    final playable = item[3] == '可播';

    return InkWell(
      onTap: () => _open(item),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 9, 8, 9),
        child: Row(
          children: [
            PlatformIcon(
              platform: detectPlatform([item[0], key]),
              size: 25,
              showTile: false,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          item[0],
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w500,
                            color: text,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: (playable
                                  ? const Color(0xFF31C27C)
                                  : const Color(0xFFFF9F0A))
                              .withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          item[3],
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: playable
                                ? const Color(0xFF31C27C)
                                : const Color(0xFFFF9F0A),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    st.isEmpty ? item[2] : '$st',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: bad
                          ? const Color(0xFFFF453A)
                          : (onlySearch
                              ? const Color(0xFFFF9F0A)
                              : (ok ? const Color(0xFF31C27C) : sub)),
                    ),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: st == '检测中…' ? null : () => _check(key),
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 30),
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
              child: Text(st == '检测中…' ? '…' : '检测',
                  style: const TextStyle(fontSize: 11.5)),
            ),
            Transform.scale(
              scale: 0.78,
              child: Switch(
                value: on,
                onChanged: (v) => _toggle(key, v),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
