import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_track.dart';
import '../plugins/plugin_manager.dart';

/// 小爱音箱一台设备。
class XiaoaiDevice {
  const XiaoaiDevice({
    required this.id,
    required this.name,
    this.hardware = '',
    this.model = '',
    this.present = true,
  });

  final String id;
  final String name;
  final String hardware;
  final String model;
  final bool present;

  String get label => name.isEmpty ? id : name;
}

/// 音箱当前播放的一首歌。
class XiaoaiNowPlaying {
  const XiaoaiNowPlaying({
    required this.title,
    required this.artist,
    this.playing = true,
  });

  final String title;
  final String artist;
  final bool playing;

  String get key => '$title|$artist';
  bool get isEmpty => title.trim().isEmpty;
}

/// 小爱协同：小米账号登录 + 音箱设备 + 推流播放 + 语音点歌 + 状态回传。
///
/// 登录抓 Cookie 的坑：小爱 mina 网关认的是 **sid=micoapi** 签发的
/// `serviceToken`（Cookie 落在 `.mina.mi.com` 域）；早先登录页用的是
/// `sid=passport`，抓到的 token 只是 passport 的，拿去请求
/// `api.mina.mi.com` 一律 401 —— 这就是「获取设备列表失败」的根因。
/// 现在登录页直接走 micoapi，并在服务层补一步「换票」兜底：
/// 用已有 Cookie 请求 `serviceLogin?sid=micoapi`，跟随回调拿新的 token。
class XiaoaiService extends ChangeNotifier {
  XiaoaiService._();

  static final XiaoaiService instance = XiaoaiService._();

  static const String _kUser = 'xiaoai.userId';
  static const String _kToken = 'xiaoai.serviceToken';
  static const String _kPass = 'xiaoai.passToken';
  static const String _kDevice = 'xiaoai.deviceId';
  static const String _kDeviceName = 'xiaoai.deviceName';
  static const String _kVoice = 'xiaoai.voice';
  static const String _kKeepAlive = 'xiaoai.keepAlive';
  static const String _kPlatform = 'xiaoai.platform';

  static const String _ua =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 12),
      validateStatus: (_) => true,
      followRedirects: false,
    ),
  );

  String _userId = '';
  String _token = '';
  /// 换票用的长效票据：小爱网关不接受 passport 的 serviceToken，
  /// 必须用 passToken 去 serviceLogin?sid=micoapi 换出 micoapi 的票。
  String _passToken = '';
  String _deviceId = '';
  String _deviceName = '';
  bool _voiceOn = true;
  bool _keepAlive = false;
  String _platform = 'tx';

  bool _connected = false;
  String _lastError = '';

  /// 米家云（api.io.mi.com）用的凭证：userId / serviceToken / ssecurity
  String _ioUser = '';
  String _ioToken = '';
  String _ioSsecurity = '';

  String get userId => _userId;
  String get serviceToken => _token;
  String get deviceId => _deviceId;
  String get deviceName => _deviceName;
  bool get loggedIn => _userId.isNotEmpty && _token.isNotEmpty;
  bool get hasDevice => _deviceId.isNotEmpty;
  bool get voiceOn => _voiceOn;
  bool get keepAlive => _keepAlive;

  /// 最近一次和音箱通信是否成功（UI 上显示「已连接 / 未连接」）。
  bool get connected => _connected;
  String get lastError => _lastError;

  /// 榜单 / 搜索默认平台：tx / kg / wy / kw。
  String get platform => _platform;

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      _userId = p.getString(_kUser) ?? '';
      _token = p.getString(_kToken) ?? '';
      _passToken = p.getString(_kPass) ?? '';
      _deviceId = p.getString(_kDevice) ?? '';
      _deviceName = p.getString(_kDeviceName) ?? '';
      _voiceOn = p.getBool(_kVoice) ?? true;
      _keepAlive = p.getBool(_kKeepAlive) ?? false;
      _platform = p.getString(_kPlatform) ?? 'tx';
    } catch (_) {}
    notifyListeners();
  }

  Future<void> saveLogin(String userId, String token, {String passToken = ''}) async {
    _userId = userId.trim();
    _token = token.trim();
    if (passToken.trim().isNotEmpty) _passToken = passToken.trim();
    _connected = false;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kUser, _userId);
    await p.setString(_kToken, _token);
    if (_passToken.isNotEmpty) await p.setString(_kPass, _passToken);
    _restartWatch();
    notifyListeners();
  }

  /// 只更新 token（换票用，不动 userId）。
  Future<void> _saveToken(String token) async {
    _token = token.trim();
    final p = await SharedPreferences.getInstance();
    await p.setString(_kToken, _token);
  }

  Future<void> logout() async {
    _userId = '';
    _token = '';
    _passToken = '';
    _deviceId = '';
    _deviceName = '';
    _connected = false;
    final p = await SharedPreferences.getInstance();
    await p.remove(_kUser);
    await p.remove(_kToken);
    await p.remove(_kPass);
    await p.remove(_kDevice);
    await p.remove(_kDeviceName);
    _restartWatch();
    notifyListeners();
  }

  Future<void> setDevice(String id, String name) async {
    _deviceId = id.trim();
    _deviceName = name.trim();
    if (_deviceId.isEmpty) _connected = false;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kDevice, _deviceId);
    await p.setString(_kDeviceName, _deviceName);
    _restartWatch();
    notifyListeners();
  }

  Future<void> setVoiceOn(bool value) async {
    _voiceOn = value;
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kVoice, value);
    notifyListeners();
  }

  Future<void> setKeepAlive(bool value) async {
    _keepAlive = value;
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kKeepAlive, value);
    notifyListeners();
  }

  Future<void> setPlatform(String id) async {
    _platform = id;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kPlatform, id);
    notifyListeners();
  }

  /// 小爱网关的认证 Cookie：`userId` + `serviceToken`（micoapi 签发的那张）。
  /// `cUserId` 也一起带上 —— 小米不同接口对这两个名字的偏好不一致，带全不亏。
  String get _cookie {
    final parts = <String>[];
    if (_userId.isNotEmpty) {
      parts.add('userId=$_userId');
      parts.add('cUserId=$_userId');
    }
    if (_token.isNotEmpty) parts.add('serviceToken=$_token');
    return parts.join('; ');
  }

  /// 换票专用 Cookie：passToken 才是长效登录凭证。
  /// 用 passport 的 serviceToken 去换 micoapi 的票，小米一律回登录页（=失败），
  /// 这就是「账号明明登录上了、设备列表却 401」的根因。
  String get _authCookie {
    final parts = <String>[];
    if (_userId.isNotEmpty) {
      // 小爱/米家都按 cUserId 认人；userId 与 cUserId 常同值，两个都带上更稳。
      parts.add('cUserId=$_userId');
      parts.add('userId=$_userId');
    }
    if (_passToken.isNotEmpty) parts.add('passToken=$_passToken');
    if (_token.isNotEmpty) parts.add('serviceToken=$_token');
    return parts.join('; ');
  }

  Map<String, String> get _jsonHeaders => {
        'Cookie': _cookie,
        'User-Agent': _ua,
        'Accept': 'application/json, text/plain, */*',
        'Accept-Language': 'zh-CN,zh;q=0.9',
      };

  /// 设备接口域名：主域名被 CDN 拦成 HTML 时换备用域名。
  static const List<String> _hosts = [
    'https://api.mina.mi.com',
    'https://api2.mina.mi.com',
  ];

  /// 把响应体统一成 Map：dio 可能给 Map / String / bytes。
  static Map<dynamic, dynamic>? _asRoot(dynamic data) {
    if (data is Map) return data;
    if (data is List<int>) {
      try {
        return _asRoot(utf8.decode(data));
      } catch (_) {}
      return null;
    }
    if (data is String) {
      var text = data.trim();
      if (text.isEmpty) return null;
      if (text.startsWith('&&&START&&&')) {
        text = text.substring('&&&START&&&'.length);
      }
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) return decoded;
        if (decoded is String) return _asRoot(decoded);
      } catch (_) {}
      return null;
    }
    return null;
  }

  /// 用现有 Cookie 找小米换一张 micoapi 的 serviceToken。
  ///
  /// 流程：`serviceLogin?sid=micoapi&_json=true` 若已是登录态会返回
  /// `code:0 + location=https://api2.mina.mi.com/sts?sign=...`；
  /// 跟随这个 location，响应头里的 `set-cookie` 就是 mina 域的新 token。
  static String _tokenFromCookies(dynamic raw) {
    if (raw == null) return '';
    final list = raw is List ? raw : [raw];
    for (final c in list) {
      final first = '$c'.split(';').first;
      final eq = first.indexOf('=');
      if (eq <= 0) continue;
      if (first.substring(0, eq).trim() == 'serviceToken') {
        final v = first.substring(eq + 1).trim();
        if (v.isNotEmpty) return v;
      }
    }
    return '';
  }

  /// 用现有 Cookie 换一张 micoapi 的 serviceToken。
  ///
  /// 已登录时 `serviceLogin?sid=micoapi` 会 302 到
  /// `https://api2.mina.mi.com/sts?sign=...`，那一跳的响应头里
  /// 就带着 `.mina.mi.com` 域的新 `serviceToken`。—— 之前的实现只认
  /// `_json=true` 的 200 响应，一旦被 302 就直接判失败，这就是
  /// 「重登了还是 401」的原因之一。现在两种都跟。
  Future<bool> _exchangeToken() async {
    if (!loggedIn) return false;
    var next = 'https://account.xiaomi.com/pass/serviceLogin'
        '?sid=micoapi&_json=true&_locale=zh_CN';
    for (var hop = 0; hop < 6 && next.isNotEmpty; hop++) {
      Response<dynamic> r;
      try {
        r = await _dio.get<dynamic>(
          next,
          options: Options(
            headers: {
              'Cookie': _authCookie,
              'User-Agent': _ua,
              'Accept': '*/*',
            },
            responseType: ResponseType.plain,
          ),
        );
      } catch (_) {
        return false;
      }
      // 直接给票（sts 那一跳会 set-cookie）
      final got = _tokenFromCookies(r.headers['set-cookie']);
      if (got.isNotEmpty && got != 'EXP') {
        await _saveToken(got);
        return true;
      }
      // 小米的 serviceLogin JSON 里除了 location，还带 ssecurity / passToken /
      // userId —— ssecurity 只在 body 里，不在 Cookie 里，米家云签名要靠它。
      final root = _asRoot(r.data);
      var loc = '';
      if (root != null) {
        _absorbLoginJson(root);
        loc = '${root['location'] ?? ''}';
      }
      if (loc.isEmpty) {
        final code = r.statusCode ?? 0;
        if (code >= 300 && code < 400) {
          loc = r.headers.value('location') ?? '';
        }
      }
      if (loc.isEmpty) return false;
      if (loc.contains('fe/service/login')) return false;
      next = loc.startsWith('http')
          ? loc
          : Uri.parse(next).resolve(loc).toString();
    }
    return false;
  }

  /// 把 serviceLogin JSON 里的兜底凭证吸收进来（ssecurity 只在这里）。
  void _absorbLoginJson(Map<dynamic, dynamic> root) {
    final ss = '${root['ssecurity'] ?? ''}'.trim();
    if (ss.isNotEmpty) _ioSsecurity = ss;
    final pt = '${root['passToken'] ?? ''}'.trim();
    if (pt.isNotEmpty && pt != 'EXP' && pt.length > 16) _passToken = pt;
    final uid = '${root['userId'] ?? root['cUserId'] ?? ''}'.trim();
    if (uid.isNotEmpty && uid != 'null') _userId = uid;
    final st = '${root['serviceToken'] ?? ''}'.trim();
    if (st.isNotEmpty && st != 'EXP' && st.length > 16) _token = st;
  }

  /// 用当前 Cookie 重新换一张 micoapi 的票（登录页 / 401 兜底用）。
  Future<bool> repairToken() => _exchangeToken();

  /// 拉取账号下的小爱音箱设备列表。
  Future<List<XiaoaiDevice>> devices() async {
    if (!loggedIn) {
      throw Exception('请先登录小米账号');
    }
    Object? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      if (attempt == 1) {
        // 只有 401（登录态问题）才值得换票；网络错误换票也会失败。
        if ('$lastError' != 'Exception: HTTP 401') break;
        final ok = await _exchangeToken();
        if (!ok) {
          throw Exception(
            '小米账号登录态已失效（网关返回 401）。'
            '请点「重新登录」，用与音箱绑定的同一个账号重新登录一次。',
          );
        }
      }
      for (final host in _hosts) {
        try {
          final resp = await _dio.get<dynamic>(
            '$host/admin/v2/device_list',
            queryParameters: {
              'master': 0,
              'requestId': '${DateTime.now().millisecondsSinceEpoch}',
            },
            options: Options(
              headers: {..._jsonHeaders, 'Referer': 'https://home.mi.com/'},
              responseType: ResponseType.plain,
            ),
          );
          final body = '${resp.data}';
          final root = _asRoot(resp.data);
          if (root == null) {
            if (resp.statusCode == 401) {
              lastError = Exception('HTTP 401');
              continue;
            }
            lastError = Exception(
              '设备列表返回异常（HTTP ${resp.statusCode}，'
              '${body.trim().isEmpty ? '内容为空' : '内容：${body.trim().substring(0, body.trim().length > 80 ? 80 : body.trim().length)}'}）',
            );
            continue;
          }
          final code = (root['code'] as num?)?.toInt() ?? -1;
          if (code == 401 || code == -2 || code == 3) {
            lastError = Exception('HTTP 401');
            break;
          }
          if (code != 0) {
            throw Exception(
              '${root['message'] ?? root['desc'] ?? '设备列表拉取失败'}（code $code）',
            );
          }
          // 两种已知结构：data 直接是数组；或 data.list / data.devices
          dynamic list = root['data'];
          if (list is Map) {
            list = list['list'] ?? list['devices'] ?? list['items'];
          }
          final items = list is List ? list : const [];
          final out = <XiaoaiDevice>[];
          for (final raw in items.whereType<Map>()) {
            final m = raw.cast<dynamic, dynamic>();
            String pick(List<String> keys) {
              for (final k in keys) {
                final v = '${m[k] ?? ''}'.trim();
                if (v.isNotEmpty && v != 'null') return v;
              }
              return '';
            }

            final id = pick(['deviceID', 'deviceId', 'device_id', 'did']);
            if (id.isEmpty) continue;
            out.add(
              XiaoaiDevice(
                id: id,
                name: pick(['name', 'alias', 'deviceName']),
                hardware: pick(['hardware', 'deviceType']),
                model: pick(['serialNumber', 'miotDID', 'model']),
                present: '${m['presence'] ?? ''}' != 'offline',
              ),
            );
          }
          _lastError = '';
          return out;
        } catch (e) {
          lastError = e;
        }
      }
    }
    final msg = '$lastError'.replaceFirst('Exception: ', '');
    _lastError = msg;
    throw Exception(
      msg == 'HTTP 401'
          ? '小米账号登录态已失效（网关返回 401）。'
              '请点「重新登录」，用与音箱绑定的同一个账号重新登录一次。'
          : (msg.isEmpty ? '设备列表返回异常，请稍后重试' : msg),
    );
  }


  /// 从响应头里把 set-cookie 拆成 name -> value。
  static Map<String, String> _setCookies(dynamic raw) {
    final out = <String, String>{};
    if (raw == null) return out;
    final list = raw is List ? raw : [raw];
    for (final c in list) {
      final first = '$c'.split(';').first;
      final eq = first.indexOf('=');
      if (eq <= 0) continue;
      final name = first.substring(0, eq).trim();
      final value = first.substring(eq + 1).trim();
      if (value.isEmpty) continue;
      out[name] = value;
    }
    return out;
  }

  /// 换米家云（sid=xiaomiio）的凭证，顺带拿到 ssecurity（签名密钥）。
  ///
  /// 小爱的 mina 网关对部分账号已经只认米家云的设备列表了，
  /// 这条链路用 ssecurity 做 HMAC 签名，跟 App 端米家是同一套。
  Future<bool> _authIo() async {
    if (!loggedIn) return false;
    // 已经有 ssecurity 就不必再换（同一进程内复用）
    if (_ioSsecurity.isNotEmpty && _ioToken.isNotEmpty && _ioUser.isNotEmpty) {
      return true;
    }
    var next = 'https://account.xiaomi.com/pass/serviceLogin'
        '?sid=xiaomiio&_json=true&_locale=zh_CN';
    for (var hop = 0; hop < 6 && next.isNotEmpty; hop++) {
      Response<dynamic> r;
      try {
        r = await _dio.get<dynamic>(
          next,
          options: Options(
            headers: {
              'Cookie': _authCookie,
              'User-Agent': _ua,
              'Accept': '*/*',
            },
            responseType: ResponseType.plain,
          ),
        );
      } catch (_) {
        return false;
      }
      final jar = _setCookies(r.headers['set-cookie']);
      final st = jar['serviceToken'] ?? '';
      if (st.isNotEmpty && st != 'EXP' && st.length > 16) _ioToken = st;
      final uid = jar['userId'] ?? '';
      if (uid.isNotEmpty) _ioUser = uid;

      final root = _asRoot(r.data);
      String loc = '';
      if (root != null) {
        // ← 关键：ssecurity 在 serviceLogin 的 JSON 里，不在 Cookie 里。
        //   之前只在 set-cookie 里找，所以永远是「米家云登录态换取失败」。
        final ss = '${root['ssecurity'] ?? ''}'.trim();
        if (ss.isNotEmpty) _ioSsecurity = ss;
        final pt = '${root['passToken'] ?? ''}'.trim();
        if (pt.isNotEmpty && pt != 'EXP' && pt.length > 16) _passToken = pt;
        final rid = '${root['userId'] ?? root['cUserId'] ?? ''}'.trim();
        if (rid.isNotEmpty && rid != 'null') {
          _ioUser = rid;
          _userId = rid;
        }
        loc = '${root['location'] ?? ''}';
      }
      if (loc.isEmpty) {
        final code = r.statusCode ?? 0;
        if (code >= 300 && code < 400) {
          loc = r.headers.value('location') ?? '';
        }
      }
      // 只要拿到 sts 那一跳的 set-cookie 就算齐活
      if (_ioToken.isNotEmpty &&
          _ioUser.isNotEmpty &&
          _ioSsecurity.isNotEmpty) {
        return true;
      }
      if (loc.isEmpty) break;
      if (loc.contains('fe/service/login')) return false;
      next = loc.startsWith('http')
          ? loc
          : Uri.parse(next).resolve(loc).toString();
    }
    return _ioToken.isNotEmpty && _ioSsecurity.isNotEmpty;
  }

  static String _b64(List<int> bytes) => base64.encode(bytes);

  /// signed_nonce = base64(sha256(base64decode(ssecurity) + base64decode(nonce)))
  static String _signNonce(String ssecurity, String nonce) {
    final key = base64.decode(ssecurity);
    final n = base64.decode(nonce);
    return _b64(sha256.convert([...key, ...n]).bytes);
  }

  /// 米家云签名：`METHOD&path&data&nonce` 的 HMAC-SHA256。
  ///
  /// 米家（api.io.mi.com）跟小爱 mina 用的不是同一套：签名串里必须带
  /// **请求方法**和 **nonce**，路径还要带 `/app` 前缀。之前只签
  /// `uri&data`，服务端一律回 401 —— 这就是「米家云登录态换取失败」
  /// 之后的第二道墙。
  static String _signData(
    String method,
    String path,
    String data,
    String nonce,
    String signedNonce,
  ) {
    final hmac = Hmac(sha256, base64.decode(signedNonce));
    return _b64(hmac.convert(utf8.encode('$method&$path&$data&$nonce')).bytes);
  }

  /// 走米家云拉设备列表（mina 网关 401 时的兜底）。
  Future<List<XiaoaiDevice>> devicesViaIo() async {
    if (!await _authIo()) {
      throw Exception('米家云登录态换取失败');
    }
    const path = '/home/device_list';
    const fullPath = '/app$path';
    final data = jsonEncode({
      'getVirtualModel': false,
      'getHuamiDevices': 0,
      'getGroup': 1,
    });
    final rnd = Random.secure();
    final nonce = _b64(List<int>.generate(8, (_) => rnd.nextInt(256)));
    final signedNonce = _signNonce(_ioSsecurity, nonce);
    // 三种签名写法都试一遍（不同版本服务端认的不一样），第一个 code=0 就用它。
    final signatures = <String>[
      _signData('POST', fullPath, data, nonce, signedNonce),
      _signData('POST', path, data, nonce, signedNonce),
      _b64(
        Hmac(sha256, base64.decode(signedNonce))
            .convert(utf8.encode('$fullPath&$data'))
            .bytes,
      ),
    ];
    Object? lastErr;
    for (final sig in signatures) {
      try {
        final url = Uri.parse('https://api.io.mi.com/app$path').replace(
          queryParameters: {
            'data': data,
            '_nonce': nonce,
            'signature': sig,
          },
        );
        final resp = await _dio.post<dynamic>(
          url.toString(),
          data: 'data=${Uri.encodeComponent(data)}',
          options: Options(
            headers: {
              'Cookie': 'cUserId=$_ioUser; userId=$_ioUser; '
                  'serviceToken=$_ioToken',
              'Content-Type': 'application/x-www-form-urlencoded',
              'x-xiaomi-protocal-flag-cli': 'PROTOCAL_CONTENT',
              'User-Agent': _ua,
            },
            responseType: ResponseType.plain,
          ),
        );
        final root = _asRoot(resp.data);
        if (root == null) {
          lastErr = Exception('米家云返回异常（HTTP ${resp.statusCode}）');
          continue;
        }
        final code = (root['code'] as num?)?.toInt() ?? -1;
        if (code != 0) {
          lastErr = Exception(
            '${root['message'] ?? '米家云设备列表失败'}（code $code）',
          );
          continue;
        }
        return _parseIoDevices(root);
      } catch (e) {
        lastErr = e;
      }
    }
    throw Exception('$lastErr'.replaceFirst('Exception: ', ''));
  }

  /// 解析米家云 `home/device_list` 的结果，只留小爱音箱类设备。
  List<XiaoaiDevice> _parseIoDevices(Map<dynamic, dynamic> root) {
    final result = root['result'];
    final list = result is Map ? result['list'] : null;
    final items = list is List ? list : const [];
    final out = <XiaoaiDevice>[];
    for (final raw in items.whereType<Map>()) {
      final m = raw.cast<dynamic, dynamic>();
      final did = '${m['did'] ?? ''}'.trim();
      if (did.isEmpty) continue;
      final model = '${m['model'] ?? ''}'.trim();
      final name = '${m['name'] ?? ''}'.trim();
      // 只要小爱音箱类设备，别把灯泡空调都列出来
      final isSpeaker = model.contains('speaker') ||
          model.contains('wifi.speaker') ||
          name.contains('小爱');
      if (!isSpeaker) continue;
      out.add(
        XiaoaiDevice(
          id: did,
          name: name.isEmpty ? model : name,
          hardware: model,
          model: '${m['mac'] ?? ''}'.trim(),
          present: '${m['isOnline'] ?? 'true'}' != 'false',
        ),
      );
    }
    return out;
  }

  /// 诊断：把「到底哪一步不通」摊开给用户看。
  ///
  /// 401 这种问题只看一句「获取失败」没法定位，这里返回 CID、token 指纹、
  /// HTTP 状态码和响应片段，截图发过来就能判断是 token 无效还是接口变了。
  Future<String> diagnose() async {
    final b = StringBuffer();
    b.writeln('账号：${_userId.isEmpty ? '未登录' : _mask(_userId)}');
    b.writeln('令牌：${_token.isEmpty ? '无' : '${_mask(_token)}（长度 ${_token.length}）'}');
    b.writeln('设备：${_deviceId.isEmpty ? '未选择' : _deviceId}');
    for (final host in _hosts) {
      try {
        final resp = await _dio.get<dynamic>(
          '$host/admin/v2/device_list',
          queryParameters: {
            'master': 0,
            'requestId': '${DateTime.now().millisecondsSinceEpoch}',
          },
          options: Options(
            headers: {..._jsonHeaders, 'Referer': 'https://home.mi.com/'},
            responseType: ResponseType.plain,
          ),
        );
        final body = '${resp.data}'.replaceAll(RegExp(r'\s+'), ' ').trim();
        final cut = body.length > 120 ? body.substring(0, 120) : body;
        b.writeln('${host.replaceFirst('https://', '')} → HTTP ${resp.statusCode}  $cut');
      } catch (e) {
        b.writeln('${host.replaceFirst('https://', '')} → 异常 $e');
      }
    }
    return b.toString();
  }

  static String _mask(String v) {
    if (v.length <= 10) return '${v.substring(0, v.length ~/ 2)}**';
    return '${v.substring(0, 6)}…${v.substring(v.length - 4)}';
  }

  /// 通用 ubus 调用（音箱的远程控制通道都走这里）。
  Future<Map<dynamic, dynamic>> _ubus(
    String method,
    String path,
    Map<String, dynamic> message, {
    bool silent = false,
  }) async {
    if (!loggedIn) throw Exception('请先登录小米账号');
    if (!hasDevice) throw Exception('请先选择小爱音箱');
    final body = jsonEncode(message);
    Object? lastError;
    for (final host in _hosts) {
      try {
        final resp = await _dio.post<dynamic>(
          '$host/remote/ubus'
          '?deviceId=$_deviceId'
          '&method=$method'
          '&path=$path'
          '&requestId=${DateTime.now().millisecondsSinceEpoch}',
          data: 'message=${Uri.encodeComponent(body)}',
          options: Options(
            headers: {
              ..._jsonHeaders,
              'Content-Type': 'application/x-www-form-urlencoded',
              'Referer': 'https://home.mi.com/',
            },
            responseType: ResponseType.plain,
          ),
        );
        final root = _asRoot(resp.data);
        if (root == null) {
          lastError = Exception('音箱没有响应（HTTP ${resp.statusCode}）');
          continue;
        }
        final code = (root['code'] as num?)?.toInt() ?? -1;
        if (code == 0) {
          if (!_connected) {
            _connected = true;
            _lastError = '';
            notifyListeners();
          }
          return root;
        }
        lastError = Exception(
          '${root['message'] ?? root['msg'] ?? '音箱没有响应'}（code $code）',
        );
        if (code == 401 || code == -2) break;
      } catch (e) {
        lastError = e;
      }
    }
    _lastError = '$lastError'.replaceFirst('Exception: ', '');
    if (_connected) {
      _connected = false;
      notifyListeners();
    }
    final msg = _lastError;
    throw Exception(msg.isEmpty ? '音箱没有响应，检查设备是否在线' : msg);
  }

  /// 让音箱执行一句语音指令（语音点歌走这里）。
  Future<void> say(String text) async {
    if (!_voiceOn) throw Exception('语音点歌已关闭');
    await _ubus('text_to_speech', 'audio_player_action', {'text': text});
  }

  /// 语音点歌：让音箱播放指定歌曲（音箱自己按曲库找）。
  Future<void> sing(String title, {String artist = ''}) {
    final name = artist.isEmpty ? title : '$title $artist';
    return say('播放歌曲$name');
  }

  /// 直接把音频直链推给音箱播放（走「小爱播放你自己的歌」）。
  ///
  /// type=1 表示音乐；音箱会立刻切歌，不再自己去曲库搜，
  /// 所以听到的和 App 里点的是同一首、同一个音质。
  Future<void> playUrl(String url, {String name = '', String artist = ''}) async {
    if (url.trim().isEmpty) throw Exception('没有取到音频直链');
    await _ubus('player_play_url', 'mediaplayer', {
      'url': url,
      'type': 1,
    });
    _lastNow = XiaoaiNowPlaying(title: name, artist: artist);
  }

  Future<void> pause() => _ubus('player_pause', 'mediaplayer', {});

  /// 播放控制（对齐音箱 App 的远程遥控）。
  Future<void> resume() => _ubus('player_play', 'mediaplayer', {});

  Future<void> next() => _ubus('player_next', 'mediaplayer', {});

  Future<void> prev() => _ubus('player_prev', 'mediaplayer', {});

  Future<void> setVolume(int volume) =>
      _ubus('player_set_volume', 'mediaplayer', {'volume': volume.clamp(0, 100)});

  // ── 歌单推送 ────────────────────────────────────────────────────────
  // 小爱只接受「一首一个 URL」的推流，没有队列接口。整单推送的做法是：
  // App 侧记住列表 + 当前下标，推第一首；轮询发现音箱已经不在放这一首了，
  // 就自动解析并推下一首 —— 表现上就是「整张歌单推过去，它会一首首放完」。
  List<MusicTrack> _castTracks = const [];
  int _castIndex = 0;
  int _castMiss = 0;
  String _castTitle = '';
  Future<String> Function(MusicTrack track)? _castResolver;

  bool get casting => _castTracks.isNotEmpty;
  int get castIndex => _castIndex;
  int get castTotal => _castTracks.length;

  /// 推送整张歌单：先推第一首，后续自动接上。
  Future<void> castPlaylist(
    List<MusicTrack> tracks,
    Future<String> Function(MusicTrack track) resolve, {
    int startAt = 0,
  }) async {
    final list = tracks.where((t) => t.source != 'local').toList();
    if (list.isEmpty) throw Exception('这个歌单里没有可推送的在线歌曲');
    _castTracks = list;
    _castResolver = resolve;
    _castIndex = startAt.clamp(0, list.length - 1);
    _castMiss = 0;
    await _pushCurrent();
  }

  Future<void> _pushCurrent() async {
    if (_castTracks.isEmpty) return;
    final track = _castTracks[_castIndex];
    final resolve = _castResolver;
    if (resolve == null) return;
    final url = await resolve(track);
    if (url.trim().isEmpty) throw Exception('取不到音频直链');
    markPlaying(track.title, track.artist.split('/').first);
    _castTitle = track.title.trim();
    _castMiss = 0;
    await playUrl(
      url,
      name: track.title,
      artist: track.artist.split('/').first,
    );
  }

  Future<void> castNext() async {
    if (_castTracks.isEmpty) return;
    if (_castIndex + 1 >= _castTracks.length) {
      await stopCast();
      return;
    }
    _castIndex++;
    await _pushCurrent();
  }

  Future<void> stopCast() async {
    _castTracks = const [];
    _castResolver = null;
    _castTitle = '';
    _castMiss = 0;
  }


  Future<void> stop() => _ubus('player_stop', 'mediaplayer', {});

  /// 查询音箱当前播放状态（语音点歌回传靠它）。
  Future<XiaoaiNowPlaying?> status() async {
    if (!loggedIn || !hasDevice) return null;
    try {
      final root = await _ubus(
        'player_get_play_status',
        'mediaplayer',
        const {},
        silent: true,
      );
      final data = root['data'];
      dynamic info = data is Map ? data['info'] : null;
      Map<dynamic, dynamic>? m;
      if (info is String) {
        m = _asRoot(info);
      } else if (info is Map) {
        m = info;
      }
      m ??= _asRoot(data);
      if (m == null) return null;
      String pick(List<String> keys) {
        for (final k in keys) {
          final v = '${m![k] ?? ''}'.trim();
          if (v.isNotEmpty && v != 'null') return v;
        }
        return '';
      }

      final detail = m['play_song_detail'];
      String title = pick(['title']);
      String artist = pick(['artist']);
      if (detail is String) {
        final d = _asRoot(detail);
        if (d != null) {
          if (title.isEmpty) title = '${d['title'] ?? ''}'.trim();
          if (artist.isEmpty) artist = '${d['artist'] ?? ''}'.trim();
        }
      }
      final st = (m['status'] as num?)?.toInt() ?? 1;
      if (title.isEmpty) return null;
      return XiaoaiNowPlaying(title: title, artist: artist, playing: st == 1);
    } catch (_) {
      return null;
    }
  }

  /// 连接测试：能拿到状态就算通。
  Future<bool> ping() async {
    try {
      final root = await _ubus('player_get_play_status', 'mediaplayer', {});
      _connected = (root['code'] as num?)?.toInt() == 0;
    } catch (_) {
      _connected = false;
    }
    notifyListeners();
    return _connected;
  }

  Timer? _watch;
  bool _watchWanted = false;
  XiaoaiNowPlaying? _lastNow;
  void Function(XiaoaiNowPlaying song)? _onSong;

  /// 监听音箱播放状态：语音点歌时把歌名回传给 App，
  /// 让手机端自动跳播放页（[onSong] 只在「换歌」时触发一次）。
  void startWatch(void Function(XiaoaiNowPlaying song) onSong) {
    _onSong = onSong;
    _watchWanted = true;
    _restartWatch();
  }

  /// 登录 / 选设备之后要能自动重开轮询，否则「先连好再点歌」永远收不到回传。
  void _restartWatch() {
    _watch?.cancel();
    _watch = null;
    if (!_watchWanted || !loggedIn || !hasDevice) return;
    _watch = Timer.periodic(const Duration(seconds: 4), (_) async {
      if (!loggedIn || !hasDevice) return;
      final now = await status();
      if (now == null || now.isEmpty) return;
      if (_lastNow?.key == now.key) return;
      _lastNow = now;
      // 整单推送：音箱离开当前曲目一段时间就接下一首
      if (_castTracks.isNotEmpty && _castTitle.isNotEmpty) {
        if (now.title.trim() != _castTitle) {
          _castMiss++;
          if (_castMiss >= 2) {
            _castMiss = 0;
            unawaited(castNext());
          }
        } else {
          _castMiss = 0;
        }
      }
      _onSong?.call(now);
    });
  }

  void stopWatch() {
    _watchWanted = false;
    _watch?.cancel();
    _watch = null;
  }

  /// 手动记一笔「刚推给音箱的歌」，避免自己推流时又被轮询判成新歌。
  void markPlaying(String title, String artist) {
    _lastNow = XiaoaiNowPlaying(title: title, artist: artist);
  }

  @override
  void dispose() {
    stopWatch();
    super.dispose();
  }
}

/// 把一首歌推给小爱音箱播放。
///
/// 先尝试取音频直链用 `player_play_url` 推流（音箱放的就是这一首、这个音质），
/// 取不到再退回「让小爱按曲库自己搜」。返回是否下发成功。
Future<bool> castTrackToXiaoai(PluginManager plugins, MusicTrack track) async {
  final svc = XiaoaiService.instance;
  if (!svc.voiceOn || !svc.loggedIn || !svc.hasDevice) return false;
  final artist = track.artist.split('/').first.trim();
  if (track.source != 'local') {
    try {
      await plugins.ensureReadyFor(track.source);
      final quality = plugins.effectiveQualityFor(
        track.source,
        plugins.preferredQuality(track.source, '320k'),
      );
      final url = await plugins.resolveUrl(track, quality);
      if (url.trim().isNotEmpty) {
        svc.markPlaying(track.title, artist);
        await svc.playUrl(url, name: track.title, artist: artist);
        return true;
      }
    } catch (_) {}
  }
  try {
    await svc.sing(track.title, artist: artist);
    return true;
  } catch (_) {}
  return false;
}
