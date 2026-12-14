import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../models/music_track.dart';
import 'cache_service.dart';

/// 歌曲缓存：在线播放时把音频落到本地，二次播放直接读文件。
///
/// 设计约束：
/// - **绝不阻塞播放**：只有「已缓存」才用本地文件；首次播放仍走在线流，
///   缓存下载在后台进行，失败静默（网络差 / 存储满都不影响听歌）。
/// - 落盘先写 `.part` 再改名，避免半截文件被当成完整缓存播放。
/// - 按【缓存上限】与【有效期】自动淘汰，空间不会无限增长。
class SongCache {
  SongCache._();

  static final SongCache instance = SongCache._();

  static const _dirName = 'song_cache';
  static const _partSuffix = '.part';

  /// 不做本地缓存的音源。
  ///
  /// 汽水（sd）以前有个隐蔽的大坑：服务端对部分曲目只回 30 秒试听，
  /// 那份「试听片段」有几百 KB，能过 64KB 的合法性检查，于是被当成完整
  /// 歌曲落盘 —— 之后哪怕取流逻辑全修好，播放器读的仍是这份残片，
  /// 表现就是「怎么改都只播一段」。汽水直连本来就快，直接不缓存。
  static const _noCacheSources = <String>{'sd', 'qs', 'qishui_car'};

  /// 残片判定下限：按时长反推最小体积（约 32kbps），比它小的必然是截断的。
  static int _minBytesFor(MusicTrack track) {
    final d = track.duration;
    if (d == null || d.inSeconds < 20) return 0;
    return d.inSeconds * 4000;
  }

  Directory? _dir;
  bool _evicting = false;

  Future<Directory?> _ensureDir() async {
    if (_dir != null) return _dir;
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}/$_dirName');
      if (!await dir.exists()) await dir.create(recursive: true);
      _dir = dir;
      return dir;
    } catch (e) {
      debugPrint('歌曲缓存目录不可用：$e');
      return null;
    }
  }

  /// 文件名：只用 uid 的安全字符，保证不同音源的同名歌不互相覆盖。
  String _prefixOf(MusicTrack track) {
    final raw = '${track.source}_${track.id}';
    final safe = raw.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return safe.length > 96 ? safe.substring(0, 96) : safe;
  }

  String _fileName(MusicTrack track, String url) =>
      '${_prefixOf(track)}${_extensionOf(url)}';

  /// 删除某首歌的全部缓存（缓存文件损坏导致播放失败时用）。
  Future<void> remove(MusicTrack track) async {
    try {
      final dir = await _ensureDir();
      if (dir == null) return;
      final prefix = _prefixOf(track);
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        if (!entity.uri.pathSegments.last.startsWith(prefix)) continue;
        try {
          await entity.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  String _extensionOf(String url) {
    try {
      final path = Uri.parse(url).path.toLowerCase();
      for (final ext in const ['.flac', '.m4a', '.aac', '.mp3', '.ogg', '.wav']) {
        if (path.endsWith(ext)) return ext;
      }
    } catch (_) {}
    return '.mp3';
  }

  /// 命中缓存返回本地文件路径（绝对路径），未命中返回 null。
  Future<String?> hitPath(MusicTrack track, {String url = ''}) async {
    if (_noCacheSources.contains(track.source)) return null;
    try {
      final dir = await _ensureDir();
      if (dir == null) return null;
      final days = await CacheService.songDays();
      final name = _fileName(track, url);
      final file = File('${dir.path}/$name');
      if (!await file.exists()) {
        // 没有 URL 时按常见后缀逐个探测（老缓存 / 后缀变化）。
        // 这里绝不能 list 整个目录：缓存上千首后，每次播放都扫目录会成为
        // 「偶发卡顿」的主要来源（起播前要等目录遍历完才 setUrl）。
        final prefix = name.substring(0, name.length - _extensionOf(url).length);
        for (final ext in const ['.mp3', '.flac', '.m4a', '.aac', '.ogg', '.wav']) {
          final guess = File('${dir.path}/$prefix$ext');
          if (!await guess.exists()) continue;
          final stat = await guess.stat();
          final age = DateTime.now().difference(stat.modified);
          if (age.inDays > days) {
            try {
              await guess.delete();
            } catch (_) {}
            return null;
          }
          if (_isTruncated(track, stat.size)) {
            try {
              await guess.delete();
            } catch (_) {}
            return null;
          }
          return guess.path;
        }
        return null;
      }
      final stat = await file.stat();
      if (DateTime.now().difference(stat.modified).inDays > days) {
        try {
          await file.delete();
        } catch (_) {}
        return null;
      }
      if (_isTruncated(track, stat.size)) {
        try {
          await file.delete();
        } catch (_) {}
        return null;
      }
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// 文件比「这首歌应有的最小体积」还小 → 视为试听片段 / 下载中断残片。
  bool _isTruncated(MusicTrack track, int size) {
    final need = _minBytesFor(track);
    if (need <= 0) return false;
    return size < need;
  }

  /// 是否已有缓存任务在跑：单并发，避免起播瞬间多首歌同时下载抢带宽。
  bool _downloading = false;

  static const MethodChannel _channel = MethodChannel(
    'com.miumusic.miu_music/native',
  );

  /// 当前是否在 WiFi（true/false），拿不到环境时返回 null（按「允许」处理）。
  Future<bool?> _onWifi() async {
    try {
      final type = await _channel
          .invokeMethod<String>('networkType')
          .timeout(const Duration(seconds: 2), onTimeout: () => null);
      if (type == null || type.isEmpty) return null;
      return type == 'wifi' || type == 'ethernet';
    } catch (_) {
      return null;
    }
  }

  /// 后台缓存一首歌；已缓存或正在下载则直接返回。
  ///
  /// [preload] 预取模式：由「下一首预加载」发起。此时当前歌已经稳定
  /// 播放了一段（调用方在起播 1.2 秒后才触发），不需要再等 6 秒，
  /// 直接开始落盘 —— 切歌时本地已有完整文件，连网络都不用等。
  Future<void> store(
    MusicTrack track,
    String url, {
    Map<String, String>? headers,
    bool preload = false,
  }) async {
    if (url.isEmpty || url.startsWith('file')) return;
    if (_noCacheSources.contains(track.source)) return;
    // 边听边存总开关：关掉后不再写新缓存，已有缓存仍可离线播放
    if (!await CacheService.listenEnabled()) return;
    // 仅 WiFi：明确在移动网络时才跳过（拿不到网络类型就照常缓存）
    if (await CacheService.listenWifiOnly()) {
      final wifi = await _onWifi();
      if (wifi == false) return;
    }
    // 单并发：正在缓存别的歌就先放弃这一首（下次播放还会再触发）
    if (_downloading) return;
    _downloading = true;
    try {
      // 起播后 6 秒再开始下载：刚出声时整首并发下载会把带宽抢走，
      // 弱网下表现为播放中途卡一下。预取模式由调用方保证时机，不再等。
      if (!preload) {
        await Future<void>.delayed(const Duration(seconds: 6));
      }
      final dir = await _ensureDir();
      if (dir == null) return;
      final name = _fileName(track, url);
      final target = File('${dir.path}/$name');
      final part = File('${dir.path}/$name$_partSuffix');
      if (await target.exists()) return;
      if (await part.exists()) return; // 正在下载
      await part.create(recursive: true);
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 120),
          headers: headers,
          followRedirects: true,
          maxRedirects: 5,
        ),
      );
      // 后台下载整首，不阻塞播放
      await dio.download(url, part.path);
      final size = await part.length();
      if (size < 64 * 1024) {
        // 太小基本是错误页 / 试听片段，不当作缓存
        await part.delete();
        return;
      }
      await part.rename(target.path);
      unawaited(_enforceLimit());
    } catch (e) {
      debugPrint('歌曲缓存失败：$e');
      try {
        final dir = await _ensureDir();
        final part = File('${dir?.path}/$_fileName(track, url)$_partSuffix');
        if (await part.exists()) await part.delete();
      } catch (_) {}
    } finally {
      _downloading = false;
    }
  }

  /// 超出上限 / 过期就按最久未访问淘汰。
  Future<void> _enforceLimit() async {
    if (_evicting) return;
    _evicting = true;
    try {
      final dir = await _ensureDir();
      if (dir == null) return;
      final limit = (await CacheService.songLimitMb()) * 1024 * 1024;
      final days = await CacheService.songDays();
      final entries = <MapEntry<File, FileStat>>[];
      var total = 0;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final stat = await entity.stat();
        if (entity.path.endsWith(_partSuffix)) {
          // 残留的半截文件（进程被杀）超过 1 天就清掉
          if (DateTime.now().difference(stat.modified).inHours > 24) {
            try {
              await entity.delete();
            } catch (_) {}
          }
          continue;
        }
        total += stat.size;
        entries.add(MapEntry(entity, stat));
      }
      final now = DateTime.now();
      entries.sort((a, b) => a.value.modified.compareTo(b.value.modified));
      for (final entry in entries) {
        final expired = now.difference(entry.value.modified).inDays > days;
        if (!expired && total <= limit) break;
        try {
          await entry.key.delete();
          total -= entry.value.size;
        } catch (_) {}
      }
    } catch (_) {
    } finally {
      _evicting = false;
    }
  }

  Future<int> totalSize() async {
    try {
      final dir = await _ensureDir();
      if (dir == null) return 0;
      var total = 0;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        try {
          total += await entity.length();
        } catch (_) {}
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  Future<void> clear() async {
    try {
      final dir = await _ensureDir();
      if (dir == null) return;
      await for (final entity in dir.list()) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 启动时清理一次过期缓存（不阻塞首帧）。
  Future<void> sweep() async {
    await _dropLegacyQishui();
    await _enforceLimit();
  }

  /// 一次性清掉历史遗留的汽水缓存（含被判为试听片段却没被识别的那些）。
  /// 这些文件是「只播一段」的元凶，留着只会继续被命中。
  Future<void> _dropLegacyQishui() async {
    try {
      final dir = await _ensureDir();
      if (dir == null) return;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.path.split('/').last;
        if (name.startsWith('sd_') ||
            name.startsWith('qs_') ||
            name.startsWith('qishui_car_')) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }
}
