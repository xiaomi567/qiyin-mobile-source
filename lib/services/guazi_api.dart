import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../core/secret.dart';
import 'monitor_service.dart';

/// 服务端多网关分级调度客户端（1.52 起）。
///
/// 这里**不再依赖任何第三方「瓜子 / api.guazi.fun」网关**——那个 Key 早已被封。
/// 客户端取流入口统一到自建服务端 `miu-app:3000`，由服务端按「源 / 档位」分级
/// 调度；本类只是这套服务端网关的轻量客户端封装（方法签名保持兼容，全项目
/// 40+ 处调用不受影响）。
///
/// 服务端分级链路（详情见服务端 app.py 的 /lx/url）：
///   1. 服务端取流网关（主入口）`/lx/url?best=1&pids=...` —— 一次请求自动挑最高
///      可用档，服务端插件宿主跑导入脚本取整首；
///   2. 汽水总开关闸门 `/lx/gate?consume=0` —— 起播前只读探针；
///   3. 车机网关（3002/3003 `/api/qs/audio`）—— 标准/高品直链最快，高档走解密，
///      会员曲只给试听时由服务端丢给 CIT 取整首；
///   4. CIT 聚合网关（anime.xisb.cn/kfz、/cit/lx）—— 服务端代取整首完整直链；
///   5. 星海酷狗兜底（/lx/search?source=kg + /lx/url?source=kg）—— 灰歌毫秒级签
///      完整 mp3；
///   6. 本地 QuickJS 插件沙箱 —— 导入脚本在本机跑，key / 接口原样本地使用。
///
/// 对外方法：
///   - 取流：`/lx/url?source=wy&songId=<id>&quality=320k`
///   - 音质：`/lx/qualities?source=wy&songId=<id>`
///   - 苹果搜索：`/lx/apple/search?source=am&keyword=xx&limit=30`
///   - 苹果取流：`/lx/url?source=am&songId=xx&quality=256k`
///
/// 鉴权头 `X-Request-Key` 用的是服务端自己下发的 key（密文存储），与瓜子无关。
/// Apple 全曲不使用脚本里的 `client=am-hook-v1/v3` 绕 DRM 钩子，只走正规通道。
class GuaziApi {
  GuaziApi._();

  static final GuaziApi instance = GuaziApi._();

  /// 服务端网关统一入口（miu-app:3000 的公网地址）。所有取流 / 探测 / 上报
  /// 都打这里，由服务端按源 / 档位分级调度（见类注释）。客户端不再直连任何
  /// 第三方音源网关。
  static String get _base => 'https://${Secret.gatewayHost}/lx';

  /// 服务端网关鉴权 key（密文存储）。仅为兼容旧字段名保留 apiKey 这个 getter。
  static String get apiKey => Secret.lxKey;

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 6),
      receiveTimeout: const Duration(seconds: 10),
      headers: {
        'X-Request-Key': apiKey,
        'User-Agent': 'lx-music-request/2.0',
      },
    ),
  )..interceptors.add(
      InterceptorsWrapper(
        onRequest: (o, h) {
          // 每一路 /lx/* 都带机型：控制台设备排行按机型聚合，
          // 同一台手机换 WiFi / 换 IP 也不会被拆成好几条。
          final m = (MonitorService.instance.modelName ?? '').trim();
          if (m.isNotEmpty) {
            o.headers['X-Device-Model'] = m;
          }
          h.next(o);
        },
      ),
    );

  /// 汽水源闸门（控制台总开关 / 每日额度 / 单设备额度）。
  ///
  /// 插件自带通道直连 api.qishui.com，网关的 /lx/url 闸门管不到它，
  /// 所以起播前必须先问这一句：
  ///   · consume=true  → 判开关 + 判额度 + 计一次请求（每播一首只计一次）；
  ///   · consume=false → 只读开关状态（直链缓存命中路径用，不占额度）。
  ({bool ok, String msg, bool enabled})? _gateRes;
  DateTime? _gateAt;
  String _gateKey = '';

  Future<({bool ok, String msg, bool enabled})> qishuiGate({
    String quality = '320k',
    bool consume = false,
  }) async {
    final key = '$quality|$consume';
    final now = DateTime.now();
    // 计数路径只复用 1.2 秒（同一次起播会问两遍，别计成两次）；
    // 只读路径缓存 2 秒，对齐控制台「关闭 2 秒生效」。
    final ttl = consume ? 1200 : 1800;
    if (_gateRes != null &&
        _gateKey == key &&
        _gateAt != null &&
        now.difference(_gateAt!).inMilliseconds < ttl) {
      return _gateRes!;
    }
    try {
      final r = await _dio
          .get<dynamic>(
            '$_base/gate',
            queryParameters: {
              'sharecode': _statShare,
              'q': quality,
              'consume': consume ? '1' : '0',
            },
            options: Options(responseType: ResponseType.plain),
          )
          .timeout(const Duration(milliseconds: 1200));
      final raw = r.data;
      final d = jsonDecode(raw is String ? raw : jsonEncode(raw));
      if (d is Map && d['ok'] is bool) {
        _gateRes = (
          ok: d['ok'] == true,
          msg: '${d['msg'] ?? ''}',
          enabled: d['enabled'] != false,
        );
        _gateKey = key;
        _gateAt = now;
        return _gateRes!;
      }
    } catch (_) {}
    // 拿不到就不拦：网络抖动/统计故障不能把播放搞挂
    return (ok: true, msg: '', enabled: true);
  }

  Future<bool> qishuiGateOpen({bool consume = false, String quality = '320k'}) async =>
      (await qishuiGate(quality: quality, consume: consume)).ok;


  /// 栖音汽水用量上报（/qsmon 控制台）。
  /// 上报失败一律静默——统计不能影响播放。返回 false 表示被风控拉黑。
  static String get _statBase => 'https://${Secret.gatewayHost}/api/qssrc';
  static String get _aggBase => 'https://${Secret.gatewayHost}/api/aggsrc';
  static String get _statShare => Secret.shareCode;

  final Dio _statDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 4),
      receiveTimeout: const Duration(seconds: 6),
      headers: const {'Content-Type': 'application/json'},
    ),
  )..interceptors.add(
      InterceptorsWrapper(
        onRequest: (o, h) {
          // 把机型塞进 UA / 自定义头：控制台设备列表据此显示真名，
          // 第三方脚本（不上报 model 字段）也能认出来，不再显示「未知机型」。
          final m = MonitorService.instance.modelName;
          if (m != null && m.trim().isNotEmpty) {
            o.headers['X-Device-Model'] = m.trim();
            o.headers['User-Agent'] =
                'Mozilla/5.0 (Linux; Android 14; ${m.trim()}) AppleWebKit/537.36 QiYin';
          }
          h.next(o);
        },
      ),
    );

  /// 播放诊断上报：取流失败时把「哪一层、什么错误」送到服务端。
  /// 排查「用户说播不了、本地全通」的现场靠它，不影响播放本身。
  Future<void> reportPlayLog(Map<String, dynamic> data) async {
    try {
      await _statDio.post<dynamic>(
        'https://${Secret.gatewayHost}/api/playlog?sharecode=$_statShare',
        data: data,
      );
    } catch (_) {}
  }

  Future<bool> reportQishui(
    String quality,
    bool ok,
    int ms,
    String device, {
    Map<String, dynamic>? info,
  }) async {
    try {
      final r = await _statDio.post<dynamic>(
        '$_statBase/report?sharecode=$_statShare',
        data: {
          'quality': quality,
          'ok': ok,
          'ms': ms,
          'device': device,
          ...?info,
        },
      );
      final d = r.data;
      if (d is Map && d['blocked'] == true) return false;
      return true;
    } on DioException catch (e) {
      final d = e.response?.data;
      if (d is Map && d['blocked'] == true) return false;
      return true;
    } catch (_) {
      return true;
    }
  }

  /// 心跳：让控制台知道这台设备还在用汽水音源。
  Future<bool> pingQishui(String device, {Map<String, dynamic>? info}) async {
    try {
      final r = await _statDio.post<dynamic>(
        '$_statBase/ping?sharecode=$_statShare',
        data: {'device': device, ...?info},
      );
      final d = r.data;
      if (d is Map) {
        if (d['blocked'] == true) return false;
        if (d['enabled'] is bool) return d['enabled'] as bool;
      }
      return true;
    } catch (_) {
      return true;
    }
  }

  /// 三平台聚合源（网易云 / 酷狗 / QQ）用量上报（/aggmon 控制台）。
  /// 返回 false 表示被风控拉黑，或该源已被管理端关闭 —— 调用方据此立即停用。
  Future<bool> reportAgg(
    String source,
    String quality,
    bool ok,
    int ms,
    String device, {
    Map<String, dynamic>? info,
  }) async {
    try {
      final r = await _statDio.post<dynamic>(
        '$_aggBase/report?sharecode=$_statShare',
        data: {
          'source': source,
          'quality': quality,
          'ok': ok,
          'ms': ms,
          'device': device,
          if (info != null) ...info,
        },
      );
      final d = r.data;
      if (d is Map && (d['blocked'] == true || d['disabled'] == true)) {
        return false;
      }
      return true;
    } on DioException catch (e) {
      final d = e.response?.data;
      if (d is Map && (d['blocked'] == true || d['disabled'] == true)) {
        return false;
      }
      return true;
    } catch (_) {
      return true;
    }
  }

  /// 聚合源心跳：让控制台显示「在线」，同时把最新开关带回来。
  Future<Map<String, bool>?> pingAgg(
    String device, {
    Map<String, dynamic>? info,
  }) async {
    try {
      final r = await _statDio.post<dynamic>(
        '$_aggBase/ping?sharecode=$_statShare',
        data: {'device': device, if (info != null) ...info},
      );
      final d = r.data;
      if (d is Map) {
        if (d['blocked'] == true) return const {'wy': false, 'kg': false, 'qq': false};
        final agg = d['agg'];
        if (agg is Map) {
          return {
            'wy': agg['wy'] is bool ? agg['wy'] as bool : true,
            'kg': agg['kg'] is bool ? agg['kg'] as bool : true,
            'qq': agg['qq'] is bool ? agg['qq'] as bool : true,
          };
        }
      }
    } catch (_) {}
    return null;
  }

  final Map<String, String> _cache = {};
  final Map<String, DateTime> _cacheAt = {};

  /// Apple 平台是否开通（一次探测后缓存，避免每次都吃 403）。
  bool? _appleEnabled;

  /// [receive] 用于慢请求：汽水无损首次要现场解 CENC（29MB 约 2~15 秒），
  /// 默认 10 秒的 receiveTimeout 会直接把它掐断，表现就是「汽水取流失败」。
  Future<Map<String, dynamic>?> _get(
    String path,
    Map<String, String> q, {
    Duration? receive,
  }) async {
    try {
      // 机型同时走 query（dev）和请求头：老网关/反代丢头时仍能按机型归并。
      final devModel = (MonitorService.instance.modelName ?? '').trim();
      final resp = await _dio.get<dynamic>(
        '$_base$path',
        // 公网入口一律要 sharecode，漏了会被反代拦成「链接不完整」HTML，
        // 客户端再 jsonDecode 失败就当取流失败——之前所有源同时失败的假象之一。
        queryParameters: {
          ...q,
          'sharecode': _statShare,
          if (devModel.isNotEmpty) 'dev': devModel,
        },
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: receive,
        ),
      );
      final raw = resp.data;
      final text = raw is String ? raw : jsonEncode(raw);
      final decoded = jsonDecode(text);
      return decoded is Map ? decoded.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  /// 网易云取流（当前 Key 唯一可用的主力通道）。
  Future<String?> neteaseUrl(String songId, {String quality = '320k'}) async {
    final id = songId.trim();
    if (id.isEmpty) return null;
    final key = 'wy|$id|$quality';
    final at = _cacheAt[key];
    final hit = _cache[key];
    if (hit != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 10)) {
      return hit;
    }
    final body = await _get('/url', {
      'source': 'wy',
      'songId': id,
      'quality': quality,
    });
    if (body == null || body['code'] != 200) return null;
    final url = '${body['url'] ?? ''}'.trim();
    if (url.isEmpty) return null;
    final https = url.startsWith('http://')
        ? url.replaceFirst('http://', 'https://')
        : url;
    _cache[key] = https;
    _cacheAt[key] = DateTime.now();
    if (_cache.length > 80) {
      final oldest =
          _cacheAt.entries.reduce((a, b) => a.value.isBefore(b.value) ? a : b);
      _cache.remove(oldest.key);
      _cacheAt.remove(oldest.key);
    }
    return https;
  }

  /// Apple 搜索。Key 未开通 Apple 时返回 null（不报错、不阻塞）。
  Future<List<Map<String, dynamic>>?> appleSearch(
    String keyword, {
    int limit = 30,
  }) async {
    final body = await _get('/apple/search', {
      'source': 'am',
      'keyword': keyword.trim(),
      'limit': '$limit',
    });
    if (body == null) return null;
    if (body['code'] == 403) {
      _appleEnabled = false;
      return null;
    }
    _appleEnabled = true;
    final data = body['data'];
    final list = data is Map ? data['list'] : data;
    if (list is! List) return const [];
    return list.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  /// Apple 取流（不带 client=am-hook 参数，只走正规通道）。
  Future<String?> appleUrl(String songId, {String quality = '256k'}) async {
    if (_appleEnabled == false) return null;
    final body = await _get('/url', {
      'source': 'am',
      'songId': songId.trim(),
      'quality': quality,
    });
    if (body == null) return null;
    if (body['code'] == 403) {
      _appleEnabled = false;
      return null;
    }
    final url = '${body['url'] ?? ''}'.trim();
    return url.isEmpty ? null : url;
  }

  /// 汽水取流（em 的 `/lx/url?source=sd`）。
  ///
  /// 直接在 Dart 里请求，不经过 QuickJS 沙箱：
  ///   · 少一次 JS 求值 + 一次桥接往返，切歌更快；
  ///   · 返回的是**整首**（实测 8~9 MB / 200s+），不像匿名直链只给 30 秒。
  /// 音质按 hires → flac → 320k → 128k 逐档，服务端不支持某档会回 409。
  /// 网易云整首直连（宿主侧，不经 JS 沙箱）。
  ///
  /// 上游是按音质档位独立取地址的，同一首歌常出现「320k 说没版权、
  /// flac / 128k 却能取到」，所以这里按「请求档 → 其余档」全试一遍，
  /// 每档还重试一次，避免单次抖动就把整首歌判死。
  Future<String?> neteaseFullUrl(
    String songId, {
    String quality = '320k',
  }) async {
    final m = RegExp(r'(\d{6,})$').firstMatch(songId.trim());
    final id = m?.group(1) ?? songId.trim();
    if (id.isEmpty || !RegExp(r'^\d{6,}$').hasMatch(id)) return null;
    const order = <String>['flac', '320k', '128k'];
    final start = order.indexOf(quality);
    final chain = <String>[
      if (start >= 0) ...order.sublist(start),
      ...order,
    ];
    final seen = <String>{};
    final sw = Stopwatch()..start();
    for (final q in chain) {
      if (!seen.add(q)) continue;
      for (var attempt = 0; attempt < 2; attempt++) {
        if (sw.elapsedMilliseconds > 9000) return null;
        try {
          final u = await neteaseUrl(id, quality: q)
              .timeout(const Duration(seconds: 6));
          if (u != null && u.isNotEmpty) {
            lastNeteaseQuality = q;
            return u;
          }
        } catch (_) {}
      }
    }
    return null;
  }

  /// 上一次直连实际拿到的网易云音质（可能低于请求档）。
  String? lastNeteaseQuality;

  /// 通用取流：wy / tx / sd 都能直接走自建 LX 兼容层。
  ///
  /// 这是「龟子 Key 被封」之后的主通道——不经过 JS 沙箱、不经过任何第三方
  /// Key，服务端自己拿 Cookie / vkey / 汽水车机协议去取。
  /// [name]/[artist] 只在 QQ 是 VIP 曲（purl 为空）时用作网易云同名兜底。
  Future<String?> songUrl(
    String source,
    String songId, {
    String quality = '320k',
    String? name,
    String? artist,
  }) async {
    final src = source == 'qq' ? 'tx' : source;
    var id = songId.trim();
    final colon = id.lastIndexOf(':');
    if (colon >= 0) id = id.substring(colon + 1).trim();
    // 歌单 / 榜单里的曲目 id 带平台前缀（tx-002xxx / wy-123456）：
    // 上游 vkey 只认裸 mid，整串丢过去拼出的文件名不存在 → 一律 404。
    id = id.replaceFirst(
      RegExp(r'^(?:tx|qq|wy|kg|kw|mg|sd|qs)[-_]', caseSensitive: false),
      '',
    );
    if (id.isEmpty) return null;
    final key = '$src|$id|$quality';
    final at = _cacheAt[key];
    final hit = _cache[key];
    if (hit != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 3)) {
      return hit;
    }
    final body = await _get('/url', {
      'source': src,
      'songId': id,
      'quality': quality,
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      if (artist != null && artist.trim().isNotEmpty) 'artist': artist.trim(),
    }, receive: const Duration(seconds: 8));
    if (body == null || body['code'] != 200) return null;
    final url = '${body['url'] ?? ''}'.trim();
    if (url.isEmpty) return null;
    _cache[key] = url;
    _cacheAt[key] = DateTime.now();
    lastOwnQuality = '${body['quality'] ?? quality}';
    if (_cache.length > 200) {
      final oldest =
          _cacheAt.entries.reduce((a, b) => a.value.isBefore(b.value) ? a : b);
      _cache.remove(oldest.key);
      _cacheAt.remove(oldest.key);
    }
    return url;
  }

  /// 作废某首汽水歌的直链缓存（可只作废某一档）。
  ///
  /// 切音质必须清：不清就会复用到上一档 / 已过期 token 的死链，
  /// 表现是「切到录音室 → 播放失败」，然后被上层一路降回标准音质。
  void invalidateSoda(String songId, {String? quality}) {
    var id = songId.trim();
    final colon = id.lastIndexOf(':');
    if (colon >= 0) id = id.substring(colon + 1).trim();
    if (id.isEmpty) return;
    bool hit(String k) {
      if (!k.startsWith('sd|$id|')) return false;
      if (quality == null) return true;
      final parts = k.split('|');
      return parts.length >= 3 && parts[2] == quality;
    }

    _cache.removeWhere((k, _) => hit(k));
    _cacheAt.removeWhere((k, _) => hit(k));
    _negAt.removeWhere((k, _) => hit(k));
    _bestQuality.removeWhere((k, _) => hit(k));
  }

  /// 汽水五档 ← 上游 quality_map 的对应关系。
  /// 上游：immersive / highest / lossless / higher / medium
  /// 汽水：atmos(超清全景声) / hires(录音室) / flac(无损) / 320k(超高) / 128k(标准)
  static const Map<String, String> _qsTierOf = {
    'atmos': 'immersive',
    'hires': 'highest',
    'flac': 'lossless',
    '320k': 'higher',
    '128k': 'medium',
  };

  /// 批量判断汽水歌曲是否还能播（无版权 / 下架），并带回各档真实字节。
  ///
  /// 服务端只读上游元数据，不取流、不占额度，一页 50 首约 1 秒。
  /// 返回的 sizes 已经映射成汽水五档 key，下载页可以直接零网络使用。
  Future<Map<String, ({bool ok, Map<String, int> sizes})>> probeQishui(
      List<String> ids) async {
    final out = <String, ({bool ok, Map<String, int> sizes})>{};
    if (ids.isEmpty) return out;
    final body = await _get(
      '/probe',
      {'ids': ids.join(',')},
      receive: const Duration(seconds: 25),
    );
    if (body == null || body['code'] != 200) return out;
    final d = body['data'];
    if (d is! Map) return out;
    for (final e in d.entries) {
      final v = e.value;
      if (v is! Map) continue;
      final raw = v['sizes'];
      final sizes = <String, int>{};
      if (raw is Map) {
        for (final t in _qsTierOf.entries) {
          final n = raw[t.value];
          if (n is num && n > 0) sizes[t.key] = n.toInt();
        }
      }
      out['${e.key}'] = (ok: v['ok'] == true, sizes: sizes);
    }
    return out;
  }

  /// 自建通道上一次实际拿到的音质（QQ VIP 曲会降级 / 转网易云同名）。
  String? lastOwnQuality;

  Future<String?> sodaUrl(String songId,
      {String quality = 'hires', bool forDownload = false}) async {
    var id = songId.trim();
    final colon = id.lastIndexOf(':');
    if (colon >= 0) id = id.substring(colon + 1).trim();
    if (id.isEmpty || !RegExp(r'^\d{6,}$').hasMatch(id)) return null;
    // 下载通道与播放通道分开缓存：下载要 m4a，播放要真无损，不能串。
    final key = 'sd|$id|$quality${forDownload ? '|dl' : ''}';
    final at = _cacheAt[key];
    final hit = _cache[key];
    // 服务端直链带 token，实测有效期约 6 分钟；缓存压到 3 分钟，
    // 避免「播到一半 token 过期 → 续读 403 → 只播一段」。
    if (hit != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 3)) {
      return hit;
    }
    // 这一档刚失败过：直接返回 null，不再等一次服务端解密（7~12 秒）。
    // 服务端侧同样有 60 秒负缓存，两边一起兜住「反复试同一个不可用档」。
    final negAt = _negAt[key];
    if (negAt != null &&
        DateTime.now().difference(negAt) < const Duration(seconds: 60)) {
      return null;
    }
    final body = await _get('/url', {
      'source': 'sd',
      'songId': id,
      'quality': quality,
      // dl=1 → 服务端返回该档真实可播的 m4a，字节数与下载面板精确一致。
      if (forDownload) 'dl': '1',
    }, receive: const Duration(seconds: 6));
    if (body == null || body['code'] != 200) {
      _negAt[key] = DateTime.now();
      return null;
    }
    final url = '${body['url'] ?? ''}'.trim();
    if (url.isEmpty) {
      _negAt[key] = DateTime.now();
      return null;
    }
    _negAt.remove(key);
    _cache[key] = url;
    _cacheAt[key] = DateTime.now();
    // 记录服务端实际给的档位：汽水会按解密后 FLAC 的位深回 hires(24bit)/lossless(16bit)，
    // 以前一律按循环里的 'hires' 上报，音质识别就会假报成录音室。
    final got = '${body['quality'] ?? ''}'.trim();
    if (got.isNotEmpty) lastOwnQuality = got;
    if (_cache.length > 120) {
      final oldest =
          _cacheAt.entries.reduce((a, b) => a.value.isBefore(b.value) ? a : b);
      _cache.remove(oldest.key);
      _cacheAt.remove(oldest.key);
    }
    return url;
  }

  /// 失败档位记忆（key → 时间），只放内存，60 秒过期。
  final Map<String, DateTime> _negAt = <String, DateTime>{};

  /// 一次拿到「这首歌实际能到的最高档」。
  ///
  /// 以前客户端从 hires 起逐档串行请求：每档一次往返，不可用的档还要让
  /// 服务端现场解一遍 CENC 才知道不行（7~12 秒/档），五档试完二十多秒，
  /// 用户看到的就是「进播放页半天识别不出音质」。
  ///
  /// 现在交给服务端一次判定（`best=1`），客户端只等一个往返：
  /// 会员曲首次 0.2~7 秒（解无损是物理耗时，避不掉，但只解一次），
  /// 之后命中直链缓存 <0.1 秒；非会员曲 0.9 秒、二次 0.1 秒。
  Future<({String url, String quality})?> sodaBest(
    String songId, {
    String quality = 'hires',
    bool forDownload = false,
    String name = '',
    String artist = '',
  }) async {
    var id = songId.trim();
    final colon = id.lastIndexOf(':');
    if (colon >= 0) id = id.substring(colon + 1).trim();
    if (id.isEmpty || !RegExp(r'^\d{6,}$').hasMatch(id)) return null;
    final key = 'sd|$id|best${forDownload ? '|dl' : ''}';
    final at = _cacheAt[key];
    final hit = _cache[key];
    if (hit != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 3)) {
      final q = _bestQuality[key] ?? quality;
      return (url: hit, quality: q);
    }
    final negAt = _negAt[key];
    if (negAt != null &&
        DateTime.now().difference(negAt) < const Duration(seconds: 60)) {
      return null;
    }
    final body = await _get('/url', {
      'source': 'sd',
      'songId': id,
      'quality': quality,
      'best': '1',
      // 带歌名/歌手：服务端 same_song 同曲兜底要靠它们去酷狗/CIT 取整首，
      // 不带就只能回官方 1 分钟试听链——这正是「汽水只播 1 分钟」的开关。
      if (name.isNotEmpty) 'name': name,
      if (artist.isNotEmpty) 'artist': artist,
      if (forDownload) 'dl': '1',
    }, receive: const Duration(seconds: 9));
    if (body == null || body['code'] != 200) {
      _negAt[key] = DateTime.now();
      return null;
    }
    final url = '${body['url'] ?? ''}'.trim();
    if (url.isEmpty) {
      _negAt[key] = DateTime.now();
      return null;
    }
    final got = '${body['quality'] ?? ''}'.trim();
    final q = got.isEmpty ? quality : got;
    _negAt.remove(key);
    _cache[key] = url;
    _cacheAt[key] = DateTime.now();
    _bestQuality[key] = q;
    lastOwnQuality = q;
    return (url: url, quality: q);
  }

  /// best 请求实际拿到的档位（与直链缓存同生命周期）
  final Map<String, String> _bestQuality = <String, String>{};


  /// 汽水搜索（em 服务端自带接口，和取流同一套 Key）。
  ///
  /// em 脚本自身只声明了 `musicUrl`，没有 search，所以「em 的汽水」以前
  /// 只能借小Q / 车机网关来搜：id 形态一旦对不上，取流就会拿到试听片段。
  /// 这里直接用它自家的 `/lx/search`，id 与 `/lx/url` 完全同源。
  /// 各音质档位在这首歌上的真实文件大小（字节）。
  ///
  /// 音质面板用它显示「28.9MB / 24.1MB」。服务端只读元数据、不解密，
  /// 所以很快（汽水走 /bitrates，QQ 走 get_song_detail，网易走 song/detail）。
  Future<Map<String, int>?> qualitySizes(String source, String songId,
      {int durationSeconds = 0}) async {
    final id = songId.trim();
    if (id.isEmpty) return null;
    final key = 'sz|$source|$id';
    final at = _cacheAt[key];
    final hit = _cache[key];
    if (hit != null && at != null && DateTime.now().difference(at).inMinutes < 30) {
      try {
        final m = jsonDecode(hit);
        if (m is Map) return m.map((k, v) => MapEntry('$k', (v as num).toInt()));
      } catch (_) {}
    }
    final d = await _get('/sizes', {
      'source': source,
      'songId': id,
      if (durationSeconds > 20) 'dur': '$durationSeconds',
    }, receive: const Duration(seconds: 15));
    final raw = d?['sizes'];
    if (raw is! Map) return null;
    final out = <String, int>{};
    raw.forEach((k, v) {
      final n = v is num ? v.toInt() : int.tryParse('$v') ?? 0;
      if (n > 0) out['$k'] = n;
    });
    if (out.isEmpty) return null;
    _cache[key] = jsonEncode(out);
    _cacheAt[key] = DateTime.now();
    return out;
  }

  /// 起播后预热同歌全档直链（fire-and-forget，绝不阻塞播放）。
  ///
  /// v1.45.3 取流加速：服务端 /lx/warm 会在后台并发把这首歌所有音质档的
  /// 直链解析好写入缓存，之后切换音质直接命中（<2ms），不再现场取流 0.5s。
  /// 只对聚合源四平台与汽水发；失败静默，不影响播放。
  static const Set<String> _warmSources = {
    'wy', 'netease', 'qq', 'tx', 'kg', 'bd', 'sd', 'qs', 'qishui',
  };

  void warmTiers(String source, String songId,
      {String name = '', String artist = ''}) {
    final id = songId.trim();
    if (id.isEmpty) return;
    final raw = source.contains(':') ? source.split(':').last : source;
    final base = raw.startsWith('sd') ? 'sd' : (raw.startsWith('qs') ? 'qs' : raw);
    if (!_warmSources.contains(base)) return;
    unawaited(
      _get('/warm', {
        'source': base,
        'songId': id,
        if (name.isNotEmpty) 'name': name,
        if (artist.isNotEmpty) 'artist': artist,
      }).catchError((Object _) => null),
    );
    // 同步预热真实体积：起播即后台拉取，音质/下载面板打开时直接命中缓存。
    // sizes 网关只认 'sd'（汽水），其余用 base 原样。
    final szSrc = (base == 'sd' || base == 'qs') ? 'sd' : base;
    unawaited(qualitySizes(szSrc, id, durationSeconds: 0)
        .catchError((Object _) => null));
  }

  /// 歌单级批量预热：一次把前 N 首的播放直链在服务端解析好写进缓存。
  /// 用户点歌时 /lx/url 直接命中（<2ms），播放页不用再逐首拉取歌曲。
  /// 接口立刻返回、后台并发执行，不阻塞列表渲染。
  Future<void> warmQueue(List<String> ids, {String quality = '320k'}) async {
    if (ids.isEmpty) return;
    final list = ids
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .take(24)
        .toList();
    if (list.isEmpty) return;
    try {
      await _get(
        '/warmbatch',
        {'ids': list.join(','), 'quality': quality},
        receive: const Duration(seconds: 5),
      );
    } catch (_) {}
  }

  /// 汽水五档下载文件的**真实体积**（PC 端通道，一次拿全）。
  ///
  /// 与 [qualitySizes] 的区别：那个读在线音质元数据 /bitrates；这里只读
  /// PC 端已落盘的派生文件字节数（HiRes / 无损 / 全景声 / 高品 / 标准
  /// 各是一个独立文件，体积互不相同）。下载面板专用——按用户定的双通道：
  ///   · 下载大小 → PC 端 /lx/pcsizes
  ///   · 在线音质识别 → 车机 /lx/url
  /// 一次请求把五档字节数全部带回来，比逐档 Range 探测（每个都要先取流、
  /// 还可能被回落链换成同一条直链）又快又准。
  Future<Map<String, int>?> pcSizes(String songId) async {
    var id = songId.trim();
    final colon = id.lastIndexOf(':');
    if (colon >= 0) id = id.substring(colon + 1).trim();
    final m = RegExp(r'(\d{6,})$').firstMatch(id);
    final sid = m?.group(1) ?? id;
    if (sid.isEmpty) return null;
    final key = 'pcsz|$sid';
    final at = _cacheAt[key];
    final hit = _cache[key];
    // 派生文件落盘后字节数不再变，缓存 30 分钟。
    if (hit != null &&
        at != null &&
        DateTime.now().difference(at).inMinutes < 30) {
      try {
        final m2 = jsonDecode(hit);
        if (m2 is Map) {
          return m2.map((k, v) => MapEntry('$k', (v as num).toInt()));
        }
      } catch (_) {}
    }
    final d = await _get(
      '/pcsizes',
      {'songId': sid},
      receive: const Duration(seconds: 15),
    );
    final raw = d?['sizes'];
    if (raw is! Map) return null;
    final out = <String, int>{};
    raw.forEach((k, v) {
      final n = v is num ? v.toInt() : int.tryParse('$v') ?? 0;
      if (n > 0) out['$k'] = n;
    });
    if (out.isEmpty) return null;
    _cache[key] = jsonEncode(out);
    _cacheAt[key] = DateTime.now();
    return out;
  }

  /// 聚合源独立曲库搜索（波点 bd / 酷狗 kg）。
  /// 服务端 /lx/search 的 data 是数组；_get 会自动补 sharecode。
  Future<List<Map<String, dynamic>>> lxSearch(
    String source,
    String keyword, {
    int limit = 20,
  }) async {
    final body = await _get('/search', {
      'source': source,
      'keyword': keyword.trim(),
      'limit': '$limit',
    });
    if (body == null || body['code'] != 200) return const [];
    final data = body['data'];
    if (data is! List) return const [];
    return data
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
  }

  Future<List<Map<String, dynamic>>> sodaSearch(
    String keyword, {
    int limit = 30,
  }) async {
    final body = await _get('/search', {
      'source': 'sd',
      'keyword': keyword.trim(),
      'limit': '$limit',
    });
    if (body == null || body['code'] != 200) return const [];
    final data = body['data'];
    final list = data is Map ? data['list'] : data;
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
  }

  /// 探活：返回耗时毫秒，失败 -1。
  Future<int> ping() async {
    final watch = Stopwatch()..start();
    final url = await neteaseUrl('18902710');
    watch.stop();
    return url == null ? -1 : watch.elapsedMilliseconds;
  }

  /// 【已停用 · 取消星海酷狗兜底】当前播放器不再调用此方法，保留实现仅作存档。
  /// 1.51f 星海酷狗兜底：灰歌 / 汽水取流失败（无版权、下架、连试听都没有）
  /// 时按「歌名 + 歌手」走我方网关找同款整首，毫秒~0.6s。机制对齐气泡水Pro：
  ///   ① /lx/search?source=kg  → 酷狗 FileHash
  ///   ② /lx/url?source=kg&quality=flac&songId=<hash> → 网关星海后端签酷狗真 FLAC
  ///   ③ 酷狗整条失败 → 退网易 320k（能播的 mp3）
  /// 实测服务端星海酷狗回的是 audio/x-flac、Content-Length 全曲、Accept-Ranges，
  /// 播放器可直接播（服务端已验证 ExoPlayer 对该 quflac 直链兼容性好）。
  /// 全程走网关，客户端不出现任何第三方地址 / 服务端 key。
  static String _normName(String s) =>
      s.replaceAll(RegExp(r'[\s\-_·.,、]'), '').toLowerCase();

  /// 从 /lx/url 返回里挑一个可播直链（mp3 / aac / flac 均可）。
  static String? _pickPlayableUrl(dynamic j) {
    if (j is! Map) return null;
    if ('${j['code']}' != '200') return null;
    final u = '${j['url'] ?? ''}'.trim();
    if (!u.startsWith('http')) return null;
    return u;
  }

  Future<String?> xinghaiFallback({
    required String name,
    required String artist,
  }) async {
    final title = name.trim();
    if (title.isEmpty) return null;
    final artistName = artist.trim();
    final kw = artistName.isEmpty ? title : '$title $artistName';

    // 从 /lx/search 结果里挑最佳匹配，返回酷狗 hash。
    String? pickId(dynamic j) {
      if (j is! Map) return null;
      final data = j['data'];
      if (data is! List) return null;
      final want = _normName(title);
      String? best;
      var bestScore = -1;
      for (final it in data) {
        if (it is! Map) continue;
        final nm = _normName('${it['songName'] ?? it['name'] ?? ''}');
        final id = '${it['songId'] ?? it['hash'] ?? it['fileHash'] ?? ''}';
        if (id.isEmpty) continue;
        var score = nm == want
            ? 100
            : (nm.contains(want) || want.contains(nm) ? 70 : 0);
        if (artistName.isNotEmpty) {
          final sing = '${it['singer'] ?? it['artistName'] ?? ''}';
          final first = artistName.split(RegExp(r'\s+')).first;
          if (first.isNotEmpty && sing.contains(first)) score += 25;
        }
        if (score > bestScore) {
          bestScore = score;
          best = id;
        }
      }
      return bestScore >= 50 ? best : null;
    }

    // ① 星海酷狗：搜索偶发空结果重试 3 次。
    String? hash;
    for (var attempt = 0; attempt < 3 && hash == null; attempt++) {
      final body = await _get('/search', {
        'source': 'kg',
        'keyword': kw,
        'limit': '6',
      }, receive: const Duration(seconds: 9));
      if (body != null) hash = pickId(body);
    }

    if (hash != null) {
      // 取流偶发 403 重试 4 次。quality=flac 走服务端星海酷狗后端签
      // 本曲真 FLAC 完整直链（320k 档服务端无 mp3 会回 404，实测）。
      for (var t = 0; t < 4; t++) {
        final body = await _get('/url', {
          'source': 'kg',
          'songId': hash,
          'quality': 'flac',
          'name': title,
          'artist': artistName,
        }, receive: const Duration(seconds: 9));
        final u = _pickPlayableUrl(body);
        if (u != null) return u;
      }
    }

    // ② 酷狗整条失败 → 退网易 320k。
    final wyBody = await _get('/search', {
      'source': 'wy',
      'keyword': kw,
      'limit': '5',
    }, receive: const Duration(seconds: 8));
    if (wyBody != null) {
      final data = wyBody['data'];
      if (data is List && data.isNotEmpty && data.first is Map) {
        final wid = '${data.first['songId'] ?? ''}';
        if (wid.isNotEmpty) {
          final r2 = await _get('/url', {
            'source': 'wy',
            'songId': wid,
            'quality': '320k',
            'name': title,
            'artist': artistName,
          }, receive: const Duration(seconds: 9));
          final u = _pickPlayableUrl(r2);
          if (u != null) return u;
        }
      }
    }
    return null;
  }
}
