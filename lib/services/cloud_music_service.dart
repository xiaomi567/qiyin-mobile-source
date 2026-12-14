import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:pointycastle/api.dart'
    show KeyParameter, ParametersWithIV, PaddedBlockCipherParameters;
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/cbc.dart';
import 'package:pointycastle/padded_block_cipher/padded_block_cipher_impl.dart';
import 'package:pointycastle/paddings/pkcs7.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 云盘歌单的两家平台。
enum CloudMusicProvider { netease, kugou }

extension CloudMusicProviderX on CloudMusicProvider {
  String get key => this == CloudMusicProvider.netease ? 'wy' : 'kg';

  String get label =>
      this == CloudMusicProvider.netease ? '网易云音乐' : '酷狗音乐';

  String get shortLabel => this == CloudMusicProvider.netease ? '网易云' : '酷狗';

  /// 云盘歌单在曲库里使用的音源标识（播放时据此取直链）。
  String get sourceKey =>
      this == CloudMusicProvider.netease ? 'wy' : 'kg';
}

class CloudMusicException implements Exception {
  const CloudMusicException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 云盘里的一首歌。
class CloudSong {
  CloudSong({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.sizeBytes,
    required this.durationMs,
    required this.addedAt,
    this.cover,
    this.albumId = '',
    this.raw = const <String, dynamic>{},
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final String? cover;
  final int sizeBytes;
  final int durationMs;

  /// 添加时间（秒），未知为 0。
  final int addedAt;
  final String albumId;
  final Map<String, dynamic> raw;

  Duration? get duration => durationMs > 0 ? Duration(milliseconds: durationMs) : null;

  CloudSong copyWith({
    String? title,
    String? artist,
    String? album,
    String? cover,
    int? sizeBytes,
    int? durationMs,
    String? albumId,
  }) {
    return CloudSong(
      id: id,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      cover: cover ?? this.cover,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      durationMs: durationMs ?? this.durationMs,
      addedAt: addedAt,
      albumId: albumId ?? this.albumId,
      raw: raw,
    );
  }

  String get subtitle {
    if (artist.isEmpty) return album;
    if (album.isEmpty) return artist;
    return '$artist · $album';
  }
}

/// 一次云盘拉取的结果：歌曲 + 容量。
class CloudLibrary {
  CloudLibrary({
    required this.provider,
    required this.songs,
    required this.usedBytes,
    required this.totalBytes,
    required this.fetchedAt,
  });

  final CloudMusicProvider provider;
  final List<CloudSong> songs;

  /// 已用空间 / 总空间（字节）。总空间未知时为 0。
  final int usedBytes;
  final int totalBytes;
  final DateTime fetchedAt;

  bool get quotaKnown => totalBytes > 0;

  double get usedRatio =>
      quotaKnown ? (usedBytes / totalBytes).clamp(0.0, 1.0) : 0.0;

  /// 把已用/总容量格式化成 “1.2 GB / 5.0 GB” 或 “1.2 GB”。
  String get quotaText {
    final used = formatBytes(usedBytes);
    return quotaKnown ? '$used / ${formatBytes(totalBytes)}' : used;
  }
}

/// 云盘排序方式。
enum CloudSort { added, title, artist, size }

extension CloudSortX on CloudSort {
  String get label => switch (this) {
        CloudSort.added => '添加时间',
        CloudSort.title => '歌曲名',
        CloudSort.artist => '歌手',
        CloudSort.size => '文件大小',
      };
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final text = value >= 100 || unit == 0
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(value >= 10 ? 1 : 2);
  return '$text ${units[unit]}';
}

/// 云盘歌单：读取酷狗音乐云盘 / 网易云音乐云盘的歌曲与容量。
///
/// 两家都靠用户自己粘贴 Cookie 授权（与汽水一致），不需要账号密码：
/// - 网易云：Cookie 里带 `MUSIC_U`，走 `/api/v1/cloud/get`；
/// - 酷狗：Cookie 里带 `userid` / `token`，走 `mcloudservice/v1/get_list`
///   （请求体 AES-128-CBC + RSA 加密，与官方客户端一致）。
class CloudMusicService {
  CloudMusicService._();

  static final CloudMusicService instance = CloudMusicService._();

  static const String _wyCookieKey = 'cloudmusic.netease.cookie';
  static const String _kgCookieKey = 'cloudmusic.kugou.cookie';

  static const String _wyUa =
      'Mozilla/5.0 (Linux; Android 13; MiuMusic) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

  static const int _kgAppId = 1005;
  static const int _kgClientVer = 20489;
  static const String _kgSalt = 'OIlwieks28dk2k092lksi2UIkp';

  /// 酷狗标准版 RSA 公钥（1024 位）的模数与指数。
  static const String _kgModulus =
      'C8006ED03842D2628209BD314984CA5ED6CFE06E30C95F9D4704D9C49791D7A935'
      'BA950ECB0BC8EBF5F5994F0BAC927A7EB151B3C1DE343303FA539C83136ECCFD7'
      'D7E511E2DBCE18EAA9F784C9B50D443E75865979E0A5E216E46C684066A8D6B99'
      '8580BBAA22D73F5790286BB14742E83244E44DB6D707FFE162C5C7002D45';
  static const int _kgExponent = 65537;

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 22),
      sendTimeout: const Duration(seconds: 12),
      followRedirects: true,
      validateStatus: (int? code) => code != null && code < 500,
    ),
  );

  String _mid = '';

  // ---------------------------------------------------------------- Cookie

  Future<String> cookie(CloudMusicProvider provider) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key =
          provider == CloudMusicProvider.netease ? _wyCookieKey : _kgCookieKey;
      final raw = prefs.getString(key) ?? '';
      // 酷狗官网/网页端登录后，凭据可能是 KugooID + t，或一个复合的
      // KuGoo=KugooID=..&t=.. 串，统一补成下游接口要的 userid / token。
      return provider == CloudMusicProvider.kugou
          ? normalizeKugouCookie(raw)
          : raw;
    } catch (_) {
      return '';
    }
  }

  /// 把任意来源的酷狗 Cookie 归一化出 `userid` / `token` / `dfid`。
  ///
  /// 兼容三种写法：
  /// - 新版网页：`userid=123; token=abc`
  /// - 官网导出：`KugooID=123; t=abc`
  /// - 复合串：`KuGoo=KugooID=123&t=abc&a_id=1010`
  static String normalizeKugouCookie(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return text;

    final jar = <String, String>{};
    void put(String k, String v) {
      final key = k.trim();
      final val = v.trim();
      if (key.isEmpty || val.isEmpty) return;
      jar.putIfAbsent(key, () => val);
    }

    for (final part in text.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      put(part.substring(0, idx), part.substring(idx + 1));
    }
    // 复合 KuGoo 串拆开（同名不覆盖显式字段）
    for (final entry in Map<String, String>.from(jar).entries) {
      if (entry.key.toLowerCase() != 'kugoo') continue;
      for (final seg in entry.value.split('&')) {
        final i = seg.indexOf('=');
        if (i <= 0) continue;
        put(seg.substring(0, i), seg.substring(i + 1));
      }
    }

    String pick(List<String> keys) {
      for (final k in keys) {
        for (final e in jar.entries) {
          if (e.key.toLowerCase() == k.toLowerCase() && e.value.isNotEmpty) {
            return e.value;
          }
        }
      }
      return '';
    }

    final uid = pick(<String>['userid', 'user_id', 'kugouid', 'kgid']);
    // 注意：不认顶层 t —— 网页 cookie 里 `t` 有很多含义，只有复合 KuGoo
    // 串里的 t 才是登录令牌，用错会让云盘接口直接判登录失效。
    var token = pick(<String>['token', 'kugootoken']);
    if (token.isEmpty) {
      final kugoo = jar.entries
          .where((MapEntry<String, String> e) => e.key.toLowerCase() == 'kugoo')
          .map((MapEntry<String, String> e) => e.value)
          .join('&');
      if (kugoo.isNotEmpty) {
        for (final seg in kugoo.split('&')) {
          final i = seg.indexOf('=');
          if (i <= 0) continue;
          if (seg.substring(0, i).trim().toLowerCase() == 't') {
            final v = seg.substring(i + 1).trim();
            if (v.length >= 16) token = v;
          }
        }
      }
    }
    final dfid = pick(<String>['dfid', 'kg_dfid', 'kgdfid']);
    final mid = pick(<String>['mid', 'kg_mid', 'kgmid']);

    // 原串里已有同名字段就不重复追加（大小写不敏感）
    bool has(String key) =>
        jar.keys.any((String k) => k.toLowerCase() == key.toLowerCase());

    final out = StringBuffer(text);
    if (uid.isNotEmpty && !has('userid')) out.write('; userid=$uid');
    if (token.isNotEmpty && !has('token')) out.write('; token=$token');
    if (dfid.isNotEmpty && !has('dfid')) out.write('; dfid=$dfid');
    if (mid.isNotEmpty && !has('mid')) out.write('; mid=$mid');
    return out.toString();
  }

  Future<void> setCookie(CloudMusicProvider provider, String value) async {
    final prefs = await SharedPreferences.getInstance();
    final key =
        provider == CloudMusicProvider.netease ? _wyCookieKey : _kgCookieKey;
    final text = value.trim();
    if (text.isEmpty) {
      await prefs.remove(key);
    } else {
      await prefs.setString(key, text);
    }
  }

  Future<void> clearCookie(CloudMusicProvider provider) => setCookie(provider, '');

  /// 判断一段内容是不是这家平台的登录凭据（给登录页做即时校验）。
  bool looksValid(CloudMusicProvider provider, String raw) {
    if (provider == CloudMusicProvider.netease) {
      return raw.contains('MUSIC_U') || raw.contains('__csrf');
    }
    final ck = normalizeKugouCookie(raw);
    final uid = _cookieValue(ck, 'userid');
    final token = _cookieValue(ck, 'token');
    return uid.isNotEmpty && token.isNotEmpty;
  }

  // ---------------------------------------------------------------- 拉取

  Future<CloudLibrary> load(
    CloudMusicProvider provider, {
    bool enrich = false,
  }) async {
    final ck = await cookie(provider);
    if (ck.isEmpty) {
      throw CloudMusicException('还没有登录${provider.label}云盘');
    }
    final lib = provider == CloudMusicProvider.netease
        ? await _loadNetease(ck)
        : await _loadKugou(ck);
    return enrich ? this.enrich(lib) : lib;
  }

  /// 补全歌曲信息与封面（目前只有酷狗需要）。
  ///
  /// 列表接口给的信息很少，补全要逐首请求，耗时可达数秒；所以由 UI 先渲染
  /// 列表，再在后台调用本方法增量替换，避免整页卡在加载态。
  Future<CloudLibrary> enrich(CloudLibrary lib, {int limit = 120}) async {
    if (lib.provider != CloudMusicProvider.kugou) return lib;
    final songs = lib.songs;
    if (songs.isEmpty) return lib;
    final filled = await _fillKugouInfo(songs, limit: limit);
    if (identical(filled, songs)) return lib;
    return CloudLibrary(
      provider: lib.provider,
      songs: filled,
      usedBytes: lib.usedBytes,
      totalBytes: lib.totalBytes,
      fetchedAt: lib.fetchedAt,
    );
  }

  Future<CloudLibrary> _loadNetease(String cookie) async {
    const pageSize = 200;
    final songs = <CloudSong>[];
    var offset = 0;
    var count = 0;
    var used = 0;
    var total = 0;

    for (var page = 0; page < 40; page++) {
      final resp = await _dio.post<dynamic>(
        'https://music.163.com/api/v1/cloud/get',
        queryParameters: <String, dynamic>{'limit': pageSize, 'offset': offset},
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: <String, String>{
            'Cookie': cookie,
            'Referer': 'https://music.163.com/',
            'User-Agent': _wyUa,
          },
        ),
      );
      final body = _asMap(resp.data);
      final code = _asInt(body['code']);
      if (code == 301 || code == -460 || code == 250) {
        throw const CloudMusicException('网易云登录已失效，请重新粘贴 Cookie');
      }
      if (code != 200) {
        throw CloudMusicException('网易云返回异常（code=$code）');
      }
      final list = (body['data'] as List?) ?? const <dynamic>[];
      count = _asInt(body['count']);
      if (used == 0) used = _asInt(body['size']);
      if (total == 0) {
        total = _asInt(body['maxSize']) != 0
            ? _asInt(body['maxSize'])
            : _asInt(body['max_size']);
      }
      for (final item in list) {
        if (item is Map) songs.add(_neteaseSong(item.cast<String, dynamic>()));
      }
      offset += list.length;
      if (list.length < pageSize) break;
      if (count > 0 && songs.length >= count) break;
    }

    if (songs.isNotEmpty) {
      await _fillNeteaseCovers(cookie, songs);
    }
    final sum = songs.fold<int>(0, (int a, CloudSong s) => a + s.sizeBytes);
    return CloudLibrary(
      provider: CloudMusicProvider.netease,
      songs: songs,
      usedBytes: used > 0 ? used : sum,
      totalBytes: total,
      fetchedAt: DateTime.now(),
    );
  }

  CloudSong _neteaseSong(Map<String, dynamic> e) {
    final simple = (e['simpleSong'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    final album = (simple['al'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    final artists = (simple['ar'] as List?) ?? const <dynamic>[];
    final artist = _asStr(e['artist']).isNotEmpty
        ? _asStr(e['artist'])
        : artists
            .whereType<Map>()
            .map((Map m) => _asStr(m['name']))
            .where((String s) => s.isNotEmpty)
            .join(' / ');
    final fileName = _asStr(e['fileName']);
    var title = _asStr(e['songName']);
    if (title.isEmpty) title = _asStr(simple['name']);
    if (title.isEmpty) title = _stripExt(fileName);
    var name = artist;
    if (name.isEmpty) {
      final split = _splitFileName(fileName);
      name = split.$1;
    }
    final cover = _asStr(album['picUrl']);
    return CloudSong(
      id: '${_asInt(e['songId']) != 0 ? _asInt(e['songId']) : simple['id'] ?? ''}',
      title: title.isEmpty ? '未命名' : title,
      artist: name,
      album: _asStr(e['album']).isNotEmpty
          ? _asStr(e['album'])
          : _asStr(album['name']),
      cover: cover.isEmpty ? null : cover,
      sizeBytes: _asInt(e['fileSize']),
      durationMs: _asInt(simple['dt']) != 0
          ? _asInt(simple['dt'])
          : _asInt(e['duration']),
      addedAt: _asInt(e['addTime']),
      raw: e,
    );
  }

  /// 云盘列表接口不带封面（只有 simpleSong 时才有），按 id 批量补一次。
  Future<void> _fillNeteaseCovers(String cookie, List<CloudSong> songs) async {
    final missing = songs.where((CloudSong s) => s.cover == null).toList();
    if (missing.isEmpty) return;
    for (var i = 0; i < missing.length; i += 100) {
      final chunk = missing.sublist(i, min(i + 100, missing.length));
      final ids = chunk.map((CloudSong s) => s.id).where((String s) => s.isNotEmpty);
      if (ids.isEmpty) continue;
      try {
        final resp = await _dio.get<dynamic>(
          'https://music.163.com/api/song/detail',
          queryParameters: <String, dynamic>{'ids': '[${ids.join(',')}]'},
          options: Options(
            headers: <String, String>{
              'Cookie': cookie,
              'Referer': 'https://music.163.com/',
              'User-Agent': _wyUa,
            },
          ),
        );
        final body = _asMap(resp.data);
        final list = (body['songs'] as List?) ?? const <dynamic>[];
        final byId = <String, Map<String, dynamic>>{};
        for (final item in list) {
          if (item is Map) {
            final m = item.cast<String, dynamic>();
            byId['${_asInt(m['id'])}'] = m;
          }
        }
        for (final song in chunk) {
          final m = byId[song.id];
          if (m == null) continue;
          final al = (m['al'] as Map?)?.cast<String, dynamic>() ??
              const <String, dynamic>{};
          final pic = _asStr(al['picUrl']);
          if (pic.isNotEmpty) {
            song.raw['cover'] = pic;
            song.raw['coverHd'] = pic;
          }
          final dt = _asInt(m['dt']);
          if (dt > 0) song.raw['dt'] = dt;
        }
      } catch (_) {
        // 封面只是锦上添花，失败就留占位图
      }
    }
    // 把补到的封面写回不可变对象
    for (var i = 0; i < songs.length; i++) {
      final s = songs[i];
      final pic = _asStr(s.raw['cover']);
      if (s.cover == null && pic.isNotEmpty) {
        songs[i] = CloudSong(
          id: s.id,
          title: s.title,
          artist: s.artist,
          album: s.album,
          cover: pic,
          sizeBytes: s.sizeBytes,
          durationMs: s.durationMs,
          addedAt: s.addedAt,
          raw: s.raw,
        );
      }
    }
  }

  // ------------------------------------------------------------ 酷狗扫码登录
  //
  // 网页登录拿到的是 web token，与 App 端（plat=4）不通用，直接拿去调
  // mcloudservice 会被判登录失效。扫码登录接口返回的就是 App token，
  // 且二维码图片由服务端直接下发，客户端只需轮询状态。

  static const String _kgWebSalt = 'NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt';

  static const String _kgWebUa =
      'Mozilla/5.0 (Linux; Android 13; Pixel 6) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

  /// 酷狗 web 签名：MD5(盐 + 按 key 排序的 k=v 串 + 盐)。
  Map<String, String> _kgWebParams(Map<String, String> extra) {
    final clienttime =
        (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final p = <String, String>{
      'dfid': '-',
      'mid': _midValue,
      'uuid': '-',
      'appid': '$_kgAppId',
      'clientver': '$_kgClientVer',
      'clienttime': clienttime,
      ...extra,
    };
    final keys = p.keys.toList()..sort();
    final raw = keys.map((String k) => '$k=${p[k]}').join();
    p['signature'] =
        md5.convert(utf8.encode('$_kgWebSalt$raw$_kgWebSalt')).toString();
    return p;
  }

  Future<Map<String, dynamic>> _kgWebGet(
    String url,
    Map<String, String> params,
  ) async {
    final p = _kgWebParams(params);
    final resp = await _dio.get<dynamic>(
      url,
      queryParameters: p,
      options: Options(
        headers: <String, String>{
          'User-Agent': _kgWebUa,
          'Referer': 'https://www.kugou.com/',
          'mid': p['mid']!,
          'dfid': '-',
          'clienttime': p['clienttime']!,
        },
      ),
    );
    return _asMap(resp.data);
  }

  /// 生成扫码二维码：返回扫码 key 与服务端下发的二维码图片（base64）。
  ///
  /// appid 必须与轮询时**完全一致**：二维码是按 appid 绑定的，
  /// 之前建码用 1001、查询用 1005，扫码后一直停在「已扫码」拿不到 token，
  /// 表现就是「扫码了但获取不到登录态」。
  Future<({String key, String image})> kugouQrCreate() async {
    final body = await _kgWebGet(
      'https://login-user.kugou.com/v2/qrcode',
      <String, String>{
        'type': '1',
        'plat': '4',
        'qrcode_txt':
            'https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=$_kgAppId&',
        'srcappid': '2919',
      },
    );
    final data = _asMap(body['data']);
    final key = _asStr(data['qrcode']);
    var img = _asStr(data['qrcode_img']);
    if (key.isEmpty) {
      throw const CloudMusicException('二维码生成失败，请点重试');
    }
    final comma = img.indexOf('base64,');
    if (comma >= 0) img = img.substring(comma + 7);
    return (key: key, image: img);
  }

  /// 轮询扫码状态：0 已过期 / 1 待扫码 / 2 已扫码待确认 / 4 授权成功。
  ///
  /// 授权成功后再校验一次 token：有些 appid 会回一个「形似成功」的 token，
  /// 但云盘 / 歌单接口不认，之前会写进本地，页面显示已登录、拉数据全空。
  /// 校验不过就换 1001 再要一次（老二维码接口的兜底），仍不行就保持待确认。
  Future<KugouQrStatus> kugouQrCheck(String key) async {
    var best = 1;
    for (final appid in const <int>[_kgAppId, 1001]) {
      final body = await _kgWebGet(
        'https://login-user.kugou.com/v2/get_userinfo_qrcode',
        <String, String>{
          'appid': '$appid',
          'plat': '4',
          'srcappid': '2919',
          'qrcode': key,
        },
      );
      final data = _asMap(body['data']);
      // data.status 为 0 表示二维码已过期，不能用外层 status 顶替
      final status = data.containsKey('status')
          ? _asInt(data['status'])
          : _asInt(body['status']);
      final uid = _asStr(data['userid']);
      final token = _asStr(data['token']);
      if (status > best) best = status;
      if (status == 4 && uid.isNotEmpty && token.isNotEmpty) {
        if (await _kugouTokenUsable(uid, token)) {
          // 直接用 App token 落库，mid 与本次请求一致，云盘接口才认
          await setCookie(
            CloudMusicProvider.kugou,
            'userid=$uid; token=$token; mid=$_midValue; dfid=-',
          );
          return KugouQrStatus(status: 4, userid: uid, token: token);
        }
        // token 不被接口接受：保持「已扫码」，换下一个 appid 再要一次
        lastKugouQrError = '授权成功但 token 不可用（appid $appid）';
        continue;
      }
      if (status < 4) break;
    }
    return KugouQrStatus(status: best, userid: '', token: '');
  }

  /// 最近一次扫码失败原因（页面可展示）。
  String lastKugouQrError = '';

  /// token 是否真的可用：拿「我的歌单」轻量探一次。
  ///
  /// 未登录时接口返回 error_code=20010，能被明确识别；网络异常按「可用」
  /// 处理，不能因为一次抖动把刚扫码成功的登录挡在门外。
  Future<bool> _kugouTokenUsable(String uid, String token) async {
    try {
      final body = await _kgGatewayPost(
        '/v7/get_all_list',
        query: <String, String>{'plat': '1', 'userid': uid, 'token': token},
        body: <String, dynamic>{
          'userid': int.tryParse(uid) ?? uid,
          'token': token,
          'total_ver': 979,
          'type': 2,
          'page': 1,
          'pagesize': 1,
        },
        router: 'cloudlist.service.kugou.com',
      );
      final code = _asInt(body['error_code'] ?? body['errcode']);
      // 只要 error_code 非 0 就当作不可用：20010/20011 是未登录，
      // 20017 是 token 与 mid 不匹配（以前漏判 → 登录「成功」但歌单永远空）。
      if (code != 0) return false;
      return true;
    } catch (_) {
      return true;
    }
  }

  /// 酷狗网关签名 POST：signature = MD5(盐 + 排序参数串 + body + 盐)。
  Future<Map<String, dynamic>> _kgGatewayPost(
    String path, {
    Map<String, String> query = const <String, String>{},
    Map<String, dynamic> body = const <String, dynamic>{},
    required String router,
  }) async {
    final ct = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final mid = _midValue;
    final params = <String, String>{
      'appid': '$_kgAppId',
      'clientver': '$_kgClientVer',
      'clienttime': ct,
      'dfid': '-',
      'mid': mid,
      'uuid': '-',
      ...query,
    };
    final raw = body.isEmpty ? '' : jsonEncode(body);
    final keys = params.keys.toList()..sort();
    final joined = keys.map((String k) => '$k=${params[k]}').join();
    params['signature'] = md5
        .convert(utf8.encode('$_kgAndroidSalt$joined$raw$_kgAndroidSalt'))
        .toString();
    final resp = await _dio.post<dynamic>(
      'https://gateway.kugou.com$path',
      queryParameters: params,
      data: raw.isEmpty ? null : raw,
      options: Options(
        headers: <String, String>{
          'User-Agent':
              'Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi',
          'x-router': router,
          if (raw.isNotEmpty) 'Content-Type': 'application/json',
          'mid': mid,
          'dfid': '-',
          'clienttime': ct,
        },
      ),
    );
    return _asMap(resp.data);
  }

  /// 云盘接口只认身份 + 设备字段；整段网页 Cookie（KuGoo、kg_mid 等）
  /// 会干扰服务端解析，可能被当成无效登录态。
  static String _slimKugouCookie(String raw) {
    const allow = <String>{
      'userid',
      'token',
      'dfid',
      'mid',
      'kg_mid',
      'kg_dfid',
      'kugouid',
    };
    final out = <String>[];
    for (final part in raw.split(';')) {
      final i = part.indexOf('=');
      if (i <= 0) continue;
      final k = part.substring(0, i).trim();
      if (!allow.contains(k.toLowerCase())) continue;
      out.add('$k=${part.substring(i + 1).trim()}');
    }
    return out.join('; ');
  }

  Future<CloudLibrary> _loadKugou(String cookie) async {
    final uid = _cookieValue(cookie, 'userid');
    final token = _cookieValue(cookie, 'token');
    if (uid.isEmpty || token.isEmpty) {
      throw const CloudMusicException(
        '没拿到酷狗登录凭据（缺 userid / token）。\n'
        '请点「重新登录」→ 在网页里完成扫码或验证码登录 → '
        '等页面自动跳回酷狗首页后再点「完成登录」',
      );
    }
    const pageSize = 100;
    final songs = <CloudSong>[];
    var total = 0;
    var used = 0;

    for (var page = 1; page <= 40; page++) {
      final body = await _kgPost(
        '/v1/get_list',
        <String, dynamic>{'page': page, 'pagesize': pageSize, 'getkmr': 1},
        uid: uid,
        token: token,
        cookie: cookie,
      );
      final status = _asInt(body['status']);
      final errorCode = _asInt(body['error_code']);
      if (status != 1 && status != 200 && errorCode != 0) {
        final msg = _asStr(body['error']);
        throw CloudMusicException(
          msg.isNotEmpty
              ? '酷狗云盘：$msg（status=$status）'
              : '酷狗云盘登录已失效（status=$status, code=$errorCode）。'
                  '请在登录页重新扫码，或改用手机号验证码登录',
        );
      }
      final data = body['data'];
      final list = data is Map
          ? ((data['list'] ?? data['info'] ?? data['songs']) as List?) ??
              const <dynamic>[]
          : (data is List ? data : const <dynamic>[]);
      // 容量字段各家版本命名不一，全部兜一遍
      if (data is Map) {
        final maxSize = _asInt(data['max_size']) != 0
            ? _asInt(data['max_size'])
            : _asInt(data['maxsize']);
        if (maxSize > 0) total = maxSize;
        final space = _asInt(data['used_size']) != 0
            ? _asInt(data['used_size'])
            : _asInt(data['size']);
        if (space > 0) used = space;
      }
      if (list.isEmpty) break;
      for (final item in list) {
        if (item is Map) songs.add(_kugouSong(item.cast<String, dynamic>()));
      }
      if (list.length < pageSize) break;
    }

    final sum = songs.fold<int>(0, (int a, CloudSong s) => a + s.sizeBytes);
    return CloudLibrary(
      provider: CloudMusicProvider.kugou,
      songs: songs,
      usedBytes: used > 0 ? used : sum,
      totalBytes: total,
      fetchedAt: DateTime.now(),
    );
  }

  /// 在（可能嵌套的）映射里按候选键找第一个非空值。
  ///
  /// 酷狗云盘列表的字段命名在不同版本里差异很大：可能是 filename / name /
  /// audio_name，歌手可能是 singer / singername / authors[0].author_name，
  /// 而且常被包一层 audio_info、file 之类的子对象。与其逐个猜，不如按候选键
  /// 递归找，深度限制 3 层，命中即返回。
  static String _pickText(
    Map<String, dynamic> map,
    List<String> keys, {
    int depth = 0,
  }) {
    for (final k in keys) {
      for (final entry in map.entries) {
        if (entry.key.toLowerCase() != k) continue;
        final v = entry.value;
        if (v is String && v.trim().isNotEmpty) return v.trim();
        if (v is num && v != 0) return '$v';
        if (v is List && v.isNotEmpty && v.first is String) {
          final f = (v.first as String).trim();
          if (f.isNotEmpty) return f;
        }
        if (v is List && v.isNotEmpty && v.first is Map) {
          final f = _pickText(
            (v.first as Map).cast<String, dynamic>(),
            keys,
            depth: depth + 1,
          );
          if (f.isNotEmpty) return f;
        }
        if (v is Map) {
          final f = _pickText(
            v.cast<String, dynamic>(),
            keys,
            depth: depth + 1,
          );
          if (f.isNotEmpty) return f;
        }
      }
    }
    if (depth >= 2) return '';
    for (final v in map.values) {
      if (v is Map) {
        final f = _pickText(v.cast<String, dynamic>(), keys, depth: depth + 1);
        if (f.isNotEmpty) return f;
      }
      if (v is List && v.isNotEmpty && v.first is Map) {
        final f = _pickText(
          (v.first as Map).cast<String, dynamic>(),
          keys,
          depth: depth + 1,
        );
        if (f.isNotEmpty) return f;
      }
    }
    return '';
  }

  static const List<String> _kTitleKeys = <String>[
    'songname',
    'song_name',
    'audio_name',
    'filename',
    'file_name',
    'orifilename',
    'ori_name',
    'original_name',
    'name',
    'title',
    'display_name',
    'remark',
  ];

  static const List<String> _kArtistKeys = <String>[
    'singername',
    'singer_name',
    'singer',
    'author_name',
    'authorname',
    'artist',
    'artist_name',
    'authors',
  ];

  CloudSong _kugouSong(Map<String, dynamic> e) {
    final fileName = _pickText(e, const <String>[
      'filename',
      'file_name',
      'orifilename',
      'ori_name',
      'original_name',
    ]);
    var title = _pickText(e, _kTitleKeys);
    // 取到的可能仍是完整文件名（带扩展名 / “歌手 - 歌名”），统一拆一次
    if (title.contains('.') &&
        RegExp(r'\.(mp3|flac|m4a|aac|wav|ogg|ape|wma|alac|dsf)$',
                caseSensitive: false)
            .hasMatch(title)) {
      title = _stripExt(title);
    }
    var artist = _pickText(e, _kArtistKeys);
    final split = _splitFileName(fileName.isNotEmpty ? fileName : title);
    if (artist.isEmpty) artist = split.$1;
    if (title.isEmpty) title = split.$2;
    // 文件名形如“歌手 - 歌名”但歌名里也带着歌手时，去掉重复前缀
    if (artist.isNotEmpty && title.startsWith('$artist - ')) {
      title = title.substring(artist.length + 3).trim();
    }
    if (artist == title) artist = '';

    var cover = _pickText(e, const <String>[
      'cover',
      'img',
      'imgurl',
      'img_url',
      'image',
      'pic',
      'album_img',
      'albumimg',
      'picurl',
    ]);
    cover = _sizeCover(cover);

    final sizeRaw = _pickText(e, const <String>[
      'filesize',
      'file_size',
      'size',
      'filelength',
    ]);
    final timeRaw = _pickText(e, const <String>[
      'timelen',
      'time_length',
      'timelength',
      'duration',
      'duration_ms',
    ]);
    final secRaw = _pickText(e, const <String>['time', 'duration_s']);
    final timeValue = _asInt(timeRaw);
    // timelen 一般是毫秒；小于 10000 时按秒理解，避免出现 0:00
    final durationMs = timeValue > 0
        ? (timeValue < 10000 ? timeValue * 1000 : timeValue)
        : (_asInt(secRaw) > 0 ? _asInt(secRaw) * 1000 : 0);

    return CloudSong(
      id: _pickText(e, const <String>['hash', 'filehash', 'file_hash']),
      title: title.isEmpty ? '未命名' : title,
      artist: artist,
      album: _pickText(e, const <String>[
        'album_name',
        'albumname',
        'album',
        'album_title',
      ]),
      cover: cover.isEmpty ? null : cover,
      sizeBytes: _asInt(sizeRaw),
      durationMs: durationMs,
      addedAt: _asInt(_pickText(e, const <String>[
        'addtime',
        'add_time',
        'create_time',
        'ctime',
        'add_time_ms',
      ])),
      albumId: _pickText(e, const <String>['album_id', 'albumid']),
      raw: e,
    );
  }

  /// 酷狗封面地址带 `{size}` 占位符，替换成实际尺寸。
  static String _sizeCover(String url) {
    if (url.isEmpty) return '';
    var u = url.replaceAll('{size}', '480').replaceAll('{Size}', '480');
    if (u.startsWith('http://')) u = 'https://${u.substring(7)}';
    return u;
  }

  static final Map<String, String> _kgCoverCache = <String, String>{};

  /// 按「歌名 + 歌手」搜一次，取专辑封面。
  ///
  /// 云盘里自上传的文件在曲库里不一定有记录，playInfo 查不到封面；这时用
  /// 搜索接口兜底。名称差异过大时宁可不要图，也不配错封面。
  Future<String> _kgSearchCover(String title, String artist) async {
    if (title.isEmpty || title == '未命名') return '';
    final key = '${title.toLowerCase()}|${artist.toLowerCase()}';
    final cached = _kgCoverCache[key];
    if (cached != null) return cached;
    try {
      final resp = await _dio.get<dynamic>(
        'https://mobiles.kugou.com/api/v3/search/song',
        queryParameters: <String, dynamic>{
          'keyword': '$title $artist'.trim(),
          'page': 1,
          'pagesize': 1,
          'showtype': 1,
        },
        options: Options(
          headers: <String, String>{
            'User-Agent': _kgWebUa,
            'Referer': 'https://m.kugou.com/',
          },
        ),
      );
      final data = _asMap(_asMap(resp.data)['data']);
      final list = (data['info'] as List?) ?? const <dynamic>[];
      if (list.isEmpty) {
        _kgCoverCache[key] = '';
        return '';
      }
      final first = (list.first as Map).cast<String, dynamic>();
      final name = _asStr(first['songname']);
      if (name.isNotEmpty && !_nameSimilar(title, name)) {
        _kgCoverCache[key] = '';
        return '';
      }
      final tp = _asMap(first['trans_param']);
      final cover = _sizeCover(
        _asStr(tp['union_cover']).isNotEmpty
            ? _asStr(tp['union_cover'])
            : _asStr(tp['union_cover_small']),
      );
      _kgCoverCache[key] = cover;
      return cover;
    } catch (_) {
      return '';
    }
  }

  /// 歌名相似度判断：去掉空格与括号内容后，互相包含即认为同一首。
  static bool _nameSimilar(String a, String b) {
    String norm(String s) => s
        .toLowerCase()
        .replaceAll(RegExp(r'[\(\)\[\]【】]'), '')
        .replaceAll(RegExp(r'\s+'), '')
        .trim();
    final x = norm(a);
    final y = norm(b);
    if (x.isEmpty || y.isEmpty) return false;
    return x == y || x.contains(y) || y.contains(x);
  }

  /// 最近一次酷狗取链失败的服务端状态，用于给用户可读的提示。
  String lastKugouError = '';

  static final Map<String, Map<String, dynamic>> _kgInfoCache =
      <String, Map<String, dynamic>>{};

  /// 补全酷狗云盘的歌曲信息与封面。
  ///
  /// 云盘列表接口只给文件名、大小、时长，歌名/歌手/封面往往缺失；用
  /// 公开的 playInfo 接口按 hash 反查，命中就补上。私有上传的文件查不到
  /// 属正常，此时保留从文件名解析出的结果，不会更差。
  Future<List<CloudSong>> _fillKugouInfo(
    List<CloudSong> songs, {
    int limit = 120,
  }) async {
    final pending = songs
        .where((CloudSong s) =>
            s.id.isNotEmpty &&
            (s.title == '未命名' || s.artist.isEmpty || s.cover == null))
        .take(limit)
        .toList();
    if (pending.isEmpty) return songs;

    Future<CloudSong> enrich(CloudSong song) async {
      var s = song;
      try {
        final info = await _kgSongInfo(s.id);
        if (info != null) s = _mergeKugouInfo(s, info);
        if (s.cover == null && s.title != '未命名') {
          final cover = await _kgSearchCover(s.title, s.artist);
          if (cover.isNotEmpty) s = s.copyWith(cover: cover);
        }
      } catch (_) {}
      return s;
    }

    final fixed = <String, CloudSong>{};
    // 并发 4：既够快，又不至于触发 playInfo 的频率限制（errcode 1002）
    const concurrency = 4;
    for (var i = 0; i < pending.length; i += concurrency) {
      final part = pending.sublist(i, min(i + concurrency, pending.length));
      final done = await Future.wait(part.map((CloudSong s) =>
          enrich(s).timeout(const Duration(seconds: 8),
              onTimeout: () => s)));
      for (var j = 0; j < part.length; j++) {
        if (!identical(done[j], part[j])) fixed[done[j].id] = done[j];
      }
      if (i + concurrency < pending.length) {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
    }
    if (fixed.isEmpty) return songs;
    return songs
        .map((CloudSong s) => fixed[s.id] ?? s)
        .toList(growable: false);
  }

  Future<Map<String, dynamic>?> _kgSongInfo(String hash) async {
    final cached = _kgInfoCache[hash];
    if (cached != null) return cached;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final resp = await _dio.get<dynamic>(
          'https://m.kugou.com/app/i/getSongInfo.php',
          queryParameters: <String, dynamic>{'cmd': 'playInfo', 'hash': hash},
          options: Options(
            receiveTimeout: const Duration(seconds: 6),
            sendTimeout: const Duration(seconds: 6),
            headers: <String, String>{
              'User-Agent': _kgWebUa,
              'Referer': 'https://m.kugou.com/',
            },
          ),
        );
        final body = _asMap(resp.data);
        // 1002 是频率限制，退避后重试
        if (_asInt(body['errcode']) == 1002) {
          await Future<void>.delayed(
            Duration(milliseconds: 600 * (attempt + 1)),
          );
          continue;
        }
        final name = _asStr(body['songName']).isNotEmpty
            ? _asStr(body['songName'])
            : _asStr(body['fileName']);
        if (name.isEmpty) return null;
        _kgInfoCache[hash] = body;
        return body;
      } catch (_) {
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      }
    }
    return null;
  }

  CloudSong _mergeKugouInfo(CloudSong song, Map<String, dynamic> info) {
    final fileName = _asStr(info['fileName']);
    var title = _asStr(info['songName']);
    if (title.isEmpty) {
      final split = _splitFileName(fileName);
      title = split.$2;
    }
    var artist = _asStr(info['singerName']);
    if (artist.isEmpty) artist = _asStr(info['author_name']);
    if (artist.isEmpty) artist = _splitFileName(fileName).$1;

    final cover = _sizeCover(
      _asStr(info['album_img']).isNotEmpty
          ? _asStr(info['album_img'])
          : _asStr(info['imgUrl']),
    );
    final album = _asStr(info['albumName']).isNotEmpty
        ? _asStr(info['albumName'])
        : _asStr(info['album_name']);

    final timeSec = _asInt(info['time']);
    final size = _asInt(info['fileSize']);

    return song.copyWith(
      title: (song.title == '未命名' && title.isNotEmpty) ? title : null,
      artist: song.artist.isEmpty && artist.isNotEmpty ? artist : null,
      album: song.album.isEmpty && album.isNotEmpty ? album : null,
      cover: song.cover == null && cover.isNotEmpty ? cover : null,
      sizeBytes: song.sizeBytes == 0 && size > 0 ? size : null,
      durationMs:
          song.durationMs == 0 && timeSec > 0 ? timeSec * 1000 : null,
      albumId: song.albumId.isEmpty && _asStr(info['albumid']).isNotEmpty
          ? _asStr(info['albumid'])
          : null,
    );
  }

  // ---------------------------------------------------------------- 取直链

  /// 取云盘歌曲的播放地址。失败返回 null。
  Future<String?> directUrl(CloudMusicProvider provider, CloudSong song) async {
    final ck = await cookie(provider);
    if (provider == CloudMusicProvider.netease) {
      return _neteaseUrl(ck, song);
    }
    return _kugouUrl(song, ck);
  }

  Future<String?> _neteaseUrl(String cookie, CloudSong song) async {
    if (song.id.isEmpty) return null;
    try {
      final resp = await _dio.post<dynamic>(
        'https://music.163.com/api/song/enhance/player/url/v1',
        queryParameters: <String, dynamic>{
          'ids': '[${song.id}]',
          'level': 'exhigh',
          'encodeType': 'flac',
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: <String, String>{
            'Cookie': cookie,
            'Referer': 'https://music.163.com/',
            'User-Agent': _wyUa,
          },
        ),
      );
      final body = _asMap(resp.data);
      final list = (body['data'] as List?) ?? const <dynamic>[];
      if (list.isEmpty) return null;
      final first = (list.first as Map).cast<String, dynamic>();
      final url = _asStr(first['url']);
      return url.isEmpty ? null : url;
    } catch (_) {
      return null;
    }
  }

  static const String _kgAndroidSalt = 'OIlwieks28dk2k092lksi2UIkp';
  static const String _kgCloudSalt = 'ebd1ac3134c880bda6a2194537843caa0162e2e7';

  /// 本机酷狗设备号（云播推荐 / 我的歌单的网关签名也要用同一个）。
  static String get kugouMid => instance._midValue;

  /// 酷狗网关签名：MD5(盐 + 参数串 + body + 盐)。
  ///
  /// [joined] 是「按 key 排序后的 k=v 直接拼接」，POST 时 body 要参与签名。
  static String kugouSignAndroid(String joined, [String body = '']) => md5
      .convert(utf8.encode('$_kgAndroidSalt$joined$body$_kgAndroidSalt'))
      .toString();

  /// Android 版接口签名：MD5(盐 + 按 key 排序的 k=v 串 + body + 盐)。
  String _kgSignAndroid(Map<String, String> params) {
    final keys = params.keys.toList()..sort();
    final raw = keys.map((String k) => '$k=${params[k]}').join();
    return md5
        .convert(utf8.encode('$_kgAndroidSalt$raw$_kgAndroidSalt'))
        .toString();
  }

  /// 从任意 JSON 结构里找出第一个音频直链（云盘接口的字段结构不稳）。
  String _firstAudioUrl(dynamic node, {int depth = 0}) {
    if (depth > 4 || node == null) return '';
    if (node is String) {
      final s = node.trim();
      if (!s.startsWith('http')) return '';
      // 排除图片（封面）地址，其余 http 链接视为音频直链：
      // 酷狗 CDN 链接不一定带扩展名，只靠后缀判断会漏。
      if (RegExp(r'\.(jpg|jpeg|png|webp|gif|bmp)(\?|$)', caseSensitive: false)
          .hasMatch(s)) {
        return '';
      }
      return s;
    }
    if (node is List) {
      for (final e in node) {
        final r = _firstAudioUrl(e, depth: depth + 1);
        if (r.isNotEmpty) return r;
      }
      return '';
    }
    if (node is Map) {
      // 直链字段优先，避免先撞到封面图
      for (final key in <String>['url', 'play_url', 'backup_url', 'src']) {
        if (node.containsKey(key)) {
          final r = _firstAudioUrl(node[key], depth: depth + 1);
          if (r.isNotEmpty) return r;
        }
      }
      for (final v in node.values) {
        final r = _firstAudioUrl(v, depth: depth + 1);
        if (r.isNotEmpty) return r;
      }
    }
    return '';
  }

  /// 标准播放取链接口（gateway /v5/url，路由到 trackercdn）。
  ///
  /// 这是客户端真正用的取流通道，云盘文件与曲库文件都走这里；签名用
  /// signKey（hash+salt+appid+mid+userid）+ 通用 android 签名。
  Future<String?> _kgV5Url(CloudSong song, String cookie) async {
    final hash = song.id.toLowerCase();
    final uid = _cookieValue(cookie, 'userid');
    final token = _cookieValue(cookie, 'token');
    final ckMid = _cookieValue(cookie, 'mid').isNotEmpty
        ? _cookieValue(cookie, 'mid')
        : _cookieValue(cookie, 'kg_mid');
    final mid = ckMid.isNotEmpty ? ckMid : _midValue;
    final dfid = _cookieValue(cookie, 'dfid').isNotEmpty
        ? _cookieValue(cookie, 'dfid')
        : (_cookieValue(cookie, 'kg_dfid').isNotEmpty
            ? _cookieValue(cookie, 'kg_dfid')
            : '-');
    final albumAudioId = _pickText(song.raw, const <String>[
      'album_audio_id',
      'albumaudioid',
      'mixsongid',
    ]);

    lastKugouError = '';
    for (final quality in const <String>['128', '320', 'flac']) {
      final ct = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
      final params = <String, String>{
        'album_id': song.albumId.isNotEmpty ? song.albumId : '0',
        'area_code': '1',
        'hash': hash,
        'ssa_flag': 'is_fromtrack',
        'version': '11430',
        'page_id': '151369488',
        'quality': quality,
        'album_audio_id': albumAudioId.isNotEmpty ? albumAudioId : '0',
        'behavior': 'play',
        'pid': '2',
        'cmd': '26',
        'pidversion': '3001',
        'IsFreePart': '0',
        'ppage_id': '463467626,350369493,788954147',
        'cdnBackup': '1',
        'module': '',
        'clientver': '11430',
        'dfid': dfid,
        'mid': mid,
        'uuid': '-',
        'appid': '$_kgAppId',
        'clienttime': ct,
        if (token.isNotEmpty) 'token': token,
        if (uid.isNotEmpty) 'userid': uid,
        // key = MD5(hash + 盐 + appid + mid + userid)
        'key': md5
            .convert(utf8.encode(
                '${hash}57ae12eb6890223e355ccfcb74edf70d$_kgAppId$mid${uid.isEmpty ? 0 : uid}'))
            .toString(),
      };
      params['signature'] = _kgSignAndroid(params);
      try {
        final resp = await _dio.get<dynamic>(
          'https://gateway.kugou.com/v5/url',
          queryParameters: params,
          options: Options(
            receiveTimeout: const Duration(seconds: 12),
            headers: <String, String>{
              'User-Agent':
                  'Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi',
              'x-router': 'trackercdn.kugou.com',
              'dfid': dfid,
              'mid': mid,
              'clienttime': ct,
            },
          ),
        );
        final body = _asMap(resp.data);
        final url = _firstAudioUrl(body);
        if (url.isNotEmpty) return url;
        final st = _asInt(body['status']);
        final ec = _asInt(body['error_code']);
        if (st != 0 || ec != 0) {
          lastKugouError = 'status=$st${ec != 0 ? ', code=$ec' : ''}';
        }
      } catch (e) {
        lastKugouError = 'v5: $e';
      }
    }
    return null;
  }

  /// 云盘歌曲取链（必须走云盘接口，公共 trackercdn 拿不到自上传文件）。
  Future<String?> _kgCloudPlayUrl(CloudSong song, String cookie) async {
    final hash = song.id.toLowerCase();
    final uid = _cookieValue(cookie, 'userid');
    final token = _cookieValue(cookie, 'token');
    final ckMid = _cookieValue(cookie, 'mid').isNotEmpty
        ? _cookieValue(cookie, 'mid')
        : _cookieValue(cookie, 'kg_mid');
    final mid = ckMid.isNotEmpty ? ckMid : _midValue;
    final dfid = _cookieValue(cookie, 'dfid').isNotEmpty
        ? _cookieValue(cookie, 'dfid')
        : (_cookieValue(cookie, 'kg_dfid').isNotEmpty
            ? _cookieValue(cookie, 'kg_dfid')
            : '-');
    final ct = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final albumAudioId = _pickText(song.raw, const <String>[
      'album_audio_id',
      'albumaudioid',
      'mixsongid',
    ]);
    final audioId = _pickText(song.raw, const <String>['audio_id', 'audioid']);

    final params = <String, String>{
      'dfid': dfid,
      'mid': mid,
      'uuid': '-',
      'appid': '$_kgAppId',
      'clientver': '$_kgClientVer',
      'clienttime': ct,
      if (token.isNotEmpty) 'token': token,
      if (uid.isNotEmpty) 'userid': uid,
      'hash': hash,
      'ssa_flag': 'is_fromtrack',
      'version': '20102',
      'ssl': '0',
      'album_audio_id': albumAudioId.isNotEmpty ? albumAudioId : '0',
      'pid': '20026',
      'audio_id': audioId.isNotEmpty ? audioId : '0',
      'kv_id': '2',
      'key': md5
          .convert(utf8.encode('musicclound${hash}20026$_kgCloudSalt'))
          .toString(),
      'bucket': 'musicclound',
      'name': _pickText(song.raw, const <String>[
            'filename',
            'file_name',
            'orifilename',
            'name',
          ]).isNotEmpty
          ? _pickText(song.raw, const <String>[
              'filename',
              'file_name',
              'orifilename',
              'name',
            ])
          : song.title,
      'with_res_tag': '0',
    };
    params['signature'] = _kgSignAndroid(params);

    final resp = await _dio.get<dynamic>(
      'https://gateway.kugou.com/bsstrackercdngz/v2/query_musicclound_url',
      queryParameters: params,
      options: Options(
        receiveTimeout: const Duration(seconds: 12),
        headers: <String, String>{
          'User-Agent':
              'Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi',
          'dfid': dfid,
          'clienttime': ct,
          'mid': mid,
          'kg-rc': '1',
          'kg-thash': '5d816a0',
          'kg-rec': '1',
          'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F',
        },
      ),
    );
    final body = _asMap(resp.data);
    if (_asInt(body['status']) == 1) {
      final url = _firstAudioUrl(body);
      if (url.isNotEmpty) return url;
    }
    final ec = _asInt(body['error_code']);
    if (ec != 0) lastKugouError = 'cloud=$ec';
    return null;
  }

  Future<String?> _kugouUrl(CloudSong song, String cookie) async {
    final hash = song.id;
    if (hash.isEmpty) return null;
    // 1) 标准播放接口（客户端同款，云盘与曲库都覆盖）
    try {
      final v5 = await _kgV5Url(song, cookie);
      if (v5 != null && v5.isNotEmpty) return v5;
    } catch (_) {}
    // 2) 云盘专用取链接口
    try {
      final cloud = await _kgCloudPlayUrl(song, cookie);
      if (cloud != null && cloud.isNotEmpty) return cloud;
    } catch (_) {}
    // 2) 兼容：曲库内文件走公共 trackercdn
    final key = md5.convert(utf8.encode('${hash}kgcloudv2')).toString();
    try {
      final resp = await _dio.get<dynamic>(
        'https://trackercdn.kugou.com/i/v2/',
        queryParameters: <String, dynamic>{
          'appid': _kgAppId,
          'pid': 2,
          'cmd': 25,
          'behavior': 'play',
          'hash': hash,
          'key': key,
        },
        options: Options(
          headers: <String, String>{
            'User-Agent': 'Android9-AndroidPhone-20489-130-0-playlist-wifi',
            'Referer': 'https://www.kugou.com/',
          },
        ),
      );
      final body = _asMap(resp.data);
      final urls = (body['url'] as List?) ?? const <dynamic>[];
      for (final u in urls) {
        final s = _asStr(u);
        if (s.isNotEmpty) return s;
      }
      if (urls.isEmpty && body['urls'] is List) {
        for (final u in body['urls'] as List) {
          final s = _asStr(u);
          if (s.isNotEmpty) return s;
        }
      }
    } catch (_) {}
    // 备用：网页播放接口
    try {
      final resp = await _dio.get<dynamic>(
        'https://wwwapi.kugou.com/yy/index.php',
        queryParameters: <String, dynamic>{
          'r': 'play/getdata',
          'hash': hash,
          'dfid': '-',
          'mid': _midValue,
          'appid': '1014',
          'platid': 4,
        },
        options: Options(
          headers: <String, String>{
            'User-Agent': _wyUa,
            'Referer': 'https://www.kugou.com/',
          },
        ),
      );
      final body = _asMap(resp.data);
      final data = (body['data'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{};
      final url = _asStr(data['play_url']).isNotEmpty
          ? _asStr(data['play_url'])
          : _asStr(data['url']).isNotEmpty
              ? _asStr(data['url'])
              : (data['backup_url'] is List && (data['backup_url'] as List).isNotEmpty
                  ? _asStr((data['backup_url'] as List).first)
                  : '');
      return url.isEmpty ? null : url;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------- 酷狗加密

  Future<Map<String, dynamic>> _kgPost(
    String path,
    Map<String, dynamic> payload, {
    required String uid,
    required String token,
    required String cookie,
  }) async {
    final rand = _randomString(6).toLowerCase();
    final digest = md5.convert(utf8.encode(rand)).toString();
    final aesKey = digest.substring(0, 16);
    final iv = digest.substring(16, 32);
    final cipher = _aesEncrypt(
      Uint8List.fromList(utf8.encode(aesKey)),
      Uint8List.fromList(utf8.encode(iv)),
      Uint8List.fromList(utf8.encode(jsonEncode(payload))),
    );
    final p = _rsaEncryptHex(
      jsonEncode(<String, dynamic>{
        'aes': rand,
        'uid': int.tryParse(uid) ?? uid,
        'token': token,
      }),
    );
    final clienttime = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final sign = md5
        .convert(utf8.encode('$_kgAppId$_kgSalt$_kgClientVer$clienttime'))
        .toString();
    // mid 必须与登录时同一台「设备」，否则服务端会判定会话失效
    final ckMid = _cookieValue(cookie, 'mid').isNotEmpty
        ? _cookieValue(cookie, 'mid')
        : _cookieValue(cookie, 'kg_mid');
    final midValue = ckMid.isNotEmpty ? ckMid : _midValue;
    final slim = _slimKugouCookie(cookie);
    final resp = await _dio.post<dynamic>(
      'https://mcloudservice.kugou.com$path',
      queryParameters: <String, dynamic>{
        'clienttime': clienttime,
        'mid': midValue,
        'key': sign,
        'clientver': _kgClientVer,
        'appid': _kgAppId,
        'p': p,
      },
      // 必须以原始二进制发送：传 base64 字符串会被判参数错误（20010）
      data: cipher,
      options: Options(
        responseType: ResponseType.bytes,
        contentType: 'application/octet-stream',
        headers: <String, String>{
          if (slim.isNotEmpty) 'Cookie': slim,
          'User-Agent':
              'Android9-AndroidPhone-20489-130-0-playlist-wifi',
        },
      ),
    );
    final bytes = Uint8List.fromList(
      (resp.data as List).map((dynamic e) => e as int).toList(),
    );
    Uint8List plain;
    try {
      plain = _aesDecrypt(
        Uint8List.fromList(utf8.encode(aesKey)),
        Uint8List.fromList(utf8.encode(iv)),
        bytes,
      );
    } catch (_) {
      plain = _aesDecrypt(
        Uint8List.fromList(utf8.encode(aesKey)),
        Uint8List.fromList(utf8.encode(iv)),
        Uint8List.fromList(base64Decode(utf8.decode(bytes, allowMalformed: true))),
      );
    }
    final text = utf8.decode(plain, allowMalformed: true);
    final json = jsonDecode(text);
    if (json is Map) return json.cast<String, dynamic>();
    return <String, dynamic>{};
  }

  static Uint8List _aesEncrypt(Uint8List key, Uint8List iv, Uint8List data) {
    final cipher = PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
      ..init(
        true,
        PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
          ParametersWithIV<KeyParameter>(KeyParameter(key), iv),
          null,
        ),
      );
    return cipher.process(data);
  }

  static Uint8List _aesDecrypt(Uint8List key, Uint8List iv, Uint8List data) {
    final cipher = PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
      ..init(
        false,
        PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
          ParametersWithIV<KeyParameter>(KeyParameter(key), iv),
          null,
        ),
      );
    return cipher.process(data);
  }

  /// RSAES-PKCS1-v1_5 加密，返回大写十六进制（酷狗 `p` 参数）。
  static String _rsaEncryptHex(String text) {
    final msg = utf8.encode(text);
    final modulus = BigInt.parse(_kgModulus, radix: 16);
    final k = (_kgModulus.length ~/ 2);
    if (msg.length > k - 11) {
      throw const CloudMusicException('酷狗登录信息过长');
    }
    final random = Random.secure();
    final ps = List<int>.generate(k - msg.length - 3, (_) {
      var b = 0;
      while (b == 0) {
        b = random.nextInt(256);
      }
      return b;
    });
    final block = <int>[0x00, 0x02, ...ps, 0x00, ...msg];
    final value = block.fold<BigInt>(
      BigInt.zero,
      (BigInt acc, int byte) => (acc << 8) | BigInt.from(byte),
    );
    final encrypted = value.modPow(BigInt.from(_kgExponent), modulus);
    return encrypted.toRadixString(16).padLeft(k * 2, '0').toUpperCase();
  }

  String get _midValue {
    if (_mid.isEmpty) {
      final random = Random.secure();
      _mid = List<String>.generate(
        32,
        (_) => random.nextInt(16).toRadixString(16),
      ).join().toUpperCase();
    }
    return _mid;
  }

  // ---------------------------------------------------------------- 工具

  static String _randomString(int len) {
    const chars =
        'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final random = Random.secure();
    return List<String>.generate(
      len,
      (_) => chars[random.nextInt(chars.length)],
    ).join();
  }

  static Map<String, dynamic> _asMap(dynamic raw) {
    if (raw is Map) return raw.cast<String, dynamic>();
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) return decoded.cast<String, dynamic>();
      } catch (_) {}
    }
    return <String, dynamic>{};
  }

  static int _asInt(dynamic raw) {
    if (raw is int) return raw;
    if (raw is double) return raw.toInt();
    if (raw is String) return int.tryParse(raw) ?? 0;
    return 0;
  }

  static String _asStr(dynamic raw) {
    if (raw == null) return '';
    if (raw is String) return raw.trim();
    return '$raw';
  }

  static String _stripExt(String name) {
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  /// “歌手 - 歌名” → (歌手, 歌名)
  static (String, String) _splitFileName(String name) {
    final base = _stripExt(name);
    for (final sep in <String>[' - ', '-', '_']) {
      final idx = base.indexOf(sep);
      if (idx > 0 && idx < base.length - sep.length) {
        final left = base.substring(0, idx).trim();
        final right = base.substring(idx + sep.length).trim();
        if (left.isNotEmpty && right.isNotEmpty) return (left, right);
      }
    }
    return ('', base);
  }

  /// 取 cookie 值（字段名大小写不敏感：UserID / userid / token / Token 都认）。
  static String _cookieValue(String raw, String key) {
    final lower = key.toLowerCase();
    for (final part in raw.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      if (part.substring(0, idx).trim().toLowerCase() != lower) continue;
      final value = part.substring(idx + 1).trim();
      if (value.isNotEmpty) return value;
    }
    return '';
  }
}

/// 酷狗扫码登录状态。
class KugouQrStatus {
  const KugouQrStatus({
    required this.status,
    required this.userid,
    required this.token,
  });

  final int status;
  final String userid;
  final String token;

  bool get ok => status == 4 && userid.isNotEmpty && token.isNotEmpty;
  bool get expired => status == 0;
  bool get scanned => status == 2;
}
