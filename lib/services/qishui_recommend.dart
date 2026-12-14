import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_track.dart';
import '../plugins/music_plugin.dart';
import '../plugins/musicfree_plugin.dart';
import 'library_store.dart';
import 'qishui_car.dart';
import 'qishui_direct.dart';
import 'qishui_login.dart';

/// 汽水推荐流：按「个人听歌画像 + 当前模式」分批出歌。
///
/// 画像来源：本地收藏（权重 3）+ 最近播放（权重 1），按歌手累计。
/// 每批先按画像最靠前的歌手取歌（等价于"汽水收藏里的歌"），
/// 再按模式补风格词，凑满 20 首。
///
/// 播到队尾由 PlayerService.queueExtender 自动续下一批。
class QishuiRecommend {
  QishuiRecommend._();

  static final QishuiRecommend instance = QishuiRecommend._();

  final Random _rng = Random();

  /// **推荐过的曲目 uid**：落盘保存（跨点击、跨重启都生效），
  /// 只要推过一次，之后任何模式都不会再出现。
  final List<String> _seen = [];
  static const _seenKey = 'qishui.rec.seen';

  /// 去重窗口：1500 首 ≈ 75 批，足够覆盖日常使用且不会无限涨。
  static const _seenLimit = 1500;
  bool _seenLoaded = false;

  /// 每个关键词已翻到第几页：同一批词反复点会往后翻，避免永远只拿第 1 页。
  final Map<String, int> _page = {};

  /// 汽水歌单种子：用户指定的两张歌单，整张灌进「为你推荐 / 熟悉」。
  ///
  /// - https://qishui.douyin.com/s/iXcFvxuP/ → playlist_id=7150214733843529761
  /// - https://qishui.douyin.com/s/iXcFtgkc/ → playlist_id=7150195077536432131
  ///
  /// 两首单里可能有重合曲目，合并时按 uid 去重。
  static const List<String> seedPlaylistIds = [
    '7150214733843529761',
    '7150195077536432131',
  ];
  static const List<String> seedShareLinks = [
    'https://qishui.douyin.com/s/iXcFvxuP/',
    'https://qishui.douyin.com/s/iXcFtgkc/',
  ];
  List<MusicTrack> _seeds = const [];

  /// 两张种子歌单合并后的曲目数（UI 上显示「共 N 首」，方便核对是否拉全）。
  final ValueNotifier<int> seedCount = ValueNotifier<int>(0);
  bool _seedLoading = false;
  bool _seedLoaded = false;

  /// 收藏里的歌，避免推荐又推回来。
  final Set<String> _favUids = {};

  /// 登录账号画像：从账号原生推荐流里抽出的歌手。
  /// 拉取一次缓存 6 小时，失败不影响本地画像。
  final Map<String, int> _accountScore = {};

  /// 本次会话已经推过的歌手（歌手 → 次数）。
  /// 用来保证「后面几批」和前面是同一批歌手的风格，而不是换一种曲风。
  final Map<String, int> _sessionArtists = <String, int>{};

  /// 账号推荐池（推荐流总池，供轮转 / UI 使用）。
  List<QishuiAccountTrack> _accountTracks = const [];

  /// 三条账号流的原始分轨（不交错，按模式各取所需）：
  /// - [_mobileFeed]：手机版汽水音乐「推荐」页同源流（其余场景模式都吃它）
  /// - [_recFeed] / [_famFeed]：车机网关的 recommend / familiar 两条账号流，
  ///   「为你推荐」按 1:1 交错消费。
  List<QishuiAccountTrack> _mobileFeed = const [];
  List<QishuiAccountTrack> _recFeed = const [];
  List<QishuiAccountTrack> _famFeed = const [];

  /// 这次出歌是否来自一次新的点击（决定「为你推荐」是 20 首还是增量 10 首）。
  bool _freshClick = false;
  String _lastMode = '';

  /// **推荐池**：汽水移动端账号原生推荐流 + 账号云端 feed。
  /// 这是本版唯一的推荐来源（不再读收藏 / 历史 / 歌单曲目）。
  List<QishuiAccountTrack> _feedTracks = const [];

  DateTime? _accountAt;
  String _accountHint = '';

  /// 账号「我喜欢的音乐」：按用户要求以 10% 比例混进推荐池
  /// （20 首里约 2 首），只做混入，不平替原生推荐流。
  List<QishuiAccountTrack> _likedTracks = const [];
  DateTime? _likedAt;
  int _likedCursor = 0;

  /// 读取账号「我喜欢的音乐」，缓存 30 分钟。失败不影响推荐主链路。
  Future<void> _ensureLiked() async {
    final now = DateTime.now();
    if (_likedTracks.isNotEmpty &&
        _likedAt != null &&
        now.difference(_likedAt!) < const Duration(minutes: 30)) {
      return;
    }
    try {
      final list = await QishuiCar.instance
          .likedTracks(limit: 80)
          .timeout(
            const Duration(seconds: 6),
            onTimeout: () => <QishuiCarSong>[],
          );
      if (list.isEmpty) {
        _likedAt = now;
        return;
      }
      _likedTracks = list
          .map(
            (s) => QishuiAccountTrack(
              id: s.id,
              title: s.name,
              artist: s.artist,
              cover: s.cover,
              durationMs: s.durationMs,
            ),
          )
          .where((e) => e.id.isNotEmpty && e.title.isNotEmpty)
          .toList(growable: false);
      _likedAt = now;
    } catch (_) {
      _likedAt = now;
    }
  }

  /// 推荐池轮转游标：每次新开一批往后走一段，保证「每次打开
  /// 换一批汽水歌」。以前固定从头取，配合永久 _seen 去重后每次都是
  /// 同一批（甚至越来越少），用户看到的就是「换一批不生效」。
  int _feedCursor = 0;

  /// 本次会话已经从这里推过的曲目：防止游标绕回去时同一批歌反复出现。
  /// 只在内存里，重启 App 自然清空。
  final List<String> _feedPlayed = [];

  /// 推荐里不想要的「合集 / 搬运」词：带这些词的标题基本是抖音热歌合集、
  /// 热门音乐串烧，跟账号原生推荐流的口味无关。
  /// 按用户要求补齐：中文 / 热歌 / 热榜 / 火爆 / 嗨曲 / 猜你喜欢 / 抖音 /
  /// 热门音乐 —— 命中任一即不纳入推荐。
  static const List<String> _junkWords = [
    '中文',
    '热歌',
    '热榜',
    '火爆',
    '嗨曲',
    '猜你喜欢',
    '抖音',
    '热门音乐',
  ];

  /// 标题 / 专辑命中垃圾词就丢掉。
  static bool _isJunk(String title, [String album = '']) {
    final t = title.trim();
    if (t.isEmpty) return true;
    final a = album.trim();
    for (final w in _junkWords) {
      if (t.contains(w)) return true;
      if (a.isNotEmpty && a.contains(w)) return true;
    }
    return false;
  }

  /// 归一化：去空格与常见标点、统一小写，用来判「同一首歌」。
  static String _normText(String s) {
    return s
        .toLowerCase()
        .replaceAll(RegExp(r'''[\s\-_/·.,，。、()（）\[\]【】《》「」“”"'!?！？~]'''), '');
  }

  static String _artistOf(String raw) {
    final a = raw.trim();
    if (a.isEmpty) return '';
    for (final sep in const ['/', '&', '、', ',']) {
      if (a.contains(sep)) return a.split(sep).first.trim();
    }
    return a;
  }

  /// 同一首歌的指纹：标题 + 主歌手。同曲不同 id（不同音源 / 不同批次
  /// 抓到的同一条）用这个兜住，避免「听着听着又跳回刚才那首」。
  static String _songKey(String title, String artist) {
    return '${_normText(title)}|${_normText(_artistOf(artist))}';
  }

  /// 每个场景模式在推荐池里的起始偏移：模式不同 → 吃到的片段不同，
  /// 但都在同一条池子里，不会跑偏到关键词搜出来的野歌。
  int _modeOffset(String mode, [int? length]) {
    final total = length ?? _feedTracks.length;
    if (total <= 0) return 0;
    const keys = ['default', 'familiar', 'recommend', 'shower', 'commute', 'night'];
    final i = keys.indexOf(mode);
    if (i <= 0) return 0;
    return (i * total ~/ keys.length) % total;
  }

  /// 每次打开推荐（点模式 / 重新进入）时推进一批。
  void rotateAccountBatch() {
    // 这是一次「新点击」：为你推荐首屏给 20 首，之后增量只给 10 首。
    _freshClick = true;
    if (_feedTracks.isEmpty) return;
    // 走大约 1/3 池子，既能明显换一批，又不会一步跳过太多歌
    final step = (_feedTracks.length ~/ 3).clamp(3, 12);
    _feedCursor = (_feedCursor + step) % _feedTracks.length;
    // 换批时也放掉「本会话内搜索缓存」，避免拿回同一批搜索结果
    reset();
  }

  /// 最近一次账号画像状态（设置页 / 推荐页展示用）。
  String get accountHint => _accountHint;

  /// 会话内搜索结果缓存（90 秒）：点模式时命中缓存，立即出歌。
  final Map<String, List<MusicTrack>> _cache = {};
  final Map<String, DateTime> _cacheAt = {};

  /// 每个模式的取歌词。
  ///
  /// 这三个词池是按「汽水 / 抖音实际在推什么」调的：
  /// 抖音热歌、DJ 版、车载、飙升榜 —— 出来的就是图里那种歌单
  /// （《猜不透 DJ》《舍得 DJ》《抖音热歌》这类），而不是平台泛曲库。
  static const _modeWords = {
    // Chill 放松：轻松、舒缓、Lo-Fi
    'default': ['chill', 'lofi', '放松', '轻音乐', '舒缓', '纯音乐', '爵士'],
    // 快乐时光：欢快、活力、派对
    'familiar': ['欢快', '活力', 'dj舞曲', '快乐', '派对', '开心'],
    // 为你推荐：整张歌单轮播（词池仅作兜底）
    'recommend': ['抖音热歌', '猜你喜欢', 'dj热歌', '热门dj', '每日推荐'],
    // 洗澡：汽水自己的场景模式之一，洗澡 / 浴室 / 治愈系
    // 洗澡：中文浴室歌单 + 欧美热门单曲（洗澡时最常放的就是那批英文歌）
    'shower': ['洗澡', '洗澡歌单', '浴室', '洗澡时唱的歌', '英文热歌', '英文流行', '欧美热歌', '治愈'],
    // 通勤必听：早晚高峰路的节奏，轻快但不吵
    'commute': ['通勤必听', '通勤', '通勤路上', '路上听', '城市流行'],
    // 夜晚：深夜 EMO / 睡前独处
    'night': ['深夜EMO', '夜晚', '深夜', '睡前', '夜晚emo'],
  };

  /// 只有这两个模式吃「汽水歌单种子」，其它场景模式纯按关键词取歌。
  static const _seedModes = {'recommend', 'familiar'};

  /// 加载种子歌单（一次）：把汽水歌单里的歌直接变成推荐池的一部分。
  ///
  /// 优先用汽水插件 `importMusicSheet` 拉**全量**（这张歌单实际 700+ 首，
  /// 分享页 SSR 只渲染首屏 184 首，靠它拿不全）；插件不可用时回退 SSR。
  Future<void> _ensureSeeds([MusicPlugin? plugin]) async {
    if (_seedLoaded || _seedLoading) return;
    _seedLoading = true;
    final all = <MusicTrack>[];
    final seen = <String>{};

    void absorb(Iterable<MusicTrack> list) {
      for (final t in list) {
        if (t.id.isEmpty || t.title.isEmpty) continue;
        if (seen.add(t.uid)) all.add(t);
      }
    }

    try {
      // ① 沙箱歌单（同一个 JS 沙箱不能并发 eval，保持逐张串行）
      Future<void> loadSheets() async {
        if (plugin is! MusicFreePlugin) return;
        for (final link in seedShareLinks) {
          try {
            final raw = await plugin.invoke('importMusicSheet', [link]);
            final list = raw is Map ? raw['musicList'] : null;
            if (list is List && list.isNotEmpty) {
              absorb(
                list.whereType<Map>().map(
                  (e) => MusicTrack.fromMusicFree(
                    e.cast<String, dynamic>(),
                    plugin.sourceIdFor('sd', aliases: const ['qs', 'qishui']),
                  ),
                ),
              );
            }
          } catch (_) {}
        }
      }

      // ② 直连歌单：多个 playlist_id 并发，不再一个等一个
      final jobs = <Future<void>>[loadSheets()];
      for (final id in seedPlaylistIds) {
        jobs.add(() async {
          try {
            final raw = await QishuiDirect.instance.playlistTracks(id);
            absorb(
              raw.map(
                (e) => MusicTrack(
                  id: '${e['id']}',
                  source: _srcIdOf(plugin),
                  title: '${e['title']}',
                  artist: '${e['artist']}',
                  album: '${e['album']}',
                  cover: '${e['cover']}'.isEmpty ? null : '${e['cover']}',
                  duration: (e['duration'] is int && (e['duration'] as int) > 0)
                      ? Duration(milliseconds: e['duration'] as int)
                      : null,
                ),
              ),
            );
          } catch (_) {}
        }());
      }
      await Future.wait(jobs);
      if (all.isNotEmpty) {
        _seeds = all;
        _seedLoaded = true;
        seedCount.value = all.length;
        debugPrint('[qishui] 种子歌单合计 ${all.length} 首');
      }
    } catch (_) {
    } finally {
      _seedLoading = false;
    }
  }

  /// 启动后第一次出歌前把落盘的去重记录读回来。
  Future<void> _loadSeen() async {
    if (_seenLoaded) return;
    _seenLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_seenKey);
      if (saved != null && saved.isNotEmpty) {
        for (final e in saved) {
          if (e.isNotEmpty && !_seen.contains(e)) _seen.add(e);
        }
      }
    } catch (_) {}
  }

  void _saveSeen() {
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList(_seenKey, _seen);
      } catch (_) {}
    }());
  }

  /// 歌手偏好画像：登录账号（权重最高）+ 收藏 3 + 最近播放 1。
  List<MapEntry<String, int>> _profile(LibraryStore library) {
    final score = <String, int>{};
    // ① 汽水账号里的歌手：直接反映「这个人平时听什么」，
    //    排在最前面，保证新装设备没收藏记录时也有画像。
    _accountScore.forEach((artist, w) {
      final a = artist.trim();
      if (a.isEmpty) return;
      score[a] = (score[a] ?? 0) + w;
    });
    for (final t in library.favorites) {
      final a = t.artist.trim();
      if (a.isEmpty) continue;
      score[a] = (score[a] ?? 0) + 3;
      _favUids.add(t.uid);
    }
    for (final t in library.recent.take(60)) {
      final a = t.artist.trim();
      if (a.isEmpty) continue;
      score[a] = (score[a] ?? 0) + 1;
    }
    final list = score.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return list;
  }

  /// 汽水曲目该挂哪个 source id：内置 / 汽水脚本是 `sd`，
  /// 墨澜这类聚合脚本声明的是 `qs`。搜出来的歌如果还挂 `sd`，
  /// 播放时按 source 找不到插件，就成了「漫游能出歌、点了不响」。
  String _srcIdOf(MusicPlugin? p) {
    if (p == null) return 'sd';
    if (p is MusicFreePlugin) {
      return p.sourceIdFor('sd', aliases: const ['qs', 'qishui']);
    }
    for (final s in p.sources) {
      final id = s.id.split(':').last.toLowerCase();
      if (id == 'sd' || id == 'qs' || id == 'qishui') return s.id;
    }
    return 'sd';
  }

  /// 带缓存 + 翻页的搜索。
  ///
  /// 每次取一批都会把这个词的页码往后推一格，翻到第 5 页再回到第 1 页；
  /// 配合全局去重，连点同一个模式也不会一直吃同一批歌。
  Future<List<MusicTrack>> _search(MusicPlugin p, String word) async {
    final page = _page[word] ?? 1;
    final keep = page >= 5 ? 1 : page + 1;
    final key = '$word|$page';
    final at = _cacheAt[key];
    if (at != null &&
        DateTime.now().difference(at) < const Duration(seconds: 300)) {
      // 命中缓存：本次零等待出歌，同时悄悄把下一页备好。
      // 以前每次调用都先翻页再查缓存，预热过的词第二次点仍要发网络。
      _page[word] = keep;
      unawaited(_fetchPage(p, word, keep));
      return _cache[key] ?? const [];
    }
    _page[word] = keep;
    return _fetchPage(p, word, page);
  }

  /// 真正发一次搜索。后台预取与前台请求共用，避免同一页重复发。
  Future<List<MusicTrack>> _fetchPage(
    MusicPlugin p,
    String word,
    int page,
  ) async {
    final key = '$word|$page';
    final at = _cacheAt[key];
    if (at != null &&
        DateTime.now().difference(at) < const Duration(seconds: 300)) {
      return _cache[key] ?? const [];
    }
    List<MusicTrack> list;
    try {
      list = await p
          .search(_srcIdOf(p), word, page: page)
          .timeout(const Duration(milliseconds: 1600));
    } catch (_) {
      list = const [];
    }
    _cache[key] = list;
    _cacheAt[key] = DateTime.now();
    return list;
  }

  /// 读账号推荐池，分两层，**都是账号云端的真实曲目**：
  ///
  /// - 基础层：我喜欢的音乐 + 最近播放 + 收藏 / 自建歌单里的曲目
  ///   （网关车机接口 + 本机 sessionid 的 luna 手机端接口合并去重）
  /// - 叠加层：汽水手机端账号自带的推荐流 + 账号云端 feed
  ///
  /// 登录汽水账号后的推荐来源：**只**取移动端账号原生推荐流 + 云端 feed。
  ///
  /// 不再读取「我喜欢的音乐 / 最近播放 / 收藏歌单」的曲目作为推荐基础：
  /// 收藏与历史都是「用户已经听过」的内容，长期占主导会让推荐越来越像
  /// 复读；原生推荐流与云端 feed 才是平台按口味实时算出来的，更贴近
  /// 官方 App「推荐」页的效果。
  Future<({List<QishuiAccountTrack> base, List<QishuiAccountTrack> feed})>
  _accountTracksFromGateway() async {
    final feed = <QishuiAccountTrack>[];
    final seenFeed = <String>{};

    QishuiAccountTrack car(QishuiCarSong s) => QishuiAccountTrack(
      id: s.id,
      title: s.name,
      artist: s.artist,
      cover: s.cover,
      durationMs: s.durationMs,
    );

    void addFeed(Iterable<QishuiAccountTrack> songs) {
      for (final s in songs) {
        if (s.id.isEmpty || s.title.isEmpty || !seenFeed.add(s.id)) continue;
        feed.add(s);
      }
    }

    final prefs = await SharedPreferences.getInstance();
    final sid = (prefs.getString('settings.qishuiSessionId') ?? '').trim();

    // 「手机端推荐流」与「PC 端推荐流」分开收，最后交错合并：
    // 以前是按接口顺序整段拼接，手机端一次回 60 首，前 20 首就全被它占满，
    // PC 端那一路根本没露面 —— 用户要的「首屏融合两端推荐」看不出来。
    final mobile = <QishuiAccountTrack>[];
    final pcFamiliar = <QishuiAccountTrack>[];
    final pcRecommend = <QishuiAccountTrack>[];

    final feedFutures = <Future<dynamic>>[
      // ① 汽水移动端账号原生推荐流（与官方 App「推荐」页同源）
      if (sid.isNotEmpty)
        QishuiLogin.instance
            .fetchRecommendFeed(sid, count: 100)
            .timeout(
              const Duration(seconds: 9),
              onTimeout: () => <QishuiAccountTrack>[],
            ),
      // ② 账号云端推荐流 familiar（按常听口味算）
      QishuiCar.instance
          .feedTracks(preference: 'familiar', limit: 100)
          .timeout(
            const Duration(seconds: 6),
            onTimeout: () => <QishuiCarSong>[],
          ),
      // ③ 账号云端推荐流 recommend（按相似口味算）
      QishuiCar.instance
          .feedTracks(preference: 'recommend', limit: 100)
          .timeout(
            const Duration(seconds: 6),
            onTimeout: () => <QishuiCarSong>[],
          ),
    ];
    final results = await Future.wait(feedFutures);
    var slot = 0;
    for (final r in results) {
      final list = r is List<QishuiCarSong>
          ? r.map(car).toList()
          : (r is List<QishuiAccountTrack> ? r : const <QishuiAccountTrack>[]);
      if (list.isEmpty) continue;
      switch (slot++) {
        case 0:
          mobile.addAll(list);
          break;
        case 1:
          pcFamiliar.addAll(list);
          break;
        default:
          pcRecommend.addAll(list);
      }
    }
    // 交错合并：手机端 1 首 → PC familiar 1 首 → PC recommend 1 首 → 循环。
    // 这样一批 20 首里两端推荐都有，首屏就是「融合」效果。
    // 三条原始分轨单独留一份：场景模式吃手机版推荐流，
    // 「为你推荐」吃 recommend + familiar 的 1:1 交错。
    _mobileFeed = mobile;
    _recFeed = pcRecommend;
    _famFeed = pcFamiliar;
    final lanes = <List<QishuiAccountTrack>>[
      mobile,
      pcFamiliar,
      pcRecommend,
    ].where((e) => e.isNotEmpty).toList();
    if (lanes.length == 1) {
      addFeed(lanes.first);
    } else {
      var i = 0;
      var added = true;
      while (added) {
        added = false;
        for (final lane in lanes) {
          if (i >= lane.length) continue;
          addFeed(<QishuiAccountTrack>[lane[i]]);
          added = true;
        }
        i++;
      }
    }
    // 本版起没有「基础层」：推荐列表 100% 来自账号原生推荐流与云端 feed。
    return (base: <QishuiAccountTrack>[], feed: feed);
  }

  /// 读取登录汽水账号的推荐池：移动端原生推荐流 + 云端 feed（不再读收藏 /
  /// 历史 / 歌单曲目）。五个场景模式（通勤 / 夜晚 / 洗澡 / 快乐时光 / Chill）
  /// 也都吃这一份池：推荐流打底、场景词补氛围。
  Future<void> _ensureAccountProfile() async {
    final now = DateTime.now();
    final ttl = _accountTracks.isEmpty
        ? const Duration(minutes: 2)
        : const Duration(hours: 6);
    if (_accountAt != null && now.difference(_accountAt!) < ttl) return;
    // 未登录（车机与本机 sessionid 都没有）：直接短路，不跑任何带 6~9s
    // 超时的账号网络探测。否则每次点场景都要干等一轮，就是「点开转半天」。
    try {
      final prefs0 = await SharedPreferences.getInstance();
      final sid0 = (prefs0.getString('settings.qishuiSessionId') ?? '').trim();
      if (!QishuiCar.instance.knownLoggedIn && sid0.isEmpty) {
        _accountHint = '未登录汽水账号';
        _accountAt = now;
        return;
      }
    } catch (_) {}
    try {
      final pools = await _accountTracksFromGateway();
      var feed = pools.feed;
      // 兜底：网关整体拿不到推荐流时，只靠本机 sessionid 的 luna 推荐流
      // 再补一次。不再回退「账号真实曲目 / 收藏歌单」——本版起推荐只吃
      // 移动端原生推荐流与云端 feed。
      if (feed.isEmpty) {
        final prefs = await SharedPreferences.getInstance();
        final sid = (prefs.getString('settings.qishuiSessionId') ?? '').trim();
        if (sid.isNotEmpty) {
          feed = await QishuiLogin.instance
              .fetchRecommendFeed(sid, count: 60)
              .timeout(
                const Duration(seconds: 9),
                onTimeout: () => <QishuiAccountTrack>[],
              );
        }
      }

      _feedTracks = feed;
      _accountTracks = feed;
      // 只拿到兜底流时，把它同时当作「手机版推荐流」，其余场景模式照样有歌。
      if (_mobileFeed.isEmpty) _mobileFeed = feed;

      if (_accountTracks.isNotEmpty) {
        final artists = <String>[];
        for (final t in _accountTracks) {
          final a = t.artist.trim();
          if (a.isNotEmpty && !artists.contains(a)) artists.add(a);
        }
        if (artists.isNotEmpty) {
          _accountScore.clear();
          for (var i = 0; i < artists.length; i++) {
            _accountScore[artists[i]] = (8 - i ~/ 8).clamp(1, 8);
          }
        }
        _accountHint = '账号推荐流 ${feed.length} 首 · ${artists.length} 位常听歌手';
        debugPrint('[qishui] 账号推荐池：推荐流 ${feed.length}（原生推荐流 + 云端 feed）');
      } else {
        // 仍然拿不到曲目才退回「只抽歌手名」的老链路
        final prefs = await SharedPreferences.getInstance();
        final sid = (prefs.getString('settings.qishuiSessionId') ?? '').trim();
        if (sid.isNotEmpty) {
          final artists = await QishuiLogin.instance
              .fetchAccountArtists(sid)
              .timeout(const Duration(seconds: 4), onTimeout: () => <String>[]);
          if (artists.isNotEmpty) {
            _accountScore.clear();
            for (var i = 0; i < artists.length; i++) {
              _accountScore[artists[i]] = (8 - i ~/ 8).clamp(1, 8);
            }
            _accountHint = '已读取账号里的 ${artists.length} 位常听歌手';
          } else {
            _accountHint = '账号歌曲读取失败，用本地画像';
          }
        } else {
          _accountHint = '未登录汽水账号';
        }
      }
      _accountAt = now;
    } catch (_) {
      _accountAt = now;
    }
  }

  /// 按模式选推荐池。
  ///
  /// - 为你推荐：recommend + familiar 两条账号流 **1:1 交错**，
  ///   首屏就是「一半新口味、一半熟歌」；
  /// - 其余场景模式（快乐时光 / 洗澡 / 通勤 / 夜晚 / Chill）：
  ///   手机版汽水音乐「推荐」页同源流；
  /// - 任一为空时退回三路合并总池，保证不会开天窗。
  List<QishuiAccountTrack> _poolFor(String mode) {
    if (mode == 'recommend') {
      final rec = _recFeed;
      final fam = _famFeed;
      if (rec.isEmpty && fam.isEmpty) return _feedTracks;
      final out = <QishuiAccountTrack>[];
      final seen = <String>{};
      final n = rec.length > fam.length ? rec.length : fam.length;
      for (var i = 0; i < n; i++) {
        if (i < rec.length && seen.add(rec[i].id)) out.add(rec[i]);
        if (i < fam.length && seen.add(fam[i].id)) out.add(fam[i]);
      }
      return out.isEmpty ? _feedTracks : out;
    }
    if (_mobileFeed.isNotEmpty) return _mobileFeed;
    return _feedTracks;
  }

  /// 取下一批（默认 20 首）。
  Future<List<MusicTrack>> nextBatch({
    required MusicPlugin? plugin,
    required LibraryStore library,
    required String mode,
    int size = 20,
  }) async {
    var p = plugin;
    if (p == null) return const [];
    // 「为你推荐」批量：首次点击 20 首，之后增量（播完一批续播）只补 10 首。
    final fresh = _freshClick || _lastMode != mode;
    _freshClick = false;
    _lastMode = mode;
    if (mode == 'recommend') {
      size = fresh ? (size < 20 ? size : 20) : (size > 10 ? 10 : size);
    }
    // 插件还没就绪就当场拉起来（最多 2.5 秒），而不是直接返回空。
    // 以前这里直接 return const []，于是「推荐流播完一批、点下一首」
    // 什么都发生不了：队列补不到歌，界面看起来就是「点了没反应」。
    if (p.status != PluginStatus.ready) {
      try {
        await p.initialize().timeout(const Duration(milliseconds: 2500));
      } catch (_) {}
      if (p.status != PluginStatus.ready) return const [];
    }

    // 三件准备工作互不依赖，并行发车：以前串行 await，账号画像 6s +
    // 种子歌单 5~10s 会整段叠在「点推荐 / 点下一首」的等待里。
    // 五个场景模式现在也拉「移动端原生推荐流 + 云端 feed」，
    // 直接组成推荐歌单（不再只是按场景词搜歌）；未登录会被上面的短路挡掉，
    // 不产生任何额外等待。
    await Future.wait([
      _loadSeen(),
      _ensureAccountProfile(),
      _ensureLiked(),
      if (_seedModes.contains(mode)) _ensureSeeds(plugin),
    ]);
    final profile = _profile(library);
    final picked = <MusicTrack>[];
    final batchSeen = <String>{};
    // 同一批里每个歌手默认最多一首：以前会一口气推四五首同一个人的歌，
    // 整张推荐单看着像某位歌手的专辑。池子不够凑满 20 首时按轮次放宽到 2 首。
    final batchArtistCount = <String, int>{};
    // 同曲不同 id 的指纹去重（标题 + 主歌手）。
    final batchSongs = <String>{};
    // 最近播放过的也算「听过」：首次点击就不该再出现
    final listened = library.recent.take(120).map((e) => e.uid).toSet();

    /// 一条候选能不能进本批（垃圾词 / 同歌手 / 同曲 / 重复）。
    bool acceptable(
      String title,
      String artist,
      String uid, {
      String album = '',
      bool ignoreArtistQuota = false,
      bool ignoreJunk = false,
      int maxPerArtist = 1,
    }) {
      if (_isJunk(title, album) && !ignoreJunk) return false;
      if (batchSeen.contains(uid)) return false;
      final key = _songKey(title, artist);
      if (batchSongs.contains(key)) return false;
      final a = _normText(_artistOf(artist));
      final used = a.isEmpty ? 0 : (batchArtistCount[a] ?? 0);
      if (!ignoreArtistQuota && a.isNotEmpty && used >= maxPerArtist) {
        return false;
      }
      batchSeen.add(uid);
      batchSongs.add(key);
      if (a.isNotEmpty) batchArtistCount[a] = used + 1;
      return true;
    }

    void take(List<MusicTrack> list, {String? artist}) {
      for (final t in list) {
        if (picked.length >= size) return;
        if (_seen.contains(t.uid) || listened.contains(t.uid)) continue;
        // 熟悉模式要的就是「你已经收藏的歌」，这里不屏蔽；
        // 默认 / 为你推荐才避开收藏，避免推荐变成复读。
        if (mode != 'familiar' && _favUids.contains(t.uid)) continue;
        // 按歌手取歌时，优先保留同歌手的（避免搜歌手名却混进翻唱合集）
        if (artist != null && t.artist.trim().isNotEmpty) {
          if (!t.artist.contains(artist) && !artist.contains(t.artist)) {
            continue;
          }
        }
        if (!acceptable(t.title, t.artist, t.uid, album: t.album)) continue;
        picked.add(t);
      }
    }

    // ⓪ 种子歌单：为你推荐 = 整张歌单吃满（全部歌曲轮播）；熟悉 = 一半
    if (mode == 'recommend' && _seeds.isNotEmpty) {
      // 整张歌单轮完一遍后开启新一轮，保证每一首都能反复听到
      final allSeen = _seeds.every((t) => _seen.contains(t.uid));
      if (allSeen) {
        final seedUids = _seeds.map((e) => e.uid).toSet();
        _seen.removeWhere(seedUids.contains);
        _saveSeen();
      }
    }
    // 登录账号后优先吃「账号真实曲目 + 推荐流」，固定的两张种子歌单
    // 只在账号池为空（未登录 / 全部接口失败）时兜底，避免把账号推荐挤掉。
    if (_accountTracks.isEmpty &&
        _seedModes.contains(mode) &&
        _seeds.isNotEmpty) {
      final quota = mode == 'recommend' ? size : (size ~/ 2);
      for (final t in _seeds) {
        if (picked.length >= quota) break;
        if (_seen.contains(t.uid) ||
            listened.contains(t.uid) ||
            !batchSeen.add(t.uid)) {
          continue;
        }
        picked.add(t);
      }
    }

    // 推荐主池：**所有漫游模式**都只吃「移动端原生推荐流 + 云端 feed」。
    //    通勤必听 / 夜晚 / 洗澡 / 快乐时光 / Chill 放松 也是这份推荐流打底。
    //
    //    ★ 本版起推荐流要「整批吃满」：以前场景模式只吃 60%（20 首里的
    //      前 12 首），剩下 8 首拿场景关键词去搜，于是从第 13 首开始就
    //      脱离原生推荐流、跑出一堆搬运合集 —— 也正是「前面正常、后面
    //      跑偏 + 重复抓歌」的来源。现在只要池子够，一批 20 首全部来自
    //      同一条原生推荐流；池子不够时才用关键词补，且补的部分也会
    //      过滤同歌手 / 抖音合集。
    //    场景差异靠「模式在池子里的起始偏移」体现，而不是换一种取歌方式。
    //    - 池子从轮转游标开始取，每次打开往后走一段 → 「换一批」真生效；
    //    - 推荐流的歌不受全局 _seen 永久去重影响，只用批内去重 +
    //      最近播放避让 + 本次会话已推记录，保证不重复、又能一直轮下去。
    {
      final srcKey = _srcIdOf(p);
      // 给「我喜欢的音乐」留出 10% 的位置（20 首里 2 首）：
      // 推荐流先只吃 90%，剩两首由喜欢的歌补齐，整批仍是原生流打底。
      final likedTarget =
          (_likedTracks.isNotEmpty && size >= 10)
          ? (size * 0.1).round().clamp(1, 5)
          : 0;
      final feedTarget = size - likedTarget;
      // 池子按模式取：
      //  · 为你推荐 = recommend + familiar 两条账号流 1:1 交错；
      //  · 其余场景模式 = 手机版汽水音乐「推荐」页同源流；
      //  · 都拿不到才退回三路合并的总池。
      final pool = _poolFor(mode);
      if (pool.isNotEmpty) {
        final total = pool.length;
        final feedStart = (_feedCursor + _modeOffset(mode, total)) % total;
        var feedTaken = 0;
        var cursor = feedStart;
        // 三轮宽松度递增，目标只有一个：**这一批必须凑满 size**。
        //   第 1 轮：跳过本次会话已推 + 最近播放，一位歌手最多 1 首（最干净）
        //   第 2 轮：只避最近播放（池子够长时仍能拿到全新的一批）
        //   第 3 轮：不再避让、一位歌手放宽到 2 首（池子短也必须凑满 20 首）
        // 以前只有两轮且第二轮仍卡「一位歌手一首 + 避最近播放」，
        // 池子里歌手数少于 20 时永远只能出十几首，20 首的配额看着就像没生效。
        for (var round = 0; round < 3 && picked.length < feedTarget; round++) {
          final skipPlayed = round == 0;
          final skipListened = round < 2;
          final maxPerArtist = round >= 2 ? 2 : 1;
          final before = picked.length;
          for (var step = 0; step < total && picked.length < feedTarget; step++) {
            final idx = (cursor + step) % total;
            final tr = pool[idx];
            final uid = '$srcKey:${tr.id}';
            // 注意：这里**不看 _seen**。推荐流的歌本来就会被记进 _seen
            // （供搜索兜底去重），若拿它来卡推荐流，一轮之后整条池子
            // 都会被判成「推过」，第二批开始就只剩关键词搜出来的野歌。
            if (skipPlayed && _feedPlayed.contains(uid)) continue;
            if (skipListened && listened.contains(uid)) continue;
            final artist = _artistOf(tr.artist);
            if (!acceptable(
              tr.title,
              artist,
              uid,
              maxPerArtist: maxPerArtist,
            )) {
              continue;
            }
            picked.add(
              MusicTrack(
                id: tr.id,
                source: srcKey,
                title: tr.title,
                artist: artist,
                cover: tr.cover.isEmpty ? null : tr.cover,
                duration: tr.durationMs > 0
                    ? Duration(milliseconds: tr.durationMs)
                    : null,
              ),
            );
            _feedPlayed.add(uid);
            feedTaken++;
          }
          // 这一轮一条都没吃到，说明池子被「本会话已推」占满了：
          // 清掉记忆，让整条流从头再轮一遍（宁可重复也不空着）。
          if (picked.length == before && round == 0) {
            _feedPlayed.clear();
          }
          final grew = picked.length - before;
          cursor = (cursor + (grew < 1 ? 1 : grew)) % total;
        }
        if (_feedPlayed.length > 400) {
          _feedPlayed.removeRange(0, _feedPlayed.length - 400);
        }
        // 游标按「真正吃掉的条数」前进：以前按配额前进，池子不够时会
        // 大步跳过中间的歌，看着像「漏抓 + 重复」。
        _feedCursor = (feedStart + (feedTaken < 1 ? 1 : feedTaken)) % total;
      }

      // 混入账号「我喜欢的音乐」（10%）：轮转取，避免每批都是同两首。
      if (likedTarget > 0) {
        var inserted = 0;
        final total = _likedTracks.length;
        for (var step = 0; step < total && inserted < likedTarget; step++) {
          final tr = _likedTracks[(_likedCursor + step) % total];
          final uid = '$srcKey:${tr.id}';
          if (picked.any((e) => e.uid == uid)) continue;
          final artist = _artistOf(tr.artist);
          if (!acceptable(tr.title, artist, uid)) continue;
          final song = MusicTrack(
            id: tr.id,
            source: srcKey,
            title: tr.title,
            artist: artist,
            cover: tr.cover.isEmpty ? null : tr.cover,
            duration: tr.durationMs > 0
                ? Duration(milliseconds: tr.durationMs)
                : null,
          );
          // 均匀插进整批里，而不是全堆在队尾。
          final at = ((inserted + 1) * picked.length / (likedTarget + 1))
              .round()
              .clamp(0, picked.length);
          picked.insert(at, song);
          inserted++;
          _likedCursor = (_likedCursor + step + 1) % total;
        }
      }
    }

    // 尾部补歌：推荐池轮完 / 被过滤掉一部分时，只搜「这一批已经在放的歌手」
    // 与本次会话推过的歌手，保证补进来的歌和前面是同一路风格。
    // 以前这里用账号画像的前 6 位常听歌手，画像和当下这批未必同风格；
    // 更早的版本还会落到「抖音热歌 / dj / 热门」，那才是「后面整批跑偏」的根。
    if (picked.length < size) {
      final tailArtists = _styleArtists(picked, profile);
      if (tailArtists.isNotEmpty) {
        final pending = <int, Future<List<MusicTrack>>>{
          for (var i = 0; i < tailArtists.length; i++)
            i: _search(p, tailArtists[i]),
        };
        while (pending.isNotEmpty && picked.length < size) {
          final done = await Future.any(
            pending.entries.map((e) async => MapEntry(e.key, await e.value)),
          );
          pending.remove(done.key);
          take(done.value, artist: tailArtists[done.key]);
        }
      }
    }

    // ① 熟悉模式：先把收藏里的歌本身放进来（最多 8 首），
    //    这一档因此真的接近「汽水收藏里的歌曲」，而不只是搜收藏歌手。
    if (mode == 'familiar') {
      for (final t in library.favorites) {
        if (picked.length >= 8) break;
        if (_seen.contains(t.uid) || !batchSeen.add(t.uid)) continue;
        picked.add(t);
      }
    }

    // ①+② 画像歌手 + 模式风格词：**并行**发起，再按原优先级顺序取歌。
    //    原来是一条条 await，6 个歌手就要串 6 次网络，这是"取歌慢"的根因。
    // 画像歌手只对「为你推荐 / 快乐时光」有意义；
    // 洗澡、通勤必听、夜晚、Chill 是纯场景，掺入收藏歌手反而不贴题，
    // 还会多等一轮网络，这里直接跳过。
    final artistQuota = mode == 'familiar' ? 5 : (mode == 'recommend' ? 4 : 0);
    final artistKeys = profile
        .take(artistQuota)
        .map((e) => e.key)
        .toList(growable: false);
    final words = List<String>.from(_modeWords[mode] ?? _modeWords['default']!)
      ..shuffle(_rng);
    // 关键词去重：歌手名和风格词撞车时不重复发请求
    final keywords = <String>[];
    for (final w in <String>[...artistKeys, ...words]) {
      if (w.trim().isEmpty || keywords.contains(w)) continue;
      keywords.add(w);
    }
    final artistCount = artistKeys.length;

    // 不再 Future.wait 等「最慢那个」：谁先回来先吃谁，
    // 凑够 20 首就立刻结束，剩下的请求丢在后台不再阻塞出歌。
    // ★ 推荐流已经凑满一批时**一条搜索都不发**：以前这里无条件把 6~12 个
    //   关键词全发出去（还各自翻页），既慢又成了「重复抓歌」的来源。
    if (picked.length < size) {
      final pending = <int, Future<List<MusicTrack>>>{
        for (var i = 0; i < keywords.length; i++) i: _search(p, keywords[i]),
      };
      while (pending.isNotEmpty && picked.length < size) {
        final done = await Future.any(
          pending.entries.map((e) async => MapEntry(e.key, await e.value)),
        );
        pending.remove(done.key);
        final isArtist = done.key < artistCount;
        take(done.value, artist: isArtist ? keywords[done.key] : null);
      }
    }

    // 所有关键词都吃完了还是没凑到歌（去重窗口把候选吃光）：
    // 放掉最老的一批记录再取一次。否则「播完 20 首点下一首」会拿不到新歌，
    // 队列补不上就只能停住或跳回第一首。
    if (picked.isEmpty) {
      if (_seen.isNotEmpty) {
        final drop = (_seen.length * 0.4).round().clamp(1, _seen.length);
        _seen.removeRange(0, drop);
      }
      // 一条都没出：优先按「同风格歌手」再试一轮（本次会话推过 / 账号画像），
      // 都没有才退回本场景自己的词。绝不落到「抖音热歌 / dj」这类搬运合集，
      // 那是「点开一个场景、出来的却是另一种曲风」的根源。
      final retryArtists = _styleArtists(picked, profile).take(6).toList();
      final retry = retryArtists.isNotEmpty
          ? retryArtists
          : List<String>.from(_modeWords[mode] ?? _modeWords['default']!)
                .take(3)
                .toList();
      for (final w in retry) {
        if (picked.length >= size) break;
        try {
          final list = await _search(p, w);
          take(list, artist: retryArtists.contains(w) ? w : null);
        } catch (_) {}
      }
    }

    // 记住本批歌手，供下一批补歌时「顺着同一路风格」继续，
    // 而不是换画像里另一批不相干的歌手。
    for (final t in picked) {
      final a = _artistOf(t.artist).trim();
      if (a.isEmpty) continue;
      _sessionArtists[a] = (_sessionArtists[a] ?? 0) + 1;
    }
    if (_sessionArtists.length > 80) {
      final drop = _sessionArtists.length - 80;
      for (final k in _sessionArtists.keys.take(drop).toList()) {
        _sessionArtists.remove(k);
      }
    }
    debugPrint(
      '[qishui] 出歌 ${picked.length}/$size · 池 ${_feedTracks.length} · '
      '模式 $mode · 本批歌手 ${_sessionArtists.length}',
    );

    _seen.addAll(picked.map((e) => e.uid));
    if (_seen.length > _seenLimit) {
      _seen.removeRange(0, _seen.length - _seenLimit);
    }
    if (picked.isNotEmpty) _saveSeen();
    // 漫游标记：播放层据此默认「录音室音质」起播（用户没手动选过档时），
    // 音质面板仍可自由切档。放在 extra 里不改动 uid，缓存 / 去重不受影响。
    if (picked.isEmpty) return picked;
    return picked
        .map(
          (t) => t.copyWith(
            extra: <String, dynamic>{
              ...t.extra,
              'qishuiRoam': true,
              'roamDefaultQuality': 'hires',
            },
          ),
        )
        .toList(growable: false);
  }

  /// 补歌用的「同风格歌手」名单：先本批已出的歌手，再本次会话推过的，
  /// 最后才是账号画像。补进来的歌因此和已经听到的是同一路，不会跳风格。
  List<String> _styleArtists(
    List<MusicTrack> picked,
    List<MapEntry<String, int>> profile,
  ) {
    final out = <String>[];
    final seen = <String>{};
    void add(String raw) {
      final a = raw.trim();
      if (a.isEmpty) return;
      if (!seen.add(_normText(a))) return;
      out.add(a);
    }

    // ① 本批歌手（倒序：越靠后越接近「正在放」的风格）
    for (final t in picked.reversed) {
      if (out.length >= 8) break;
      add(t.artist);
    }
    // ② 本次会话推过的歌手：跨批次保持同一条风格线
    for (final k in _sessionArtists.keys) {
      if (out.length >= 10) break;
      add(k);
    }
    // ③ 账号画像兜底（前 6 位常听，仍然属于同一账号口味）
    for (final e in profile) {
      final k = e.key;
      if (out.length >= 12) break;
      add(k);
    }
    return out;
  }

  /// 预热：首页渲染后后台先把各场景的高频关键词搜一次，
  /// 用户点胶囊时直接命中 300 秒缓存，省掉一次网络往返。
  void prefetch(MusicPlugin? plugin) {
    if (plugin == null || plugin.status != PluginStatus.ready) return;
    for (final entry in _modeWords.entries) {
      final words = entry.value.take(2);
      for (final w in words) {
        // fire-and-forget：不 await，失败也无所谓，点的时候还会再搜。
        unawaited(_search(plugin, w));
      }
    }
  }

  /// 彻底清空「推荐过」的记录（设置里手动重置时才用）。
  Future<void> clearHistory() async {
    _seen.clear();
    _seenLoaded = true;
    _saveSeen();
  }

  /// 只清搜索缓存与翻页游标，**不清空去重记录**。
  void reset() {
    _cache.clear();
    _cacheAt.clear();
    _page.clear();
  }
}
