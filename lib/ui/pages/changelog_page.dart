import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../core/app_config.dart';
import '../widgets/page_bg.dart';

/// 版本更新日志（二级页）。
///
/// 上面是这次迭代的心里话；下面直接给出「主要更新 / 亮点」的原生卡片，
/// 一屏一屏往下滑就能看，不再甩一个网页链接让用户跳浏览器。
///
/// 数据来自服务端 `/changelog/list`（版本 + 日期 + 类型 + 内容），
/// 拉不到时用随包内置的最近几个版本兜底，弱网 / 断网也能看。
class ChangelogPage extends StatefulWidget {
  const ChangelogPage({super.key});

  @override
  State<ChangelogPage> createState() => _ChangelogPageState();
}

class _ChangelogPageState extends State<ChangelogPage> {
  String _latest = AppConfig.versionName;
  String _versions = '150';
  String _items = '413';
  String _first = '0.01';

  List<Map<String, dynamic>>? _list;
  bool _loading = true;

  /// 随包内置的当前版本更新说明（AppConfig.releaseNotes）。
  ///
  /// 服务端 `/changelog/list` 是运营另外维护的，发版时经常还没录进去，
  /// 页面就显示旧版本 —— 这就是「升了版本号、更新日志没跟着变」。
  /// 这里把内置清单作为**权威的最新条目**并进列表：每次改版本号，
  /// 只要在 `releaseNotes` 里补一条，页面立刻就有对应版本。
  static List<Map<String, dynamic>> _localEntries() {
    final out = <Map<String, dynamic>>[];
    AppConfig.releaseNotes.forEach((v, notes) {
      out.add(<String, dynamic>{
        'v': v,
        'build': '',
        'date': '',
        'changes': <Map<String, dynamic>>[
          for (final n in notes)
            <String, dynamic>{'t': _guessType(n), 'x': n},
        ],
      });
    });
    return out;
  }

  static String _guessType(String text) {
    if (text.contains('修复') || text.contains('修掉')) return 'fix';
    if (text.contains('新增') || text.contains('支持')) return 'feat';
    if (text.contains('优化') || text.contains('提速') || text.contains('更快')) {
      return 'opt';
    }
    return 'opt';
  }

  /// 把内置条目并到服务端列表最前面（同版本号以本地为准）。
  static List<Map<String, dynamic>> _mergeLocal(
    List<Map<String, dynamic>> remote,
  ) {
    final local = _localEntries();
    final localVersions = {for (final e in local) '${e['v']}'};
    return <Map<String, dynamic>>[
      ...local,
      for (final e in remote)
        if (!localVersions.contains('${e['v']}')) e,
    ];
  }

  @override
  void initState() {
    super.initState();
    _loadStats();
    _loadList();
  }

  Future<void> _loadStats() async {
    try {
      final r = await Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 6),
          receiveTimeout: const Duration(seconds: 8),
        ),
      ).get<dynamic>(
        '${AppConfig.serverBase}/changelog/stats',
        queryParameters: <String, dynamic>{'sharecode': AppConfig.shareCode},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true && mounted) {
        setState(() {
          // 服务端记录的 latest 常常落后于当前安装包（发版后台没来得及录），
          // 页面标题一律以本机版本为准，保证「版本号变了，标题就是新版本」。
          final remoteLatest = '${d['latest'] ?? ''}';
          _latest = remoteLatest.compareTo(AppConfig.versionName) >= 0
              ? remoteLatest
              : AppConfig.versionName;
          _versions = '${d['versions'] ?? _versions}';
          _items = '${d['items'] ?? _items}';
          _first = '${d['first'] ?? _first}';
        });
      }
    } catch (_) {}
  }

  Future<void> _loadList() async {
    try {
      final r = await Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 6),
          receiveTimeout: const Duration(seconds: 8),
        ),
      ).get<dynamic>(
        '${AppConfig.serverBase}/changelog/list',
        queryParameters: <String, dynamic>{
          'sharecode': AppConfig.shareCode,
          'limit': 12,
        },
      );
      final d = r.data;
      final raw = (d is Map ? d['list'] : null);
      if (raw is List && raw.isNotEmpty) {
        final parsed = <Map<String, dynamic>>[];
        for (final e in raw) {
          if (e is! Map) continue;
          parsed.add(<String, dynamic>{
            'v': '${e['v'] ?? ''}',
            'build': '${e['build'] ?? ''}',
            'date': '${e['date'] ?? ''}',
            'changes': [
              for (final c in (e['changes'] as List? ?? const []))
                if (c is Map)
                  <String, dynamic>{
                    't': '${c['t'] ?? 'feat'}',
                    'x': '${c['x'] ?? ''}',
                  },
            ],
          });
        }
        if (mounted && parsed.isNotEmpty) {
          setState(() {
            _list = _mergeLocal(parsed);
            _loading = false;
          });
          return;
        }
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _list ??= _mergeLocal(_fallback);
      _loading = false;
    });
  }

  String get _letter =>
      '从 $_first 的初心萌芽，到 $_latest 的稳健前行，栖音历经 $_versions 次版本蜕变，'
      '打磨出 $_items 项功能优化。每一次迭代，都是我对极致体验的执着追求。'
      '$_items 条更新记录里，藏着我的汗水，更藏着你们的期待，'
      '感谢一路相伴，栖音会一直前行。';

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        centerTitle: true,
        title: Text(
          '版本更新日志',
          style: TextStyle(color: colors.onSurface, fontSize: 17),
        ),
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded, color: colors.onSurface),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 44),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        children: [
          // 心里话
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: Container(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 22),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    const Color(0xFF4B8CFF).withValues(alpha: 0.16),
                    const Color(0xFFA06BFF).withValues(alpha: 0.07),
                    colors.surfaceContainerHighest.withValues(alpha: 0.35),
                  ],
                ),
                border: Border.all(
                  color: const Color(0xFF4B8CFF).withValues(alpha: 0.22),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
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
                            colors: [Color(0xFF4B8CFF), Color(0xFFA06BFF)],
                          ),
                        ),
                        child: const Icon(
                          Icons.auto_awesome_rounded,
                          color: Colors.white,
                          size: 21,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '写在版本日志前',
                              style: TextStyle(
                                color: colors.onSurface,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'MiuMusic $_first → 栖音 $_latest',
                              style: TextStyle(
                                color: colors.onSurfaceVariantSummary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _letter,
                    style: TextStyle(
                      color: colors.onSurface.withValues(alpha: 0.94),
                      fontSize: 14,
                      height: 1.85,
                      letterSpacing: 0.2,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      _stat(colors, _versions, '个版本'),
                      const SizedBox(width: 10),
                      _stat(colors, _items, '条记录'),
                      const SizedBox(width: 10),
                      _stat(colors, _first, '起点'),
                    ],
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                const Expanded(child: MiuixSmallTitle('主要更新 · 亮点')),
                if (_loading)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '同步中…',
                      style: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // 版本卡片：一版一张，可一直往下滑
          for (final (i, item) in (_list ?? _mergeLocal(_fallback)).indexed)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
              child: _versionCard(colors, item, latest: i == 0),
            ),

          Padding(
            padding: const EdgeInsets.fromLTRB(24, 6, 24, 0),
            child: Text(
              '只展示最近的版本；更早的记录已合并进「$_versions 个版本 / $_items 条记录」里。',
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 11.5,
                height: 1.7,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _stat(MiuixColors colors, String value, String label) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 11),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: colors.onSurface.withValues(alpha: 0.05),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: TextStyle(
                color: colors.onSurface,
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 11,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------- 版本卡片 ----------------

  static const Map<String, List<String>> _types = {
    'feat': ['新增', '0xFF2F9E68'],
    'fix': ['修复', '0xFFD9694A'],
    'opt': ['优化', '0xFF4B8CFF'],
    'ui': ['视觉', '0xFFA06BFF'],
  };

  static List<String> _typeOf(String t) =>
      _types[t] ?? _types['feat']!;

  Color _typeColor(String t) {
    final hex = _typeOf(t)[1];
    return Color(int.parse(hex.replaceFirst('0x', ''), radix: 16));
  }

  Widget _versionCard(
    MiuixColors colors,
    Map<String, dynamic> item, {
    required bool latest,
  }) {
    final v = '${item['v'] ?? ''}';
    final build = '${item['build'] ?? ''}';
    final date = '${item['date'] ?? ''}';
    final changes = (item['changes'] as List? ?? const []);
    final accent = latest ? const Color(0xFF4B8CFF) : colors.onSurface;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        color: colors.surfaceContainerHighest.withValues(alpha: 0.42),
        border: Border.all(
          color: latest
              ? const Color(0xFF4B8CFF).withValues(alpha: 0.30)
              : colors.dividerLine.withValues(alpha: 0.35),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    gradient: latest
                        ? const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [Color(0xFF4B8CFF), Color(0xFF7A5AF8)],
                          )
                        : null,
                    color: latest
                        ? null
                        : colors.onSurface.withValues(alpha: 0.06),
                  ),
                  child: Text(
                    'v$v',
                    style: TextStyle(
                      color: latest ? Colors.white : colors.onSurface,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
                if (latest) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(7),
                      color: const Color(0xFF2F9E68).withValues(alpha: 0.16),
                    ),
                    child: const Text(
                      '最新',
                      style: TextStyle(
                        color: Color(0xFF2F9E68),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                Text(
                  [build, date].where((e) => e.isNotEmpty).join(' · '),
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (changes.isEmpty)
              Text(
                '这一版以稳定性与细节打磨为主。',
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary,
                  fontSize: 12.5,
                  height: 1.6,
                ),
              ),
            for (var i = 0; i < changes.length; i++)
              Padding(
                padding: EdgeInsets.only(bottom: i == changes.length - 1 ? 0 : 9),
                child: _changeRow(
                  colors,
                  '${(changes[i] as Map)['t'] ?? 'feat'}',
                  '${(changes[i] as Map)['x'] ?? ''}',
                  accent: accent,
                  latest: latest,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _changeRow(
    MiuixColors colors,
    String type,
    String text, {
    required Color accent,
    required bool latest,
  }) {
    final info = _typeOf(type);
    final tint = _typeColor(type);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              color: tint.withValues(alpha: 0.14),
            ),
            child: Text(
              info[0],
              style: TextStyle(
                color: tint,
                fontSize: 10,
                fontWeight: FontWeight.w700,
                height: 1.4,
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text.rich(
            _richText(text, colors, latest ? accent : colors.onSurface),
            style: TextStyle(
              color: colors.onSurface.withValues(alpha: 0.92),
              fontSize: 12.8,
              height: 1.72,
            ),
          ),
        ),
      ],
    );
  }

  /// 更新条目里用 `**重点**` 标粗，这里直接渲染成粗体，
  /// 不再把星号原样丢给用户看。
  TextSpan _richText(String text, MiuixColors colors, Color accent) {
    final spans = <TextSpan>[];
    final parts = text.split('**');
    for (var i = 0; i < parts.length; i++) {
      if (parts[i].isEmpty) continue;
      spans.add(
        TextSpan(
          text: parts[i],
          style: i.isOdd
              ? TextStyle(fontWeight: FontWeight.w700, color: accent)
              : null,
        ),
      );
    }
    if (spans.isEmpty) return const TextSpan(text: '');
    return TextSpan(children: spans);
  }

  /// 服务端拉不到时的兜底：最近几个版本（保证页面永远有内容）。
  static final List<Map<String, dynamic>> _fallback = [
    {
      'v': '1.46.2',
      'build': 'b2399',
      'date': '2026-11-08',
      'changes': [
        {'t': 'fix', 'x': '**汽水兜底「自动跳过」**：取流抛错时先换源，换不到再退回原始直链，都不行才跳过'},
        {'t': 'fix', 'x': '**连播后几首没声音**：播放失败主动复位播放器，并清零连续失败计数'},
        {'t': 'opt', 'x': '试听探测读到响应头即取消，不再占满连接池'},
      ],
    },
    {
      'v': '1.46.1',
      'build': 'b2398',
      'date': '2026-11-08',
      'changes': [
        {'t': 'feat', 'x': '**汽水兜底**：会员曲 30 秒片段用网易云同曲补全'},
        {'t': 'fix', 'x': '备用音源页补回 Apple Music / 汽水兜底两项常驻卡片'},
      ],
    },
    {
      'v': '1.46.0',
      'build': 'b2397',
      'date': '2026-11-08',
      'changes': [
        {'t': 'feat', 'x': '**逐行歌词支持翻译**：开关默认关闭，开启后原文 + 小字译文'},
        {'t': 'fix', 'x': 'TTML 歌词错乱修正，行序与时间轴重新对齐'},
        {'t': 'feat', 'x': '榜单移除华为，汽水热歌 / 新歌对齐官方'},
      ],
    },
    {
      'v': '1.45.5',
      'build': 'b2395',
      'date': '2026-11-08',
      'changes': [
        {'t': 'opt', 'x': '搜索框平台胶囊固定常驻，不再随音源状态消失'},
        {'t': 'ui', 'x': '播放页取色背景与封面过渡更柔和'},
      ],
    },
  ];
}
