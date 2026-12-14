import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

/// 汽水音乐（车机版）扫码登录。
///
/// 与车机版 App 同一套护照接口：
///   1) `POST /passport/web/get_qrcode/` → `qrcode_index_url` + `token`
///   2) 把 `qrcode_index_url` 原样渲染成二维码，手机汽水音乐 App 扫码确认
///   3) `POST /passport/web/check_qrconnect/` 轮询：new / scanned / confirmed
///   4) 确认后从 Cookie 取 `sessionid`，写入设置，取流时带上
///
/// 请求按官方要求补齐：设备身份（device_id / install_id / msToken）、
/// `x-tt-passport-verify-portrait`、`x-tt-passport-trace-id`，
/// 以及 `x-ss-stub = MD5(body) 大写`。缺这些时接口直接返回 error_code=7，
/// 这是上一版扫码失败的主因。
///
/// 仍被风控时用 [extractSessionId] 从粘贴的 Cookie 自动提取 sessionid。
class QishuiLogin {
  QishuiLogin._();

  static final QishuiLogin instance = QishuiLogin._();

  static const String _host = 'https://api.qishui.com';
  static const String _aid = '386088';
  static const String _ua =
      'com.luna.music/110801 (Linux; U; Android 13; zh_CN; Pixel 7; '
      'Build/TQ3A.230805.001; Cronet/TTNetVersion:5f9640e5 2023-11-01)';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 10),
      sendTimeout: const Duration(seconds: 10),
      validateStatus: (_) => true,
      headers: {
        'User-Agent': _ua,
        'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
        'Accept': 'application/json',
      },
    ),
  );

  // 单次运行内固定的设备身份：create 与 check 必须一致，
  // 换身份会被判成另一台设备，二维码直接失效。
  final String _deviceId = _randDigits(16);
  final String _installId = _randDigits(15);
  final String _msToken = _randToken(88);
  final String _portraitId = _uuidV4();
  String _cookie = '';

  static final Random _rng = Random.secure();

  static String _randDigits(int n) {
    final sb = StringBuffer();
    for (var i = 0; i < n; i++) {
      sb.write(_rng.nextInt(10));
    }
    return sb.toString();
  }

  static String _randToken(int len) {
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
    final sb = StringBuffer();
    for (var i = 0; i < len; i++) {
      sb.write(chars[_rng.nextInt(chars.length)]);
    }
    return sb.toString();
  }

  static String _hex(int n) {
    final sb = StringBuffer();
    for (var i = 0; i < n; i++) {
      sb.write(_rng.nextInt(16).toRadixString(16));
    }
    return sb.toString();
  }

  static String _uuidV4() =>
      '${_hex(8)}-${_hex(4)}-4${_hex(3)}-a${_hex(3)}-${_hex(12)}';

  Map<String, String> _common() => {
    'aid': _aid,
    'app_name': 'luna',
    'device_platform': 'android',
    'device_type': 'Pixel 7',
    'device_id': _deviceId,
    'install_id': _installId,
    'msToken': _msToken,
    'version_code': '110801',
    'version_name': '11.8.1',
    'channel': 'googleplay',
    'os_version': '13',
  };

  Map<String, String> _headers(String body) => {
    'x-ss-stub': md5.convert(utf8.encode(body)).toString().toUpperCase(),
    'x-tt-passport-verify-portrait': _portraitId,
    'x-tt-passport-trace-id': _uuidV4(),
    'x-tt-trace-id': _uuidV4(),
    if (_cookie.isNotEmpty) 'Cookie': _cookie,
  };

  String _encode(Map<String, String> params) => params.entries
      .map(
        (e) =>
            '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
      )
      .join('&');

  /// 创建二维码。
  Future<QishuiQr> createQr() async {
    final body = _encode({..._common(), 'need_monitor': '1'});
    try {
      final resp = await _dio.post<dynamic>(
        '$_host/passport/web/get_qrcode/',
        data: body,
        options: Options(headers: _headers(body)),
      );
      _absorbCookie(resp);
      final map = _asMap(resp.data);
      final data = _asMap(map['data']);
      final url = '${data['qrcode_index_url'] ?? data['qrcode'] ?? ''}';
      final token = '${data['token'] ?? ''}';
      if (url.isEmpty || token.isEmpty) {
        return QishuiQr.fail(_describe(map, resp.statusCode));
      }
      return QishuiQr(ok: true, scanUrl: url, token: token, message: '');
    } on DioException catch (e) {
      return QishuiQr.fail(
        '网络异常：${e.type.name}（${e.response?.statusCode ?? '-'}）',
      );
    } catch (e) {
      return QishuiQr.fail('$e');
    }
  }

  /// 轮询扫码状态。
  Future<QishuiQrStatus> check(String token) async {
    final body = _encode({..._common(), 'token': token});
    try {
      final resp = await _dio.post<dynamic>(
        '$_host/passport/web/check_qrconnect/',
        data: body,
        options: Options(headers: _headers(body)),
      );
      _absorbCookie(resp);
      final map = _asMap(resp.data);
      final data = _asMap(map['data']);
      final rawStatus = '${data['status'] ?? map['status'] ?? ''}'
          .toLowerCase();
      final code = map['error_code'];
      final sid =
          extractSessionId(jsonEncode(map)) ??
          extractSessionId(resp.headers['set-cookie']?.join('; ') ?? '') ??
          (_cookie.isEmpty ? null : extractSessionId(_cookie));

      if (code == 7) {
        return const QishuiQrStatus(
          state: QishuiQrState.waiting,
          message: '扫码接口限流中，正在自动重试…',
        );
      }
      if (sid != null &&
          (rawStatus.isEmpty ||
              rawStatus == 'new' ||
              rawStatus == 'confirmed')) {
        return QishuiQrStatus(
          state: QishuiQrState.confirmed,
          message: '登录成功',
          sessionId: sid,
        );
      }
      if (rawStatus == 'new' || rawStatus.isEmpty) {
        return const QishuiQrStatus(
          state: QishuiQrState.waiting,
          message: '等待扫码',
        );
      }
      if (rawStatus == 'scanned') {
        return const QishuiQrStatus(
          state: QishuiQrState.scanned,
          message: '已扫码，请在手机上确认',
        );
      }
      if (rawStatus == 'confirmed' ||
          rawStatus == 'success' ||
          rawStatus == 'logged_in' ||
          rawStatus == '3') {
        return const QishuiQrStatus(
          state: QishuiQrState.confirmed,
          message: '已确认，但没取到 sessionid，请用自动提取通道',
        );
      }
      if (rawStatus == '2' ||
          rawStatus == 'expired' ||
          rawStatus == 'canceled') {
        return const QishuiQrStatus(
          state: QishuiQrState.expired,
          message: '二维码已过期，请点刷新',
        );
      }
      return QishuiQrStatus(state: QishuiQrState.waiting, message: rawStatus);
    } on DioException catch (e) {
      return QishuiQrStatus(
        state: QishuiQrState.waiting,
        message: '网络异常：${e.type.name}',
      );
    } catch (e) {
      return QishuiQrStatus(state: QishuiQrState.waiting, message: '$e');
    }
  }

  void _absorbCookie(Response<dynamic> resp) {
    final raw = resp.headers['set-cookie'];
    if (raw == null || raw.isEmpty) return;
    final jar = _parseCookie(_cookie);
    for (final line in raw) {
      final head = line.split(';').first;
      final i = head.indexOf('=');
      if (i > 0)
        jar[head.substring(0, i).trim()] = head.substring(i + 1).trim();
    }
    if (jar.isEmpty) return;
    _cookie = jar.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  static Map<String, String> _parseCookie(String raw) {
    final map = <String, String>{};
    for (final part in raw.split(';')) {
      final i = part.indexOf('=');
      if (i > 0) {
        map[part.substring(0, i).trim()] = part.substring(i + 1).trim();
      }
    }
    return map;
  }

  /// 从任意文本自动提取 sessionid。
  ///
  /// 支持整段 Cookie（`a=1; sessionid=xxx; b=2`）、JSON 响应、抓包文本，
  /// 或只有一串会话串的情况。优先级：sessionid > sessionid_ss > sid_tt > sid_guard。
  /// 拉取账号资料（昵称 / 头像）。接口路径不固定，逐个尝试，全失败返回 null。
  Future<QishuiProfile?> fetchProfile(String sessionId) async {
    final sid = sessionId.trim();
    if (sid.isEmpty) return null;
    const paths = <String>[
      '/luna/user/profile/',
      '/api/user/info/',
      '/passport/account/info/',
      '/luna/user/account/',
      '/api/user/profile/',
    ];
    for (final p in paths) {
      try {
        final body = _encode(_common());
        final resp = await _dio.post<dynamic>(
          '$_host$p',
          data: body,
          options: Options(
            headers: {..._headers(body), 'Cookie': 'sessionid=$sid'},
          ),
        );
        final map = _asMap(resp.data);
        final dataMap = _asMap(map['data']);
        final data = dataMap.isNotEmpty ? dataMap : map;
        final um = _asMap(data['user']);
        final im = _asMap(data['user_info']);
        final am = _asMap(data['account']);
        final user = um.isNotEmpty
            ? um
            : (im.isNotEmpty ? im : (am.isNotEmpty ? am : data));
        final nick =
            '${user['nickname'] ?? user['nick_name'] ?? user['name'] ?? user['screen_name'] ?? ''}'
                .trim();
        var avatar = '';
        final at = _asMap(user['avatar_thumb']);
        final al = _asMap(user['avatar_larger']);
        final av = _asMap(user['avatar']);
        final a = at.isNotEmpty ? at : (al.isNotEmpty ? al : av);
        if (a.isNotEmpty) {
          final urls = a['url_list'];
          if (urls is List && urls.isNotEmpty) avatar = '${urls.first}';
          if (avatar.isEmpty) avatar = '${a['url'] ?? ''}';
        }
        if (avatar.isEmpty) avatar = '${user['avatar_url'] ?? ''}';
        if (nick.isNotEmpty) {
          return QishuiProfile(nickname: nick, avatar: avatar);
        }
      } catch (_) {}
    }
    return null;
  }

  /// 读取登录账号里的「我喜欢的音乐 / 最近播放」，抽出发歌手名做推荐画像。
  ///
  /// 汽水不同端（车机 / PC / 手机）的收藏接口路径不一致，这里按优先级逐个探测，
  /// 第一个能返回曲目列表的就用，全部失败返回空（推荐逻辑自动回落到本地画像）。
  Future<List<String>> fetchAccountArtists(String sessionId) async {
    final sid = sessionId.trim();
    if (sid.isEmpty) return const <String>[];
    const paths = <String>[
      '/luna/user/like/list/',
      '/luna/user/collect/song/list/',
      '/luna/user/play/list/',
      '/luna/user/song/list/',
      '/luna/user/music/list/',
      '/luna/user/collect/list/',
    ];
    for (final p in paths) {
      try {
        final body = _encode({
          ..._common(),
          'cursor': '0',
          'offset': '0',
          'count': '50',
        });
        final resp = await _dio.post<dynamic>(
          '$_host$p',
          data: body,
          options: Options(
            headers: {..._headers(body), 'Cookie': 'sessionid=$sid'},
          ),
        );
        final map = _asMap(resp.data);
        final data = _asMap(map['data']);
        final list = _firstTrackList(data.isNotEmpty ? data : map);
        if (list.isEmpty) continue;
        final artists = <String>[];
        for (final e in list) {
          final a = _artistOf(_asMap(e));
          if (a.isNotEmpty && !artists.contains(a)) artists.add(a);
        }
        if (artists.isNotEmpty) return artists;
      } catch (_) {}
    }
    return const <String>[];
  }

  /// 读取登录账号里的歌（我喜欢的 / 最近播放），直接作为推荐池。
  ///
  /// 和 [fetchAccountArtists] 打同一批接口，但保留曲目本身 —— 推荐要
  /// 「贴近汽水给自己推的歌」，只抽歌手名太粗，直接用账号里的歌最准。
  Future<List<QishuiAccountTrack>> fetchAccountTracks(String sessionId) async {
    final sid = sessionId.trim();
    if (sid.isEmpty) return const <QishuiAccountTrack>[];
    const paths = <String>[
      '/luna/user/like/list/',
      '/luna/user/collect/song/list/',
      '/luna/user/play/list/',
      '/luna/user/song/list/',
      '/luna/user/music/list/',
      '/luna/user/collect/list/',
    ];
    for (final p in paths) {
      try {
        final body = _encode({
          ..._common(),
          'cursor': '0',
          'offset': '0',
          'count': '50',
        });
        final resp = await _dio.post<dynamic>(
          '$_host$p',
          data: body,
          options: Options(
            headers: {..._headers(body), 'Cookie': 'sessionid=$sid'},
          ),
        );
        final map = _asMap(resp.data);
        final data = _asMap(map['data']);
        final list = _firstTrackList(data.isNotEmpty ? data : map);
        if (list.isEmpty) continue;
        final out = <QishuiAccountTrack>[];
        final seen = <String>{};
        for (final e in list) {
          final t = _trackOf(_asMap(e));
          if (t == null) continue;
          if (!seen.add(t.id)) continue;
          out.add(t);
        }
        if (out.isNotEmpty) return out;
      } catch (_) {}
    }
    return const <QishuiAccountTrack>[];
  }

  /// 汽水手机端账号自带的推荐流歌曲（猜你喜欢 / 每日推荐 / 推荐流）。
  ///
  /// 与 [fetchAccountTracks] 走同一套 luna 手机端护照接口，带登录态
  /// sessionid；拿到的是该账号云端真实下发的推荐曲目，不是「抽歌手名
  /// 再乱搜」。手机端推荐流各版本返回结构差异很大，所以用
  /// [_findTrackList] 在返回 JSON 里递归找「像曲目列表」的数组。
  Future<List<QishuiAccountTrack>> fetchRecommendFeed(
    String sessionId, {
    int count = 40,
  }) async {
    final sid = sessionId.trim();
    if (sid.isEmpty) return const <QishuiAccountTrack>[];
    const paths = <String>[
      '/luna/recommend/song/list/',
      '/luna/recommend/list/',
      '/luna/feed/song/list/',
      '/luna/daily/song/list/',
      '/luna/daily/recommend/',
      '/luna/user/recommend/song/list/',
      '/luna/playlist/recommend/song/list/',
      '/luna/discover/song/list/',
    ];
    // 并发打，别让 8 个候选路径串行把「点推荐」拖到几十秒
    final batches = await Future.wait(
      paths.map((path) async {
        try {
          final body = _encode({
            ..._common(),
            'cursor': '0',
            'offset': '0',
            'count': '$count',
            'scene': 'recommend',
            'recommend_type': '1',
          });
          final resp = await _dio.post<dynamic>(
            '$_host$path',
            data: body,
            options: Options(
              headers: {..._headers(body), 'Cookie': 'sessionid=$sid'},
            ),
          );
          return _findTrackList(resp.data);
        } catch (_) {
          return <dynamic>[];
        }
      }),
    );
    final out = <QishuiAccountTrack>[];
    final seen = <String>{};
    for (final list in batches) {
      for (final e in list) {
        final t = _trackOf(_asMap(e));
        if (t == null || !seen.add(t.id)) continue;
        out.add(t);
        if (out.length >= count) return out;
      }
    }
    return out;
  }

  /// 在任意嵌套 JSON 里找出「像曲目列表」的数组。
  /// 推荐流可能包在 data / song_list / cell_list / recommend_list 里，
  /// 写死键名很容易一个都命中不了。
  static List<dynamic> _findTrackList(dynamic v, {int depth = 0}) {
    if (depth > 5) return const <dynamic>[];
    if (v is List) {
      if (v.isEmpty) return const <dynamic>[];
      var trackLike = 0;
      for (final e in v.take(3)) {
        if (e is Map && _looksLikeTrack(e.cast<String, dynamic>())) trackLike++;
      }
      if (trackLike > 0) return v;
      for (final e in v) {
        final hit = _findTrackList(e, depth: depth + 1);
        if (hit.isNotEmpty) return hit;
      }
      return const <dynamic>[];
    }
    if (v is Map) {
      final m = v.cast<String, dynamic>();
      for (final k in const [
        'song_list',
        'music_list',
        'track_list',
        'recommend_list',
        'recommend_songs',
        'song_infos',
        'music_infos',
        'songs',
        'list',
        'items',
        'data',
      ]) {
        final hit = _findTrackList(m[k], depth: depth + 1);
        if (hit.isNotEmpty) return hit;
      }
      for (final val in m.values) {
        final hit = _findTrackList(val, depth: depth + 1);
        if (hit.isNotEmpty) return hit;
      }
    }
    return const <dynamic>[];
  }

  static bool _looksLikeTrack(Map<String, dynamic> m) {
    const idKeys = ['id', 'track_id', 'music_id', 'song_id', 'item_id', 'rid'];
    const nameKeys = ['title', 'name', 'song_name', 'track_name'];
    final hasId = idKeys.any((k) {
      final v = m[k];
      return v != null && '$v'.trim().isNotEmpty && '$v' != '0';
    });
    final hasName = nameKeys.any((k) {
      final v = m[k];
      return v is String && v.trim().isNotEmpty;
    });
    return hasId && hasName;
  }

  static QishuiAccountTrack? _trackOf(Map<String, dynamic> m) {
    if (m.isEmpty) return null;
    var id = '';
    for (final k in const [
      'id',
      'track_id',
      'music_id',
      'song_id',
      'item_id',
      'rid',
    ]) {
      final v = m[k];
      if (v is String && v.trim().isNotEmpty) {
        id = v.trim();
        break;
      }
      if (v is num) {
        id = '${v.toInt()}';
        break;
      }
    }
    var title = '';
    for (final k in const ['title', 'name', 'song_name', 'track_name']) {
      final v = m[k];
      if (v is String && v.trim().isNotEmpty) {
        title = v.trim();
        break;
      }
    }
    if (id.isEmpty || title.isEmpty) return null;
    final artist = _artistOf(m);
    var cover = '';
    for (final k in const ['cover', 'cover_url', 'album_cover', 'pic']) {
      final v = m[k];
      if (v is String && v.trim().isNotEmpty) {
        cover = v.trim();
        break;
      }
    }
    if (cover.isEmpty) {
      final album = _asMap(m['album']);
      final imgs = album['url_list'] ?? album['cover'] ?? album['pic'];
      if (imgs is List && imgs.isNotEmpty) cover = '${imgs.first}';
      if (imgs is String) cover = imgs;
    }
    var duration = 0;
    for (final k in const ['duration', 'duration_ms', 'duration_sec']) {
      final v = m[k];
      if (v is num && v > 0) {
        duration = k == 'duration_sec' ? (v * 1000).toInt() : v.toInt();
        break;
      }
    }
    // 汽水部分接口给的是秒
    if (duration > 0 && duration < 7200) duration *= 1000;
    return QishuiAccountTrack(
      id: id,
      title: title,
      artist: artist,
      cover: cover,
      durationMs: duration,
    );
  }

  static List<dynamic> _firstTrackList(Map<String, dynamic> data) {
    for (final k in const [
      'song_list',
      'music_list',
      'track_list',
      'songs',
      'list',
      'items',
      'data',
    ]) {
      final v = data[k];
      if (v is List && v.isNotEmpty) return v;
      if (v is Map) {
        final inner = _firstTrackList(v.cast<String, dynamic>());
        if (inner.isNotEmpty) return inner;
      }
    }
    return const [];
  }

  static String _artistOf(Map<String, dynamic> m) {
    for (final k in const [
      'singer',
      'singers',
      'artist',
      'artists',
      'author',
    ]) {
      final v = m[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
      if (v is Map) {
        final n = '${v['name'] ?? v['nickname'] ?? ''}'.trim();
        if (n.isNotEmpty) return n;
      }
      if (v is List && v.isNotEmpty) {
        final n = '${_asMap(v.first)['name'] ?? ''}'.trim();
        if (n.isNotEmpty) return n;
      }
    }
    return '';
  }

  static String? extractSessionId(String raw) {
    if (raw.trim().isEmpty) return null;
    const keys = ['sessionid', 'sessionid_ss', 'sid_tt', 'sid_guard'];
    for (final key in keys) {
      final quoted = RegExp('"$key"\\s*:\\s*"([^"]+)"').firstMatch(raw);
      if (quoted != null && (quoted.group(1) ?? '').isNotEmpty) {
        return quoted.group(1)!.trim();
      }
      final cookie = RegExp('(?:^|[;\\s])$key=([^;\\s"]+)').firstMatch(raw);
      if (cookie != null && (cookie.group(1) ?? '').isNotEmpty) {
        return cookie.group(1)!.trim();
      }
    }
    // 兜底：形如 v02xxxx… 的会话串（汽水 sessionid 多以 v0 开头）
    final bare = RegExp(r'\b(v0[0-9a-zA-Z%]{20,})\b').firstMatch(raw);
    final hit = bare?.group(1);
    if (hit != null && hit.isNotEmpty) return hit;
    return null;
  }

  String _describe(Map<String, dynamic> map, int? status) {
    final msg = '${map['message'] ?? map['msg'] ?? ''}';
    final code = map['error_code'];
    if (code == 7) return '扫码接口限流（error_code=7），请稍后重试或走自动提取通道';
    if (msg.isNotEmpty && msg != 'null') {
      return '$msg${code != null ? '（error_code=$code）' : ''}';
    }
    if (code != null) return '接口返回 error_code=$code';
    return '扫码接口未返回二维码（HTTP $status）';
  }

  static Map<String, dynamic> _asMap(dynamic v) {
    if (v is Map) return v.cast<String, dynamic>();
    if (v is String) {
      try {
        final decoded = jsonDecode(v);
        if (decoded is Map) return decoded.cast<String, dynamic>();
      } catch (_) {}
    }
    return const {};
  }
}

/// 汽水账号里的一首歌（推荐池用）。
class QishuiAccountTrack {
  const QishuiAccountTrack({
    required this.id,
    required this.title,
    this.artist = '',
    this.cover = '',
    this.durationMs = 0,
  });

  final String id;
  final String title;
  final String artist;
  final String cover;
  final int durationMs;
}

enum QishuiQrState { waiting, scanned, confirmed, expired, failed }

/// 汽水账号资料（扫码登录后展示用）。
class QishuiProfile {
  const QishuiProfile({required this.nickname, this.avatar = ''});

  final String nickname;
  final String avatar;
}

class QishuiQr {
  const QishuiQr({
    required this.ok,
    required this.scanUrl,
    required this.token,
    required this.message,
  });

  factory QishuiQr.fail(String message) =>
      QishuiQr(ok: false, scanUrl: '', token: '', message: message);

  final bool ok;
  final String scanUrl;
  final String token;
  final String message;
}

class QishuiQrStatus {
  const QishuiQrStatus({
    required this.state,
    required this.message,
    this.sessionId,
  });

  final QishuiQrState state;
  final String message;
  final String? sessionId;
}
