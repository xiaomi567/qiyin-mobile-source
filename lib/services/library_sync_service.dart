import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_config.dart';
import '../models/music_sheet.dart';
import '../models/music_track.dart';
import 'library_store.dart';
import 'license_service.dart';

/// 跨设备音乐库同步（收藏 / 歌单）。
///
/// 【1.51 平板：歌单与收藏按设备隔离 —— 已停用跨设备同步】
/// 以前手机端收藏/歌单一变就推到服务端，车机 / 平板启动后自动拉取并合并，
/// 于是「手机上的歌单在平板上也看得到」。按 1.51 需求改为设备隔离：
/// 每台设备只保留自己本机的歌单与收藏，不再把云端（其他设备）的内容
/// 拉取合并进本机，也不再把本机内容推给别的设备。
///
/// 歌单「最新进度」改为按需加载：不再进 App 就同步全部，
/// 只有点进对应歌单详情页时才从音源平台刷新最新曲目（见 SheetPage._autoRefresh）。
///
/// 实现方式：[deviceIsolated] 总开关让 [start]/[pull]/[push] 全部短路，
/// 三个调用点（main 启动、音乐库页、汽水页）无需改动即自动变成 no-op，
/// 改动集中、零重启、可随时回滚（改成 false 即恢复旧的跨设备同步）。
class LibrarySyncService {
  LibrarySyncService._();
  static final LibrarySyncService instance = LibrarySyncService._();

  /// 歌单 / 收藏按设备隔离：true = 完全关闭跨设备 pull/push。
  static const bool deviceIsolated = true;

  static const _keyPref = 'sync.key';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 10),
      contentType: Headers.jsonContentType,
    ),
  );

  bool _started = false;
  bool _bound = false;
  bool _pulling = false;
  Timer? _timer;
  Timer? _pushDebounce;
  String _key = '';
  DateTime? _lastSync;
  String? _error;

  /// 正在把远端数据写进本地：此时忽略本地变更事件，避免「拉取→推送」死循环。
  bool _applying = false;

  String get key => _key;
  DateTime? get lastSync => _lastSync;
  String? get error => _error;
  bool get active => _key.isNotEmpty;

  /// 自定义同步码（留空则跟随卡密）。
  Future<void> setCustomKey(String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = value.trim();
      if (v.isEmpty) {
        await prefs.remove(_keyPref);
      } else {
        await prefs.setString(_keyPref, v);
      }
    } catch (_) {}
    _key = await _resolveKey();
    if (_key.isNotEmpty) unawaited(syncNow());
  }

  /// 汽水（sd / qishui）歌单不参与跨设备同步。
  static bool _isQishuiSheet(MusicSheet s) {
    final src = s.source.toLowerCase();
    if (src.startsWith('sd') || src.contains('qishui')) return true;
    return s.tracks.any((t) => t.source.startsWith('sd'));
  }

  Future<String> _resolveKey() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final custom = (prefs.getString(_keyPref) ?? '').trim();
      if (custom.isNotEmpty) return custom;
    } catch (_) {}
    return (LicenseService.instance.code ?? '').trim();
  }

  /// 启动：解析同步码 → 拉一次 → 开始定时拉 + 本地变更自动推。
  ///
  /// 卡密可能在 App 启动之后才激活（先装后用卡），所以这里挂上
  /// LicenseService 的监听：一旦拿到卡密就立刻绑定并同步一次，
  /// 否则「激活后仍不同步」要等下一次冷启动。
  Future<void> start() async {
    if (deviceIsolated) return; // 设备隔离：启动不拉云端，避免同步进其他设备的歌单/收藏
    if (_started) return;
    _started = true;
    LicenseService.instance.addListener(_onLicenseChanged);
    _key = await _resolveKey();
    if (_key.isEmpty) return;
    _bind();
    await pull();
  }

  /// 卡密变化（激活 / 换码 / 退出）：重新绑定并立即双向同步。
  void _onLicenseChanged() {
    unawaited(_rebind());
  }

  Future<void> _rebind() async {
    final k = await _resolveKey();
    if (k.isEmpty) return;
    if (k == _key && _bound) return;
    _key = k;
    _bind();
    await syncNow();
  }

  /// 挂上「本地库变更 → 防抖推送」与定时拉取（只挂一次）。
  void _bind() {
    if (_bound) return;
    final lib = LibraryStore.current;
    if (lib == null) {
      // 存储层还没就绪：稍后重试一次，避免错过监听。
      Timer(const Duration(seconds: 3), () {
        if (_bound) return;
        _bind();
        unawaited(pull());
      });
      return;
    }
    _bound = true;
    lib.addListener(_onLibraryChanged);
    _timer?.cancel();
    // 3 分钟一轮：手机改完歌单，车机最迟 3 分钟内自动出现。
    _timer = Timer.periodic(
      const Duration(minutes: 3),
      (_) => unawaited(pull()),
    );
  }

  void _onLibraryChanged() {
    if (_applying) return;
    _pushDebounce?.cancel();
    _pushDebounce = Timer(const Duration(seconds: 2), () => unawaited(push()));
  }

  /// 拉取远端并合并进本地。
  Future<bool> pull() async {
    if (deviceIsolated) return false; // 设备隔离：不拉取其他设备的歌单/收藏
    if (_key.isEmpty || _pulling) return false;
    _pulling = true;
    try {
      final r = await _dio.post<Map<String, dynamic>>(
        AppConfig.libPullUrl,
        data: {'key': _key},
      );
      final d = r.data ?? const <String, dynamic>{};
      if (d['ok'] != true) return false;
      final favs = <MusicTrack>[];
      final rawFav = d['favorites'];
      if (rawFav is List) {
        for (final e in rawFav) {
          if (e is Map) {
            try {
              favs.add(MusicTrack.fromJson(e.cast<String, dynamic>()));
            } catch (_) {}
          }
        }
      }
      final sheets = <MusicSheet>[];
      final rawSheets = d['sheets'];
      if (rawSheets is List) {
        for (final e in rawSheets) {
          if (e is Map) {
            try {
              final sheet = MusicSheet.fromJson(e.cast<String, dynamic>());
              if (_isQishuiSheet(sheet)) continue; // 汽水歌单按设备隔离
              sheets.add(sheet);
            } catch (_) {}
          }
        }
      }
      _applying = true;
      final merged =
          await LibraryStore.current?.mergeRemote(
            favorites: favs,
            sheets: sheets,
          ) ??
          false;
      _applying = false;
      _lastSync = DateTime.now();
      _error = null;
      // 本地有而远端没有的内容（比如车机上也收藏过），合并后回推一次。
      if (merged) unawaited(push());
      return true;
    } catch (e) {
      _error = '$e';
      debugPrint('音乐库同步失败(pull)：$e');
      return false;
    } finally {
      _pulling = false;
    }
  }

  /// 把本地收藏 / 歌单推给服务端。
  Future<bool> push() async {
    if (deviceIsolated) return false; // 设备隔离：不把本机歌单/收藏推给其他设备
    if (_key.isEmpty) return false;
    final lib = LibraryStore.current;
    if (lib == null) return false;
    try {
      await _dio.post<Map<String, dynamic>>(
        AppConfig.libPushUrl,
        data: {
          'key': _key,
          'favorites': lib.favorites.map((e) => e.toJson()).toList(),
          // 本机删过的收藏：服务端是「并集」合并，不带这个就永远删不掉，
          // 下次 pull 会把它们原样补回来（重启后收藏复位）。
          'removedFavorites': lib.removedFavoriteKeys,
          // 汽水歌单不同步：它跟着「这台设备自己的汽水账号」走，
          // 推到云端会让另一台设备凭空多出别人的歌单。
          'sheets': lib.sheets
              .where((e) => !_isQishuiSheet(e))
              .map((e) => e.toJson())
              .toList(),
        },
      );
      _lastSync = DateTime.now();
      _error = null;
      return true;
    } catch (e) {
      _error = '$e';
      debugPrint('音乐库同步失败(push)：$e');
      return false;
    }
  }

  Future<void> syncNow() async {
    await pull();
    await push();
  }
}
