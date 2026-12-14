import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_config.dart';
import 'http_service.dart';

/// 全版本一次性推送的批次记录键。
///
/// 服务端每开启一个新批次（pushOnce 递增），所有客户端——包括已经装在
/// 最新版本的设备——都会弹一次更新通知；弹过之后把批次号落盘，
/// 之后无论轮询多少次、重启多少次都不再重复弹。
const String kPushOncePrefKey = 'push_once_notified';

/// 读取本机已推送过的批次号（0 = 从未推送过）。
Future<int> readPushNotifiedBatch() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getInt(kPushOncePrefKey) ?? 0;
}

/// 记录已推送过的批次号。
Future<void> writePushNotifiedBatch(int batch) async {
  if (batch <= 0) return;
  final prefs = await SharedPreferences.getInstance();
  await prefs.setInt(kPushOncePrefKey, batch);
}

/// 「稍后」记录：批次号 / 暂缓到什么时候 / 同一批次点了几次。
const String kPushSnoozeBatchKey = 'push_snooze_batch';
const String kPushSnoozeUntilKey = 'push_snooze_until';
const String kPushSnoozeTimesKey = 'push_snooze_times';

Future<int> readPushSnoozeBatch() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getInt(kPushSnoozeBatchKey) ?? 0;
}

Future<int> readPushSnoozeUntil() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getInt(kPushSnoozeUntilKey) ?? 0;
}

Future<int> readPushSnoozeTimes(int batch) async {
  final prefs = await SharedPreferences.getInstance();
  if ((prefs.getInt(kPushSnoozeBatchKey) ?? 0) != batch) return 0;
  return prefs.getInt(kPushSnoozeTimesKey) ?? 0;
}

Future<void> writePushSnooze(int batch, int untilMs, int times) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setInt(kPushSnoozeBatchKey, batch);
  await prefs.setInt(kPushSnoozeUntilKey, untilMs);
  await prefs.setInt(kPushSnoozeTimesKey, times);
}

class UpdateInfo {
  const UpdateInfo({
    required this.versionCode,
    required this.versionName,
    required this.notes,
    this.url = '',
    this.force = false,
    this.minVersionCode = 0,
    this.notice = '',
    this.pushOnce = 0,
    this.deprecated = false,
  });

  final int versionCode;
  final String versionName;
  final List<String> notes;
  final String url;
  final bool force;

  /// 低于该 versionCode 的客户端已停用（禁止继续使用）。
  final int minVersionCode;

  /// 服务端附加的停用说明（可选）。
  final String notice;

  /// 全版本一次性推送批次号。
  ///
  /// 大于 0 时表示服务端向**所有版本**（含已装最新版的设备）广播一次
  /// 更新通知；客户端只对没见过的新批次弹一次，弹过即落屏不再重复。
  final int pushOnce;

  /// 服务端明确点名停用（/update.json 的 deprecated=true）。
  /// 这一位优先于「自愿更新」，是后台能远程停掉已发布旧版的唯一通道。
  final bool deprecated;

  /// 生效的停用线：未下发时按「最新版本以下全部停用」处理。
  int get effectiveMinVersion => minVersionCode > 0 ? minVersionCode : versionCode;

  /// 当前运行版本是否已被停用。
  ///
  /// 加了跳变保护：停用线与当前版本相差超过 [maxBlockJump] 时视为配置错误，
  /// 只提示不拦截，避免后台版本号填错把用户永久锁死。
  bool get blocked => isBlockedFor(AppConfig.versionCode);

  /// 指定版本号是否会被停用（便于测试与排查）。
  bool isBlockedFor(int current) {
    // 服务端点名停用：优先于「自愿更新」，否则后台下发再多次强更也拦不住旧包。
    // 仍要求停用线高于自身 build，避免停用线填低时把已升级的设备误锁。
    if (deprecated && current < effectiveMinVersion) return true;
    if (AppConfig.voluntaryUpdate) return false; // 手机版自愿更新：普通更新不停用
    if (current >= effectiveMinVersion) return false;
    if (effectiveMinVersion - current > maxBlockJump) return false;
    return true;
  }

  bool get hasNewer => versionCode > AppConfig.versionCode;

  UpdateInfo copyWith({
    int? minVersionCode,
    bool? force,
    String? notice,
    int? pushOnce,
    bool? deprecated,
  }) {
    return UpdateInfo(
      versionCode: versionCode,
      versionName: versionName,
      notes: notes,
      url: url,
      force: force ?? this.force,
      minVersionCode: minVersionCode ?? this.minVersionCode,
      notice: notice ?? this.notice,
      pushOnce: pushOnce ?? this.pushOnce,
      deprecated: deprecated ?? this.deprecated,
    );
  }

  /// 版本号最多允许跨越的量，超出即认为是服务端配置异常。
  static const int maxBlockJump = 100;

  /// 归一化版本号。
  ///
  /// 分 ABI 打包时 Flutter 会在 versionCode 上叠加 1000×ABI（arm64 = +2000，
  /// v7a = +1000），后台若照着安装包的号填（如 2024），与 Dart 侧的 24
  /// 相差过大，会导致「永远提示更新、装完还提示」。这里按 1000 取模还原。
  static int normalize(int raw) {
    if (raw >= 1000 && raw - AppConfig.versionCode > maxBlockJump) {
      final folded = raw % 1000;
      if (folded > 0) return folded;
    }
    return raw;
  }
}

/// 更新检测：读取远程发布页 / JSON，与本地 versionCode 比较。
///
/// 数据源：
///   1. 纯 JSON：{"versionCode":24,"versionName":"1.0.15","notes":[],"url":"",
///      "force":true,"minVersionCode":24}
///   2. 发布页 HTML：内嵌 `<script id="miu-update" type="application/json">…</script>`
class UpdateService {
  UpdateService(this.http);

  final HttpService http;

  /// 内置版本检测：不依赖任何网络，用于强制更新兜底。
  UpdateInfo? checkBuiltIn() {
    if (AppConfig.latestVersionCode <= AppConfig.versionCode) return null;
    return UpdateInfo(
      versionCode: AppConfig.latestVersionCode,
      versionName: AppConfig.latestVersionName,
      notes: AppConfig.latestNotes,
      // 断网 / 服务端不可达时用发布页兜底：一页列出四端安装包。
      url: AppConfig.releasePageUrl,
      force: !AppConfig.voluntaryUpdate,
      minVersionCode: AppConfig.minVersionCode,
    );
  }

  /// 综合远程与内置：取版本号更大的、停用线更高的那个。
  Future<UpdateInfo?> checkAny(String endpoint) async {
    final builtIn = checkBuiltIn();
    UpdateInfo? remote;
    try {
      remote = await check(endpoint);
    } catch (_) {}
    return merge(builtIn, remote);
  }

  /// 同时检查多个地址（内置固定源 + 用户自定义源），取最严格的结果。
  Future<UpdateInfo?> checkAll(Iterable<String> endpoints) async {
    UpdateInfo? result = checkBuiltIn();
    for (final endpoint in endpoints.toSet()) {
      if (endpoint.trim().isEmpty) continue;
      try {
        result = merge(result, await check(endpoint));
      } catch (_) {}
    }
    return result;
  }

  UpdateInfo? merge(UpdateInfo? a, UpdateInfo? b) {
    if (a == null) return b;
    if (b == null) return a;
    final newer = a.versionCode >= b.versionCode ? a : b;
    return newer.copyWith(
      minVersionCode: math.max(a.effectiveMinVersion, b.effectiveMinVersion),
      force: a.force || b.force,
      pushOnce: math.max(a.pushOnce, b.pushOnce),
      deprecated: a.deprecated || b.deprecated,
      // 公告文案：远程有就用远程的（内置版没有公告）
      notice: newer.notice.isNotEmpty
          ? newer.notice
          : (a.notice.isNotEmpty ? a.notice : b.notice),
    );
  }

  Future<UpdateInfo?> check(String endpoint) async {
    final url = endpoint.trim();
    if (url.isEmpty) return null;

    final text = await http.getText(
      url,
      headers: {
        'Cache-Control': 'no-cache',
        'User-Agent': 'QiYin/${AppConfig.versionName}',
      },
    );
    if (text.trim().isEmpty) return null;

    Map<String, dynamic>? data;
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) data = decoded.cast<String, dynamic>();
    } catch (_) {
      data = _fromHtml(text);
    }
    if (data == null) return null;

    final rawCode = _intOf(data['versionCode']);
    if (rawCode <= 0) return null;
    final code = UpdateInfo.normalize(rawCode);

    final notes = <String>[];
    final rawNotes = data['notes'];
    if (rawNotes is List) {
      for (final item in rawNotes) {
        if ('$item'.trim().isNotEmpty) notes.add('$item');
      }
    } else if (data['changelog'] != null) {
      notes.add('${data['changelog']}');
    }

    return UpdateInfo(
      versionCode: code,
      versionName: '${data['versionName'] ?? code}',
      notes: notes,
      url: '${data['url'] ?? ''}',
      force: _boolOf(data['force']) && !AppConfig.voluntaryUpdate,
      minVersionCode: UpdateInfo.normalize(
        _intOf(
          data['minVersionCode'] ?? data['deprecatedBelow'] ?? data['minVersion'],
        ),
      ),
      notice: '${data['notice'] ?? ''}',
      pushOnce: _intOf(data['pushOnce']),
      deprecated: _boolOf(data['deprecated']),
    );
  }

  int _intOf(Object? raw) {
    if (raw is num) return raw.toInt();
    return int.tryParse('${raw ?? ''}') ?? 0;
  }

  bool _boolOf(Object? raw) {
    if (raw is bool) return raw;
    final text = '${raw ?? ''}'.trim().toLowerCase();
    return text == 'true' || text == '1' || text == 'yes';
  }

  Map<String, dynamic>? _fromHtml(String html) {
    final match = RegExp(
      r'''<script[^>]*id=["']miu-update["'][^>]*>([\s\S]*?)</script>''',
      caseSensitive: false,
    ).firstMatch(html);
    if (match == null) return null;
    try {
      final decoded = jsonDecode(match.group(1) ?? '');
      if (decoded is Map) return decoded.cast<String, dynamic>();
    } catch (_) {}
    return null;
  }
}
