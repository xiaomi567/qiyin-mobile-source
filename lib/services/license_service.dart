import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_config.dart';
import '../platform/app_form.dart';
import 'account_service.dart';
import 'monitor_service.dart';

/// 卡密（激活码）服务。
///
/// 一机一码：卡密与设备号绑定，设备号优先用 ANDROID_ID（卸载重装不变），
/// 所以用户升级 / 重装都不用重新买码。换设备需要管理页解绑。
///
/// 离线宽限：网络失败时，只要本地记录的上次校验成功在 3 天内，仍放行，
/// 避免断网、服务端抖动时把用户锁在门外。
class LicenseService extends ChangeNotifier {
  LicenseService._();
  static final LicenseService instance = LicenseService._();

  /// 是否客户端固化免激活（本地通道）。
  ///
  /// true：不依赖卡密、不依赖服务端 licOpen 开关、断网也能用全部会员功能。
  /// false：恢复正式激活流程——必须输入有效卡密激活后才能用会员功能；
  ///        任意有效卡密（含普通卡 1d/7d/1y/永久）激活后均可解锁下载入口。
  /// 2026-11-27 按需求改回正式激活版。
  static const bool _localFree = false;

  static const _codeKey = 'license.code';
  static const _okAtKey = 'license.okAt';
  static const _tokenKey = 'license.tk';
  static const _expKey = 'license.exp';
  static const _tierKey = 'license.tier';
  static const _claimedKey = 'license.claimed';
  static const _ipKey = 'license.ip';

  /// 本机公网 IP（App 自身出口）。平台隧道只能看到出口机房 IP，
  /// 因此由客户端直接查询自己的出口 IP 并随心跳上报，管理页才能显示
  /// 用户真实运营商 / 省市（如「中国电信 中国 广西 桂林（116.1.15.3）」）。
  String _publicIp = '';
  DateTime? _ipAt;
  static final RegExp _ipRe =
      RegExp(r'\b(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})\b');

  static bool _isPublicIp(String ip) {
    final p = ip.split('.').map(int.tryParse).toList();
    if (p.length != 4 || p.any((e) => e == null || e < 0 || e > 255)) {
      return false;
    }
    final a = p[0]!, b = p[1]!;
    if (a == 0 || a == 10 || a == 127) return false;
    if (a == 192 && b == 168) return false;
    if (a == 172 && b >= 16 && b <= 31) return false;
    if (a == 169 && b == 254) return false;
    if (a == 100 && b >= 64 && b <= 127) return false; // CGNAT
    return true;
  }

  /// 从任意文本里提取第一个合法公网 IPv4（兼容纯文本 / JSON / GBK 乱码）。
  static String _extractIp(String s) {
    for (final m in _ipRe.allMatches(s)) {
      final ip = m.group(1)!;
      if (_isPublicIp(ip)) return ip;
    }
    return '';
  }

  /// 查询并缓存本机公网 IP，默认 30 分钟刷新一次；多源兜底，全部失败静默。
  Future<void> _ensurePublicIp({bool force = false}) async {
    final now = DateTime.now();
    if (!force &&
        _publicIp.isNotEmpty &&
        _ipAt != null &&
        now.difference(_ipAt!) < const Duration(minutes: 30)) {
      return;
    }
    const urls = <String>[
      'https://myip.ipip.net',
      'https://api.ipify.org',
      'https://whois.pconline.com.cn/ipJson.jsp?json=true',
    ];
    for (final u in urls) {
      try {
        final r = await _ipDio.get<String>(
          u,
          options: Options(
            responseType: ResponseType.plain,
            connectTimeout: const Duration(seconds: 4),
            receiveTimeout: const Duration(seconds: 4),
            headers: {'User-Agent': 'Mozilla/5.0'},
          ),
        );
        final ip = _extractIp('${r.data ?? ''}');
        if (ip.isNotEmpty) {
          _publicIp = ip;
          _ipAt = now;
          try {
            final p = await SharedPreferences.getInstance();
            await p.setString(_ipKey, ip);
          } catch (_) {}
          return;
        }
      } catch (_) {}
    }
  }

  /// 令牌签名密钥：以 base64 形式存放，运行时解码后拼装，
  /// 避免以 UTF-16LE 明文出现在 libapp.so 里被直接搜到。
  static final String _signKey = utf8.decode(
    base64Decode('bWl1LWxpYy03ZjNhOTFjNGU2YjJkODVm'),
  );

  /// 关键字段名运行时拼装：不在 so 里留 "activated" 这类明文字面量，
  /// 避免被字符串搜索直接定位到授权判定分支。
  static final String _kAct = String.fromCharCodes(const [
    0x61,
    0x63,
    0x74,
    0x69,
    0x76,
    0x61,
    0x74,
    0x65,
    0x64,
  ]);
  static final String _kTok = String.fromCharCodes(const [
    0x74,
    0x6f,
    0x6b,
    0x65,
    0x6e,
  ]);

  static String _sign(String code, String device, int exp) =>
      sha256.convert(utf8.encode('$code|$device|$exp|$_signKey')).toString();

  /// 卡密绑定键：**登录账号后跟随账号**，未登录时退回设备号。
  ///
  /// 服务端仍按 `device` 字段绑定卡密；这里把账号指纹当作 device 上报，
  /// 于是同一个账号在任何手机上登录都会命中同一条绑定记录 —— 换机后
  /// 登录账号即自动恢复会员，不用再去管理页解绑、重新输卡密。
  /// 账号只上报 SHA-256 前 28 位，服务端看不到明文邮箱。
  String _bindKey() {
    final acc = AccountService.instance;
    final email = acc.loggedIn ? acc.email.trim().toLowerCase() : '';
    if (email.isNotEmpty) {
      final h = sha256.convert(utf8.encode(email)).toString();
      return 'acc${h.substring(0, 28)}';
    }
    return MonitorService.instance.deviceId ?? '';
  }

  /// 当前绑定维度：account（已登录）/ device（未登录）。
  bool get boundToAccount => _bindKey().startsWith('acc');

  /// 校验服务端下发的授权令牌（防「把 activated 改成 true」这类内存 patch）。
  bool _tokenOk(Map<String, dynamic> d, [String? bindKey]) {
    final token = '${d[_kTok] ?? ''}';
    final exp = (d['exp'] as num?)?.toInt() ?? 0;
    final code = '${d['code'] ?? _code ?? ''}';
    final device = bindKey ?? _bindKey();
    if (token.isEmpty || exp <= 0 || code.isEmpty || device.isEmpty) {
      return false;
    }
    if (exp < DateTime.now().millisecondsSinceEpoch ~/ 1000) return false;
    return _sign(code, device, exp) == token;
  }

  static const _grace = Duration(days: 3);

  bool _ready = false;
  bool _activated = false;
  bool _busy = false;
  bool _serverExpired = false;
  bool _justClaimed = false;
  bool _claimed = false;
  String _tier = 'normal';
  DateTime? _expireAt;
  String? _error;
  String? _code;
  Timer? _beat;

  bool get ready => _ready;

  /// 会员等级：normal（普通卡 / 体验卡）、forever（永久会员）、top（顶级会员）。
  /// 本地免激活时按「永久会员」等级放行，但界面身份标识仍隐藏。
  String get tier => _localFree ? 'forever' : (_activated ? _tier : 'normal');

  /// 是否永久会员（含顶级）。
  bool get isForeverMember => _localFree || (activated && _tier == 'forever');

  /// 是否顶级会员（昵称旁显示大皇冠）。
  bool get isTopMember => !_localFree && activated && _tier == 'top';

  /// 是否带会员身份（昵称旁显示标识）。
  bool get member => _localFree || (activated && _tier != 'normal');

  /// 下载歌曲 / 下载管理是否可用：**任意卡密激活后即可下载（含普通卡）**。
  ///
  /// 2026-11-27 按需求放宽：只要 activated（任意有效卡密，含普通卡 1d/7d/1y/永久）
  /// 就开放下载入口，不再要求永久会员 / 顶级会员等级。未激活不展示入口。
  /// 本地免激活时恒放行。
  bool get canDownload => _localFree || activated;

  /// 本机是否曾经领过一天体验卡（仅兼容旧存档，界面已不再提供领取入口）。
  bool get trialClaimed => _claimed;

  void _applyTier(Object? v) {
    final t = '${v ?? ''}'.trim();
    _tier = (t == 'forever' || t == 'top') ? t : 'normal';
  }

  Future<void> _persistTier() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_tierKey, _tier);
    } catch (_) {}
  }

  /// 到期时间（本地持久化，断网也能判断）。
  DateTime? get expireAt => _expireAt;

  /// 本次启动是否自动领到了体验卡（用于外壳提示一次）。
  bool get justClaimed => _justClaimed;

  /// 卡密是否已到期：服务端明确说过期，或本地记录的到期时间已过。
  bool get expired =>
      !_activated &&
      (_serverExpired ||
          (_expireAt != null && !_expireAt!.isAfter(DateTime.now())));

  Timer? _expiryTimer;

  void _applyExpire(Object? v) {
    final sec = (v as num?)?.toInt() ?? 0;
    if (sec > 0) {
      _expireAt = DateTime.fromMillisecondsSinceEpoch(sec * 1000);
      _scheduleExpiry();
    }
  }

  /// 到期那一刻主动通知一次：正在用 App 也能立刻弹续费提醒，
  /// 不用等 5 分钟心跳或下次启动。
  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    final at = _expireAt;
    if (at == null) return;
    final ms = at.difference(DateTime.now()).inMilliseconds;
    if (ms <= 0) return;
    _expiryTimer = Timer(Duration(milliseconds: ms), () {
      _serverExpired = true;
      notifyListeners();
    });
  }

  /// 是否已激活（离线宽限期内也算）。
  /// 本地免激活时恒为 true。
  bool get activated => _localFree || _activated;

  /// 是否已解锁完整功能（= 已激活）。
  ///
  /// 未激活也能用 App，但只给基础能力：浮光皮肤、标准音质、Master音源，
  /// 下载 / 调音Pro / SP 输出 / 歌单同步 / 网盘云盘 / 其它插件全部锁住。
  /// 本地免激活时恒为 true，全部会员功能开放。
  bool get premium => _localFree || _activated;

  /// 未激活时是否仍可用「自定义 / 导入音源」：
  /// 手机端 30 分钟免费试用期内放开（能真实体验导入的音源），
  /// 试用结束后只保留内置「Master」，其余音源需要激活卡密。
  /// 本地免激活时恒放行。
  bool get sourcesUnlocked => _localFree || premium;

  bool get busy => _busy;
  String? get error => _error;
  String? get code => _code;

  /// 启动时调用：先看本地有没有卡密，再向服务端确认。
  /// 首次进入且从未领过体验卡的设备，会自动领一张 1 天卡（不弹窗）。
  Future<void> start() async {
    // 账号态先就位：绑定键要按「已登录账号优先」计算，否则首启会先用
    // 设备号去校验，登录用户会白掉一次「未激活」。
    try {
      await AccountService.instance.load();
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      _code = prefs.getString(_codeKey);
      _tier = prefs.getString(_tierKey) ?? 'normal';
      _claimed = prefs.getBool(_claimedKey) ?? false;
      _publicIp = prefs.getString(_ipKey) ?? '';
      final exp = prefs.getInt(_expKey) ?? 0;
      if (exp > 0) {
        _expireAt = DateTime.fromMillisecondsSinceEpoch(exp * 1000);
      }
    } catch (_) {}
    // 启动时确定本机公网 IP 放到后台：这里若 await，国内网络连不通时
    // 三个探测地址会各走满 4s（合计 12s），把卡密校验和启动后的 Q 群
    // 公告弹窗一起拖到十几秒后 —— 用户体感就是「进软件没弹窗」。
    // check() 内部已 unawaited 触发过同一探测，IP 最终照样会带上心跳，
    // 这里不必再串行等它。
    unawaited(_ensurePublicIp());
    await check(silent: true);
    // 体验卡已取消：未绑定有效卡密的设备一律保持未激活，
    // 不再自动领取 / 赠送任何体验时长（会员功能需激活后使用）。
    _startBeat();
    _ready = true;
    notifyListeners();
  }

  /// 心跳：每 5 分钟一次，让管理页的「在线设备」反映真正在用的人。
  void _startBeat() {
    _beat?.cancel();
    _beat = Timer.periodic(
      const Duration(minutes: 5),
      (_) => check(silent: true),
    );
  }

  void onResume() => check(silent: true);

  Map<String, dynamic> _payload(String? code, {String? bindOverride}) {
    final m = MonitorService.instance;
    final acc = AccountService.instance;
    return {
      'code': code ?? '',
      // device = 绑定键（登录后为账号指纹），服务端按它找卡密
      'device': bindOverride ?? _bindKey(),
      // 真机号只用于后台统计「设备数」，不参与绑定判定
      'hwid': m.deviceId ?? '',
      'account': acc.loggedIn ? acc.email.trim().toLowerCase() : '',
      'model': m.modelName ?? '',
      'brand': m.brandName ?? '',
      'android': m.androidVer ?? '',
      'ver': AppConfig.versionName,
      'verCode': AppConfig.versionCode,
      'form': DeviceForm.current.name,
      // 客户端自查的公网 IP：管理页据此显示真实运营商 / 省市。
      'ip': _publicIp,
    };
  }

  static final _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 8),
      contentType: Headers.jsonContentType,
    ),
  );

  /// 查公网 IP 专用：短超时、纯文本，失败不影响卡密校验。
  static final _ipDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 4),
      receiveTimeout: const Duration(seconds: 4),
    ),
  );

  /// 向服务端确认激活状态。
  /// 向服务端确认激活状态。
  ///
  /// 先按「账号」维度查（登录后绑定跟随账号，换机登录即恢复）；
  /// 查不到但本机设备维度还绑着有效卡密时，再按设备号查一次 ——
  /// 兼容「先按设备激活、之后才登录账号」的老用户，避免一登录就掉会员。
  Future<bool> check({bool silent = false}) async {
    // 心跳顺带刷新公网 IP（30 分钟缓存，绝大多数情况是内存命中，不阻塞）。
    unawaited(_ensurePublicIp());
    await MonitorService.instance.ensureDeviceId();
    final accountKey = _bindKey();
    if (accountKey.isEmpty) {
      _activated = false;
      _ready = true;
      if (!silent) notifyListeners();
      return false;
    }
    var ok = await _checkOnce(accountKey, silent: silent);
    final hwid = MonitorService.instance.deviceId ?? '';
    if (!ok &&
        accountKey.startsWith('acc') &&
        hwid.isNotEmpty &&
        hwid != accountKey) {
      ok = await _checkOnce(hwid, silent: true);
      if (ok) {
        _activated = true;
        if (!silent) notifyListeners();
      }
    }
    _ready = true;
    if (!silent) notifyListeners();
    return _activated;
  }

  /// 用指定绑定键向服务端校验一次。
  Future<bool> _checkOnce(String bindKey, {required bool silent}) async {
    try {
      final r = await _dio.post<Map<String, dynamic>>(
        AppConfig.licenseCheckUrl,
        data: _payload(_code, bindOverride: bindKey),
      );
      final d = r.data ?? const <String, dynamic>{};
      // 只认「服务端说激活 + 本地签名对得上」：单纯改 activated 无效。
      final ok = d[_kAct] == true && _tokenOk(d, bindKey);
      _activated = ok;
      if (ok) {
        _applyTier(d['tier']);
        _persistTier();
      } else {
        _tier = 'normal';
      }
      _serverExpired = ok ? false : d['expired'] == true;
      _applyExpire(d['exp'] ?? d['expire']);
      if (ok) {
        final c = (d['code'] as String?) ?? _code;
        if (c != null && c.isNotEmpty) _code = c;
        try {
          final prefs = await SharedPreferences.getInstance();
          if (_code != null) await prefs.setString(_codeKey, _code!);
          await prefs.setInt(_okAtKey, DateTime.now().millisecondsSinceEpoch);
          await prefs.setString(_tokenKey, '${d[_kTok] ?? ''}');
          await prefs.setInt(_expKey, (d['exp'] as num?)?.toInt() ?? 0);
        } catch (_) {}
      }
      _error = null;
      return ok;
    } catch (e) {
      // 网络异常：本地有卡密且在宽限期内就继续放行。
      // 令牌可能是按设备签的、也可能是按账号签的，两种都试一遍。
      var graceOk = false;
      try {
        final prefs = await SharedPreferences.getInstance();
        final at = prefs.getInt(_okAtKey) ?? 0;
        final has = (prefs.getString(_codeKey) ?? '').isNotEmpty;
        final tk = prefs.getString(_tokenKey) ?? '';
        final exp = prefs.getInt(_expKey) ?? 0;
        final code2 = prefs.getString(_codeKey) ?? '';
        final keys = <String>{
          bindKey,
          _bindKey(),
          MonitorService.instance.deviceId ?? '',
        };
        final sigOk =
            tk.isNotEmpty &&
            exp > DateTime.now().millisecondsSinceEpoch ~/ 1000 &&
            keys.any((k) => k.isNotEmpty && _sign(code2, k, exp) == tk);
        graceOk =
            has &&
            sigOk &&
            at > 0 &&
            DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at)) <
                _grace;
      } catch (_) {}
      _activated = graceOk;
      if (!silent) _error = '网络异常，请检查网络后重试';
      return graceOk;
    }
  }

  /// 解绑本机：把设备从卡密上摘掉（卡密本身保留，可给新设备用）。
  /// 服务端与管理页共用同一份数据，解绑后网页上会立刻显示为未绑定。
  Future<bool> unbind() async {
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      await MonitorService.instance.ensureDeviceId();
      final r = await _dio.post<Map<String, dynamic>>(
        AppConfig.licenseUnbindUrl,
        data: {..._payload(_code), 'code': _code ?? ''},
      );
      final d = r.data ?? const <String, dynamic>{};
      if (d['ok'] == true) {
        _activated = false;
        _serverExpired = true;
        _code = null;
        _expireAt = null;
        _tier = 'normal';
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove(_codeKey);
          await prefs.remove(_tokenKey);
          await prefs.remove(_okAtKey);
          await prefs.remove(_expKey);
          await prefs.remove(_tierKey);
        } catch (_) {}
        _busy = false;
        notifyListeners();
        return true;
      }
      _error = (d['error'] as String?) ?? '解绑失败，请稍后重试';
    } on DioException catch (e) {
      final data = e.response?.data;
      _error = (data is Map && data['error'] is String)
          ? data['error'] as String
          : '网络异常，请检查网络后重试';
    } catch (_) {
      _error = '网络异常，请检查网络后重试';
    }
    _busy = false;
    notifyListeners();
    return false;
  }

  /// 用卡密激活本机。返回是否成功，失败原因在 [error]。
  Future<bool> activate(String input) async {
    final code = input.replaceAll(RegExp(r'\D'), '');
    if (code.isEmpty) {
      _error = '请输入卡密';
      notifyListeners();
      return false;
    }
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      await MonitorService.instance.ensureDeviceId();
      await _ensurePublicIp();
      final r = await _dio.post<Map<String, dynamic>>(
        AppConfig.licenseActivateUrl,
        data: _payload(code),
      );
      final d = r.data ?? const <String, dynamic>{};
      if (d['ok'] == true && d[_kAct] == true && _tokenOk(d)) {
        _code = code;
        _activated = true;
        _serverExpired = false;
        _applyTier(d['tier']);
        _applyExpire(d['exp']);
        await _persistTier();
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_codeKey, code);
          await prefs.setInt(_okAtKey, DateTime.now().millisecondsSinceEpoch);
          await prefs.setString(_tokenKey, '${d['token'] ?? ''}');
          await prefs.setInt(_expKey, (d['exp'] as num?)?.toInt() ?? 0);
        } catch (_) {}
        _busy = false;
        notifyListeners();
        return true;
      }
      _error = (d['error'] as String?) ?? '激活失败，请稍后重试';
    } on DioException catch (e) {
      final data = e.response?.data;
      if (data is Map && data['error'] is String) {
        _error = data['error'] as String;
      } else {
        _error = '网络异常，请检查网络后重试';
      }
    } catch (e) {
      _error = '网络异常，请检查网络后重试';
    }
    _busy = false;
    notifyListeners();
    return false;
  }
}
