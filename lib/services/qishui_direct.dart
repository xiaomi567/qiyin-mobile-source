import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

/// 汽水音乐「内置直链」——**不依赖任何导入的音源 / 插件**。
///
/// 为什么需要它：
///   汽水的歌在 App 里通常要靠「汽水插件」（MusicFree 的 qishui.js）取流，
///   而插件要下载脚本、进 JS 沙箱、还要算 PC 签名。用户如果把音源全部关掉、
///   或者脚本上游挂了，汽水的歌就整片播不了。
///
///   字节其实留了一个**免登录、免签名**的 H5 SEO 接口：
///
///     GET https://beta-luna.douyin.com/luna/h5/seo_track
///         ?track_id=<曲目 id>&device_platform=web
///
///   直接返回播放元数据，音频直链在
///   `track_player.video_model.video_list[0].main_url`（或 `url_list[]`）。
///   只要知道汽水的 track_id（搜出来的歌本身就带着），就能直接出声，
///   跟落雪脚本 / MusicFree 插件**完全无关**。
///
/// 边界（必须说清楚）：
///   - 免费歌：完整可播；
///   - VIP 歌：服务端只下发 30 秒试听，这是平台侧的硬切，不做任何绕过；
///   - 音质：由接口决定（一般为 aac / 320k），不保证无损。
class QishuiDirect {
  QishuiDirect._();

  static final QishuiDirect instance = QishuiDirect._();

  /// 通道开关（备用音源页可关）：关掉后取流不再尝试直链，
  /// 只走插件链。默认开。
  bool enabled = true;

  /// 用户登录汽水后的 Cookie（SettingsStore 注入）。
  ///
  /// 带登录态请求 seo_track 时，会员曲的 `playable_range` 才是整首；
  /// 不带 Cookie 的平台侧只下发 17~30 秒试听——这就是「瓜子能放、
  /// 我们只放一段」的根因，不是接口不同。
  String cookie = '';

  /// H5 SEO 接口（免登录免签名），两个域名是同一套后端：
  ///   · `api.qishui.com` —— 官方主域名，最稳；
  ///   · `beta-luna.douyin.com` —— 老的灰度域名，偶发抽风（返回空壳 HTML）。
  /// 取流时先打主域名，失败自动回退备域名。
  static const String _seoTrack =
      'https://api.qishui.com/luna/h5/seo_track';
  static const String _seoTrackBackup =
      'https://beta-luna.douyin.com/luna/h5/seo_track';

  /// PC 搜索（免签名）：视频条目 / 下架曲目取流失败时，用标题找回同曲。
  static const String _pcSearch = 'https://api.qishui.com/luna/pc/search/all';

  /// 抖音「音乐视频」分享页（免登录）：拿 mp4 直链 + 时长 / 封面。
  static const String _ugcVideo =
      'https://music.douyin.com/qishui/share/ugc_video';

  /// 移动端 UA：H5 接口对桌面 UA 也能用，但移动 UA 返回的字段更全。
  static const String _ua =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 6),
      receiveTimeout: const Duration(seconds: 8),
      headers: {'User-Agent': _ua, 'Referer': 'https://music.douyin.com/'},
    ),
  );

  /// 直链缓存：同一首歌 10 分钟内不重复请求（直链本身带时效）。
  final Map<String, String> _urlCache = {};
  final Map<String, DateTime> _urlAt = {};

  /// 从曲目 uid 里取出汽水的 track_id。
  ///
  /// 汽水曲目的 uid 形如 `sd:7123456789` / `sd2:7123456789` / `7123456789`，
  /// 统一取冒号后那段纯数字。
  static String? trackIdOf(String uid) {
    var value = uid.trim();
    final colon = value.lastIndexOf(':');
    if (colon >= 0) value = value.substring(colon + 1);
    value = value.split('|').first.trim();
    if (value.isEmpty) return null;
    if (!RegExp(r'^\d{6,}$').hasMatch(value)) return null;
    return value;
  }

  /// 取音频直链；失败返回 null（调用方继续走别的兜底）。
  ///
  /// [title] 是可选兜底：汽水歌单里的「音乐视频」条目只有视频 id，
  /// 没有对应音轨（`seo_track` 对 video_id 直接回「SEO页面歌曲未知」），
  /// 这时用标题去 PC 搜索里找同曲的 track_id 顶上，至少能出声。
  Future<String?> mediaUrl(String uid, {String? title, String? artist}) async {
    if (!enabled) return null;
    final id = trackIdOf(uid);
    if (id == null) {
      // id 不是纯数字（分享链接 / 视频条目 / 导入歌单里的第三方 id）：
      // 以前这里直接 return null，等于「有歌名也救不回来」。改成按
      // 歌名 + 歌手找回同曲的真实 track id，至少能出声。
      final kw = _searchKeyword(title);
      if (kw == null) return null;
      final mapped = await _searchTrackId(
        kw,
        wantTitle: title ?? kw,
        wantArtist: artist,
      );
      if (mapped == null) return null;
      return _fetchUrl(mapped);
    }

    final direct = await _fetchUrl(id);
    if (direct != null) return direct;

    // 之前已经映射过：直接复用，不再重复搜索
    final alias = _alias[id];
    if (alias != null) {
      final cached = await _fetchUrl(alias);
      if (cached != null) return cached;
    }

    final keyword = _searchKeyword(title);
    if (keyword == null) return null;
    // 必须带上标题 + 歌手做严格校验，否则会串到同名翻唱 / 别的歌上
    final mapped = await _searchTrackId(
      keyword,
      wantTitle: title ?? keyword,
      wantArtist: artist,
    );
    if (mapped == null || mapped == id) return null;
    _alias[id] = mapped;
    if (_alias.length > 120) _alias.remove(_alias.keys.first);
    return _fetchUrl(mapped);
  }

  /// 视频 id → 可播放 track id 的映射（进程内缓存）。
  final Map<String, String> _alias = {};

  /// 抖音「音乐视频」直链（原生实现，不经过 JS 沙箱）。
  ///
  /// 汽水歌单里的视频条目（`is_video`）只有视频 id，`seo_track` 查不到；
  /// 唯一能拿到 mp4 的是分享页接口：
  ///
  ///   GET https://music.douyin.com/qishui/share/ugc_video
  ///       ?ugc_video_id={id}&__loader=ugc_video_page
  ///
  /// 插件里也是这条接口，但走 QuickJS 沙箱容易在 axios 参数 / 页面结构上
  /// 失败，失败后整条视频就「播放失败」。这里用原生 Dio 直接打，
  /// 同时把播放必需的请求头（Referer / UA）一起带回去。
  Future<QishuiVideoSource?> video(String uid) async {
    if (!enabled) return null;
    final id = trackIdOf(uid);
    if (id == null) return null;
    final at = _videoAt[id];
    final cached = _videoCache[id];
    if (cached != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 8)) {
      return cached;
    }
    try {
      final resp = await _dio.get<dynamic>(
        _ugcVideo,
        queryParameters: {'ugc_video_id': id, '__loader': 'ugc_video_page'},
        options: Options(
          responseType: ResponseType.json,
          headers: const {
            'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            'User-Agent':
                'Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)',
          },
          validateStatus: (c) => c != null && c < 500,
        ),
      );
      final root = _asMap(resp.data);
      if (root == null) return null;
      final options = _asMap(root['videoOptions']) ?? _asMap(root['video_options']);
      var url = _strOrNull(options?['url']) ?? _strOrNull(options?['main_url']);
      final status = _numOf(options?['status_code']);
      if (url == null || url.isEmpty) {
        // 结构变体：深搜一个像视频的地址
        url = _deepFindUrl(options ?? root, 0);
      }
      if (url == null || url.isEmpty) return null;
      if (status != null && status != 0) return null;
      final https = url.startsWith('http://')
          ? url.replaceFirst('http://', 'https://')
          : url;
      final durMs = _numOf(
            options?['duration'] ?? root['duration'] ?? options?['offsetDuration'],
          ) ??
          0;
      final out = QishuiVideoSource(
        url: https,
        headers: playbackHeaders,
        title: '${options?['videoName'] ?? root['video_name'] ?? ''}'.trim(),
        artist: '${options?['artistName'] ?? ''}'.trim(),
        cover: _coverUrl(
          options?['coverURL'] ?? options?['firstFrameURL'] ?? options?['metaURL'],
        ),
        durationMs: durMs > 0
            ? (durMs > 10000 ? durMs.toInt() : (durMs * 1000).toInt())
            : null,
      );
      _videoCache[id] = out;
      _videoAt[id] = DateTime.now();
      if (_videoCache.length > 40) {
        final oldest =
            _videoAt.entries.reduce((a, b) => a.value.isBefore(b.value) ? a : b);
        _videoCache.remove(oldest.key);
        _videoAt.remove(oldest.key);
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  final Map<String, QishuiVideoSource> _videoCache = {};
  final Map<String, DateTime> _videoAt = {};

  /// 抖音 CDN 只认这套头：缺 Referer / UA 直接 403。
  static const Map<String, String> playbackHeaders = {
    'Accept': '*/*',
    'Accept-Language': 'zh-CN,zh;q=0.9',
    'Referer': 'https://www.douyin.com/',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/95.0.4638.69 Safari/537.36',
  };

  /// 按 track_id 取直链（带 10 分钟缓存）。
  Future<String?> _fetchUrl(String id) async {
    final cachedAt = _urlAt[id];
    final cached = _urlCache[id];
    if (cached != null &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < const Duration(minutes: 10)) {
      return cached;
    }
    try {
      // 主域名 → 备域名，任意一个拿到直链就返回
      String? url;
      var previewOnly = false;
      for (final host in [_seoTrack, _seoTrackBackup]) {
        try {
          final resp = await _dio.get<dynamic>(
            host,
            queryParameters: {'track_id': id, 'device_platform': 'h5'},
            options: cookie.trim().isEmpty
                ? null
                : Options(headers: {'Cookie': cookie.trim()}),
          );
          // 会员曲 / 未登录：平台只下发 30~52 秒试听片段。
          // 以前只在不带 Cookie 时才丢，登录后就把试听链当整首播，
          // 表现是「会员歌听到 30 秒突然断」。现在一律丢，让上层
          // 走网关整首（CIT 兜底）或换源，绝不拿片段糊弄用户。
          if (_previewOnly(resp.data)) {
            previewOnly = true;
            return null;
          }
          url = _pickUrl(resp.data);
        } catch (_) {}
        if (url != null && url.isNotEmpty) break;
      }
      if (previewOnly) return null;
      if (url == null || url.isEmpty) return null;
      final https = url.startsWith('http://')
          ? url.replaceFirst('http://', 'https://')
          : url;
      _urlCache[id] = https;
      _urlAt[id] = DateTime.now();
      if (_urlCache.length > 80) {
        final oldest = _urlAt.entries.reduce((a, b) => a.value.isBefore(b.value) ? a : b);
        _urlCache.remove(oldest.key);
        _urlAt.remove(oldest.key);
      }
      return https;
    } catch (_) {
      return null;
    }
  }

  /// 用关键词搜汽水曲库，挑一首**确认是同曲**的 track_id。
  ///
  /// 这里绝不能再「取第一条」：luna 搜索是全文召回，同一关键词的第一条
  /// 经常是同名翻唱 / DJ 版 / 串烧 / 完全不相关的歌，直接拿去播就是用户
  /// 反馈的「播放的歌曲对不上」。现在要求标题吻合 + 歌手命中，否则返回
  /// null（宁可不给流，也不放错歌）。
  Future<String?> _searchTrackId(
    String keyword, {
    String? wantTitle,
    String? wantArtist,
  }) async {
    final want = _norm(wantTitle ?? keyword);
    final wantAr = _norm(wantArtist ?? '');
    try {
      final resp = await _dio.get<dynamic>(
        _pcSearch,
        queryParameters: {
          ..._pcParams,
          'q': keyword,
          'keyword': keyword,
          'count': '15',
        },
        options: Options(
          responseType: ResponseType.json,
          headers: _pcHeaders,
          validateStatus: (c) => c != null && c < 500,
        ),
      );
      final data = _asMap(resp.data);
      final groups = data?['result_groups'];
      if (groups is! List) return null;
      String? bestId;
      var bestScore = 0;
      for (final g in groups) {
        final map = _asMap(g);
        if (map == null || '${map['id']}' != 'tracks') continue;
        final items = map['data'];
        if (items is! List) continue;
        for (final it in items) {
          final track = _asMap(_asMap(_asMap(it)?['entity'])?['track']);
          final id = '${track?['id'] ?? ''}';
          if (!RegExp(r'^\d{6,}$').hasMatch(id)) continue;
          final name = _norm('${track?['name'] ?? ''}');
          if (name.isEmpty) continue;
          // 标题必须吻合：完全相同 > 互相包含（翻唱常带后缀，靠歌手再筛）
          final exact = name == want;
          final contains = want.isNotEmpty &&
              (name.contains(want) || want.contains(name));
          if (!exact && !contains) continue;
          // 歌手必须有交集，避免同名不同人
          var artistOk = false;
          if (wantAr.isNotEmpty) {
            final artists = track?['artists'];
            final buf = StringBuffer();
            if (artists is List) {
              for (final a in artists) {
                buf.write(' ${_asMap(a)?['name'] ?? ''}');
              }
            }
            buf.write(' ${track?['artistName'] ?? ''}');
            final got = _norm(buf.toString());
            artistOk = got.isNotEmpty &&
                (got.contains(wantAr) || wantAr.contains(got.trim()));
          }
          if (wantAr.isNotEmpty && !artistOk) continue;
          final score = (exact ? 100 : 40) + (artistOk ? 60 : 0);
          if (score > bestScore) {
            bestScore = score;
            bestId = id;
          }
          if (exact && artistOk) return id; // 完美命中，直接收工
        }
      }
      // 只有「标题擦边且歌手对不上」的候选 → 不放
      if (bestId == null || bestScore < 100) return null;
      return bestId;
    } catch (_) {
      return null;
    }
  }

  /// 归一化：小写、去括号内容（feat / remix / 伴奏 等）、只留中英文数字。
  String _norm(String s) {
    var t = s.toLowerCase();
    t = t.replaceAll(RegExp(r'[\(（\[【].*?[\)）\]】]'), ' ');
    t = t.replaceAll(RegExp(r'[^\u4e00-\u9fa5a-z0-9]'), '');
    return t.trim();
  }

  /// 标题 → 搜索关键词。
  ///
  /// 视频条目的标题通常是「正文 + #话题 + @某人」，直接丢进搜索命中率反而高
  /// （luna 搜索是全文召回），但要把 emoji / 话题符号清掉，否则会污染查询。
  String? _searchKeyword(String? title) {
    if (title == null) return null;
    var t = title
        .replaceAll(RegExp(r'#[^\s#]+'), ' ')
        .replaceAll(RegExp(r'@[^\s@]+'), ' ')
        .replaceAll(RegExp(r'[\u0000-\u001F]'), ' ');
    // 去掉 emoji / 符号，只留中英文数字和空格
    t = t.replaceAll(RegExp(r'[^\u4e00-\u9fa5A-Za-z0-9 ]'), ' ');
    t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.length < 2) return null;
    return t.length > 24 ? t.substring(0, 24) : t;
  }

  /// 通道探活：用任意 id 打一次 seo_track，能拿到 JSON 就说明接口在线。
  /// 返回耗时毫秒；失败返回 -1。
  Future<int> ping() async {
    final watch = Stopwatch()..start();
    try {
      final resp = await _dio.get<dynamic>(
        _seoTrack,
        queryParameters: {'track_id': '1', 'device_platform': 'h5'},
      );
      watch.stop();
      final map = _asMap(resp.data);
      if (map == null) return -1;
      // status_code 有值就说明接口本身通了（曲目不存在是正常返回）
      return map.containsKey('status_code') || map.containsKey('data')
          ? watch.elapsedMilliseconds
          : -1;
    } catch (_) {
      return -1;
    }
  }

  /// 曲目元数据（歌名 / 歌手 / 封面 / 时长 / 是否为试听片段）。
  /// 歌单同步、推荐补信息时可用，不参与播放。
  Future<Map<String, dynamic>?> detail(String uid) async {
    final id = trackIdOf(uid);
    if (id == null) return null;
    try {
      final resp = await _dio.get<dynamic>(
        _seoTrack,
        queryParameters: {'track_id': id, 'device_platform': 'h5'},
      );
      final root = _asMap(resp.data);
      if (root == null) return null;
      final data = _asMap(root['data']) ?? root;
      // 新接口把曲目挂在 `seo_track.track`（旧的是 `data.track`），两者都兼容
      final seo = _asMap(root['seo_track']);
      final track = _asMap(seo?['track']) ??
          _asMap(data['track']) ??
          const <String, dynamic>{};
      final audio = _asMap(track['audioWithLyricsOption']) ??
          _asMap(data['audioWithLyricsOption']) ??
          const <String, dynamic>{};
      final full = _int(track['duration']) ?? _int(audio['duration']);
      final offset = _int(audio['offsetDuration']);
      // 服务端实际下发的流时长（秒）。明显短于整曲 = 试听片段，
      // 新接口不再给 offsetDuration，只能靠这个判断。
      final streamSec = _numOf(
        _asMap(_asMap(root['track_player'])?['video_model'])?['video_duration'],
      );
      final preview = (streamSec != null && full != null && full > 0)
          ? (streamSec * 1000 < full * 0.9)
          : (full != null && offset != null && offset > 0 && offset < full * 0.9);
      final artists = track['artists'];
      final artistName = artists is List && artists.isNotEmpty
          ? artists
                .map((e) => '${_asMap(e)?['name'] ?? ''}'.trim())
                .where((e) => e.isNotEmpty)
                .join('/')
          : '${track['artistName'] ?? audio['artistName'] ?? ''}'.trim();
      final album = _asMap(track['album']);
      var cover = _coverUrl(album?['url_cover']);
      if (cover.isEmpty) cover = '${track['coverURL'] ?? audio['coverURL'] ?? ''}';
      final lyric =
          '${_asMap(root['lyric'])?['content'] ?? _asMap(audio['lyric'])?['content'] ?? ''}';
      return {
        'track_id': id,
        'title': '${track['name'] ?? audio['trackName'] ?? ''}',
        'artist': artistName,
        'cover': cover,
        'duration_ms': full,
        'is_preview': preview,
        'lyric': lyric,
      };
    } catch (_) {
      return null;
    }
  }


  /// 汽水歌词 → LRC。
  ///
  /// seo_track 返回的 `lyric.content` 是汽水自己的紧凑格式：
  ///   `[11940,3020]灯光没开你背对我[14960,2490]只剩手机幽幽屏幕光`
  /// 每个 `[起始毫秒,时长毫秒]` 后面跟一句词。这里转成标准 LRC，
  /// 直接给现有歌词面板用，**不依赖任何插件**。
  Future<String?> lyricLrc(String uid, {String? title}) async {
    var detail = await this.detail(uid);
    var raw = '${detail?['lyric'] ?? ''}'.trim();
    // 视频条目 / 已下架曲目查不到词：用标题搜回同曲再取一次
    if (raw.isEmpty) {
      final keyword = _searchKeyword(title);
      if (keyword != null) {
        final mapped = await _searchTrackId(keyword);
        if (mapped != null && mapped != trackIdOf(uid)) {
          detail = await this.detail('sd:$mapped');
          raw = '${detail?['lyric'] ?? ''}'.trim();
        }
      }
    }
    if (raw.isEmpty) return null;
    // 已经是 LRC 就直接用
    if (raw.startsWith('[0') || raw.contains('\n[0')) return raw;
    final re = RegExp(r'\[(\d+),(\d+)\]([^\[]*)');
    final buffer = StringBuffer();
    for (final m in re.allMatches(raw)) {
      final start = int.tryParse(m.group(1) ?? '') ?? 0;
      // 新接口的歌词带逐字时间标签 `<0,290,0>山<290,280,0>岚`，先剥掉
      final text = (m.group(3) ?? '').replaceAll(RegExp(r'<[^>]*>'), '').trim();
      if (text.isEmpty) continue;
      final min = (start ~/ 60000).toString().padLeft(2, '0');
      final sec = ((start % 60000) / 1000).toStringAsFixed(2).padLeft(5, '0');
      buffer.writeln('[$min:$sec]$text');
    }
    return buffer.isEmpty ? null : buffer.toString();
  }

  /// 汽水歌单曲目（分享链接落地页里的 `_ROUTER_DATA`）。
  ///
  /// 用于把「某个汽水歌单」整张灌进熟悉 / 为你推荐模式当种子。
  /// [playlistId] 从 `music.douyin.com/qishui/share/playlist?playlist_id=xxx` 取。
  Future<List<Map<String, dynamic>>> playlistTracks(String playlistId) async {
    final detail = await playlistDetail(playlistId);
    final tracks = detail?['tracks'];
    return tracks is List ? tracks.cast<Map<String, dynamic>>() : const [];
  }

  /// 汽水歌单详情：曲目 + 标题 / 封面 / 作者。
  ///
  /// 优先走官方 PC 接口（`/luna/pc/playlist/detail`，count=100 分页）：
  /// 这是插件 `importMusicSheet` 同一条链路，能拿到**全量、原顺序**的曲目。
  /// 之前只解析分享页 SSR，那一页只渲染前 100 多首，导入后就会出现
  /// 「歌单少歌 / 对不上 / 进度条对不上」。
  ///
  /// 接口不可用时再退回分享页 `_ROUTER_DATA`（兼容普通歌单 / 视频歌单）。
  Future<Map<String, dynamic>?> playlistDetail(String playlistId) async {
    final id = playlistId.trim();
    if (id.isEmpty) return null;
    final api = await _playlistFromApi(id);
    if (api != null) return api;
    return _playlistFromWeb(id);
  }

  /// 官方 PC 接口（免登录；只读公开歌单）。
  ///
  /// 坑：`media_resources` 里每一项都是**包装体**——
  ///   `{type: 'track', entity: {track_wrapper: {track: {...}}}}`
  ///   `{type: 'video', entity: {video: {...}}}`
  /// 直接把外层当曲目解析会全部拿不到 name，被判空丢掉，
  /// 于是「接口调用成功但 0 首」→ 静默回退分享页 SSR（只有 109 首）。
  /// 这正是 460 首歌单导入只剩 109 首的根因。
  ///
  /// 游标窗口并发分页（每批 5 窗），一直走到 has_more=false 为止，
  /// 保证拿到歌单**全部**曲目（含 600+ 首的大歌单）。
  Future<Map<String, dynamic>?> _playlistFromApi(String playlistId) async {
    try {
      // 先拿第一页：同时拿到 count_tracks（歌单真实总曲目数）与首页游标。
      final first = await _pcPage(playlistId, 0);
      if (first == null) return null;
      final info = _asMap(first['playlist']);
      final total =
          ((info?['count_tracks'] ?? info?['count_tracks_total']) as num?)
              ?.toInt() ??
          0;
      final resources = <Map>[
        ...(first['media_resources'] as List? ?? const []).whereType<Map>(),
      ];

      // 游标是「绝对下标窗口」，每窗 100 格；被删/不可用的条目仍占位，
      // 所以一窗通常只回几十条，且 count_tracks 会比游标最大值小得多
      // （463 首的歌单游标要走到 1000）。必须一直走到 has_more=false，
      // 不能按 count_tracks/100 算页数——那会漏掉一大半歌。
      var cursor = 100;
      var more = true;
      while (more && cursor <= 3000) {
        final slice = <int>[for (var i = 0; i < 5; i++) cursor + i * 100];
        final batch = await Future.wait(slice.map((c) => _pcPage(playlistId, c)));
        var anyMore = false;
        for (final data in batch) {
          if (data == null) continue;
          final list = data['media_resources'];
          if (list is List) resources.addAll(list.whereType<Map>());
          if (_truthy(data['has_more'])) anyMore = true;
        }
        more = anyMore;
        cursor += 500;
      }

      if (resources.isEmpty) return null;
      final out = <Map<String, dynamic>>[];
      final seen = <String>{};
      for (final raw in resources) {
        final t = _trackFromApi(raw);
        if (t == null) continue;
        if (!seen.add(t['id'] as String)) continue;
        out.add(t);
      }
      if (out.isEmpty) return null;
      debugPrint('[qishui] 歌单 $playlistId 拉到 ${out.length} / ${total} 首');
      final title = '${info?['title'] ?? info?['name'] ?? ''}'.trim();
      final owner = _asMap(info?['owner']);
      return {
        'title': title.isEmpty ? '汽水歌单' : title,
        'author': '${owner?['nickname'] ?? ''}'.trim(),
        'cover': _coverUrl(info?['url_cover']),
        'total': out.length,
        'tracks': out,
      };
    } catch (_) {
      return null;
    }
  }

  /// 单页请求（失败重试一次，仍失败返回 null，不影响其它页）。
  Future<Map<String, dynamic>?> _pcPage(String playlistId, int offset) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final json = await _dio.get<dynamic>(
          attempt == 0
              ? 'https://api.qishui.com/luna/pc/playlist/detail'
              : 'https://beta-luna.douyin.com/luna/pc/playlist/detail',
          queryParameters: {
            ..._pcParams,
            'playlist_id': playlistId,
            'cursor': '$offset',
            'count': '100',
          },
          options: Options(
            responseType: ResponseType.json,
            headers: _pcHeaders,
            validateStatus: (c) => c != null && c < 500,
          ),
        );
        final data = _asMap(json.data);
        if (data != null && data['media_resources'] is List) return data;
      } catch (_) {}
    }
    return null;
  }

  static bool _truthy(dynamic v) => v == true || v == 1 || v == '1';

  /// PC 接口条目 → 统一结构（拆包装体，兼容 track / video 两种类型）。
  Map<String, dynamic>? _trackFromApi(Map raw) {
    var t = _asMap(raw);
    if (t == null) return null;
    // 拆包装体：entity.track_wrapper.track / entity.video_wrapper.video…
    final entity = _asMap(t['entity']);
    if (entity != null) {
      final tw = _asMap(entity['track_wrapper']);
      final vw = _asMap(entity['video_wrapper']);
      final video = _asMap(vw?['video']) ?? _asMap(entity['video']);
      t = _asMap(tw?['track']) ??
          _asMap(video?['music']) ??
          _asMap(video?['track']) ??
          _asMap(entity['track']) ??
          _asMap(entity['music']) ??
          video ??
          _asMap(entity['audio']) ??
          t;
    }
    final id = '${t['id'] ?? t['video_id'] ?? t['vid'] ?? t['ugc_video_id'] ?? ''}';
    var name = '${t['name'] ?? t['title'] ?? t['videoName'] ?? t['description'] ?? ''}'.trim();
    // 视频条目的 description 常常是多行文案，只取第一行当标题
    final nl = name.indexOf('\n');
    if (nl > 0) name = name.substring(0, nl).trim();
    if (id.isEmpty || name.isEmpty) return null;
    final album = _asMap(t['album']);
    final artistsRaw = t['artists'];
    String artists;
    if (artistsRaw is List && artistsRaw.isNotEmpty) {
      artists = artistsRaw
          .map((e) => '${_asMap(e)?['name'] ?? ''}'.trim())
          .where((e) => e.isNotEmpty)
          .join('/');
    } else {
      final a = _asMap(t['artist']) ?? _asMap(t['author_info']);
      artists = '${a?['name'] ?? t['artistName'] ?? t['author'] ?? ''}'.trim();
    }
    final dur = t['duration'] ?? t['duration_ms'];
    return {
      'id': id,
      'title': name,
      'artist': artists,
      'album': '${album?['name'] ?? ''}',
      'cover': _coverUrl(album?['url_cover'] ??
          t['cover_url'] ??
          t['image_url'] ??
          t['share_cover_url']),
      'duration': dur is num ? dur.toInt() : 0,
    };
  }

  /// 抖音图床地址：`{base}{uri}~{template_prefix}-resize:960:960.png`。
  ///
  /// 只取 `uri` 是拿不到图的（CDN 返回 400 fail to get template），
  /// 这是之前「导入的歌单封面全空」的根因。
  String _coverUrl(dynamic cover) {
    if (cover is String) return cover.startsWith('http') ? cover : '';
    final m = _asMap(cover);
    if (m == null) return '';
    final uri = '${m['uri'] ?? ''}'.trim();
    final tp = '${m['template_prefix'] ?? ''}'.trim();
    if (uri.isNotEmpty && tp.isNotEmpty) {
      return 'https://p3-luna.douyinpic.com/img/$uri~$tp-resize:960:960.png';
    }
    final urls = m['urls'];
    if (urls is List && urls.isNotEmpty) {
      final first = '${urls.first}'.trim();
      if (uri.isEmpty || first.contains(uri)) return first;
      return '$first$uri';
    }
    return uri.startsWith('http') ? uri : '';
  }

  static const Map<String, String> _pcHeaders = {
    'Accept': '*/*',
    'Content-Type': 'application/json; charset=utf-8',
    'User-Agent': 'LunaPC/3.8.0(467160162)',
    'x-luna-background-type': 'foreground',
    'x-luna-is-background-req': '0',
    'x-luna-is-local-user': '0',
  };

  static const Map<String, String> _pcParams = {
    'aid': '386088',
    'app_name': 'luna_pc',
    'region': 'cn',
    'geo_region': 'cn',
    'os_region': 'cn',
    'sim_region': '',
    'device_id': '2081836196178571',
    'cdid': '',
    'iid': '2081836196182667',
    'version_name': '3.8.0',
    'version_code': '30080000',
    'channel': 'official',
    'build_mode': 'master',
    'network_carrier': '',
    'ac': 'wifi',
    'tz_name': 'Asia/Shanghai',
    'resolution': '',
    'device_platform': 'windows',
    'device_type': 'Windows',
    'os_version': 'Windows 11 Pro for Workstations',
    'fp': '2081836196178571',
  };

  /// 分享页 SSR 兜底（接口被限流 / 私有歌单时）。
  Future<Map<String, dynamic>?> _playlistFromWeb(String playlistId) async {
    final id = playlistId.trim();
    if (id.isEmpty) return null;
    try {
      final resp = await _dio.get<dynamic>(
        'https://music.douyin.com/qishui/share/playlist',
        queryParameters: {'playlist_id': id},
        options: Options(responseType: ResponseType.plain),
      );
      final html = resp.data is String ? resp.data as String : '';
      if (html.isEmpty) return null;
      final start = html.indexOf('_ROUTER_DATA = ');
      if (start < 0) return null;
      var begin = html.indexOf('{', start);
      if (begin < 0) return null;
      // 花括号配平，取出完整 JSON
      var depth = 0;
      var end = -1;
      for (var i = begin; i < html.length; i++) {
        final c = html[i];
        if (c == '{') depth++;
        if (c == '}') {
          depth--;
          if (depth == 0) {
            end = i + 1;
            break;
          }
        }
      }
      if (end < 0) return null;
      final root = jsonDecode(html.substring(begin, end));
      final loader = _asMap(root?['loaderData']);
      Map? page;
      for (final key in const [
        'playlist_page',
        'playlist_detail_page',
        'video_playlist_page',
        'playlist_video_page',
        'playlist',
      ]) {
        final hit = _asMap(loader?[key]);
        if (hit != null && hit['medias'] is List) {
          page = hit;
          break;
        }
      }
      page ??= _findMediaPage(loader);
      final medias = page?['medias'];
      if (medias is! List) return null;

      final out = <Map<String, dynamic>>[];
      final seen = <String>{};
      for (final item in medias.whereType<Map>()) {
        final entity = _asMap(_asMap(item)?['entity']);
        if (entity == null) continue;
        // 普通歌单：entity.track；视频歌单：entity.video / mv，曲子挂在其 music 上
        final t = _asMap(entity['track']) ??
            _asMap(entity['music']) ??
            _asMap(_asMap(entity['video'])?['music']) ??
            _asMap(_asMap(entity['video'])?['track']) ??
            _asMap(_asMap(entity['mv'])?['music']) ??
            _asMap(_asMap(entity['audio'])?['track']) ??
            _asMap(entity['audio']);
        if (t == null) continue;
        final tid = '${t['id'] ?? t['video_id'] ?? ''}';
        final name = '${t['name'] ?? t['title'] ?? ''}'.trim();
        if (tid.isEmpty || name.isEmpty) continue;
        if (!seen.add(tid)) continue;
        final artistsRaw = t['artists'] ?? t['artist'];
        String artists;
        if (artistsRaw is List) {
          artists = artistsRaw
              .map((e) => '${_asMap(e)?['name'] ?? ''}'.trim())
              .where((e) => e.isNotEmpty)
              .join('/');
        } else {
          artists = '${_asMap(artistsRaw)?['name'] ?? ''}'.trim();
        }
        final album = _asMap(t['album']);
        final cover = _coverUrl(album?['url_cover'] ??
            t['url_cover'] ??
            _asMap(entity['video'])?['cover'] ??
            t['cover_url']);
        out.add({
          'id': tid,
          'title': name,
          'artist': artists,
          'album': '${album?['name'] ?? ''}',
          'cover': cover,
          'duration': t['duration'] is num ? (t['duration'] as num).toInt() : 0,
        });
      }
      if (out.isEmpty) return null;
      // 分享页的字段是 playlistInfo（驼峰），老结构才是 playlist_info
      final info = _asMap(page?['playlistInfo']) ??
          _asMap(page?['playlist_info']) ??
          _asMap(page?['playlist']) ??
          _asMap(page?['info']);
      var title = '${info?['name'] ?? info?['title'] ?? ''}'.trim();
      if (title.isEmpty) title = '汽水歌单';
      final author =
          '${_asMap(info?['creator'])?['nickname'] ?? _asMap(info?['owner'])?['nickname'] ?? ''}'
              .trim();
      return {
        'title': title,
        'author': author,
        'cover': _coverUrl(info?['url_cover']),
        'tracks': out,
      };
    } catch (_) {
      return null;
    }
  }

  /// 深搜 `medias` 列表所在的那一层（页面结构随版本变过）。
  Map? _findMediaPage(dynamic node, [int depth = 0]) {
    if (depth > 6) return null;
    final map = _asMap(node);
    if (map == null) return null;
    if (map['medias'] is List && (map['medias'] as List).isNotEmpty) {
      return map;
    }
    for (final value in map.values) {
      final hit = _findMediaPage(value, depth + 1);
      if (hit != null) return hit;
    }
    return null;
  }

  /// 从返回结构里挑直链。字段名随接口版本变过，这里都兼容。
  /// 判断响应里的流是否只是试听片段。
  ///
  /// 新接口把「可播放区间」放在 `seo_track.track.playable_range.duration`
  /// （毫秒），整曲时长在 `track.duration`。可播放不足整曲 60% 即为试听。
  bool _previewOnly(Object? data) {
    final root = _asMap(data);
    if (root == null) return false;
    final seo = _asMap(root['seo_track']);
    final track = _asMap(seo?['track']) ?? const <String, dynamic>{};
    final full = _numOf(track['duration']) ?? 0;
    if (full <= 0) return false;
    final range = _asMap(track['playable_range']);
    final playable = _numOf(range?['duration']) ?? 0;
    if (playable <= 0) return false;
    return playable < full * 0.6;
  }

  String? _pickUrl(dynamic raw) {
    final root = _asMap(raw);
    if (root == null) return null;
    final data = _asMap(root['data']) ?? root;

    // 1) 常见路径：track_player.video_model.video_list[0].main_url
    final player = _asMap(data['track_player']);
    final videoModel = _asMap(player?['video_model']);
    final url = _firstUrl(videoModel?['video_list']) ??
        _firstUrl(data['video_list']);
    if (url != null) return url;

    // 2) SEO 详情里的直连字段
    final audio = _asMap(data['audioWithLyricsOption']) ??
        _asMap(_asMap(data['track'])?['audioWithLyricsOption']);
    final direct = _asMap(audio?['url']);
    final fromAudio = _firstUrl(direct?['url_list']) ?? _strOrNull(direct?['url']);
    if (fromAudio != null) return fromAudio;

    // 3) 兜底：递归找第一个像音频地址的字符串
    return _deepFindUrl(data, 0);
  }

  String? _firstUrl(dynamic list) {
    if (list is! List) return null;
    for (final item in list) {
      final map = _asMap(item);
      if (map == null) continue;
      final main = _strOrNull(map['main_url']) ?? _strOrNull(map['backup_url']);
      if (main != null && _looksAudio(main)) return main;
      final urls = _firstUrlFromList(map['url_list']);
      if (urls != null) return urls;
    }
    return null;
  }

  String? _firstUrlFromList(dynamic list) {
    if (list is! List) return null;
    for (final e in list) {
      final s = _strOrNull(e) ?? _strOrNull(_asMap(e)?['url']);
      if (s != null && _looksAudio(s)) return s;
    }
    return null;
  }

  String? _deepFindUrl(dynamic node, int depth) {
    if (depth > 6 || node == null) return null;
    if (node is String) return _looksAudio(node) ? node : null;
    if (node is List) {
      for (final e in node) {
        final found = _deepFindUrl(e, depth + 1);
        if (found != null) return found;
      }
      return null;
    }
    if (node is Map) {
      for (final v in node.values) {
        final found = _deepFindUrl(v, depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  bool _looksAudio(String value) {
    if (!value.startsWith('http')) return false;
    final lower = value.toLowerCase();
    return lower.contains('.mp3') ||
        lower.contains('.m4a') ||
        lower.contains('.aac') ||
        lower.contains('.flac') ||
        lower.contains('audio') ||
        lower.contains('/video/tos/') ||
        lower.contains('douyinvod');
  }

  Map<String, dynamic>? _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return value.cast<String, dynamic>();
    if (value is String) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) return decoded.cast<String, dynamic>();
      } catch (_) {}
    }
    return null;
  }

  num? _numOf(dynamic value) {
    if (value is num) return value;
    if (value is String) return num.tryParse(value.trim());
    return null;
  }

  String? _strOrNull(dynamic value) {
    if (value is String && value.trim().isNotEmpty) return value.trim();
    return null;
  }

  int? _int(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }
}

/// 汽水「音乐视频」直链：mp4 地址 + 播放必需的请求头 + 元数据。
class QishuiVideoSource {
  const QishuiVideoSource({
    required this.url,
    required this.headers,
    this.title = '',
    this.artist = '',
    this.cover = '',
    this.durationMs,
  });

  final String url;
  final Map<String, String> headers;
  final String title;
  final String artist;
  final String cover;
  final int? durationMs;
}
