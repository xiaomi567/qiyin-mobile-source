import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/music_sheet.dart';
import '../../models/music_track.dart';
import '../../models/platform_quality.dart';
import '../../plugins/music_plugin.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/download_service.dart';
import '../../services/license_service.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../../services/rank_service.dart';
import '../../services/settings_store.dart';
import 'player_page.dart';
import 'ranks_page.dart';
import 'sheet_page.dart';
import '../widgets/song_tile.dart';
import '../../core/net_image.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.initialSource,
    this.autofocus = false,
  });

  final String initialSource;

  /// 从首页搜索框点进来时自动聚焦并弹出键盘（等入场动画走完再弹，
  /// 免得键盘上推把正在跑的转场顶掉）。
  final bool autofocus;

  @override
  SearchPageState createState() => SearchPageState();
}

class SearchPageState extends State<SearchPage> {
  final TextEditingController _controller = TextEditingController();
  int _tab = 0;
  List<ArtistItem> _artists = const [];
  List<RecommendedSheet> _albums = const [];
  List<RecommendedSheet> _sheets = const [];
  late String _source = widget.initialSource;

  /// 分类 tab 跟随平台胶囊：多数音源插件只提供「单曲搜索」，没有独立的
  /// 歌手 / 专辑 / 歌单接口，所以用该平台自己的搜索结果按歌手名、专辑名
  /// 聚合出三类详情页，歌曲缓存在这里（key = '$tab|$name'）。
  /// 'all'（全平台）与 'wy'（网易云）仍走 RankService 的原生分类接口。
  final Map<String, List<MusicTrack>> _typedTracks = {};

  bool get _followPlatform => _source != 'all' && _source != 'wy';

  List<MusicTrack> _results = [];

  /// 长按结果进入多选（批量下载）。
  bool _selecting = false;
  final Set<String> _selected = <String>{};
  bool _downloading = false;
  int _dlDone = 0;
  int _dlTotal = 0;

  /// 批量下载自定义音质：null 表示按各音源自己的默认档位。
  String? _pickedQuality;
  bool _loading = false;
  String? _error;
  String _lastKeyword = '';
  int _page = 1;
  int _requestToken = 0;

  // 网易云热歌榜 / 飙升榜（搜索时暂时隐藏）
  List<MusicTrack> _hotSongs = [];
  List<MusicTrack> _surgeSongs = [];
  List<MusicTrack> _newSongs = [];
  List<MusicTrack> _rapSongs = [];
  List<MusicTrack> _guofengSongs = [];
  static const _hotChartId = '3778678';
  static const _surgeChartId = '19723756';
  static const _newChartId = '3779629';
  static const _rapChartId = '19728365';
  // 网易云国风榜
  static const _guofengChartId = '5059642708';

  /// 搜索历史（本地持久化，最近 12 条）
  static const String _historyKey = 'search.history';
  List<String> _history = <String>[];

  /// 搜索联想：输入时下拉提示（网易云 suggest）
  List<String> _suggestions = <String>[];
  Timer? _suggestTimer;
  int _suggestToken = 0;

  /// 搜索框焦点：从首页点进来时自动聚焦。
  final FocusNode _focus = FocusNode();
  Timer? _autofocusTimer;

  @override
  void initState() {
    super.initState();
    _loadCharts();
    _loadHistory();
    if (widget.autofocus) {
      _autofocusTimer = Timer(const Duration(milliseconds: 320), () {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  Future<void> _loadHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_historyKey) ?? const <String>[];
      if (!mounted) return;
      setState(() => _history = list);
    } catch (_) {}
  }

  Future<void> _rememberKeyword(String keyword) async {
    final word = keyword.trim();
    if (word.isEmpty) return;
    final next = <String>[word, ..._history.where((e) => e != word)];
    if (next.length > 12) next.removeRange(12, next.length);
    setState(() => _history = next);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_historyKey, next);
    } catch (_) {}
  }

  Future<void> _clearHistory() async {
    setState(() => _history = <String>[]);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_historyKey);
    } catch (_) {}
  }

  Future<void> _loadCharts() async {
    final rank = context.read<RankService>();
    try {
      final results = await Future.wait([
        rank.fetchSongs(_hotChartId, limit: 12),
        rank.fetchSongs(_surgeChartId, limit: 12),
        rank.fetchSongs(_newChartId, limit: 12),
        rank.fetchSongs(_rapChartId, limit: 12),
        rank.fetchSongs(_guofengChartId, limit: 12),
      ]);
      if (!mounted) return;
      setState(() {
        _hotSongs = results[0];
        _surgeSongs = results[1];
        _newSongs = results[2];
        _rapSongs = results[3];
        _guofengSongs = results[4];
      });
    } catch (_) {}
  }

  void _playChart(MusicTrack track, List<MusicTrack> queue) {
    context
        .read<PlayerService>()
        .playTrack(track, queue: queue, channel: 'search');
    context.read<LibraryStore>().addRecent(track);
    Navigator.of(context).push(phonePlayerRoute<void>());
  }

  @override
  void didUpdateWidget(covariant SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSource != oldWidget.initialSource) {
      updateSource(widget.initialSource);
    }
  }

  void updateSource(String source, {bool autoSearch = true}) {
    if (!mounted) return;
    final changed = _source != source;
    setState(() {
      _source = source;
    });
    // 记住当前音源：音源配置管理里会给它标「使用中」。
    if (source != 'all') {
      try {
        context.read<SettingsStore>().setSearchSource(source);
      } catch (_) {}
      // 切到某个音源就把它的 JS 沙箱先热起来：等用户敲完关键词、按下
      // 搜索时基本已经 ready，不用现场等 1~3 秒的 QuickJS 冷启动。
      try {
        context.read<PluginManager>().prewarmSource(source);
      } catch (_) {}
    }
    // Apple Music：开关由「备用音源」页决定，这里不再自动点亮。
    // 以前点一下胶囊就 ensureApple() + setEnabled(true)，结果就是
    // 「只要点过 Apple，下次启动它又是开着的」，和默认关闭的设定相反。
    // 输入框里已有关键词时，点平台标签立即按该平台搜索
    if (autoSearch && changed && _controller.text.trim().isNotEmpty) {
      _search();
    }
  }

  @override
  void dispose() {
    _suggestTimer?.cancel();
    _autofocusTimer?.cancel();
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// 输入防抖 280ms 后拉搜索联想
  void _onQueryChanged(String value) {
    _suggestTimer?.cancel();
    final word = value.trim();
    if (word.isEmpty) {
      if (mounted && _suggestions.isNotEmpty) {
        setState(() => _suggestions = const []);
      }
      return;
    }
    _suggestTimer = Timer(const Duration(milliseconds: 280), () async {
      final token = ++_suggestToken;
      try {
        final list = await context.read<RankService>().fetchSuggest(word);
        if (!mounted || token != _suggestToken) return;
        setState(() => _suggestions = list);
      } catch (_) {}
    });
  }

  /// 正在输入、还没按下搜索时，显示联想下拉
  bool get _showSuggest {
    final word = _controller.text.trim();
    return word.isNotEmpty && word != _lastKeyword && _suggestions.isNotEmpty;
  }

  Widget _buildSuggestList(dynamic colors) {
    return ListView.builder(
      padding: const EdgeInsets.only(top: 6, bottom: 120),
      itemCount: _suggestions.length,
      itemBuilder: (context, i) {
        final word = _suggestions[i];
        return InkWell(
          onTap: () {
            _controller.text = word;
            _controller.selection = TextSelection.fromPosition(
              TextPosition(offset: word.length),
            );
            _search();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            child: Row(
              children: [
                Icon(
                  Icons.search_rounded,
                  size: 18,
                  color: colors.onSurfaceVariantSummary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    word,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 15, color: colors.onSurface),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _searchTyped(String keyword) async {
    // 请求令牌：快速切换「歌手 / 专辑 / 歌单」时，先发出的请求可能后返回，
    // 没有令牌会把旧结果盖到新 tab 上（表现为切了 tab 显示的还是上一类）。
    final token = ++_requestToken;
    final tab = _tab;
    final followPlatform = _followPlatform;
    setState(() {
      _loading = true;
      _error = null;
      _lastKeyword = keyword;
      // 切平台 / 切 tab 先把上一批结果清掉，别把旧平台的内容留在屏幕上。
      _typedTracks.clear();
      _artists = const [];
      _albums = const [];
      _sheets = const [];
    });
    try {
      if (followPlatform) {
        final manager = context.read<PluginManager>();
        // Apple Music 的「专辑」tab 直接问 iTunes 要专辑列表：
        // 从单曲结果里聚合经常漏（一张专辑只命中一两首就被挤掉），
        // 专辑接口拿到的 collectionId 还能点进去拉整张曲目。
        if (tab == 2 && manager.isAppleMusicSource(_source)) {
          final albums = await manager.searchAppleAlbums(_source, keyword);
          if (!mounted || token != _requestToken) return;
          setState(() {
            _albums = [
              for (final a in albums)
                RecommendedSheet(
                  id: a.id,
                  name: a.name,
                  cover: a.cover,
                  playCount: a.trackCount,
                ),
            ];
            if (_albums.isEmpty) {
              _error = '${_sourceName(_source)} 没有找到相关专辑';
            }
          });
          return;
        }
        // 分类 tab 跟随平台胶囊：拿这个平台自己的搜索结果，按歌手 / 专辑
        // 聚合成详情页。切胶囊时 updateSource 会带着关键词重新走这里。
        final tracks = await manager.searchBySourceId(_source, keyword);
        if (!mounted || token != _requestToken) return;
        _fillTypedFromPlatform(tab, tracks, keyword);
        if (mounted) {
          setState(() {
            if (_typedCount(tab) == 0) {
              _error = '${_sourceName(_source)} 没有找到相关'
                  '${const ['', '歌手', '专辑', '歌单'][tab]}';
            }
          });
        }
        return;
      }
      // 全平台 / 网易云：沿用原生分类接口，结果更全也更准。
      final service = context.read<RankService>();
      if (tab == 1) {
        final list = await service.searchArtists(keyword, limit: 30);
        if (!mounted || token != _requestToken) return;
        setState(() {
          _artists = list;
          if (list.isEmpty) _error = '没有找到相关歌手';
        });
      } else if (tab == 2) {
        final list = await service.searchAlbums(keyword, limit: 30);
        if (!mounted || token != _requestToken) return;
        setState(() {
          _albums = list;
          if (list.isEmpty) _error = '没有找到相关专辑';
        });
      } else {
        final list = await service.searchPlaylists(keyword, limit: 30);
        if (!mounted || token != _requestToken) return;
        setState(() {
          _sheets = list;
          if (list.isEmpty) _error = '没有找到相关歌单';
        });
      }
    } catch (e) {
      if (!mounted || token != _requestToken) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted && token == _requestToken) {
        setState(() => _loading = false);
      }
    }
  }

  int _typedCount(int tab) => tab == 1
      ? _artists.length
      : (tab == 2 ? _albums.length : _sheets.length);

  static final RegExp _artistSep = RegExp(r'[/、,，;；&|]+');

  /// 一首歌可能挂多个歌手（"A / B"），拆开分别归到各自的歌手页。
  /// 最多取前两位，避免「群星」「 Various Artists 」把列表刷爆。
  List<String> _splitArtists(String raw) => raw
      .split(_artistSep)
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty && e != '未知歌手')
      .take(2)
      .toList();

  /// 把某个平台的单曲搜索结果聚合成「歌手 / 专辑 / 歌单」三类条目。
  /// 所有曲目都来自该平台，详情页的 source 也是该平台，点开即可播放。
  void _fillTypedFromPlatform(
    int tab,
    List<MusicTrack> tracks,
    String keyword,
  ) {
    _typedTracks.clear();
    _artists = const [];
    _albums = const [];
    _sheets = const [];
    final usable = tracks
        .where((e) => e.title.trim().isNotEmpty)
        .toList(growable: false);
    if (usable.isEmpty) return;
    final platform = _sourceName(_source);

    if (tab == 1) {
      final groups = <String, List<MusicTrack>>{};
      for (final t in usable) {
        for (final name in _splitArtists(t.artist)) {
          groups.putIfAbsent(name, () => <MusicTrack>[]).add(t);
        }
      }
      final ranked = groups.entries.toList()
        ..sort((a, b) => b.value.length.compareTo(a.value.length));
      _artists = [
        for (final e in ranked)
          ArtistItem(
            id: e.key,
            name: e.key,
            avatar: e.value.first.cover,
          ),
      ];
      for (final e in ranked) {
        _typedTracks['1|${e.key}'] = e.value;
      }
      return;
    }

    if (tab == 2) {
      final groups = <String, List<MusicTrack>>{};
      for (final t in usable) {
        final name = t.album.trim();
        if (name.isEmpty || name == '未知专辑') continue;
        groups.putIfAbsent(name, () => <MusicTrack>[]).add(t);
      }
      final ranked = groups.entries.toList()
        ..sort((a, b) => b.value.length.compareTo(a.value.length));
      _albums = [
        for (final e in ranked)
          RecommendedSheet(
            id: e.key,
            name: e.key,
            cover: e.value.first.cover,
            playCount: e.value.length,
          ),
      ];
      for (final e in ranked) {
        _typedTracks['2|${e.key}'] = e.value;
      }
      return;
    }

    // 歌单：多数平台没有对外的歌单搜索接口，用「整份搜索结果」+
    // 按歌手拆出的精选合集充当歌单页，内容依旧全部来自当前平台。
    final sheets = <RecommendedSheet>[];
    final allName = '$keyword · $platform歌曲';
    sheets.add(
      RecommendedSheet(
        id: 'all-$keyword',
        name: allName,
        cover: usable.first.cover,
        playCount: usable.length,
      ),
    );
    _typedTracks['3|$allName'] = usable;
    final byArtist = <String, List<MusicTrack>>{};
    for (final t in usable) {
      for (final name in _splitArtists(t.artist)) {
        byArtist.putIfAbsent(name, () => <MusicTrack>[]).add(t);
      }
    }
    final ranked = byArtist.entries.toList()
      ..sort((a, b) => b.value.length.compareTo(a.value.length));
    for (final e in ranked.take(20)) {
      final name = '${e.key} · 精选';
      sheets.add(
        RecommendedSheet(
          id: 'artist-${e.key}',
          name: name,
          cover: e.value.first.cover,
          playCount: e.value.length,
        ),
      );
      _typedTracks['3|$name'] = e.value;
    }
    _sheets = sheets;
  }

  /// 点专辑：Apple Music 走 collectionId 拉整张；其它源沿用原来的现场拉取。
  Future<void> _openAlbum(RecommendedSheet album) async {
    final cached = _typedTracks['2|${album.name}'];
    if (cached != null && cached.isNotEmpty) {
      _pushTypedSheet(album.name, album.cover, cached, _source);
      return;
    }
    final manager = context.read<PluginManager>();
    if (manager.isAppleMusicSource(_source)) {
      final tracks = await manager.appleAlbumTracks(_source, album.id);
      if (!mounted) return;
      if (tracks.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('这张专辑暂时取不到曲目，换一首歌试试')),
        );
        return;
      }
      _pushTypedSheet(album.name, album.cover, tracks, _source);
      return;
    }
    await _openTyped(
      () => context.read<RankService>().fetchAlbumSongs(album.id),
      album.name,
      album.cover,
      'wy',
    );
  }

  /// 点分类结果：平台聚合出来的直接开该平台的详情页；
  /// 全平台 / 网易云仍走 RankService 现场拉歌曲。
  Future<void> _openTypedEntry(
    int tab,
    String name,
    String? cover,
    Future<List<MusicTrack>> Function() loader,
  ) async {
    final cached = _typedTracks['$tab|$name'];
    if (cached != null && cached.isNotEmpty) {
      _pushTypedSheet(name, cover, cached, _source);
      return;
    }
    await _openTyped(loader, name, cover, 'wy');
  }

  void _pushTypedSheet(
    String title,
    String? cover,
    List<MusicTrack> tracks,
    String source,
  ) {
    Navigator.of(context).push(
      appleRoute(
        SheetPage(
          sheet: MusicSheet(
            id: 'search-$source-$title',
            title: title,
            author: _sourceName(source),
            cover: cover,
            tracks: tracks,
            source: source,
          ),
        ),
      ),
    );
  }

  Widget _typedView(MiuixColors colors) {
    final double size = 52;
    Widget tile({
      required String title,
      required String? cover,
      String? subtitle,
      required VoidCallback onTap,
      bool circle = false,
    }) {
      return InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(circle ? size : 12),
                child: SizedBox(
                  width: size,
                  height: size,
                  child: cover == null || cover.isEmpty
                      ? Container(color: colors.surfaceContainerHighest)
                      : Image.network(
                          cover,
                          headers: imageHeaders(cover),
                          // 列表缩略图按显示尺寸解码：500×500 原图一张约 1MB，
                          // 50 条结果就是几十 MB，长用会因 GC 频繁出现卡顿
                          cacheWidth: (size * 3).round(),
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) =>
                              Container(color: colors.surfaceContainerHighest),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (subtitle != null && subtitle.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: colors.onSurfaceVariantActions,
                size: 20,
              ),
            ],
          ),
        ),
      );
    }

    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }

    final items = <Widget>[];
    if (_tab == 1) {
      for (final artist in _artists) {
        items.add(
          tile(
            title: artist.name,
            cover: artist.avatar,
            subtitle: _followPlatform
                ? '${_sourceName(_source)} · 歌手'
                : '歌手',
            circle: true,
            onTap: () => _openTypedEntry(
              1,
              artist.name,
              artist.avatar,
              () => context.read<RankService>().fetchArtistSongs(artist.id),
            ),
          ),
        );
      }
    } else if (_tab == 2) {
      for (final album in _albums) {
        items.add(
          tile(
            title: album.name,
            cover: album.cover,
            subtitle: _followPlatform
                ? '${_sourceName(_source)} · 专辑'
                : '专辑',
            onTap: () => _openAlbum(album),
          ),
        );
      }
    } else {
      for (final sheet in _sheets) {
        items.add(
          tile(
            title: sheet.name,
            cover: sheet.cover,
            subtitle: _followPlatform
                ? '${_sourceName(_source)} · ${sheet.playCount} 首'
                : '${sheet.playCountText} 播放',
            onTap: () => _openTypedEntry(
              3,
              sheet.name,
              sheet.cover,
              () => context.read<RankService>().fetchSongs(sheet.id),
            ),
          ),
        );
      }
    }

    if (items.isEmpty) {
      return Center(
        child: Text(
          _lastKeyword.isEmpty ? '输入关键词开始搜索' : '暂无结果',
          style: TextStyle(color: colors.onSurfaceVariantSummary, fontSize: 13),
        ),
      );
    }
    // 结果从 20 条提到 50 条后，一次性构建全部卡片（含封面图）会让
    // 搜索返回瞬间明显卡顿；改用 builder 只构建可见的几条。
    return ListView.builder(
      padding: const EdgeInsets.only(top: 4, bottom: 140),
      itemCount: items.length,
      itemBuilder: (_, i) => items[i],
    );
  }

  Future<void> _openTyped(
    Future<List<MusicTrack>> Function() loader,
    String title,
    String? cover,
    String source,
  ) async {
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
    );
    try {
      final tracks = await loader();
      if (!mounted) return;
      navigator.pop();
      if (tracks.isEmpty) {
        messenger.showSnackBar(const SnackBar(content: Text('该内容暂无歌曲')));
        return;
      }
      navigator.push(
        appleRoute(
          SheetPage(
            sheet: MusicSheet(
              id: 'search-$title',
              title: title,
              author: '网易云音乐',
              cover: cover,
              tracks: tracks,
              source: source,
            ),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      navigator.pop();
      messenger.showSnackBar(SnackBar(content: Text('加载失败：$e')));
    }
  }

  Future<void> _search({bool loadMore = false}) async {
    final keyword = _controller.text.trim();
    if (keyword.isEmpty) return;
    // 分类搜索（歌手 / 专辑 / 歌单）不参与「加载更多」的防重入：
    // 原来统一用 _loading 拦截，切 tab 时若上一次请求还没回来就直接 return，
    // 表现为点了「歌手 / 专辑 / 歌单」毫无反应。
    if (_tab != 0) {
      await _searchTyped(keyword);
      return;
    }
    if (_loading) return;

    final manager = context.read<PluginManager>();
    final options = manager.searchableSources;
    // 全平台：不限单一音源，所有已启用的源一起搜，结果交错合并
    final allMode = _source == 'all';
    SourceOption? option;
    for (final item in options) {
      if (item.id == _source) option = item;
    }
    if (!allMode && option == null) {
      // 插件可能是冷启动还没跑完 / 上次加载失败：这里自动重试一次再判定，
      // 避免用户看到「尚未就绪」后还要手动去插件页重载。
      final retry = manager.plugins.where(
        (p) => p.status == PluginStatus.error || p.status == PluginStatus.idle,
      );
      for (final p in retry) {
        try {
          await p.initialize();
        } catch (_) {}
      }
      for (final item in manager.searchableSources) {
        if (item.id == _source) option = item;
      }
      // 仍然是空：说明这个源在这台机器上根本不存在（首页默认的 wy 被移除 /
      // 内置源全撤）。与其弹「网易云尚未就绪」这种误导提示，不如直接落到
      // 第一个可用源上（通常是 Apple Music）。
      if (option == null && manager.searchableSources.isNotEmpty) {
        option = manager.searchableSources.first;
        final fixed = option.id;
        if (mounted) setState(() => _source = fixed);
      }
      if (option == null) {
        setState(() {
          _error = '${_sourceName(_source)} 尚未就绪，请到「设置 → 插件」重新加载';
          _results = [];
        });
        return;
      }
    }

    final page = loadMore ? _page + 1 : 1;
    final token = ++_requestToken;
    setState(() {
      _loading = true;
      _error = null;
      if (!loadMore) {
        _results = [];
        _lastKeyword = keyword;
      }
    });

    try {
      List<MusicTrack> list;
      String? hitSource;
      if (allMode) {
        final tasks = options.map(
          (o) => manager
              .search(o, keyword, page: page)
              .catchError((_) => <MusicTrack>[]),
        );
        final lists = await Future.wait(tasks);
        list = _mergeAllSources(lists);
      } else if (loadMore) {
        // 分页沿用当前源，保持页码语义清晰（顺延只在首次搜索生效）。
        list = await manager.search(option!, keyword, page: page);
      } else {
        // 单源搜索：当前源搜不到 / 报错时，按启用顺序自动顺延下一个源。
        final hit = await manager.searchWithFallback(
          option!,
          keyword,
          page: page,
        );
        list = hit.tracks;
        hitSource = hit.option.id;
      }
      if (!mounted || token != _requestToken) return;
      setState(() {
        // 顺延命中了别的源：同步胶囊选中态，让用户看到真正生效的音源。
        if (hitSource != null && hitSource != _source) _source = hitSource;
        _page = page;
        _results = loadMore ? [..._results, ...list] : list;
        if (_results.isEmpty) _error = '没有找到相关歌曲';
      });
      // 结果一到就后台预热这些平台的导入脚本沙箱：点歌时第一下就能命中，
      // 不会因为「脚本还没建好」要点两三次才出声。
      manager.warmImportedForSources(list.map((e) => e.source));
      if (!loadMore) await _rememberKeyword(keyword);
    } catch (e) {
      if (!mounted || token != _requestToken) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted && token == _requestToken) {
        setState(() => _loading = false);
      }
    }
  }

  /// 全平台结果合并：各源轮流取一首，让每个平台都能露头；
  /// 按「歌名+歌手」去重，避免同一首歌被多个源重复刷屏。
  List<MusicTrack> _mergeAllSources(List<List<MusicTrack>> lists) {
    final out = <MusicTrack>[];
    final seen = <String>{};
    var index = 0;
    var added = true;
    while (added && index < 60) {
      added = false;
      for (final list in lists) {
        if (index >= list.length) continue;
        final t = list[index];
        final key = '${t.title.toLowerCase()}|${t.artist.toLowerCase()}';
        if (seen.add(key)) {
          out.add(t);
          added = true;
        }
      }
      index++;
    }
    return out;
  }

  void _play(MusicTrack track) {
    final player = context.read<PlayerService>();
    // 点击立即触发取流播放：即使点的就是当前显示的那首，也要交给
    // playTrack 判断 —— 冷启动恢复 / 上次取流失败时它并没有音源，
    // 以前这里直接打开播放页就 return，用户只能再点一次播放键。
    player.playTrack(track, queue: _results, channel: 'search');
    context.read<LibraryStore>().addRecent(track);
    Navigator.of(context).push(phonePlayerRoute<void>());
  }

  void _toggleSelect(MusicTrack track) {
    setState(() {
      if (!_selected.add(track.uid)) _selected.remove(track.uid);
      if (_selected.isEmpty) _selecting = false;
    });
  }

  /// 长按批量选择时的「自定义音质」弹窗。选项与下载页一致（通用四档），
  /// 选中的档位会作为 qualityOverride 传给整批下载。
  Future<void> _pickBatchQuality() async {
    final colors = MiuixTheme.of(context).colors;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Text(
                '批量下载 · 选择音质',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            InkWell(
              onTap: () => Navigator.of(ctx).pop(''),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '跟随各音源默认',
                        style: TextStyle(color: colors.onSurface, fontSize: 14.5),
                      ),
                    ),
                    if (_pickedQuality == null)
                      Icon(
                        Icons.check_circle_rounded,
                        size: 20,
                        color: colors.primary,
                      ),
                  ],
                ),
              ),
            ),
            for (final key in DownloadService.qualities)
              InkWell(
                onTap: () => Navigator.of(ctx).pop(key),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          qualityLabelOf(key),
                          style: TextStyle(
                            color: colors.onSurface,
                            fontSize: 14.5,
                          ),
                        ),
                      ),
                      if (_pickedQuality == key)
                        Icon(
                          Icons.check_circle_rounded,
                          size: 20,
                          color: colors.primary,
                        ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _pickedQuality = picked.isEmpty ? null : picked);
  }

  Future<void> _downloadSelected() async {
    if (_downloading || _selected.isEmpty) return;
    final tracks = _results.where((t) => _selected.contains(t.uid)).toList();
    if (tracks.isEmpty) return;
    final manager = context.read<PluginManager>();
    setState(() {
      _downloading = true;
      _dlDone = 0;
      _dlTotal = tracks.length;
    });
    final ok = await DownloadService.instance.startBatch(
      tracks,
      manager,
      qualityOverride: _pickedQuality,
      onProgress: (done, total) {
        if (!mounted) return;
        setState(() {
          _dlDone = done;
          _dlTotal = total;
        });
      },
    );
    if (!mounted) return;
    setState(() {
      _downloading = false;
      _selecting = false;
      _selected.clear();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('批量下载完成 $ok / ${tracks.length} 首')),
    );
  }

  Widget _selectionBar(MiuixColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 10, 0),
      child: Row(
        children: [
          IconButton(
            onPressed: () => setState(() {
              _selecting = false;
              _selected.clear();
            }),
            icon: Icon(Icons.close_rounded, color: colors.onSurface),
          ),
          Text(
            '已选 ${_selected.length} 首',
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          const Spacer(),
          TextButton(
            onPressed: () => setState(() {
              if (_selected.length == _results.length) {
                _selected.clear();
              } else {
                _selected
                  ..clear()
                  ..addAll(_results.map((e) => e.uid));
              }
            }),
            child: Text(
              _selected.length == _results.length ? '取消全选' : '全选',
              style: TextStyle(color: colors.onSurface, fontSize: 13.5),
            ),
          ),
          if (LicenseService.instance.premium)
            TextButton(
              onPressed: _downloading ? null : _pickBatchQuality,
              child: Text(
                '音质${_pickedQuality == null ? '' : '·${qualityLabelOf(_pickedQuality!)}'}',
                style: TextStyle(color: colors.onSurface, fontSize: 13.5),
              ),
            ),
          if (LicenseService.instance.premium)
            GestureDetector(
              onTap: _downloading ? null : _downloadSelected,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: colors.primary,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Text(
                  _downloading ? '$_dlDone/$_dlTotal' : '下载',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<PluginManager>();
    final library = context.watch<LibraryStore>();
    final player = context.watch<PlayerService>();
    final colors = MiuixTheme.of(context).colors;
    final options = manager.searchableSources;

    // 当前选中的音源可能「不存在」：首页默认传的是 wy，而网易云在这台
    // 机器上可能被移除 / 没启用；用户明明打开的是苹果，搜索页却顶着
    // 「网易云音乐 尚未就绪」。这里按第一个可用源渲染，并把 _source 修正过来。
    var effectiveSource = _source;
    if (options.isNotEmpty &&
        _source != 'all' &&
        !options.any((o) => o.id == _source)) {
      effectiveSource = options.first.id;
      final fixed = effectiveSource;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _source != fixed) {
          setState(() => _source = fixed);
          try {
            context.read<SettingsStore>().setSearchSource(fixed);
          } catch (_) {}
        }
      });
    }

    final showCharts =
        _results.isEmpty &&
        _lastKeyword.isEmpty &&
        !_loading &&
        (_hotSongs.isNotEmpty ||
            _surgeSongs.isNotEmpty ||
            _newSongs.isNotEmpty ||
            _rapSongs.isNotEmpty ||
            _guofengSongs.isNotEmpty);

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Column(
          children: [
            if (_selecting) _selectionBar(colors),
            if (!_selecting)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 10, 0),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: Icon(
                      Icons.arrow_back_ios_new_rounded,
                      size: 19,
                      color: colors.onSurface,
                    ),
                  ),
                  Expanded(
                    child: Container(
                      height: 46,
                      decoration: BoxDecoration(
                        color: colors.surfaceContainer,
                        borderRadius: BorderRadius.circular(23),
                      ),
                      child: TextField(
                        controller: _controller,
                        focusNode: _focus,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => _search(),
                        onChanged: _onQueryChanged,
                        style: TextStyle(color: colors.onSurface, fontSize: 15),
                        decoration: InputDecoration(
                          hintText: '搜索歌曲、歌手、专辑、歌单',
                          hintStyle: TextStyle(
                            color: colors.onSurfaceVariantSummary,
                            fontSize: 15,
                          ),
                          prefixIcon: Icon(
                            Icons.search_rounded,
                            size: 20,
                            color: colors.onSurfaceVariantSummary,
                          ),
                          border: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 13,
                          ),
                        ),
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _search(),
                    child: Text(
                      '搜索',
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // 关键词区：最近搜索（输入时下方会出搜索联想）
            if (_lastKeyword.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_history.isNotEmpty) ...[
                      Row(
                        children: [
                          Text(
                            '最近搜索',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: colors.onSurfaceVariantSummary,
                            ),
                          ),
                          const Spacer(),
                          GestureDetector(
                            onTap: _clearHistory,
                            child: Text(
                              '清空',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.onSurfaceVariantSummary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 7),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final word in _history)
                            _keywordChip(word, colors, history: true),
                        ],
                      ),
                      const SizedBox(height: 10),
                    ],
                  ],
                ),
              ),
            // 分类 tab：单曲 / 歌手 / 专辑 / 歌单，均走小易（网易云）接口
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 2),
              child: Row(
                children: [
                  for (var i = 0; i < 4; i++)
                    Expanded(
                      child: GestureDetector(
                        onTap: () {
                          // 「单曲」已经是选中态时，红块再点一次 = 进入音乐榜单
                          if (i == 0 && _tab == 0) {
                            // 未激活：榜单入口不展示内容，这里静默忽略。
                            if (!LicenseService.instance.premium) return;
                            Navigator.of(
                              context,
                            ).push(appleRoute(const RanksPage()));
                            return;
                          }
                          setState(() {
                            _tab = i;
                            _error = null;
                          });
                          if (_controller.text.trim().isNotEmpty) _search();
                        },
                        child: Column(
                          children: [
                            if (i == 0 && _tab == 0)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFF3B30),
                                  borderRadius: BorderRadius.circular(9),
                                ),
                                child: const Text(
                                  '单曲',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              )
                            else
                              Text(
                                const ['单曲', '歌手', '专辑', '歌单'][i],
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: i == _tab
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: i == _tab
                                      ? const Color(0xFFFF3B30)
                                      : colors.onSurfaceVariantSummary,
                                ),
                              ),
                            const SizedBox(height: 6),
                            Container(
                              height: 3,
                              width: 22,
                              decoration: BoxDecoration(
                                color: i == _tab
                                    ? const Color(0xFFFF3B30)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 36,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 18),
                itemCount: options.length + (options.isEmpty ? 1 : 0),
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  if (options.isEmpty) {
                    return Center(
                      child: MiuixText(
                        manager.isBootstrapping ? '插件加载中…' : '暂无可用音源',
                        style: MiuixTheme.of(context).textStyles.footnote2,
                        color: colors.onSurfaceVariantSummary,
                      ),
                    );
                  }
                  final option = options[index];
                  final selected = option.id == effectiveSource;
                  return _SourcePill(
                    label: option.name,
                    selected: selected,
                    onTap: () => updateSource(option.id),
                  );
                },
              ),
            ),
            const SizedBox(height: 6),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 6, 18, 6),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 16,
                      color: colors.error,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: MiuixText(
                        _error!,
                        style: MiuixTheme.of(context).textStyles.footnote2,
                        color: colors.error,
                      ),
                    ),
                  ],
                ),
              ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            Expanded(
              child: _showSuggest
                  ? _buildSuggestList(colors)
                  : _tab != 0
                  ? _typedView(colors)
                  : _results.isEmpty
                  ? (showCharts
                        ? _buildCharts(colors)
                        : Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.queue_music_rounded,
                                  size: 44,
                                  color: colors.outline,
                                ),
                                const SizedBox(height: 10),
                                MiuixText(
                                  _lastKeyword.isEmpty ? '输入关键词开始搜索' : '暂无结果',
                                  style: MiuixTheme.of(
                                    context,
                                  ).textStyles.footnote1,
                                  color: colors.onSurfaceVariantSummary,
                                ),
                                const SizedBox(height: 4),
                                MiuixText(
                                  '支持酷狗 / QQ / 网易云（LX）与汽水（MusicFree）',
                                  style: MiuixTheme.of(
                                    context,
                                  ).textStyles.footnote2,
                                  color: colors.onSurfaceVariantSummary,
                                ),
                              ],
                            ),
                          ))
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 140, top: 4),
                      itemCount: _results.length + 2,
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return InkWell(
                            onTap: () => _play(_results.first),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(18, 8, 18, 10),
                              child: Row(
                                children: [
                                  Container(
                                    width: 26,
                                    height: 26,
                                    decoration: const BoxDecoration(
                                      color: Color(0xFFFF3B30),
                                      shape: BoxShape.circle,
                                    ),
                                    child: const Icon(
                                      Icons.play_arrow_rounded,
                                      size: 18,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Text(
                                    '播放全部(${_results.length})',
                                    style: TextStyle(
                                      color: colors.onSurface,
                                      fontSize: 17,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }
                        if (index == _results.length + 1) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 18,
                              vertical: 12,
                            ),
                            child: Center(
                              child: _loading
                                  ? const SizedBox.shrink()
                                  : InkWell(
                                      onTap: () => _search(loadMore: true),
                                      borderRadius: BorderRadius.circular(12),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 6,
                                        ),
                                        child: MiuixText(
                                          '共 ${_results.length} 首 · 点击加载更多',
                                          style: MiuixTheme.of(
                                            context,
                                          ).textStyles.footnote2,
                                          color: colors.onSurfaceVariantSummary,
                                        ),
                                      ),
                                    ),
                            ),
                          );
                        }
                        final track = _results[index - 1];
                        return SongTile(
                          track: track,
                          isCurrent: player.current?.uid == track.uid,
                          isLoading:
                              player.isLoading &&
                              player.current?.uid == track.uid,
                          favorite: library.isFavorite(track),
                          selectionMode: _selecting,
                          selected: _selected.contains(track.uid),
                          onLongPress: LicenseService.instance.premium
                              ? () {
                                  setState(() => _selecting = true);
                                  if (!_selected.contains(track.uid)) {
                                    _toggleSelect(track);
                                  }
                                }
                              : null,
                          onFavorite: _selecting
                              ? null
                              : () => library.toggleFavorite(track),
                          onTap: () {
                            if (_selecting) {
                              _toggleSelect(track);
                              return;
                            }
                            _play(track);
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _keywordChip(
    String word,
    dynamic colors, {
    bool allMode = false,
    bool history = false,
  }) {
    final active = allMode && _source == 'all';
    return GestureDetector(
      onTap: () {
        if (allMode) {
          setState(() => _source = 'all');
          if (_controller.text.trim().isNotEmpty) _search();
          return;
        }
        _controller.text = word;
        _controller.selection = TextSelection.fromPosition(
          TextPosition(offset: word.length),
        );
        _search();
      },
      onLongPress: history
          ? () {
              setState(
                () => _history = _history.where((e) => e != word).toList(),
              );
            }
          : null,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active
              ? const Color(0xFFFF3B30)
              : colors.surfaceContainer.withValues(alpha: 0.9),
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
            color: active
                ? const Color(0xFFFF3B30)
                : colors.dividerLine.withValues(alpha: 0.5),
          ),
        ),
        child: Text(
          word,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? Colors.white : colors.onSurface,
          ),
        ),
      ),
    );
  }

  Widget _buildCharts(dynamic colors) {
    // 全部音乐榜单：会员专属。未激活时整块不渲染（连提示也不显示）。
    if (!LicenseService.instance.premium) {
      return const SizedBox.shrink();
    }
    return ListView(
      padding: const EdgeInsets.only(top: 4, bottom: 120),
      children: [
        // 红块入口：点这里进各平台音乐榜单（QQ / 酷狗 / 酷我 / 苹果 / 汽水）
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
          child: GestureDetector(
            onTap: () =>
                Navigator.of(context).push(appleRoute(const RanksPage())),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: const Color(0xFFFF3B30),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.leaderboard_rounded,
                    size: 19,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '全部音乐榜单',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  Text(
                    'QQ · 酷狗 · 苹果 · 汽水',
                    style: TextStyle(
                      fontSize: 11,
                      color: Colors.white.withValues(alpha: 0.85),
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: Colors.white,
                  ),
                ],
              ),
            ),
          ),
        ),
        _chartSection(
          '网易云热歌榜',
          Icons.local_fire_department_rounded,
          _hotSongs,
          colors,
        ),
        _chartSection('网易云飙升榜', Icons.trending_up_rounded, _surgeSongs, colors),
        _chartSection('网易云新歌榜', Icons.fiber_new_rounded, _newSongs, colors),
        _chartSection('网易云说唱榜', Icons.mic_rounded, _rapSongs, colors),
        _chartSection(
          '网易云国风榜',
          Icons.music_note_rounded,
          _guofengSongs,
          colors,
        ),
      ],
    );
  }

  Widget _chartSection(
    String title,
    IconData icon,
    List<MusicTrack> tracks,
    dynamic colors,
  ) {
    if (tracks.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 8),
          child: Row(
            children: [
              Icon(icon, size: 16, color: colors.primary),
              const SizedBox(width: 6),
              MiuixText(title, style: MiuixTheme.of(context).textStyles.body1),
            ],
          ),
        ),
        SizedBox(
          height: 148,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            itemCount: tracks.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final track = tracks[index];
              return InkWell(
                onTap: () => _playChart(track, tracks),
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 104,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox(
                          width: 104,
                          height: 104,
                          child: track.cover != null && track.cover!.isNotEmpty
                              ? Image.network(
                                  track.cover!,
                                  headers: imageHeaders(track.cover!),
                                  cacheWidth: 320,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => Container(
                                    color: colors.surfaceContainer,
                                    child: Icon(
                                      Icons.music_note_rounded,
                                      color: colors.outline,
                                    ),
                                  ),
                                )
                              : Container(
                                  color: colors.surfaceContainer,
                                  child: Icon(
                                    Icons.music_note_rounded,
                                    color: colors.outline,
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      Text(
                        track.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  String _sourceName(String source) {
    // 优先用胶囊自己声明的音源名（导入的自定义源也能正确显示）。
    try {
      for (final option in context.read<PluginManager>().searchableSources) {
        if (option.id == source) return option.name;
      }
    } catch (_) {}
    const names = {
      'kg': '酷狗音乐',
      'tx': 'QQ音乐',
      'wy': '网易云音乐',
      'sd': '汽水音乐',
      'kw': '酷我音乐',
      'mg': '咪咕音乐',
      'apple': 'Apple Music',
      'jo': 'JOOX',
      'bili': '哔哩哔哩',
    };
    return names[source] ?? source;
  }
}

class _SourcePill extends StatelessWidget {
  const _SourcePill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFFF3B30) : colors.surfaceContainer,
          borderRadius: BorderRadius.circular(18),
        ),
        child: MiuixText(
          label,
          style: MiuixTheme.of(context).textStyles.footnote2,
          color: selected ? Colors.white : colors.onSurface,
        ),
      ),
    );
  }
}
