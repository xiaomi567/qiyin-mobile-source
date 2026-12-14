import 'dart:convert';

import 'package:dio/dio.dart';

import '../models/music_track.dart';
import 'gd_api.dart';
import 'pan123_sign.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 网盘歌单：夸克 / 123 云盘。
///
/// 采用网页登录 Cookie 方式接入（两家均无面向第三方的公开音频 API），
/// 登录后拉取文件列表，过滤音频文件，取直链交给播放器。
enum CloudProvider { quark, pan123 }

extension CloudProviderX on CloudProvider {
  bool get isQuark => this == CloudProvider.quark;

  String get key => isQuark ? 'quark' : '123';

  String get label => isQuark ? '夸克网盘' : '123 云盘';

  String get loginUrl =>
      isQuark ? 'https://pan.quark.cn/' : 'https://www.123pan.com/login/';

  /// 登录页候选地址：123 云盘有多套域名镜像（123pan / 123684 / 123865 /
  /// 123912），主域在部分网络或 WebView 下会白屏，逐级回落。
  List<String> get loginFallbacks => isQuark
      ? const <String>['https://pan.quark.cn/']
      : const <String>[
          // 必须带尾斜杠：不带斜杠会 301 到 http://，WebView 里会卡住白屏
          'https://www.123pan.com/login/',
          'https://www.123684.com/login/',
          'https://www.123865.com/login/',
          'https://www.123912.com/login/',
        ];

  /// 列表 / 直链接口所需的来源站点（Cookie 域）。
  ///
  /// 123 用镜像域：主域 www.123pan.com 只有静态页，`/b/api/*` 全是 404。
  String get siteUrl =>
      isQuark ? 'https://pan.quark.cn/' : 'https://www.123684.com/';
}

class CloudFile {
  const CloudFile({
    required this.provider,
    required this.fid,
    required this.name,
    required this.size,
    required this.isDir,
    required this.raw,
  });

  final CloudProvider provider;
  final String fid;
  final String name;
  final int size;
  final bool isDir;
  final Map<String, dynamic> raw;

  static const _audioExt = <String>[
    '.mp3', '.flac', '.m4a', '.wav', '.ape', '.ogg', '.aac',
    '.dsf', '.dff', '.wma', '.opus', '.alac', '.aiff', '.aif',
  ];

  bool get isAudio {
    final n = name.toLowerCase();
    return _audioExt.any(n.endsWith);
  }

  /// 去掉扩展名后的显示名。
  String get title {
    final i = name.lastIndexOf('.');
    return i > 0 ? name.substring(0, i) : name;
  }

  String get sizeText {
    if (size <= 0) return '未知大小';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var v = size.toDouble();
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(v >= 100 || i == 0 ? 0 : 1)} ${units[i]}';
  }
}

class CloudDriveService {
  CloudDriveService._();

  static final CloudDriveService instance = CloudDriveService._();

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 25),
      sendTimeout: const Duration(seconds: 15),
      validateStatus: (_) => true,
    ),
  );

  static const _ua =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/124.0.0.0 Mobile Safari/537.36';

  /// 夸克接口认 PC 端登录态：手机 UA 的 cookie 常被判为未登录。
  static const _pcUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  static String _cookieKey(CloudProvider p) => 'cloud.${p.key}.cookie';

  static String _hostKey(CloudProvider p) => 'cloud.${p.key}.host';

  static String _tokenKey(CloudProvider p) => 'cloud.${p.key}.token';

  /// 123 云盘把 JWT 存在网页 localStorage 的 authorization 里（不在 Cookie），
  /// 接口必须带 `Authorization: Bearer xxx`，否则一律 401 —— 这就是之前
  /// 「登录成功但加载文件失败」的根因。
  Future<String> token(CloudProvider p) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_tokenKey(p)) ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> setToken(CloudProvider p, String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = value.trim();
      if (v.isEmpty) {
        await prefs.remove(_tokenKey(p));
      } else {
        await prefs.setString(_tokenKey(p), v);
      }
    } catch (_) {}
  }

  /// 123 接口鉴权头：优先用网页 localStorage 里的 authorization。
  Future<String> _authHeader(String ck) async {
    var t = await token(CloudProvider.pan123);
    if (t.isEmpty) t = _tokenFromCookie(ck);
    if (t.isEmpty) return '';
    return t.toLowerCase().startsWith('bearer ') ? t : 'Bearer $t';
  }

  /// 123 云盘实际登录成功的站点（镜像域名），接口按这个域拼。
  Future<String> host(CloudProvider p) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final h = prefs.getString(_hostKey(p)) ?? '';
      if (h.isNotEmpty) return h;
    } catch (_) {}
    return p.siteUrl;
  }

  Future<void> setHost(CloudProvider p, String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = value.trim();
      if (v.isEmpty) {
        await prefs.remove(_hostKey(p));
      } else {
        await prefs.setString(_hostKey(p), v);
      }
    } catch (_) {}
  }

  Future<String> cookie(CloudProvider p) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_cookieKey(p)) ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> setCookie(CloudProvider p, String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cookieKey(p), value.trim());
    } catch (_) {}
  }

  Future<void> clearCookie(CloudProvider p) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_cookieKey(p));
    } catch (_) {}
  }

  /// 拉取指定目录下的文件；[parent] 为 '0' 表示根目录。
  Future<List<CloudFile>> list(CloudProvider p, {String parent = '0'}) async {
    final ck = await cookie(p);
    if (p.isQuark) {
      if (ck.isEmpty) throw const CloudException('未登录，请先网页登录获取 Cookie');
      return _quarkList(ck, parent);
    }
    // 123 云盘的登录态在 localStorage 的 authorToken 里，没有 Cookie 也能用：
    // 之前这里一律要 Cookie，导致「网页登录成功、点完成却列不出文件夹」。
    if (ck.isEmpty && (await token(p)).isEmpty) {
      throw const CloudException('未登录，请先网页登录 123 云盘');
    }
    return _pan123List(ck, parent);
  }

  /// 夸克有两套接口域：PC 版（drive-pc）与移动版（drive-m）。
  /// 登录 UA 不同拿到的 cookie 认的域也不同，逐个试，谁有数据用谁。
  Future<List<CloudFile>> _quarkList(String ck, String parent) async {
    Object? lastErr;
    for (final host in const <String>[
      'https://drive-pc.quark.cn',
      'https://drive-m.quark.cn',
    ]) {
      try {
        final list = await _quarkListOn(host, ck, parent);
        if (list.isNotEmpty) return list;
      } catch (e) {
        lastErr = e;
      }
    }
    if (lastErr != null) throw lastErr;
    return const <CloudFile>[];
  }

  Future<List<CloudFile>> _quarkListOn(
      String host, String ck, String parent) async {
    final resp = await _dio.get<dynamic>(
      '$host/1/clouddrive/file/sort',
      queryParameters: <String, dynamic>{
        'pr': 'ucpro',
        'fr': 'pc',
        'uc_param_str': '',
        'pdir_fid': parent,
        '_page': 1,
        '_size': 200,
        '_fetch_total': 1,
        '_sort': 'file_type:asc,updated_at:desc',
      },
      options: Options(headers: <String, dynamic>{
        'Cookie': ck,
        'User-Agent': _pcUa,
        'Referer': 'https://pan.quark.cn/',
        'Origin': 'https://pan.quark.cn',
        'Accept': 'application/json, text/plain, */*',
      }),
    );
    final data = _decode(resp.data);
    _ensureOk(data, '夸克网盘');
    final rawData = data['data'];
    final list = (rawData is Map
            ? (rawData['list'] ?? <dynamic>[])
            : (data['list'] ?? <dynamic>[])) as List;
    return list.map((dynamic e) {
      final m = Map<String, dynamic>.from(e as Map);
      final type = m['file_type'];
      return CloudFile(
        provider: CloudProvider.quark,
        fid: '${m['fid'] ?? ''}',
        name: '${m['file_name'] ?? m['name'] ?? ''}',
        size: (m['size'] as num?)?.toInt() ?? 0,
        isDir: type == 0 || m['dir'] == true,
        raw: m,
      );
    }).where((CloudFile f) => f.fid.isNotEmpty).toList();
  }

  Future<List<CloudFile>> _pan123List(String ck, String parent) async {
    final auth = await _authHeader(ck);
    if (auth.isEmpty) {
      throw const CloudException('123 云盘没拿到登录令牌，请退出后重新登录');
    }
    final saved = (await host(CloudProvider.pan123)).replaceAll(
      RegExp(r'/+$'),
      '',
    );
    // 实测：www.123pan.com 主域**没有**接口（/b/api/* 一律 404 并回 index.html），
    // 真正提供 JSON 的是这几个镜像域。之前默认拿主域当 base，所以永远只
    // 拿到 <!doctype html> —— 这就是「一直加载文件失败」的根因。
    final bases = <String>[
      // 2025 起网页端主力域换成了 yun.123pan.com，放最前面试
      'https://yun.123pan.com',
      'https://www.123684.com',
      'https://www.123865.com',
      'https://www.123912.com',
      'https://www.123pan.cn',
      if (saved.isNotEmpty &&
          !saved.contains('123pan.com') &&
          !saved.contains('123pan.cn'))
        saved,
    ];
    CloudException? lastErr;
    for (final base in bases) {
      for (final path in const <String>[
        '/b/api/file/list/new',
        '/api/file/list/new',
      ]) {
        try {
          return await _pan123ListOn(base, path, auth, ck, parent);
        } catch (e) {
          lastErr = e is CloudException ? e : CloudException('$e');
        }
      }
    }
    throw lastErr ?? const CloudException('123 云盘加载失败');
  }

  /// 探测某个候选 token 是否可用（登录时逐个试，避免存了个假 token）。
  ///
  /// 只有「明确被服务端拒绝」才判失败；网络不通 / 域名被拦这类错误
  /// 不能把好不容易抓到的 token 丢掉，否则重新登录也会一直被拒。
  Future<bool> probeToken(String value) async {
    final ck = await cookie(CloudProvider.pan123);
    final prev = await token(CloudProvider.pan123);
    try {
      await setToken(CloudProvider.pan123, value);
      await _pan123List(ck, '0');
      return true;
    } catch (e) {
      // 只有「真的列到了文件」才算这个 token 可用；其余一律判失败。
      // 之前只要错误里没有这几个关键词就当成功，结果存了个假 token，
      // 保存时显示成功、进页面却拉不到文件夹。
      try {
        await setToken(CloudProvider.pan123, prev);
      } catch (_) {}
      return false;
    }
  }

  Future<List<CloudFile>> _pan123ListOn(String base, String path,
      String auth, String ck, String parent) async {
    // 接口签名：缺了 k / v，服务端一律判非法请求（这就是「登录成功但加载文件失败」）
    final sign = Pan123Sign.of(path);
    final resp = await _dio.get<dynamic>(
      '$base$path',
      queryParameters: <String, dynamic>{
        'k': sign.k,
        'v': sign.v,
        'driveId': 0,
        'limit': 100,
        'next': 0,
        'orderBy': 'file_name',
        'orderDirection': 'asc',
        'parentFileId': parent,
        'trashed': 'false',
        'Search': 'false',
        'Page': 1,
        // 网页端列表请求实际带的参数，缺了会被后端当作非法请求
        'operateType': 4,
        'si': 0,
        'onlyLookAbnormalFile': 0,
      },
      options: Options(
        headers: <String, dynamic>{
          'Cookie': ck,
          if (auth.isNotEmpty) 'Authorization': auth,
          'User-Agent': _ua,
          'Accept': 'application/json, text/plain, */*',
          'Accept-Language': 'zh-CN,zh;q=0.9',
          // 123 网页端接口必须声明 platform: web，否则 401 / 空列表
          'platform': 'web',
          'app-version': '3',
          'x-app-version': '3',
          'Referer': '$base/',
          'Origin': base,
        },
        // 不要自动跟随 302：被重定向到登录页时会拿到一坨 HTML，
        // 关掉之后能明确区分「登录态失效」和「目录为空」。
        followRedirects: false,
        validateStatus: (_) => true,
      ),
    );
    final status = resp.statusCode ?? 0;
    if (status >= 300 && status < 400) {
      throw const CloudException('123 云盘登录态已失效（接口被重定向到登录页），请重新登录');
    }
    final data = _decode(resp.data, who: '123 云盘');
    final code = (data['code'] as num?)?.toInt() ?? 0;
    if (code == 20101 || code == 401 || code == 5113) {
      throw CloudException('123 云盘登录已失效（code $code），请重新登录');
    }
    _ensureOk(data, '123 云盘');
    final rawData = data['data'];
    final info = (rawData is Map
            ? (rawData['InfoList'] ?? <dynamic>[])
            : (data['InfoList'] ?? <dynamic>[])) as List;
    return info.map((dynamic e) {
      final m = Map<String, dynamic>.from(e as Map);
      return CloudFile(
        provider: CloudProvider.pan123,
        fid: '${m['FileId'] ?? m['fileId'] ?? ''}',
        name: '${m['FileName'] ?? m['fileName'] ?? ''}',
        size: (m['Size'] as num?)?.toInt() ?? 0,
        isDir: ((m['Type'] as num?)?.toInt() ?? 0) == 1,
        raw: m,
      );
    }).where((CloudFile f) => f.fid.isNotEmpty).toList();
  }

  /// 取音频直链；失败返回 null（页面提示，不抛异常）。
  Future<String?> directUrl(CloudFile f) async {
    try {
      final ck = await cookie(f.provider);
      if (ck.isEmpty) return null;
      return f.provider.isQuark
          ? await _quarkUrl(ck, f.fid)
          : await _pan123Url(ck, f);
    } catch (_) {
      return null;
    }
  }

  Future<String?> _quarkUrl(String ck, String fid) async {
    Object? lastErr;
    for (final host in const <String>[
      'https://drive-pc.quark.cn',
      'https://drive-m.quark.cn',
    ]) {
      try {
        final resp = await _dio.post<dynamic>(
          '$host/1/clouddrive/file/download',
          queryParameters: <String, dynamic>{'pr': 'ucpro', 'fr': 'pc'},
          data: <String, dynamic>{
            'fids': <String>[fid],
          },
          options: Options(headers: <String, dynamic>{
            'Cookie': ck,
            'User-Agent': _pcUa,
            'Accept': 'application/json, text/plain, */*',
            'Referer': 'https://pan.quark.cn/',
            'Origin': 'https://pan.quark.cn',
            'Content-Type': 'application/json',
          }),
        );
        final data = _decode(resp.data);
        _ensureOk(data, '夸克网盘');
        final raw = data['data'];
        final arr = (raw is List
            ? raw
            : (raw is Map ? (raw['list'] ?? <dynamic>[]) : <dynamic>[])) as List;
        if (arr.isNotEmpty) {
          final m = Map<String, dynamic>.from(arr.first as Map);
          var url = '${m['download_url'] ?? m['url'] ?? ''}';
          if (url.isEmpty) {
            final sub = m['download_url'];
            if (sub is List && sub.isNotEmpty) url = '${sub.first}';
          }
          if (url.isNotEmpty) return url;
        }
        throw const CloudException('夸克未返回下载地址（多为登录态失效或该文件被限制）');
      } catch (e) {
        lastErr = e;
      }
    }
    throw lastErr ?? const CloudException('夸克取流失败');
  }

  Future<String?> _pan123Url(String ck, CloudFile f) async {
    final auth = await _authHeader(ck);
    final saved = (await host(CloudProvider.pan123)).replaceAll(
      RegExp(r'/+$'),
      '',
    );
    final bases = <String>[
      // 2025 起网页端主力域换成了 yun.123pan.com，放最前面试
      'https://yun.123pan.com',
      'https://www.123684.com',
      'https://www.123865.com',
      'https://www.123912.com',
      'https://www.123pan.cn',
      if (saved.isNotEmpty && !saved.contains('123pan.com')) saved,
    ];
    // 网页端下载接口的真实载荷（顺序与字段名都不能省）
    final fullBody = <String, dynamic>{
      'driveId': 0,
      'etag': f.raw['Etag'] ?? f.raw['etag'] ?? '',
      'fileId': f.raw['FileId'] ?? f.fid,
      'fileName': f.name,
      's3keyFlag': f.raw['S3KeyFlag'] ?? f.raw['s3keyFlag'] ?? '',
      'size': f.size,
      'type': f.raw['Type'] ?? 0,
    };
    final minBody = <String, dynamic>{'fileId': f.raw['FileId'] ?? f.fid};

    // 2026 起 123 的下载 / 取链接口只认 `platform: android`：
    // 带 web（或干脆不带）服务端一律回 5113「今日下载流量已超出」——
    // 这条其实是平台校验失败的假报文，正是「列表能出来、点播放失败」的根因。
    final tries = <List<Object>>[];
    for (final base in bases) {
      tries.add(<Object>[base, '/b/api/file/download_info', 'android', fullBody]);
      tries.add(<Object>[base, '/api/file/download_info', 'android', fullBody]);
      tries.add(<Object>[base, '/b/api/file/download_info', 'android', minBody]);
    }
    // 兜底：个别老服务端仍按 web 校验
    tries.add(<Object>[
      bases.first,
      '/b/api/file/download_info',
      'web',
      fullBody,
    ]);

    Object? lastErr;
    String? trafficErr;
    for (final t in tries) {
      final base = t[0] as String;
      final path = t[1] as String;
      final platform = t[2] as String;
      final body = t[3] as Map<String, dynamic>;
      try {
        final sign = Pan123Sign.of(path, platform: platform);
        final resp = await _dio.post<dynamic>(
          '$base$path',
          queryParameters: <String, dynamic>{
            'k': sign.k,
            'v': sign.v,
            'driveId': 0,
          },
          data: body,
          options: Options(
            headers: <String, dynamic>{
              'Cookie': ck,
              if (auth.isNotEmpty) 'Authorization': auth,
              // 请求头 platform 与 UA 必须和签名里的平台一致
              'User-Agent': platform == 'android' ? _ua : _pcUa,
              'Accept': 'application/json, text/plain, */*',
              'Accept-Language': 'zh-CN,zh;q=0.9',
              'platform': platform,
              'app-version': '3',
              'x-app-version': '3',
              'Referer': 'https://yun.123pan.com/',
              'Origin': base,
              'Content-Type': 'application/json',
            },
            followRedirects: false,
            validateStatus: (_) => true,
          ),
        );
        final status = resp.statusCode ?? 0;
        // 少数情况下接口直接 302 到 CDN：Location 就是直链
        if (status >= 300 && status < 400) {
          final loc = resp.headers.value('location');
          if (loc != null && loc.isNotEmpty) return loc;
        }
        final data = _decode(resp.data, who: '123 云盘');
        final code = '${data['code'] ?? ''}';
        final msg = '${data['message'] ?? ''}';
        if (code == '5113' || code == '5114' || msg.contains('流量')) {
          trafficErr ??= '123 云盘：$msg（$code）';
          continue;
        }
        final d = data['data'];
        String? url;
        if (d is Map) {
          url = '${d['DownloadUrl'] ?? d['downloadUrl'] ?? d['url'] ?? d['redirect_url'] ?? d['RedirectUrl'] ?? ''}';
        } else if (d is List && d.isNotEmpty && d.first is Map) {
          final m = Map<String, dynamic>.from(d.first as Map);
          url = '${m['DownloadUrl'] ?? m['downloadUrl'] ?? m['url'] ?? ''}';
        }
        if (url != null && url.isNotEmpty) {
          url = _unwrapPan123Params(url);
          if (url.startsWith('//')) return 'https:$url';
          if (url.startsWith('/')) return '$base$url';
          // DownloadUrl 多半还是一层跳转页，/ 或 params 包着的 CDN 地址，
          // 这里先跟一次 302 拿到真正的 CDN 地址，播放器才不会被 403。
          return await _resolvePan123(url, ck);
        }
        lastErr = CloudException(
          '123 云盘未返回下载地址（code=${data['code'] ?? '?'}'
          '${data['message'] != null ? ' ${data['message']}' : ''}）',
        );
      } catch (e) {
        lastErr = e;
      }
    }
    if (trafficErr != null) throw CloudException(trafficErr);
    if (lastErr != null) {
      throw lastErr is CloudException ? lastErr : CloudException('$lastErr');
    }
    return null;
  }

  /// DownloadUrl 常是跳转页：带 Referer 请求一次，取 302 的 Location
  /// （或响应体里的 redirect_url）作为真正的 CDN 地址。
  Future<String> _resolvePan123(String url, String ck) async {
    var cur = url;
    for (var i = 0; i < 3; i++) {
      try {
        final resp = await _dio.get<dynamic>(
          cur,
          options: Options(
            headers: <String, dynamic>{
              'User-Agent': _pcUa,
              'Accept': '*/*',
              'Referer': 'https://yun.123pan.com/',
              if (ck.isNotEmpty) 'Cookie': ck,
            },
            followRedirects: false,
            validateStatus: (_) => true,
          ),
        );
        final status = resp.statusCode ?? 0;
        if (status >= 300 && status < 400) {
          final loc = resp.headers.value('location');
          if (loc == null || loc.isEmpty) return cur;
          cur = Uri.parse(cur).resolve(loc).toString();
          continue;
        }
        if (status < 300) {
          try {
            final d = _decode(resp.data, who: '123 云盘');
            final dd = d['data'];
            final r = (dd is Map)
                ? (dd['redirect_url'] ?? dd['DownloadUrl'] ?? dd['downloadUrl'])
                : null;
            if (r != null && '$r'.startsWith('http')) return '$r';
          } catch (_) {}
        }
        return cur;
      } catch (_) {
        return cur;
      }
    }
    return cur;
  }

  /// 123 的 DownloadUrl 有时是 `...?params=<base64>` 的跳转页，
  /// base64 里才是真正的 CDN 地址，能解就解，解不了原样返回（靠 302 跟随）。
  String _unwrapPan123Params(String url) {
    try {
      final uri = Uri.parse(url);
      final params = uri.queryParameters['params'];
      if (params == null || params.isEmpty) return url;
      final raw = utf8.decode(
        base64Url.decode(base64Url.normalize(params)),
        allowMalformed: true,
      );
      final m = RegExp(r'https?://[^"\\\s]+').firstMatch(raw);
      if (m != null) return m.group(0)!;
    } catch (_) {}
    return url;
  }

  /// 供播放器懒取直链：从 track.extra 还原网盘文件。
  Future<String?> directUrlForTrack(Map<String, dynamic> extra) async {
    final provider =
        '${extra['cloudProvider'] ?? ''}' == 'quark'
            ? CloudProvider.quark
            : CloudProvider.pan123;
    final fid = '${extra['cloudFid'] ?? ''}';
    if (fid.isEmpty) return null;
    final raw = (extra['cloudRaw'] is Map)
        ? Map<String, dynamic>.from(extra['cloudRaw'] as Map)
        : <String, dynamic>{};
    final f = CloudFile(
      provider: provider,
      fid: fid,
      name: '${extra['cloudName'] ?? ''}',
      size: (extra['cloudSize'] as num?)?.toInt() ?? 0,
      isDir: false,
      raw: raw,
    );
    return directUrl(f);
  }

  /// 从文件名解析「歌手 - 歌名」：兼容
  /// `01. 周杰伦 - 稻香`、`周杰伦-稻香`、`稻香 - 周杰伦`、`[FLAC] 稻香`。
  static ({String title, String artist}) parseName(String fileName) {
    var n = fileName;
    final dot = n.lastIndexOf('.');
    if (dot > 0) n = n.substring(0, dot);
    n = n.replaceAll(RegExp(r'^\s*[\[\(【]?[^\]\)】]{0,12}[\]\)】]\s*'), '');
    n = n.replaceAll(RegExp(r'^\s*\d{1,3}[.、_\-\s]+'), '');
    n = n.replaceAll(RegExp(r'\s+'), ' ').trim();
    for (final sep in const <String>[' - ', ' – ', ' — ', '-', '—', '－']) {
      final i = n.indexOf(sep);
      if (i <= 0) continue;
      final a = n.substring(0, i).trim();
      final b = n.substring(i + sep.length).trim();
      if (a.isEmpty || b.isEmpty) continue;
      // 常见形态「歌手 - 歌名」；若右边像歌手（含 & 或很短）则交换
      if (b.length <= 24) return (title: b, artist: a);
      return (title: a, artist: b);
    }
    return (title: n, artist: '');
  }

  /// 由插件层（PluginManager）注入的跨源搜索能力。
  ///
  /// 放在这里而不是直接 import 插件，是为了让 service 层保持单向依赖：
  /// 插件层启动时把「按音源 id 搜索」的函数挂上来即可。
  static Future<List<MusicTrack>> Function(String sourceId, String keyword)?
      searcher;

  /// 自动识别用的音源顺序：网易云 → QQ → 酷狗 → 汽水。
  static const List<String> matchOrder = <String>['wy', 'tx', 'kg', 'sd'];

  /// 智能匹配：用「歌名 + 歌手」在多个平台找同一首歌。
  ///
  /// 返回 `source / id / name / artist / cover`，其中 id 用于取歌词，
  /// source 是平台标识（wy / tx / kg / sd）。匹配不到返回 null。
  Future<Map<String, String>?> matchSong(String title, String artist) async {
    final t = title.trim();
    if (t.isEmpty) return null;
    final a = artist.trim();
    final kw = a.isEmpty || a == '网盘歌单' ? t : '$t $a';
    // 首选网易云官方接口：不依赖插件、国内直连最快，还能一次拿到封面。
    // 插件没 bootstrap 或 iTunes 被墙时，这条是目前唯一稳的路。
    final direct = await _neteaseDirect(t, a);
    if (direct != null) return direct;
    for (final source in matchOrder) {
      try {
        List<MusicTrack> list = const <MusicTrack>[];
        final s = searcher;
        if (s != null) {
          list = await s(source, kw).timeout(const Duration(seconds: 9));
        }
        // 插件源没结果时，网易云再走一次 GD 通道（部分网络下更稳）
        if (list.isEmpty && source == 'wy') {
          final gd = await GdApi.instance.search('netease', kw, count: 8);
          list = gd
              .map((e) => MusicTrack(
                    id: '${e['url_id'] ?? e['id'] ?? ''}',
                    source: 'wy',
                    title: '${e['name'] ?? ''}',
                    artist: e['artist'] is List
                        ? (e['artist'] as List).map((x) => '$x').join(' / ')
                        : '${e['artist'] ?? ''}',
                    album: '${e['album'] ?? ''}',
                  ))
              .where((e) => e.id.isNotEmpty && e.title.isNotEmpty)
              .toList();
        }
        if (list.isEmpty) continue;
        final best = _pickBest(list, t, a);
        if (best == null) continue;
        return <String, String>{
          'source': source,
          'id': best.id,
          'name': best.title,
          'artist': best.artist,
          'cover': best.cover ?? '',
        };
      } catch (_) {}
    }
    return null;
  }


  /// 网易云官方搜索直连（不依赖插件）。
  ///
  /// 返回 source=wy 的匹配结果，含 id（取歌词用）与 cover（专辑封面）。
  Future<Map<String, String>?> _neteaseDirect(
    String title,
    String artist,
  ) async {
    try {
      final kw = '$title $artist'.trim();
      if (kw.isEmpty) return null;
      final resp = await _dio.get<dynamic>(
        'https://music.163.com/api/search/get',
        queryParameters: <String, dynamic>{
          's': kw,
          'type': 1,
          'limit': 10,
          'offset': 0,
        },
        options: Options(
          responseType: ResponseType.json,
          headers: const <String, dynamic>{
            'Referer': 'https://music.163.com/',
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 13) Chrome/124 Mobile',
            'Accept': 'application/json, text/plain, */*',
          },
          validateStatus: (_) => true,
        ),
      ).timeout(const Duration(seconds: 8));
      final raw = resp.data;
      final map = raw is Map ? raw : const <String, dynamic>{};
      final result = map['result'];
      final songs = result is Map ? result['songs'] : null;
      if (songs is! List || songs.isEmpty) return null;

      final list = <MusicTrack>[];
      final covers = <String, String>{};
      for (final e in songs) {
        if (e is! Map) continue;
        final m = e.cast<String, dynamic>();
        final id = '${m['id'] ?? ''}';
        if (id.isEmpty) continue;
        final artists = m['artists'];
        final album = m['album'];
        list.add(MusicTrack(
          id: id,
          source: 'wy',
          title: '${m['name'] ?? ''}',
          artist: artists is List
              ? artists.map((x) => '${(x as Map)['name'] ?? ''}').join(' / ')
              : '',
          album: album is Map ? '${album['name'] ?? ''}' : '',
        ));
        if (album is Map) {
          final pic = '${album['picUrl'] ?? ''}';
          if (pic.isNotEmpty) covers[id] = pic;
        }
      }
      final best = _pickBest(list, title, artist);
      if (best == null) return null;
      var cover = covers[best.id] ?? '';
      if (cover.isEmpty) cover = await _neteaseCover(best.id) ?? '';
      return <String, String>{
        'source': 'wy',
        'id': best.id,
        'name': best.title,
        'artist': best.artist,
        'cover': cover,
      };
    } catch (_) {
      return null;
    }
  }

  /// 歌曲详情补封面：搜索接口偶尔不带 picUrl，这里按 id 再查一次。
  Future<String?> _neteaseCover(String id) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://music.163.com/api/song/detail',
        queryParameters: <String, dynamic>{'ids': '[$id]'},
        options: Options(
          responseType: ResponseType.json,
          headers: const <String, dynamic>{
            'Referer': 'https://music.163.com/',
            'User-Agent': 'Mozilla/5.0 (Linux; Android 13) Chrome/124 Mobile',
          },
          validateStatus: (_) => true,
        ),
      ).timeout(const Duration(seconds: 8));
      final data = resp.data;
      final map = data is Map ? data : const <String, dynamic>{};
      final songs = map['songs'];
      if (songs is List && songs.isNotEmpty) {
        final first = songs.first;
        if (first is Map) {
          final album = first['album'];
          if (album is Map) {
            final pic = '${album['picUrl'] ?? ''}';
            if (pic.isNotEmpty) return pic;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  /// 从候选里挑最像的：歌名完全相等 > 包含，歌手命中加分。
  static MusicTrack? _pickBest(List<MusicTrack> list, String title, String artist) {
    final t = _norm(title);
    final a = _norm(artist);
    MusicTrack? best;
    var bestScore = -1.0;
    for (final item in list) {
      if (item.id.isEmpty) continue;
      final n = _norm(item.title);
      if (n.isEmpty) continue;
      var score = 0.0;
      if (n == t) {
        score += 60;
      } else if (n.contains(t) || t.contains(n)) {
        score += 32;
      } else {
        continue; // 歌名都对不上，直接丢
      }
      final ar = _norm(item.artist);
      if (a.isNotEmpty && ar.isNotEmpty) {
        if (ar == a) {
          score += 30;
        } else if (ar.contains(a) || a.contains(ar)) {
          score += 18;
        } else {
          score -= 8;
        }
      }
      if (score > bestScore) {
        bestScore = score;
        best = item;
      }
    }
    return best;
  }

  /// 去掉括号内容 / 标点 / 大小写，便于模糊比对。
  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[\(（\[【].*?[\)）\]】]'), '')
      .replaceAll(RegExp(r'[^\w\u4e00-\u9fa5]+'), '')
      .trim();

  /// 给网盘曲目补上线上元信息（封面 / 匹配 id），结果写回 extra。
  ///
  /// [enriched] 标记避免切歌时重复匹配。
  Future<MusicTrack> enrich(MusicTrack track) async {
    if ('${track.extra['enriched']}' == 'true') return track;
    try {
      final matchFuture = matchSong(track.title, track.artist);
      final coverFuture = coverFor(track.title, track.artist);
      final match = await matchFuture;
      var cover = (match?['cover'] ?? '').trim();
      if (cover.isEmpty) cover = await coverFuture ?? '';
      final extra = Map<String, dynamic>.from(track.extra);
      if (match != null) {
        extra['matchSource'] = match['source'];
        extra['matchId'] = match['id'];
        extra['matchedTitle'] = match['name'];
      }
      extra['enriched'] = true;
      return track.copyWith(
        cover: cover.isEmpty ? track.cover : cover,
        artist: (match?['artist'] ?? '').isNotEmpty
            ? '${match!['artist']}'
            : track.artist,
        title: (match?['name'] ?? '').isNotEmpty
            ? '${match!['name']}'
            : track.title,
        extra: extra,
      );
    } catch (_) {
      return track;
    }
  }

  /// 封面：iTunes 搜索（免鉴权、命中率高），取 600x600。
  Future<String?> coverFor(String title, String artist) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://itunes.apple.com/search',
        queryParameters: <String, dynamic>{
          'term': '$title $artist'.trim(),
          'media': 'music',
          'limit': 1,
        },
        options: Options(
          responseType: ResponseType.json,
          headers: const <String, dynamic>{'Accept': 'application/json'},
          validateStatus: (_) => true,
        ),
      );
      final data = resp.data;
      final map = data is Map ? data : <String, dynamic>{};
      final results = map['results'];
      if (results is List && results.isNotEmpty) {
        final r = results.first as Map;
        var art = '${r['artworkUrl100'] ?? r['artworkUrl60'] ?? ''}';
        if (art.isNotEmpty) {
          return art
              .replaceAll('100x100bb', '300x300bb')
              .replaceAll('60x60bb', '300x300bb');
        }
      }
    } catch (_) {}
    // iTunes 在国内经常连不上：兜底走网易云（国内直连，命中率也高）
    try {
      final m = await _neteaseDirect(title, artist);
      final cover = (m?['cover'] ?? '').trim();
      if (cover.isNotEmpty) return cover;
    } catch (_) {}
    return null;
  }

  /// 本地歌曲封面：网易云优先（国内直连快、命中率高），拿不到再用 iTunes。
  ///
  /// 只返回**网络图片地址**（本地页的 TrackCover 支持 http），不落盘，
  /// 由 CachedNetworkImage 统一缓存，避免每首再写一张图。
  Future<String?> coverForLocal(String title, String artist) async {
    try {
      final m = await _neteaseDirect(title, artist);
      final cover = (m?['cover'] ?? '').trim();
      if (cover.isNotEmpty) {
        return cover.contains('?') ? cover : '$cover?param=240y240';
      }
    } catch (_) {}
    // iTunes 兜底（超时压短：国内常连不上，不能拖住整批预取）
    try {
      final resp = await _dio.get<dynamic>(
        'https://itunes.apple.com/search',
        queryParameters: <String, dynamic>{
          'term': '$title $artist'.trim(),
          'media': 'music',
          'limit': 1,
        },
        options: Options(
          responseType: ResponseType.json,
          headers: const <String, dynamic>{'Accept': 'application/json'},
          validateStatus: (_) => true,
        ),
      ).timeout(const Duration(seconds: 6));
      final results = (resp.data is Map) ? (resp.data as Map)['results'] : null;
      if (results is List && results.isNotEmpty) {
        final r = results.first as Map;
        final art = '${r['artworkUrl100'] ?? r['artworkUrl60'] ?? ''}';
        if (art.isNotEmpty) {
          return art
              .replaceAll('100x100bb', '300x300bb')
              .replaceAll('60x60bb', '300x300bb');
        }
      }
    } catch (_) {}
    return null;
  }

  /// 接口码非 0 时抛出可读错误（之前被吞成「没有音频文件」，很难排查）。
  void _ensureOk(Map<String, dynamic> data, String who) {
    final code = data['code'];
    if (code == null) return;
    final n = code is num ? code.toInt() : int.tryParse('$code');
    if (n == null || n == 0) return;
    final msg = '${data['message'] ?? data['msg'] ?? ''}';
    throw CloudException(
      '$who 接口返回 $n${msg.isEmpty ? '' : '：$msg'}'
      '（多为登录态失效，请退出后重新登录）',
    );
  }

  /// 递归扫描子目录里的音频（广度优先，默认 3 层，单目录上限 200）。
  Future<List<CloudFile>> scanAudios(
    CloudProvider p, {
    int maxDepth = 3,
    void Function(int dirs, int found)? onProgress,
  }) async {
    final result = <CloudFile>[];
    final visited = <String>{'0'};
    var frontier = <String>['0'];
    var dirs = 1;
    for (var depth = 0; depth < maxDepth; depth++) {
      final next = <String>[];
      for (final parent in frontier) {
        List<CloudFile> entries;
        try {
          entries = await list(p, parent: parent);
        } catch (_) {
          continue;
        }
        for (final f in entries) {
          if (f.isDir) {
            if (visited.add(f.fid)) next.add(f.fid);
          } else if (f.isAudio) {
            result.add(f);
          }
        }
        onProgress?.call(dirs, result.length);
      }
      dirs += next.length;
      if (next.isEmpty) break;
      frontier = next;
    }
    result.sort((a, b) => a.name.compareTo(b.name));
    return result;
  }

  Map<String, dynamic> _decode(dynamic data, {String who = '网盘'}) {
    if (data is Map) return Map<String, dynamic>.from(data);
    if (data is String) {
      final t = data.trimLeft();
      if (t.isEmpty) return <String, dynamic>{};
      // 接口被前端路由接管时会直接吐 index.html —— 之前这行会抛
      // FormatException: Unexpected character (at character 1)，用户只看到一串
      // 英文栈。这里换成能看懂的原因。
      if (t.startsWith('<')) {
        throw CloudException(
          '$who 接口返回的是网页而不是数据（接口域名或登录态已失效），'
          '请退出网盘后重新登录',
        );
      }
      final v = jsonDecode(t);
      return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
    }
    return <String, dynamic>{};
  }

  String _tokenFromCookie(String ck) {
    for (final part in ck.split(';')) {
      final t = part.trim();
      for (final k in const <String>['authorToken', 'author_token', 'token']) {
        if (t.startsWith('$k=')) return t.substring(k.length + 1);
      }
    }
    return '';
  }
}

class CloudException implements Exception {
  const CloudException(this.message);

  final String message;

  @override
  String toString() => message;
}
