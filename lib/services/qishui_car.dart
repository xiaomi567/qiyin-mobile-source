import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_config.dart';

/// 汽水音乐车机协议网关客户端（抖音扫码登录 / 搜索 / 取流）。
///
/// 协议实现跑在服务端（qishui-music-api@0.2.1，车机 ticket-guard），
/// App 只与自家网关通信，不接触票据、私钥与签名参数。
class QishuiCar {
  QishuiCar._() {
    // 每台设备一个独立标识：随所有请求带给网关，网关按它分区存会话。
    // 这样 A 设备扫码只影响 A，B 默认未登录、歌单为空。
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          try {
            final d = await deviceId();
            if (d.isNotEmpty) {
              final u = options.uri;
              options.path = u
                  .replace(queryParameters: {...u.queryParameters, 'did': d})
                  .toString();
            }
          } catch (_) {}
          handler.next(options);
        },
      ),
    );
  }

  static final QishuiCar instance = QishuiCar._();

  static const String _didKey = 'settings.qishuiDeviceId';
  String? _did;

  /// 本机汽水设备标识（首次生成后长期复用）。
  Future<String> deviceId() async {
    final cached = _did;
    if (cached != null && cached.isNotEmpty) return cached;
    try {
      final prefs = await SharedPreferences.getInstance();
      var v = (prefs.getString(_didKey) ?? '').trim();
      if (v.isEmpty) {
        final rnd = Random.secure();
        final sb = StringBuffer('dev');
        for (var i = 0; i < 20; i++) {
          sb.write(rnd.nextInt(36).toRadixString(36));
        }
        v = sb.toString();
        await prefs.setString(_didKey, v);
      }
      _did = v;
      return v;
    } catch (_) {
      return '';
    }
  }

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 40),
      sendTimeout: const Duration(seconds: 12),
      validateStatus: (_) => true,
    ),
  );

  String get _base => AppConfig.qishuiGatewayUrl;

  /// App 音质档位 → 网关（车机协议）档位。
  static String gatewayQuality(String appQuality) {
    switch (appQuality) {
      case '128k':
        return 'standard';
      case '192k':
      case '256k':
      case '320k':
        return 'high';
      case 'flac':
        return 'lossless';
      // 网关没有独立的杜比 / 空间音频 / 母带流，取得到的最高档就是录音室
      // （24bit FLAC）。以前这些档全落到 default → standard，等于「选了全景声
      // 却在放标准音质」—— 现在一律按最高可用档取，严格跟随所选档位。
      case 'hires':
      case 'flac24bit':
      case 'master':
      case 'surround':
      case 'spatial':
      case 'wav':
      case 'atmos':
      case 'atmos_plus':
        return 'hires';
      default:
        return 'standard';
    }
  }

  /// 网关档位 → App 音质档位。
  static String appQualityKey(String gatewayQuality) {
    switch (gatewayQuality) {
      case 'high':
        return '320k';
      case 'lossless':
        return 'flac';
      case 'hires':
        return 'hires';
      case 'standard':
        return '128k';
      default:
        return gatewayQuality.isEmpty ? '' : gatewayQuality;
    }
  }

  Uri _u(String path, [Map<String, String>? extra]) {
    final q = <String, String>{
      if (AppConfig.shareCode.isNotEmpty) 'sharecode': AppConfig.shareCode,
      ...?extra,
    };
    return Uri.parse('$_base$path').replace(queryParameters: q);
  }

  Map<String, dynamic> _map(dynamic v) {
    if (v is Map) return v.cast<String, dynamic>();
    if (v is String && v.isNotEmpty) {
      try {
        final d = jsonDecode(v);
        if (d is Map) return d.cast<String, dynamic>();
      } catch (_) {}
    }
    return const {};
  }

  /// 创建扫码登录二维码。返回 key + base64 PNG（data URL）。
  Future<QishuiCarQr> startQr() async {
    try {
      final resp = await _dio.get<dynamic>(_u('/qr/start').toString());
      final m = _map(resp.data);
      if (m['ok'] != true) {
        return QishuiCarQr.fail('${m['error'] ?? m['msg'] ?? '网关未返回二维码'}');
      }
      final key = '${m['key'] ?? ''}';
      final image = '${m['image'] ?? ''}';
      if (key.isEmpty || image.isEmpty) return QishuiCarQr.fail('二维码数据不完整');
      return QishuiCarQr(ok: true, key: key, image: image, message: '');
    } catch (e) {
      return QishuiCarQr.fail('网络异常：$e');
    }
  }

  /// 轮询扫码结果。
  Future<QishuiCarStatus> checkQr(String key) async {
    try {
      final resp = await _dio.get<dynamic>(
        _u('/qr/check', {'key': key}).toString(),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) {
        return const QishuiCarStatus(
          state: QishuiCarState.waiting,
          message: '等待扫码',
        );
      }
      final state = '${m['state'] ?? ''}';
      final user = _map(m['user']);
      switch (state) {
        case 'confirmed':
          return QishuiCarStatus(
            state: QishuiCarState.confirmed,
            message: '登录成功',
            nickname: '${user['nickname'] ?? ''}',
            avatar: '${user['avatar'] ?? ''}',
          );
        case 'scanned':
          return const QishuiCarStatus(
            state: QishuiCarState.scanned,
            message: '已扫码，请在手机上确认',
          );
        case 'expired':
          return const QishuiCarStatus(
            state: QishuiCarState.expired,
            message: '二维码已过期，请刷新',
          );
        case 'refused':
        case 'error':
          return const QishuiCarStatus(
            state: QishuiCarState.expired,
            message: '已拒绝授权，请重新扫码',
          );
        default:
          return const QishuiCarStatus(
            state: QishuiCarState.waiting,
            message: '等待扫码',
          );
      }
    } catch (e) {
      return QishuiCarStatus(state: QishuiCarState.waiting, message: '网络异常：$e');
    }
  }

  /// 最近一次查到的登录态（内存缓存）。
  ///
  /// 网关的会话是服务端全局的，所以「已接入 / 未接入」只取决于网关；
  /// 缓存它可以让账号页登录后，备用音源页不用重新请求就能立刻变「已接入」。
  static bool _knownLoggedIn = false;
  static QishuiCarUser? _knownUser;
  static DateTime _knownAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 已知登录态（未查询过时按未登录处理）。
  bool get knownLoggedIn =>
      _knownLoggedIn ||
      DateTime.now().difference(_knownAt) < const Duration(minutes: 10);
  QishuiCarUser? get knownUser => _knownUser;

  void markLoggedIn(QishuiCarUser? user) {
    _knownLoggedIn = user != null;
    _knownUser = user;
    _knownAt = DateTime.now();
  }

  /// 最近一次 status() 是否来自本地快照（网络没打通）。
  bool get statusFromCache => _statusFromCache;
  bool _statusFromCache = false;

  /// 查询网关侧登录状态（会话由服务端持久化）。
  Future<QishuiCarUser?> status() async {
    try {
      final resp = await _dio.get<dynamic>(_u('/status').toString());
      final m = _map(resp.data);
      if (m['loggedIn'] != true) {
        _statusFromCache = false;
        _knownLoggedIn = false;
        _knownUser = null;
        _knownAt = DateTime.now();
        return null;
      }
      final u = _map(m['user']);
      final user = QishuiCarUser(
        nickname: '${u['nickname'] ?? ''}',
        avatar: '${u['avatar'] ?? ''}',
      );
      _statusFromCache = false;
      markLoggedIn(user);
      await _saveAccount(user);
      return user;
    } catch (_) {
      // 网络失败时不再拿本地旧账号冒充「已登录」：
      // 账号在服务端失效后仍显示登录态，用户就只能清数据才能重新扫码。
      // 只用本次运行内刚确认过的登录态，冷启动一律按未登录处理。
      return _statusFromCache ? null : _knownUser;
    }
  }

  // ==================== 账号 / 歌单的本地快照 ====================
  //
  // 汽水歌单本身存在账号云端，网关是同一份会话，换设备登录后能直接拉到。
  // 但第二台设备冷启动时首次 /status 或 /playlists 一旦超时，页面会直接
  // 掉成「未接入 + 0 个歌单」，看起来就是「歌单不跟账号走」。
  // 这里把最近一次成功拉到的账号与歌单落盘，先出内容再静默刷新。

  static const String _prefAccount = 'qishui.account.v1';
  static const String _prefPlaylists = 'qishui.playlists.v1';
  static const String _prefPlaylistsAt = 'qishui.playlists.at';

  DateTime? _cacheAt;
  DateTime? get lastSyncAt => _cacheAt;

  Future<void> _saveAccount(QishuiCarUser u) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
        _prefAccount,
        jsonEncode({'nickname': u.nickname, 'avatar': u.avatar}),
      );
    } catch (_) {}
  }

  Future<void> _savePlaylists(List<QishuiCarPlaylist> list) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
        _prefPlaylists,
        jsonEncode(list
            .map((e) => {
                  'id': e.id,
                  'name': e.name,
                  'cover': e.cover,
                  'count': e.count,
                  'ownerId': e.ownerId,
                })
            .toList()),
      );
      final at = DateTime.now();
      await p.setInt(_prefPlaylistsAt, at.millisecondsSinceEpoch);
      _cacheAt = at;
    } catch (_) {}
  }

  /// 上次成功同步的歌单快照（没有则返回空）。
  Future<List<QishuiCarPlaylist>> cachedPlaylists() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_prefPlaylists);
      final at = p.getInt(_prefPlaylistsAt);
      if (at != null) {
        _cacheAt = DateTime.fromMillisecondsSinceEpoch(at);
      }
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => QishuiCarPlaylist.fromMap(e.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// 手机号 + 验证码：发送短信。
  Future<({bool ok, String error})> smsSend(String mobile) async {
    try {
      // 走 POST body：公网网关会丢掉 GET 的 query，参数必须放 body
      final resp = await _dio.post<dynamic>(
        _u('/sms/send').toString(),
        data: {'mobile': mobile},
      );
      final m = _map(resp.data);
      if (m['ok'] == true) return (ok: true, error: '');
      return (ok: false, error: '${m['error'] ?? '验证码发送失败'}');
    } catch (e) {
      return (ok: false, error: '网络异常：$e');
    }
  }

  /// 手机号 + 验证码：校验并登录。
  Future<({bool ok, String error})> smsLogin(String mobile, String code) async {
    try {
      final resp = await _dio.post<dynamic>(
        _u('/sms/login').toString(),
        data: {'mobile': mobile, 'code': code},
      );
      final m = _map(resp.data);
      if (m['ok'] == true) {
        final u = await status();
        markLoggedIn(u);
        return (ok: true, error: '');
      }
      return (ok: false, error: '${m['error'] ?? '登录失败'}');
    } catch (e) {
      return (ok: false, error: '网络异常：$e');
    }
  }

  Future<void> logout() async {
    try {
      await _dio.get<dynamic>(_u('/logout').toString());
    } catch (_) {}
    _knownLoggedIn = false;
    _knownUser = null;
    _knownAt = DateTime.now();
    _statusFromCache = false;
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_prefAccount);
      await p.remove(_prefPlaylists);
      await p.remove(_prefPlaylistsAt);
    } catch (_) {}
    _cacheAt = null;
  }

  /// 搜索歌曲。
  Future<List<QishuiCarSong>> search(
    String kw, {
    int limit = 20,
    int offset = 0,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        _u('/search', {
          'kw': kw,
          'limit': '$limit',
          'offset': '$offset',
        }).toString(),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) return const [];
      final list = m['items'];
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((e) => QishuiCarSong.fromMap(e.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// 登录态取流。
  ///
  /// 直连的 `seo_track` 是匿名 H5 接口：别人收藏的歌单、抖音收藏、
  /// 「音乐视频」条目这类曲目经常只给试听片段，甚至直接查不到，
  /// 表现就是「歌单能进、点歌播不了」。网关走的是登录态播放接口，
  /// 这些曲目同样能拿到完整音频，所以作为第一优先。
  final Map<String, (String, DateTime)> _audioCache = {};

  /// 从 `sd:123`、`qishui:123|xxx` 这类 uid 里取出纯数字曲目 id。
  static String? _numericId(String uid) {
    var v = uid.trim();
    final colon = v.lastIndexOf(':');
    if (colon >= 0) v = v.substring(colon + 1);
    v = v.split('|').first.trim();
    if (!RegExp(r'^\d{6,}$').hasMatch(v)) return null;
    return v;
  }

  Future<String?> audioUrl(String uid, {String? quality}) async {
    final id = _numericId(uid);
    if (id == null) return null;
    final q = gatewayQuality(quality ?? 'standard');
    final key = '$id|$q';
    final hit = _audioCache[key];
    if (hit != null &&
        DateTime.now().difference(hit.$2) < const Duration(minutes: 5)) {
      return hit.$1;
    }
    try {
      final resp = await _dio.get<dynamic>(
        _u('/audio', {'id': id, 'quality': q}).toString(),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) return null;
      final url = '${m['url'] ?? ''}';
      if (!url.startsWith('http')) return null;
      _audioCache[key] = (url, DateTime.now());
      if (_audioCache.length > 60) {
        _audioCache.remove(_audioCache.keys.first);
      }
      return url;
    } catch (_) {
      return null;
    }
  }

  /// 我的歌单（需已扫码登录）。
  ///
  /// 歌单在汽水账号云端，网关会话全局共享，所以「第一台设备登录、
  /// 第二台打开就是同一份」。拉取失败时回落到本地快照，避免换设备
  /// 首次打开因一次超时直接显示「0 个歌单」。
  Future<List<QishuiCarPlaylist>> playlists({
    int limit = 50,
    int offset = 0,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        _u('/playlists', {'limit': '$limit', 'offset': '$offset'}).toString(),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) return await cachedPlaylists();
      final list = m['items'];
      if (list is! List) return await cachedPlaylists();
      final rows = list
          .whereType<Map>()
          .map((e) => QishuiCarPlaylist.fromMap(e.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
          .toList();
      if (rows.isEmpty) return await cachedPlaylists();
      if (offset == 0) await _savePlaylists(rows);
      return rows;
    } catch (_) {
      return await cachedPlaylists();
    }
  }

  /// 账号推荐流（服务端网关 feed）：歌单 RPC 返回 28001008 / 未登录 / 空
  /// 列表时的兜底数据源。返回的是账号云端的真实曲目（我喜欢的 / 常听），
  /// 不是「抽歌手名再乱搜」，可直接进推荐池。
  /// [preference] 常见值：familiar（熟悉）/ recommend（推荐）/ explore。
  Future<List<QishuiCarSong>> feedTracks({
    String preference = 'familiar',
    int limit = 30,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        _u('/feed', {
          'preference': preference,
          'limit': '$limit',
        }).toString(),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) return const <QishuiCarSong>[];
      final list = m['items'];
      if (list is! List) return const <QishuiCarSong>[];
      return list
          .whereType<Map>()
          .map((e) => QishuiCarSong.fromMap(e.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
          .toList();
    } catch (_) {
      return const <QishuiCarSong>[];
    }
  }

  /// 「我喜欢的音乐」：账号真实收藏曲目，推荐池第一优先。
  Future<List<QishuiCarSong>> likedTracks({int limit = 30}) async {
    try {
      final resp = await _dio.get<dynamic>(
        _u('/liked', {'limit': '$limit'}).toString(),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) return const <QishuiCarSong>[];
      final list = m['items'];
      if (list is! List) return const <QishuiCarSong>[];
      return list
          .whereType<Map>()
          .map((e) => QishuiCarSong.fromMap(e.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
          .toList();
    } catch (_) {
      return const <QishuiCarSong>[];
    }
  }

  /// 「最近播放」：账号真实听歌轨迹，推荐池第二优先。
  Future<List<QishuiCarSong>> recentTracks({int limit = 30}) async {
    try {
      final resp = await _dio.get<dynamic>(
        _u('/recent', {'limit': '$limit'}).toString(),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) return const <QishuiCarSong>[];
      final list = m['items'];
      if (list is! List) return const <QishuiCarSong>[];
      return list
          .whereType<Map>()
          .map((e) => QishuiCarSong.fromMap(e.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
          .toList();
    } catch (_) {
      return const <QishuiCarSong>[];
    }
  }

  /// 歌单内曲目（单页）。
  Future<({List<QishuiCarSong> items, bool hasMore})> playlistTracksPage(
    String id, {
    String ownerId = '',
    int limit = 100,
    int offset = 0,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        _u('/playlist', {
          'id': id,
          if (ownerId.isNotEmpty) 'ownerId': ownerId,
          'limit': '$limit',
          'offset': '$offset',
        }).toString(),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) {
        return (items: const <QishuiCarSong>[], hasMore: false);
      }
      final list = m['items'];
      final items = (list is List)
          ? list
                .whereType<Map>()
                .map((e) => QishuiCarSong.fromMap(e.cast<String, dynamic>()))
                .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
                .toList()
          : <QishuiCarSong>[];
      return (items: items, hasMore: m['hasMore'] == true);
    } catch (_) {
      return (items: const <QishuiCarSong>[], hasMore: false);
    }
  }

  /// 整单一次取回（服务端 6 路并发拉完所有分页并缓存 10 分钟）。
  /// 一次 HTTP 拿到 700+ 首，不再让客户端一页一页翻（原来要 8~20 秒）。
  Future<({List<QishuiCarSong> items, bool ok})> playlistTracksAll(
    String id, {
    String ownerId = '',
    int total = 0,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        _u('/playlistall', {
          'id': id,
          if (ownerId.isNotEmpty) 'ownerId': ownerId,
          if (total > 0) 'total': '$total',
        }).toString(),
        options: Options(receiveTimeout: const Duration(seconds: 30)),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) {
        return (items: const <QishuiCarSong>[], ok: false);
      }
      final list = m['items'];
      final items = (list is List)
          ? list
                .whereType<Map>()
                .map((e) => QishuiCarSong.fromMap(e.cast<String, dynamic>()))
                .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
                .toList()
          : <QishuiCarSong>[];
      return (items: items, ok: items.isNotEmpty);
    } catch (_) {
      return (items: const <QishuiCarSong>[], ok: false);
    }
  }

  /// 歌单内曲目。
  Future<List<QishuiCarSong>> playlistTracks(
    String id, {
    String ownerId = '',
    int limit = 100,
    int offset = 0,
  }) async {
    final r = await playlistTracksPage(
      id,
      ownerId: ownerId,
      limit: limit,
      offset: offset,
    );
    return r.items;
  }

  /// 歌单封面（取该歌单首曲的可直连图片）。
  Future<String?> playlistCover(String id, {String ownerId = ''}) async {
    try {
      final resp = await _dio.get<dynamic>(
        _u('/playlistcover', {
          'id': id,
          if (ownerId.isNotEmpty) 'ownerId': ownerId,
        }).toString(),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) return null;
      final c = '${m['cover'] ?? ''}';
      return c.isEmpty ? null : c;
    } catch (_) {
      return null;
    }
  }

  /// 取一张可直连的封面（歌单/歌曲都行，传入歌曲 id）。
  Future<String?> cover(String id) async {
    try {
      final resp = await _dio.get<dynamic>(_u('/cover', {'id': id}).toString());
      final m = _map(resp.data);
      if (m['ok'] != true) return null;
      final c = '${m['cover'] ?? ''}';
      return c.isEmpty ? null : c;
    } catch (_) {
      return null;
    }
  }

  /// 取流并返回实际音质档位（standard / high）。
  Future<({String? url, String quality, String error})> audioInfo(
    String id, {
    String quality = 'standard',
    bool strict = false,
  }) async {
    final r = await audioInfoEx(id, quality: quality, strict: strict);
    return (url: r.url, quality: r.quality, error: r.error);
  }

  /// 取流 + 是否只是试听片段。
  ///
  /// `preview` 来自网关：官方车机接口对非会员 / 无版权曲只下发 30~52 秒
  /// 试听，网关会先尝试用 CIT 取整首，仍失败才把 preview 透给客户端。
  /// 客户端必须看这个标记——以前不看，直接把试听链喂给播放器，
  /// 表现就是「会员歌听到 30 秒 / 52 秒突然断掉」。
  Future<({String? url, String quality, String error, bool preview})>
  audioInfoEx(
    String id, {
    String quality = 'standard',
    bool strict = false,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        _u('/audio', {
          'id': id,
          'quality': quality,
          // strict=1：高档（录音室 / 无损）没解好就多等一会儿，不要
          // 立刻回官方保底链——否则「默认录音室」会被降成高品 / 标准。
          if (strict) 'strict': '1',
        }).toString(),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) {
        final err = _map(m['error']);
        return (
          url: null,
          quality: '',
          preview: false,
          error:
              '${err['code'] ?? ''} ${err['message'] ?? m['error'] ?? m['msg'] ?? '取流被拒绝'}'
                  .trim(),
        );
      }
      final url = '${m['url'] ?? ''}';
      final q = '${m['quality'] ?? ''}';
      return (
        url: url.isEmpty ? null : url,
        quality: q,
        preview: m['preview'] == true,
        error: url.isEmpty ? '接口未返回直链' : '',
      );
    } catch (e) {
      return (url: null, quality: '', preview: false, error: '$e');
    }
  }

  /// 显式索取「整首」直链（会员曲兜底）。
  ///
  /// 网关优先给官方整首，拿不到就转 CIT 聚合源；两边都没有才返回 null。
  /// 播放链路在识别到 preview 时调用它补一条完整直链，避免 30 秒截断。
  Future<String?> fullAudio(
    String id, {
    String quality = 'standard',
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        _u('/full', {'id': id, 'quality': quality}).toString(),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) return null;
      final url = '${m['url'] ?? ''}';
      return url.startsWith('http') ? url : null;
    } catch (_) {
      return null;
    }
  }

  /// 取未加密播放地址（标准音质）。
  Future<String?> audio(String id, {String quality = 'standard'}) async {
    try {
      final resp = await _dio.get<dynamic>(
        _u('/audio', {'id': id, 'quality': quality}).toString(),
      );
      final m = _map(resp.data);
      if (m['ok'] != true) return null;
      final url = '${m['url'] ?? ''}';
      return url.isEmpty ? null : url;
    } catch (_) {
      return null;
    }
  }
}

enum QishuiCarState { waiting, scanned, confirmed, expired }

class QishuiCarQr {
  const QishuiCarQr({
    required this.ok,
    required this.key,
    required this.image,
    required this.message,
  });

  factory QishuiCarQr.fail(String message) =>
      QishuiCarQr(ok: false, key: '', image: '', message: message);

  final bool ok;
  final String key;

  /// `data:image/png;base64,...`
  final String image;
  final String message;
}

class QishuiCarStatus {
  const QishuiCarStatus({
    required this.state,
    required this.message,
    this.nickname = '',
    this.avatar = '',
  });

  final QishuiCarState state;
  final String message;
  final String nickname;
  final String avatar;
}

class QishuiCarUser {
  const QishuiCarUser({required this.nickname, required this.avatar});

  final String nickname;
  final String avatar;
}

class QishuiCarPlaylist {
  const QishuiCarPlaylist({
    required this.id,
    required this.name,
    required this.cover,
    required this.count,
    required this.ownerId,
  });

  factory QishuiCarPlaylist.fromMap(Map<String, dynamic> m) =>
      QishuiCarPlaylist(
        id: '${m['id'] ?? ''}',
        name: '${m['name'] ?? ''}',
        cover: '${m['cover'] ?? ''}',
        count: (m['count'] is num) ? (m['count'] as num).toInt() : 0,
        ownerId: '${m['ownerId'] ?? ''}',
      );

  final String id;
  final String name;
  final String cover;
  final int count;
  final String ownerId;
}

class QishuiCarSong {
  const QishuiCarSong({
    required this.id,
    required this.name,
    required this.artist,
    required this.album,
    required this.cover,
    required this.durationMs,
  });

  factory QishuiCarSong.fromMap(Map<String, dynamic> m) => QishuiCarSong(
    id: '${m['id'] ?? ''}',
    name: '${m['name'] ?? ''}',
    artist: '${m['artist'] ?? ''}',
    album: '${m['album'] ?? ''}',
    cover: '${m['cover'] ?? ''}',
    durationMs: (m['duration'] is num) ? (m['duration'] as num).toInt() : 0,
  );

  final String id;
  final String name;
  final String artist;
  final String album;
  final String cover;
  final int durationMs;
}
