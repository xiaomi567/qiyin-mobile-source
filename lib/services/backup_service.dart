import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_sheet.dart';
import '../models/music_track.dart';
import 'library_store.dart';
import 'settings_store.dart';

/// 数据备份与恢复：
///
/// - **自动备份**：每天一次，把音乐库（收藏/最近播放/歌单）+ 设置写入
///   `backups/auto/miu_auto_YYYYMMDD.json`；超过 7 天的自动清理；
/// - **启动兜底恢复**：当 SharedPreferences 里音乐库三个键全部缺失
///   （表现为「打开软件音乐库信息自动消除」）时，自动用最近的自动备份恢复；
/// - **导出 / 导入**：导出一个完整快照 JSON（可分享到微信/QQ/网盘），
///   导入时逐字段校验，坏字段跳过，不会连累好数据。
class BackupService {
  BackupService._();

  static final BackupService instance = BackupService._();

  static const String _magic = 'miu_music_backup';
  static const String _lastAutoKey = 'backup.lastAuto';
  static const String _lastManualDirKey = 'backup.lastManualDir';
  static const int _keepDays = 7;

  Directory? _autoDir;
  Directory? _manualRoot;
  bool _ready = false;

  bool get ready => _ready;
  DateTime? _lastAutoAt;
  String? _lastManualDir;

  /// 最近一次「立即备份」生成的文件夹：「导入恢复」时文件选择器直接跳到这里。
  String? get lastManualDir => _lastManualDir;

  Future<void> init() async {
    if (_ready) return;
    try {
      final base = await getApplicationSupportDirectory();
      _autoDir = Directory('${base.path}/backups/auto');
      if (!await _autoDir!.exists()) {
        await _autoDir!.create(recursive: true);
      }
      // 手动备份写到外部可见目录：文件管理器能直接打开这个文件夹，
      // 每次备份新建一个 backup_时间戳 子目录；无外部存储时回退到应用目录。
      var manualRoot = Directory('${base.path}/backups/manual');
      try {
        final ext = await getExternalStorageDirectory();
        if (ext != null) {
          manualRoot = Directory('${ext.path}/backups/manual');
        }
      } catch (_) {}
      _manualRoot = manualRoot;
      if (!await manualRoot.exists()) {
        await manualRoot.create(recursive: true);
      }
      _ready = true;
      final prefs = await SharedPreferences.getInstance();
      final last = prefs.getString(_lastAutoKey);
      if (last != null) _lastAutoAt = DateTime.tryParse(last);
      final lastDir = prefs.getString(_lastManualDirKey);
      if (lastDir != null && lastDir.isNotEmpty) {
        _lastManualDir = lastDir;
      }
    } catch (e) {
      debugPrint('BackupService init failed: $e');
    }
  }

  DateTime? get lastAutoBackupAt => _lastAutoAt;

  /// 音源插件快照：所有 `plugins.*` 偏好项（音源顺序、启停、内置源覆盖地址、
  /// 自定义导入源索引）+ 被禁用的音源清单文件。
  /// 换机 / 重装后恢复这份数据，导入过的落雪源、MusicFree 源不用重新导一遍。
  Future<Map<String, dynamic>> pluginSnapshot() async {
    final out = <String, dynamic>{};
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final k in prefs.getKeys()) {
        if (!k.startsWith('plugins.')) continue;
        final v = prefs.get(k);
        if (v is String || v is bool || v is int || v is double) {
          out[k] = v;
        } else if (v is List) {
          out[k] = v.map((e) => '$e').toList();
        } else if (v != null) {
          out[k] = '$v';
        }
      }
    } catch (e) {
      debugPrint('收集音源插件配置失败：$e');
    }
    try {
      final dir = await getApplicationSupportDirectory();
      final f = File('${dir.path}/miu_plugins_disabled.json');
      if (await f.exists()) {
        out['__file.miu_plugins_disabled'] = await f.readAsString();
      }
    } catch (_) {}
    return out;
  }

  Future<Map<String, dynamic>> snapshot(
    LibraryStore library,
    SettingsStore settings, {
    String type = 'manual',
  }) async {
    // 云盘 / 网盘歌单、登录后的汽水歌单：导入后都在 library.sheets 里，
    // 这里再单独归一份，恢复时即使旧备份缺字段也能并回来。
    final cloudSheets = <Map<String, dynamic>>[];
    final qishuiSheets = <Map<String, dynamic>>[];
    for (final sheet in library.sheets) {
      final src = sheet.source.toLowerCase();
      final isCloud = src.contains('cloud') ||
          src == 'quark' ||
          src == 'pan123' ||
          sheet.tracks.any((t) => t.source == 'cloud');
      final isQishui = src.startsWith('sd') ||
          src.contains('qishui') ||
          sheet.tracks.any((t) => t.source.startsWith('sd'));
      if (isCloud) {
        cloudSheets.add(sheet.toJson());
      } else if (isQishui) {
        qishuiSheets.add(sheet.toJson());
      }
    }
    return {
      'magic': _magic,
      'type': type,
      'createdAt': DateTime.now().toIso8601String(),
      'library': {
        'favorites': library.favorites.map((e) => e.toJson()).toList(),
        'recent': library.recent.map((e) => e.toJson()).toList(),
        'sheets': library.sheets.map((e) => e.toJson()).toList(),
      },
      'extraSheets': {
        'cloud': cloudSheets,
        'qishui': qishuiSheets,
      },
      'settings': settings.toJson(),
      // 听歌统计（榜单口径的本地底稿）：换机后今日/累计时长不归零
      'listen': await _listenSnapshot(),
      'plugins': await pluginSnapshot(),
    };
  }

  /// 听歌统计快照：ListenTime 把「今天已听秒数」按天存在偏好里，
  /// 备份它才能在换机后继续累计榜单数据。
  Future<Map<String, dynamic>> _listenSnapshot() async {
    try {
      final p = await SharedPreferences.getInstance();
      return {
        'today': p.getString('listen.time.today.v1') ?? '',
      };
    } catch (_) {
      return const <String, dynamic>{};
    }
  }

  Future<void> _applyListen(dynamic raw) async {
    if (raw is! Map) return;
    try {
      final p = await SharedPreferences.getInstance();
      final today = '${raw['today'] ?? ''}';
      if (today.isNotEmpty) {
        await p.setString('listen.time.today.v1', today);
      }
    } catch (_) {}
  }

  /// 生成导出文件（应用私有目录，通过系统分享发送）。
  Future<File?> exportSnapshot(
    LibraryStore library,
    SettingsStore settings,
  ) async {
    try {
      // 小米 / HyperOS 上从私有 files 目录分享常因 FileProvider 未配置而失败，
      // 改写到缓存目录（系统默认 FileProvider 覆盖的路径）。
      Directory base;
      try {
        base = await getTemporaryDirectory();
      } catch (_) {
        base = await getApplicationSupportDirectory();
      }
      final now = DateTime.now();
      final name = 'miu_backup_${now.year}${_pad(now.month)}${_pad(now.day)}_'
          '${_pad(now.hour)}${_pad(now.minute)}${_pad(now.second)}.json';
      final file = File('${base.path}/$name');
      await file.writeAsString(
        const JsonEncoder.withIndent('  ')
            .convert(await snapshot(library, settings)),
      );
      return file;
    } catch (e) {
      debugPrint('导出备份失败：$e');
      return null;
    }
  }

  /// 读取并校验一个备份文件；不合法时返回 null。
  Future<Map<String, dynamic>?> readSnapshotFile(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      final data = jsonDecode(await file.readAsString());
      if (data is! Map) return null;
      if (data['magic'] != _magic) return null;
      final lib = data['library'];
      if (lib is! Map) return null;
      return data.cast<String, dynamic>();
    } catch (e) {
      debugPrint('读取备份文件失败：$e');
      return null;
    }
  }

  /// 应用快照到内存 + 持久层。返回是否至少恢复了一个列表。
  Future<bool> applySnapshot(
    Map<String, dynamic> data,
    LibraryStore library,
    SettingsStore settings,
  ) async {
    var restored = false;
    try {
      final lib = data['library'] as Map;
      List<MusicTrack> tracks(String key) {
        final raw = lib[key];
        if (raw is! List) return const [];
        final result = <MusicTrack>[];
        for (final item in raw) {
          if (item is! Map) continue;
          try {
            result.add(MusicTrack.fromJson(item.cast<String, dynamic>()));
          } catch (_) {}
        }
        return result;
      }

      List<MusicSheet> sheets() {
        final raw = lib['sheets'];
        final result = <MusicSheet>[];
        final seen = <String>{};
        void add(dynamic item) {
          if (item is! Map) return;
          try {
            final sheet = MusicSheet.fromJson(item.cast<String, dynamic>());
            if (seen.add(sheet.id)) result.add(sheet);
          } catch (_) {}
        }

        if (raw is List) raw.forEach(add);
        // 云盘 / 网盘 / 汽水账号歌单：独立字段里的补回来（去重）
        final extra = data['extraSheets'];
        if (extra is Map) {
          for (final key in const ['cloud', 'qishui']) {
            final list = extra[key];
            if (list is List) list.forEach(add);
          }
        }
        return result;
      }

      await library.replaceAll(
        favorites: tracks('favorites'),
        recent: tracks('recent'),
        sheets: sheets(),
      );
      // 只有真的恢复出数据才算成功，避免空备份触发「已恢复」提示
      restored = library.favorites.isNotEmpty ||
          library.recent.isNotEmpty ||
          library.sheets.isNotEmpty;
    } catch (e) {
      debugPrint('恢复音乐库失败：$e');
    }
    try {
      final st = data['settings'];
      if (st is Map) {
        await settings.applyJson(st.cast<String, dynamic>());
      }
    } catch (e) {
      debugPrint('恢复设置失败：$e');
    }
    await _applyListen(data['listen']);
    await _applyPlugins(data['plugins']);
    return restored;
  }

  /// 恢复音源插件配置（`plugins.*` 偏好项 + 禁用清单文件）。
  Future<void> _applyPlugins(dynamic raw) async {
    if (raw is! Map) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final entry in raw.entries) {
        final k = '${entry.key}';
        final v = entry.value;
        if (k == '__file.miu_plugins_disabled') {
          try {
            final dir = await getApplicationSupportDirectory();
            await File('${dir.path}/miu_plugins_disabled.json')
                .writeAsString('$v');
          } catch (_) {}
          continue;
        }
        if (!k.startsWith('plugins.')) continue;
        if (v is String) {
          await prefs.setString(k, v);
        } else if (v is bool) {
          await prefs.setBool(k, v);
        } else if (v is int) {
          await prefs.setInt(k, v);
        } else if (v is double) {
          await prefs.setDouble(k, v);
        } else if (v is List) {
          await prefs.setStringList(k, v.map((e) => '$e').toList());
        }
      }
    } catch (e) {
      debugPrint('恢复音源插件失败：$e');
    }
  }

  /// 手动「立即备份」：每次生成一个**新文件夹**
  /// （backups/manual/backup_YYYYMMDD_HHMMSS/miu_backup_….json），
  /// 文件管理器可直接打开；「导入恢复」会自动跳到这里。
  Future<File?> manualBackupNow(
    LibraryStore library,
    SettingsStore settings,
  ) async {
    final root = _manualRoot;
    if (!_ready || root == null) return null;
    try {
      final now = DateTime.now();
      final stamp = '${now.year}${_pad(now.month)}${_pad(now.day)}_'
          '${_pad(now.hour)}${_pad(now.minute)}${_pad(now.second)}';
      final folder = Directory('${root.path}/backup_$stamp');
      await folder.create(recursive: true);
      final file = File('${folder.path}/miu_backup_$stamp.json');
      await file.writeAsString(
        const JsonEncoder.withIndent('  ')
            .convert(await snapshot(library, settings, type: 'manual')),
      );
      // 文件已经写成功：后面的记录时间戳 / 清理旧文件即使失败，
      // 也必须返回这个文件，否则界面会出现「文件已生成但提示失败」。
      _lastManualDir = folder.path;
      _lastAutoAt = now;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_lastAutoKey, now.toIso8601String());
        await prefs.setString(_lastManualDirKey, folder.path);
      } catch (_) {}
      try {
        await cleanOldAutoBackups();
      } catch (_) {}
      return file;
    } catch (e) {
      debugPrint('手动备份失败：$e');
      return null;
    }
  }

  /// 关键变更（导入歌单等）后立即落一份「当天」备份，覆盖同名文件，
  /// 不会像手动备份那样每次多一个文件。返回是否写成功。
  Future<bool> backupNowIfChanged(
    LibraryStore library,
    SettingsStore settings,
  ) async {
    if (!_ready || _autoDir == null) return false;
    try {
      final now = DateTime.now();
      final name = 'miu_auto_${now.year}${_pad(now.month)}${_pad(now.day)}.json';
      await File('${_autoDir!.path}/$name').writeAsString(
        jsonEncode(await snapshot(library, settings, type: 'auto')),
      );
      _lastAutoAt = now;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_lastAutoKey, now.toIso8601String());
      } catch (_) {}
      return true;
    } catch (e) {
      debugPrint('导入后备份失败：$e');
      return false;
    }
  }

  /// 自动备份（每天至多一次）。返回是否产生了新备份。
  Future<bool> runAutoBackup(
    LibraryStore library,
    SettingsStore settings,
  ) async {
    if (!_ready || _autoDir == null) return false;
    final now = DateTime.now();
    if (_lastAutoAt != null &&
        _lastAutoAt!.year == now.year &&
        _lastAutoAt!.month == now.month &&
        _lastAutoAt!.day == now.day) {
      return false;
    }
    try {
      final name = 'miu_auto_${now.year}${_pad(now.month)}${_pad(now.day)}.json';
      final file = File('${_autoDir!.path}/$name');
      await file.writeAsString(
        jsonEncode(await snapshot(library, settings, type: 'auto')),
      );
      _lastAutoAt = now;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_lastAutoKey, now.toIso8601String());
      await cleanOldAutoBackups();
      return true;
    } catch (e) {
      debugPrint('自动备份失败：$e');
      return false;
    }
  }

  Future<void> cleanOldAutoBackups({int keepDays = _keepDays}) async {
    final cutoff =
        DateTime.now().subtract(Duration(days: keepDays)).millisecondsSinceEpoch;
    if (_autoDir != null) {
      try {
        await for (final entity in _autoDir!.list()) {
          if (entity is! File) continue;
          try {
            final stat = await entity.stat();
            if (stat.modified.millisecondsSinceEpoch < cutoff) {
              await entity.delete();
            }
          } catch (_) {}
        }
      } catch (e) {
        debugPrint('清理旧备份失败：$e');
      }
    }
    // 手动备份的文件夹同样按保留期清理，避免无限增长
    final root = _manualRoot;
    if (root != null) {
      try {
        final dirs = await root
            .list()
            .where((e) => e is Directory)
            .cast<Directory>()
            .toList();
        for (final dir in dirs) {
          try {
            final stat = await dir.stat();
            if (stat.modified.millisecondsSinceEpoch < cutoff) {
              await dir.delete(recursive: true);
            }
          } catch (_) {}
        }
      } catch (e) {
        debugPrint('清理手动备份文件夹失败：$e');
      }
    }
  }

  /// 备份列表（新的在前）：自动备份目录 + 手动备份的每个文件夹。
  Future<List<File>> autoBackups() async {
    final files = <File>[];
    try {
      if (_autoDir != null && await _autoDir!.exists()) {
        files.addAll(
          await _autoDir!
              .list()
              .where((e) => e is File && e.path.endsWith('.json'))
              .cast<File>()
              .toList(),
        );
      }
    } catch (_) {}
    final root = _manualRoot;
    if (root != null) {
      try {
        final dirs = await root
            .list()
            .where((e) => e is Directory)
            .cast<Directory>()
            .toList();
        for (final dir in dirs) {
          try {
            files.addAll(
              await dir
                  .list()
                  .where((f) => f is File && f.path.endsWith('.json'))
                  .cast<File>()
                  .toList(),
            );
          } catch (_) {}
        }
      } catch (_) {}
    }
    files.sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  /// 启动兜底：prefs 音乐库键全部缺失（loadedFromStorage=false）时，
  /// 用最近一份自动备份恢复。返回是否恢复了数据。
  Future<bool> restoreLatestAutoIfEmpty(
    LibraryStore library,
    SettingsStore settings,
  ) async {
    if (!_ready) return false;
    if (library.loadedFromStorage) return false;
    final files = await autoBackups();
    if (files.isEmpty) return false;
    for (final file in files) {
      final data = await readSnapshotFile(file.path);
      if (data == null) continue;
      final ok = await applySnapshot(data, library, settings);
      if (ok) {
        debugPrint('已从自动备份恢复：${file.path}');
        return true;
      }
    }
    return false;
  }

  /// 启动时如果最新自动备份里的数据比本地更多，就直接用它恢复。
  /// （用户要求：自动备份好的文件，重新打开软件时应加载最新的那份）
  Future<bool> restoreLatestIfHasMore(
    LibraryStore library,
    SettingsStore settings,
  ) async {
    if (!_ready) return false;
    final files = await autoBackups();
    if (files.isEmpty) return false;
    final data = await readSnapshotFile(files.first.path);
    if (data == null) return false;
    final lib = data['library'];
    if (lib is! Map) return false;
    final fav = (lib['favorites'] is List)
        ? (lib['favorites'] as List).length
        : 0;
    final sheets =
        (lib['sheets'] is List) ? (lib['sheets'] as List).length : 0;
    final current = library.favorites.length + library.sheets.length;
    if (fav + sheets <= current) return false;
    debugPrint('自动恢复最新备份：$fav 收藏 / $sheets 歌单');
    return applySnapshot(data, library, settings);
  }

  Future<void> deleteAutoBackup(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  String _pad(int n) => n.toString().padLeft(2, '0');
}
