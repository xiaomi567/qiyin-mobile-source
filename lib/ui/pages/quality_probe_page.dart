import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_track.dart';
import '../../models/platform_quality.dart';
import '../../models/quality_catalog.dart';
import '../../plugins/music_plugin.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/player_service.dart';
import '../../services/settings_store.dart';
import '../widgets/miu_spinner.dart';
import '../widgets/page_bg.dart';
import '../widgets/platform_icon.dart';

/// 单档检测结果。
class _Tier {
  _Tier(this.key, this.title, this.desc);

  final String key;
  final String title;
  final String desc;

  /// null = 未开始；-1 = 取流中；>=0 = 成功耗时（毫秒）
  int? ms;
  bool failed = false;
  bool timeout = false;

  /// 这一档实际音频的字节数（HEAD / Range 探测，拿不到就是 null）。
  int? bytes;

  bool get running => ms == -1;
  bool get ok => ms != null && ms! >= 0 && !failed;
  bool get pending => ms == null;
}

/// 一个平台的检测分组。
class _Group {
  _Group({
    required this.key,
    required this.platform,
    required this.name,
    required this.plugin,
    required this.source,
    required this.tiers,
  });

  final String key;
  final MusicPlatform platform;
  final String name;
  final MusicPlugin plugin;
  final PluginSource source;
  final List<_Tier> tiers;

  MusicTrack? track;
  String song = '';
  String hint = '';

  Iterable<_Tier> get done => tiers.where((t) => !t.pending);
  Iterable<_Tier> get oks => tiers.where((t) => t.ok);
  bool get running => tiers.any((t) => t.running || t.pending);

  int get okCount => oks.length;
  int get total => tiers.length;

  int get fastest {
    final list = oks.map((e) => e.ms!).toList()..sort();
    return list.isEmpty ? 0 : list.first;
  }

  int get average {
    final list = oks.map((e) => e.ms!).toList();
    if (list.isEmpty) return 0;
    return list.reduce((a, b) => a + b) ~/ list.length;
  }

  int get doneCount => done.length;

  /// 当前设置里这个平台选的是哪一档（设置页可单独给每个平台设默认音质）。
  _Tier? tierOf(String quality) {
    for (final t in tiers) {
      if (t.key == quality) return t;
    }
    return null;
  }

  /// 这个平台是不是整体都没取到（搜索不到歌 / 全部失败）
  String get stateText {
    if (hint.isNotEmpty) return hint;
    if (running) return '检测中 ${doneCount}/${total}';
    if (okCount == 0) return '全部失败';
    return '可用 $okCount/$total · 最快 ${fastest}ms';
  }
}

/// 音源「全档检测」：**一次跑完全部音乐平台**。
///
/// 以前要在音源三点菜单里逐个平台点开、逐个检测，十个平台就要点十次；
/// 现在进来就按「已启用的所有音源」自动分组，各平台并发（平台之间 3 路
/// 并发，平台内部各档位全并发），一屏看完全部平台的每一档可用性与耗时。
///
/// 与音源卡片那枚「检测」的区别：
///   · 检测只判断「源通不通」，最多试 3 档；
///   · 这里是「音质体检」，把脚本声明的每一档都真取一次流并单独计时。
class QualityProbePage extends StatefulWidget {
  const QualityProbePage({super.key});

  @override
  State<QualityProbePage> createState() => _QualityProbePageState();
}

class _QualityProbePageState extends State<QualityProbePage> {
  static const List<String> _keywords = ['晴天', '周杰伦', '夜曲', '起风了'];
  static const int _platformWorkers = 3;

  final List<_Group> _groups = [];
  bool _running = false;
  int _elapsedMs = 0;
  String _hint = '';

  /// 因为「插件没声明任何档位」而被跳过的音源数（页面上如实告知）。
  int _skipped = 0;
  final Stopwatch _clock = Stopwatch();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    _clock.stop();
    super.dispose();
  }

  /// 枚举「已启用音源」里的所有平台，同一平台只留档位最全的那个源。
  ///
  /// 只收「插件自己报出来的档位」：
  ///   · 脚本 / 插件在 `sources[].qualitys` 里声明了几档，就测几档；
  ///   · 没声明时退一步用同平台其它插件声明过的并集（目录里有的）；
  ///   · 两者都空 → 这个源在音源页上从来没显示过任何档位，
  ///     不再拿平台内置表凭空补一整套去测。以前那样会把「咪咕 5 档」
  ///     之类插件根本取不到的档位也拉进来，结果一片红，看着像源坏了。
  List<_Group> _collectGroups() {
    final manager = context.read<PluginManager>();
    final catalog = QualityCatalog.instance;
    final byKey = <String, _Group>{};
    _skipped = 0;
    for (final p in manager.plugins) {
      if (!manager.isEnabled(p)) continue;
      if (p.status == PluginStatus.error) continue;
      for (final s in p.sources) {
        final key = SettingsStore.qualityKeyOf(s.id);
        if (key.isEmpty || key == 'local' || key == 'cloud') continue;
        final declared = s.qualities.isNotEmpty
            ? sortQualityKeys(s.qualities)
            : (catalog.declaredOf(key).isNotEmpty
                  ? catalog.declaredOf(key)
                  : catalog.qualitiesOf(key));
        if (declared.isEmpty) {
          _skipped++;
          continue;
        }
        final current = byKey[key];
        if (current != null && current.tiers.length >= declared.length) {
          continue;
        }
        final options = QualityCatalog.instance.optionsFor(
          key,
          declared: declared,
        );
        final byQuality = {for (final o in options) o.key: o};
        final official = kOfficialQualityLabels[key];
        String titleOf(String q) {
          final o = official?[q]?.trim() ?? '';
          if (o.isNotEmpty) return o;
          final t = byQuality[q]?.title.trim() ?? '';
          if (t.isNotEmpty) return t;
          return qualityLabelOf(q);
        }

        byKey[key] = _Group(
          key: key,
          platform: detectPlatform([s.name, s.id, p.displayName]),
          name: s.name,
          plugin: p,
          source: s,
          tiers: [
            for (final q in declared)
              _Tier(q, titleOf(q), byQuality[q]?.desc ?? ''),
          ],
        );
      }
    }
    final list = byKey.values.toList()
      ..sort((a, b) => _platformRank(a.key).compareTo(_platformRank(b.key)));
    return list;
  }

  /// 平台展示顺序：和音源列表一致的常见顺序，避免每次刷新乱跳。
  int _platformRank(String key) {
    const order = ['wy', 'tx', 'kg', 'kw', 'mg', 'sd', 'joox', 'apple', 'bd'];
    final i = order.indexOf(key);
    return i < 0 ? 99 : i;
  }

  Future<void> _start() async {
    if (_running) return;
    final groups = _collectGroups();
    setState(() {
      _groups
        ..clear()
        ..addAll(groups);
      _running = groups.isNotEmpty;
      _elapsedMs = 0;
      _hint = groups.isEmpty
          ? '没有可检测的音源：已启用的插件没有声明任何音质档位'
          : (_skipped > 0 ? '已跳过 $_skipped 个未声明音质档位的音源 · 只测插件里出现过的档位' : '');
    });
    if (groups.isEmpty) return;
    _clock
      ..reset()
      ..start();

    // 平台之间限流：一次性把 8 个平台的搜索 + 48 个取流全发出去，
    // 弱网 / 车机上会互相抢占，反而全部超时。
    var cursor = 0;
    Future<void> worker() async {
      while (cursor < groups.length) {
        final g = groups[cursor++];
        await _probeGroup(g);
      }
    }

    await Future.wait([
      for (var i = 0; i < _platformWorkers && i < groups.length; i++) worker(),
    ]);
    if (!mounted) return;
    _clock.stop();
    setState(() {
      _running = false;
      _elapsedMs = _clock.elapsedMilliseconds;
    });
  }

  Future<void> _probeGroup(_Group g) async {
    // 刚启用 / 冷启动的脚本可能还在加载：给一次短初始化，
    // 否则搜索会直接落空，整组被误判成「搜索无结果」。
    if (g.plugin.status != PluginStatus.ready) {
      try {
        await g.plugin.initialize().timeout(const Duration(seconds: 3));
      } catch (_) {}
      if (!mounted) return;
    }
    final track = await _findSong(g);
    if (!mounted) return;
    if (track == null) {
      setState(() {
        g.hint = g.source.searchable ? '搜索无结果，无法取流' : '该源不支持搜索，且没有同平台在播歌曲';
        for (final t in g.tiers) {
          t
            ..ms = null
            ..failed = true
            ..timeout = false;
        }
      });
      return;
    }
    setState(() {
      g.track = track;
      g.song = track.artist.isEmpty
          ? track.title
          : '${track.title} - ${track.artist}';
    });
    await Future.wait(g.tiers.map((t) => _probe(g, t)));
  }

  Future<MusicTrack?> _findSong(_Group g) async {
    if (g.source.searchable) {
      for (final kw in _keywords) {
        try {
          final list = await g.plugin
              .search(g.source.id, kw, page: 1)
              .timeout(const Duration(seconds: 8));
          if (list.isNotEmpty) return list.first;
        } catch (_) {}
      }
    }
    if (!mounted) return null;
    try {
      final cur = context.read<PlayerService>().current;
      if (cur != null && SettingsStore.qualityKeyOf(cur.source) == g.key) {
        return cur;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _probe(_Group g, _Tier tier) async {
    final track = g.track;
    if (track == null) return;
    if (mounted) setState(() => tier.ms = -1);
    final watch = Stopwatch()..start();
    var failed = false;
    var timeout = false;
    String? url;
    try {
      url = await g.plugin
          .resolveUrl(track, tier.key)
          .timeout(const Duration(seconds: 12));
      if (url == null || url.trim().isEmpty) failed = true;
    } on TimeoutException {
      timeout = true;
      failed = true;
    } catch (_) {
      failed = true;
    }
    watch.stop();
    if (!mounted) return;
    setState(() {
      tier.ms = failed ? null : watch.elapsedMilliseconds;
      tier.failed = failed;
      tier.timeout = timeout;
    });
    // 体积不参与「能不能播」的判断：单独探一次长度，超时就算了。
    if (!failed && url != null) {
      final bytes = await _probeSize(url);
      if (!mounted) return;
      if (bytes != null) setState(() => tier.bytes = bytes);
    }
  }

  /// 用 HEAD 拿 Content-Length；有些 CDN 不认 HEAD，再用 Range 0-0 读
  /// Content-Range 的总长度兜底。都是短超时，拿不到就不显示体积。
  Future<int?> _probeSize(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    Future<int?> head() async {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 3);
      try {
        final req = await client
            .headUrl(uri)
            .timeout(const Duration(seconds: 3));
        req.headers.set(HttpHeaders.userAgentHeader, 'Mozilla/5.0');
        final res = await req.close().timeout(const Duration(seconds: 4));
        final len = res.contentLength;
        try {
          await res.drain<void>().timeout(const Duration(seconds: 2));
        } catch (_) {}
        return len > 0 ? len : null;
      } catch (_) {
        return null;
      } finally {
        client.close(force: true);
      }
    }

    Future<int?> range() async {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 3);
      try {
        final req = await client
            .getUrl(uri)
            .timeout(const Duration(seconds: 3));
        req.headers.set(HttpHeaders.userAgentHeader, 'Mozilla/5.0');
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
        final res = await req.close().timeout(const Duration(seconds: 4));
        final cr = res.headers.value('content-range');
        try {
          await res.drain<void>().timeout(const Duration(seconds: 2));
        } catch (_) {}
        if (cr == null || !cr.contains('/')) return null;
        final total = int.tryParse(cr.split('/').last.trim());
        return (total != null && total > 0) ? total : null;
      } catch (_) {
        return null;
      } finally {
        client.close(force: true);
      }
    }

    return await head() ?? await range();
  }

  int get _totalTiers => _groups.fold<int>(0, (sum, g) => sum + g.tiers.length);

  int get _doneTiers => _groups.fold<int>(0, (sum, g) => sum + g.doneCount);

  int get _okTiers => _groups.fold<int>(0, (sum, g) => sum + g.okCount);

  int get _fastest {
    final list = <int>[];
    for (final g in _groups) {
      list.addAll(g.oks.map((e) => e.ms!));
    }
    if (list.isEmpty) return 0;
    list.sort();
    return list.first;
  }

  int get _average {
    final list = <int>[];
    for (final g in _groups) {
      list.addAll(g.oks.map((e) => e.ms!));
    }
    if (list.isEmpty) return 0;
    return list.reduce((a, b) => a + b) ~/ list.length;
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    const tint = Color(0xFFF0A93B);
    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        centerTitle: false,
        titleSpacing: 0,
        title: Text(
          '检测与调试',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded, color: colors.onSurface),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 36),
        children: [
          _pageHeader(colors),
          const SizedBox(height: 14),
          _summary(colors, tint),
          const SizedBox(height: 14),
          if (_hint.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 12),
              child: Text(
                _hint,
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary,
                  fontSize: 12.5,
                ),
              ),
            ),
          for (final g in _groups) ...[
            _groupCard(colors, tint, g),
            const SizedBox(height: 12),
          ],
          const SizedBox(height: 4),
          _retryButton(colors, tint),
          const SizedBox(height: 10),
          Center(
            child: Text(
              '只测插件已声明的音质档位 · 每档真取一次播放直链',
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 11.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 页头：大标题 + 一行说明（与「音源检测报告」版式一致）。
  Widget _pageHeader(MiuixColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, top: 2),
          child: Text(
            '音源检测报告',
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 22,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.only(left: 2),
          child: Text(
            '全部平台逐档真取一次流 · 每档 1 条样本 · 只测插件已声明的档位',
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 11.5,
              height: 1.3,
            ),
          ),
        ),
      ],
    );
  }

  Widget _summary(MiuixColors colors, Color tint) {
    final done = _running ? _doneTiers : _totalTiers;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _stat(colors, '平台', '${_groups.length} 个'),
              _divider(colors),
              _stat(colors, '可用', '$_okTiers/$_totalTiers'),
              _divider(colors),
              _stat(colors, '最快', _fastest == 0 ? '—' : '$_fastest ms'),
              _divider(colors),
              _stat(
                colors,
                '总耗时',
                _running && _elapsedMs == 0 ? '…' : '$_elapsedMs ms',
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: _totalTiers == 0 ? 0 : done / _totalTiers,
              minHeight: 5,
              backgroundColor: colors.outline.withValues(alpha: 0.18),
              valueColor: AlwaysStoppedAnimation<Color>(tint),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _running
                ? '正在检测全部平台 · 已完成 $done/$_totalTiers 档'
                : (_groups.isEmpty
                      ? '暂无可检测音源'
                      : '检测完成 · 平均 $_average ms · 每档独立计时'),
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 11.5,
            ),
          ),
          _currentSummary(colors),
        ],
      ),
    );
  }

  /// 汇总「当前音质」这一档在各平台的可播放情况：
  /// 设置里选的是 320k 就只看各平台的 320k，别让用户在一堆档位里自己找。
  Widget _currentSummary(MiuixColors colors) {
    if (_groups.isEmpty) return const SizedBox.shrink();
    final settings = context.watch<SettingsStore>();
    var ok = 0;
    var bad = 0;
    var wait = 0;
    final badNames = <String>[];
    for (final g in _groups) {
      final t = g.tierOf(settings.qualityFor(g.key));
      if (t == null) {
        wait++;
      } else if (t.ok) {
        ok++;
      } else if (t.failed) {
        bad++;
        badNames.add(g.name);
      } else {
        wait++;
      }
    }
    final parts = <String>['当前音质：$ok 个平台可播放'];
    if (bad > 0) parts.add('$bad 个不可播放');
    if (wait > 0) parts.add('$wait 个待检测');
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        badNames.isEmpty
            ? parts.join(' · ')
            : '${parts.join(' · ')}\n不可播放：${badNames.join(' / ')}',
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: bad > 0
              ? const Color(0xFFD9534F)
              : colors.onSurfaceVariantSummary,
          fontSize: 11,
          height: 1.45,
        ),
      ),
    );
  }

  Widget _stat(MiuixColors colors, String label, String value) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _divider(MiuixColors colors) => Container(
    width: 1,
    height: 26,
    margin: const EdgeInsets.only(right: 12),
    color: colors.outline.withValues(alpha: 0.14),
  );

  Widget _groupCard(MiuixColors colors, Color tint, _Group g) {
    // 当前音质：跟着「设置 → 播放设置 / 音质」里这个平台的档位走。
    final cur = context.watch<SettingsStore>().qualityFor(g.key);
    final curTier = g.tierOf(cur);
    final doneAll = !g.running;
    final Color countColor = doneAll && g.okCount == 0
        ? const Color(0xFFD9534F)
        : const Color(0xFF2FA36B);
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        g.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 7),
                    Container(
                      padding: const EdgeInsets.fromLTRB(5, 1, 5, 1),
                      decoration: BoxDecoration(
                        color: colors.outline.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        '${g.total} 档',
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const Spacer(),
                    if (g.running)
                      Text(
                        '${g.doneCount}/${g.total} 已测',
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      )
                    else
                      Text(
                        g.okCount == 0 ? '暂不可用' : '${g.okCount} 档可播放',
                        style: TextStyle(
                          color: countColor,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        g.song.isEmpty ? g.stateText : g.song,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: g.song.isEmpty
                              ? colors.onSurfaceVariantSummary
                              : tint,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    _currentQualityPill(colors, cur, curTier),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
            child: LayoutBuilder(
              builder: (context, box) {
                const gap = 8.0;
                final w = (box.maxWidth - gap) / 2;
                final rows = <Widget>[];
                for (var i = 0; i < g.tiers.length; i += 2) {
                  rows.add(
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: w,
                          child: _tierCell(colors, tint, g.tiers[i], cur),
                        ),
                        const SizedBox(width: gap),
                        SizedBox(
                          width: w,
                          child: i + 1 < g.tiers.length
                              ? _tierCell(colors, tint, g.tiers[i + 1], cur)
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ),
                  );
                  if (i + 2 < g.tiers.length) {
                    rows.add(const SizedBox(height: gap));
                  }
                }
                return Column(children: rows);
              },
            ),
          ),
        ],
      ),
    );
  }

  /// 「当前音质 320k · 可播放 45ms」胶囊：一眼看出设置里选中的那一档
  /// 在这台设备 / 这个账号上到底能不能播。
  Widget _currentQualityPill(MiuixColors colors, String cur, _Tier? t) {
    const green = Color(0xFF2FA36B);
    const red = Color(0xFFD9534F);
    Color fg;
    String tail;
    if (t == null) {
      fg = colors.onSurfaceVariantSummary;
      tail = '不在档位表';
    } else if (t.pending) {
      fg = colors.onSurfaceVariantSummary;
      tail = '待检测';
    } else if (t.running) {
      fg = const Color(0xFFF0A93B);
      tail = '检测中';
    } else if (t.ok) {
      fg = green;
      tail = '可播放';
    } else {
      fg = red;
      tail = t.timeout ? '超时' : '不可播放';
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 1.5, 6, 1.5),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '当前 $cur',
            style: TextStyle(
              color: fg,
              fontSize: 10,
              fontWeight: FontWeight.w700,
            ),
          ),
          Text(
            ' · $tail',
            style: TextStyle(
              color: fg.withValues(alpha: 0.9),
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// 一格档位：档名 + 状态点 / 体积 + 规格说明，两列横排。
  Widget _tierCell(
    MiuixColors colors,
    Color tint,
    _Tier t,
    String currentKey,
  ) {
    final ok = t.ok;
    final bad = t.failed;
    final isCur = t.key == currentKey;
    const green = Color(0xFF2FA36B);
    const red = Color(0xFFD9534F);
    final Color accent = ok
        ? colors.onSurface
        : colors.onSurface.withValues(alpha: 0.55);
    final Color bg = ok
        ? green.withValues(alpha: 0.06)
        : (bad ? red.withValues(alpha: 0.05) : colors.outline.withValues(alpha: 0.045));
    final String sub = t.running
        ? '正在取流…'
        : (ok
              ? (t.desc.isEmpty ? '整首可播放' : t.desc)
              : (bad
                    ? (t.timeout
                          ? '取流超时 · 不可播放'
                          : (t.desc.isEmpty ? '不可播放' : '${t.desc} · 不可播放'))
                    : (t.desc.isEmpty ? '待检测' : t.desc)));
    return Container(
      height: 96,
      padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isCur
              ? tint.withValues(alpha: 0.50)
              : colors.outline.withValues(alpha: 0.09),
          width: isCur ? 1.3 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  t.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (isCur) ...[
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.fromLTRB(4, 0.5, 4, 0.5),
                  decoration: BoxDecoration(
                    color: tint.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '当前',
                    style: TextStyle(
                      color: tint,
                      fontSize: 8.5,
                      fontWeight: FontWeight.w800,
                      height: 1.2,
                    ),
                  ),
                ),
              ],
              const Spacer(),
              if (t.running)
                const MiuSpinner(
                  size: 13,
                  color: Color(0xFFF2C14E),
                  strokeWidth: 1.5,
                )
              else if (ok)
                const Icon(Icons.check_circle_rounded, size: 15, color: green)
              else if (bad)
                const Icon(Icons.cancel_rounded, size: 15, color: red)
              else
                Icon(
                  Icons.radio_button_unchecked_rounded,
                  size: 13,
                  color: colors.onSurfaceVariantSummary.withValues(alpha: 0.45),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                _sizeLabel(t.bytes),
                style: TextStyle(
                  color: accent,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  height: 1,
                ),
              ),
              if (ok && t.ms != null)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Text(
                    '${t.ms} ms',
                    style: const TextStyle(
                      color: green,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      height: 1,
                    ),
                  ),
                ),
            ],
          ),
          const Spacer(),
          Text(
            sub,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: bad
                  ? red.withValues(alpha: 0.88)
                  : colors.onSurfaceVariantSummary,
              fontSize: 9.5,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }

  /// 体积展示：拿不到 Content-Length 时给「—」，不假装 0 MB。
  String _sizeLabel(int? bytes) {
    if (bytes == null || bytes <= 0) return '—';
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    final kb = (bytes / 1024).round();
    return kb < 1 ? '<1 KB' : '$kb KB';
  }

  Widget _retryButton(MiuixColors colors, Color tint) {
    return SizedBox(
      height: 46,
      child: FilledButton(
        onPressed: _running ? null : _start,
        style: FilledButton.styleFrom(
          backgroundColor: tint,
          disabledBackgroundColor: tint.withValues(alpha: 0.35),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (_running)
              const Padding(
                padding: EdgeInsets.only(right: 8),
                child: MiuSpinner(size: 16, color: Colors.white),
              )
            else
              const Padding(
                padding: EdgeInsets.only(right: 6),
                child: Icon(Icons.refresh_rounded, size: 18),
              ),
            Text(
              _running ? '检测中…' : '全部重新检测',
              style: const TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
