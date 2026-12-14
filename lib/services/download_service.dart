import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../models/music_track.dart';
import '../plugins/plugin_manager.dart';
import 'download_settings.dart';
import 'guazi_api.dart';
import 'local_music_service.dart';
import 'lyric_service.dart';
import 'tag_writer.dart';

/// 下载状态。
enum DownloadState { queued, running, done, failed }

/// 一条下载任务。UI 直接监听 [DownloadService] 的变更。
class DownloadTask {
  DownloadTask({required this.track, required this.quality});

  final MusicTrack track;
  final String quality;

  DownloadState state = DownloadState.queued;

  /// 0~1，未知总量时为 0。
  double progress = 0;

  /// 已下载字节 / 总字节（-1 = 未知）。
  int received = 0;
  int total = -1;

  String? path;
  String? error;

  String get key => '${track.uid}|$quality';
  bool get busy => state == DownloadState.queued || state == DownloadState.running;
}

/// 歌曲下载：全平台（任意音源）+ 全音质（标准 / 高品 / 无损 / Hi-Res）。
///
/// 落盘位置优先用公共音乐目录（`/storage/emulated/0/Music/栖音音乐`），
/// 没有写权限时回落到 App 私有目录；两种情况都会把目录交给
/// [LocalMusicService.scanDirectory] 合并进本地音乐，实现「下载完就能播」。
class DownloadService extends ChangeNotifier {
  DownloadService._();

  static final DownloadService instance = DownloadService._();

  static const MethodChannel _native =
      MethodChannel('com.miumusic.miu_music/native');

  static const List<String> qualities = <String>['128k', '320k', 'flac', 'hires'];

  final Map<String, DownloadTask> _tasks = <String, DownloadTask>{};
  final Dio _dio = Dio();

  /// 索引：key(uid|quality) -> 已完成任务信息。启动时从磁盘回读。
  final Map<String, Map<String, dynamic>> _index = <String, Map<String, dynamic>>{};
  bool _indexLoaded = false;

  Iterable<DownloadTask> get tasks => _tasks.values;

  DownloadTask? taskOf(MusicTrack track, String quality) =>
      _tasks['${track.uid}|$quality'];

  bool isDownloaded(MusicTrack track, String quality) {
    final key = '${track.uid}|$quality';
    if (_tasks[key]?.state == DownloadState.done) return true;
    final m = _index[key];
    if (m == null) return false;
    // 索引只代表「下过」，文件可能已被用户删掉（本地音乐 / 文件管理器都会）。
    // 不校验就会出现「删了还显示已下载、点了也下不动」。
    final file = '${m['file'] ?? ''}';
    if (file.isEmpty) return false;
    if (!File(file).existsSync()) {
      _index.remove(key);
      _tasks.remove(key);
      unawaited(_saveIndex());
      return false;
    }
    return true;
  }

  /// 已解析到的真实文件大小（字节），没解析过返回 null。
  /// 已下载的曲目直接读磁盘上的真实字节数——这才是「下载下来到底多大」。
  int? knownSize(MusicTrack track, String quality) {
    final key = '${track.uid}|$quality';
    final done = _index[key];
    if (done != null) {
      final size = (done['size'] as num?)?.toInt() ?? 0;
      if (size > 0) return size;
      final f = '${done['file'] ?? ''}';
      try {
        final len = File(f).lengthSync();
        if (len > 0) return len;
      } catch (_) {}
    }
    return _sizeCache[key];
  }

  final Map<String, int> _sizeCache = <String, int>{};

  /// 是否是「内置汽水源」曲目（内置小Q / 栖音汽水 / 车机汽水）。
  /// 这类曲目的下载大小走 PC 端真实文件元数据，取流严格按选中档位走，
  /// 不再经过取流链的向下回落（回落会让五档拿到同一条直链）。
  /// 「这首歌是否由栖音自营源产出」的判定函数（由 PluginManager 注入）。
  ///
  /// 外部汽水插件的 source 也叫 `sd`，只看字符串会把它的下载送进
  /// 栖音 /lx 通道：拿到别的歌、档位名套成录音室/超清全景声。
  static bool Function(MusicTrack track)? ownJudge;

  /// 是否是「栖音自营的汽水」曲目。
  ///
  /// 由注入的 [ownJudge]（[PluginManager.isOwnQishuiTrack]）判定：它已经
  /// 同时约束了「栖音自营」和「汽水平台」，不依赖裸 source 字符串——
  /// 导入的栖音汽水（source=customN）和内置 sd 都算，外部汽水插件不算。
  static bool _isOwnQishui(MusicTrack track) =>
      ownJudge?.call(track) ?? false;

  static bool isQishuiSource(String source) {
    final s = source.split(':').last.trim().toLowerCase();
    if (s.isEmpty) return false;
    return s == 'sd' ||
        s.startsWith('sd') ||
        s == 'qs' ||
        s.startsWith('qs') ||
        s == 'qishui_car';
  }

  /// 服务端（PC 端）一次性给全五档真实字节数，直接写进体积缓存。
  /// 旧逻辑逐档 `Range: bytes=0-1` 探测时，各档常被回落链换成同一条直链，
  /// Content-Range 相同 → 五档显示成一个大小；这里从根上避开。
  void primeSizes(MusicTrack track, Map<String, int> sizes) {
    var changed = false;
    sizes.forEach((q, bytes) {
      if (bytes <= 0) return;
      final key = '${track.uid}|$q';
      if (_sizeCache[key] != bytes) {
        _sizeCache[key] = bytes;
        changed = true;
      }
    });
    if (changed) notifyListeners();
  }

  /// 解析出的直链缓存（key -> url）。面板解析大小用的直链要和真正下载用的
  /// 完全同一条，否则服务端轮询不同镜像，会出现「面板写 46 MB、下下来 62 MB」。
  final Map<String, String> _urlCache = <String, String>{};
  final Map<String, DateTime> _urlAt = <String, DateTime>{};
  static const Duration _urlTtl = Duration(minutes: 5);

  /// 拿一条可下载直链：优先用刚解析过的那条（保证大小一致）。
  Future<String> _urlFor(
    MusicTrack track,
    String quality,
    PluginManager manager,
  ) async {
    final key = '${track.uid}|$quality';
    final at = _urlAt[key];
    final cached = _urlCache[key];
    if (cached != null &&
        cached.isNotEmpty &&
        at != null &&
        DateTime.now().difference(at) < _urlTtl) {
      return cached;
    }
    // 内置汽水源：严格按「用户选中的那一档」向网关取流，不经过 resolveUrl
    // 的向下回落链。服务端 /lx/url 五档各指向一个独立文件（录音室 / 无损 /
    // 全景声 / 高品 / 标准），回落会把高档换成低档、五档链接变成同一条，
    // 下载下来自然「大小一样」。只有这一条通道失败才退回常规插件链。
    var url = '';
    if (_isOwnQishui(track)) {
      url = await GuaziApi.instance
              .sodaUrl(track.id, quality: quality, forDownload: true)
              .timeout(const Duration(seconds: 80), onTimeout: () => null) ??
          '';
    }
    if (url.isEmpty) {
      url = await manager
          .resolveUrl(track, quality)
          .timeout(const Duration(seconds: 40));
    }
    if (url.isNotEmpty) {
      _urlCache[key] = url;
      _urlAt[key] = DateTime.now();
    }
    return url;
  }

  /// 解析某一档的实际体积：先 HEAD 拿 content-length，拿不到再发一个
  /// `Range: bytes=0-1` 读 `Content-Range`，都不行就返回 null（界面回落估算）。
  Future<int?> probeSize(
    MusicTrack track,
    String quality,
    PluginManager manager,
  ) async {
    final key = '${track.uid}|$quality';
    final cached = _sizeCache[key];
    if (cached != null) return cached;
    final done = _index[key];
    if (done != null) {
      final f = '${done['file'] ?? ''}';
      try {
        final len = await File(f).length();
        if (len > 0) {
          _sizeCache[key] = len;
          return len;
        }
      } catch (_) {}
    }
    try {
      final url = await _urlFor(track, quality, manager);
      if (url.isEmpty) return null;
      var len = 0;
      // 先发 Range 请求：很多 CDN（网易云 m801 / QQ ws.stream）对 HEAD
      // 不返回 content-length，但对 Range 一定回 Content-Range: bytes 0-1/XXXX，
      // 这是最准的一条。拿完立刻断开，不会把整首歌拉下来。
      try {
        final r = await _dio
            .get(
              url,
              options: Options(
                responseType: ResponseType.stream,
                followRedirects: true,
                validateStatus: (_) => true,
                headers: const {
                  'User-Agent': 'Mozilla/5.0',
                  'Range': 'bytes=0-1',
                },
              ),
            )
            .timeout(const Duration(seconds: 12));
        final cr = '${r.headers.value('content-range') ?? ''}';
        final slash = cr.lastIndexOf('/');
        if (slash > 0) len = int.tryParse(cr.substring(slash + 1)) ?? 0;
        if (len <= 1024) {
          len = int.tryParse('${r.headers.value('content-length') ?? ''}') ?? 0;
        }
        final body = r.data;
        if (body is ResponseBody) {
          try {
            await body.stream.listen(null).cancel();
          } catch (_) {}
        }
      } catch (_) {}
      if (len <= 1024) try {
        final r = await _dio
            .head(
              url,
              options: Options(
                followRedirects: true,
                validateStatus: (_) => true,
                headers: const {
                  'User-Agent': 'Mozilla/5.0',
                  'Accept': '*/*',
                },
              ),
            )
            .timeout(const Duration(seconds: 12));
        len = int.tryParse('${r.headers.value('content-length') ?? ''}') ?? 0;
      } catch (_) {}
      if (len <= 1024) {
        try {
          final r = await _dio
              .get(
                url,
                options: Options(
                  responseType: ResponseType.stream,
                  followRedirects: true,
                  validateStatus: (_) => true,
                  headers: const {
                    'User-Agent': 'Mozilla/5.0',
                    'Range': 'bytes=0-1',
                  },
                ),
              )
              .timeout(const Duration(seconds: 12));
          final cr = '${r.headers.value('content-range') ?? ''}';
          final slash = cr.lastIndexOf('/');
          if (slash > 0) {
            len = int.tryParse(cr.substring(slash + 1)) ?? 0;
          }
          // 立刻丢掉响应体，别把整首歌拉下来
          final body = r.data;
          if (body is ResponseBody) {
            try {
              await body.stream.listen(null).cancel();
            } catch (_) {}
          }
        } catch (_) {}
      }
      if (len > 1024) {
        _sizeCache[key] = len;
        notifyListeners();
        return len;
      }
    } catch (_) {}
    return null;
  }

  /// 该档已解析到的直链（未解析返回 null）。面板据此判断「两档是不是
  /// 同一个文件」——服务端在高音质缺档时会直接回落，URL 完全一致。
  String? urlOf(MusicTrack track, String quality) =>
      _urlCache['${track.uid}|$quality'];

  /// 丢掉某一档的解析结果，让下次重新解析（面板里「点击重试」用）。
  void forgetSize(MusicTrack track, String quality) {
    final key = '${track.uid}|$quality';
    _sizeCache.remove(key);
    _urlCache.remove(key);
    _urlAt.remove(key);
  }

  /// 文件被外部删掉后，让索引失效（本地音乐删除时调用）。
  void forgetPath(String path) {
    if (path.isEmpty) return;
    final drop = <String>[];
    _index.forEach((k, v) {
      if ('${v['file'] ?? ''}' == path) drop.add(k);
    });
    for (final k in drop) {
      _index.remove(k);
      _tasks.remove(k);
      _urlCache.remove(k);
      _urlAt.remove(k);
    }
    _sizeCache.clear();
    if (drop.isNotEmpty) unawaited(_saveIndex());
  }

  bool isBusy(MusicTrack track) =>
      _tasks.values.any((t) => t.track.uid == track.uid && t.busy);

  /// 已下载列表（按时间倒序），供「下载管理」页展示。
  ///
  /// 每项：uid / title / artist / cover / quality / size / file / at。
  List<Map<String, dynamic>> get downloaded {
    final list = _index.values
        .where((m) {
          final f = '${m['file'] ?? ''}';
          return f.isNotEmpty && File(f).existsSync();
        })
        .map((m) => Map<String, dynamic>.from(m))
        .toList()
      ..sort(
        (a, b) => ((b['at'] as num?) ?? 0).compareTo((a['at'] as num?) ?? 0),
      );
    return list;
  }

  /// 下载目录总占用（字节）。
  int get downloadedBytes => downloaded.fold<int>(
    0,
    (sum, m) => sum + ((m['size'] as num?)?.toInt() ?? 0),
  );

  /// 删除一条已下载的歌曲（音频 + 同名歌词，封面文件保留给其它曲目）。
  Future<void> removeEntry(Map<String, dynamic> entry) async {
    final uid = '${entry['uid'] ?? ''}';
    final quality = '${entry['quality'] ?? ''}';
    final file = '${entry['file'] ?? ''}';
    _index.remove('$uid|$quality');
    _tasks.remove('$uid|$quality');
    _sizeCache.remove('$uid|$quality');
    _urlCache.remove('$uid|$quality');
    _urlAt.remove('$uid|$quality');
    try {
      if (file.isNotEmpty) {
        final f = File(file);
        if (await f.exists()) await f.delete();
        final dot = file.lastIndexOf('.');
        final base = dot > 0 ? file.substring(0, dot) : file;
        final lrc = File('$base.lrc');
        if (await lrc.exists()) await lrc.delete();
        // 下载时存的封面副本：无人引用了就一起删，别在下载目录里
        // 留一堆无主 jpg（用户点「删除歌曲」期待的是文件彻底没了）。
        final coverPath = '${entry['coverFile'] ?? ''}';
        if (coverPath.isNotEmpty) {
          final stillUsed = _index.values.any(
            (m) => '${m['coverFile'] ?? ''}' == coverPath,
          );
          if (!stillUsed) {
            final c = File(coverPath);
            if (await c.exists()) await c.delete();
          }
        }
        LocalMusicService.onDeleted?.call(file);
      }
    } catch (_) {}
    await _saveIndex();
    notifyListeners();
  }

  /// 批量下载：按每个音源自己的下载音质串行入队（并发太高会被平台限速）。
  Future<int> startBatch(
    List<MusicTrack> tracks,
    PluginManager manager, {
    /// 手动指定的音质档位（批量选择时用户自定义）；不传则按每个音源自己的
    /// 下载音质设置，保持旧行为。
    String? qualityOverride,
    void Function(int done, int total)? onProgress,
  }) async {
    var done = 0;
    var ok = 0;
    for (final track in tracks) {
      final quality =
          qualityOverride ?? DownloadSettings.instance.qualityFor(track.source);
      try {
        final task = await start(track, quality, manager);
        if (task.state == DownloadState.done) ok++;
      } catch (_) {}
      done++;
      onProgress?.call(done, tracks.length);
    }
    return ok;
  }

  // ---------------- 目录 / 索引 ----------------

  Directory? _dirCache;

  Future<Directory> targetDir() async {
    final cached = _dirCache;
    if (cached != null && cached.existsSync()) return cached;
    if (!kIsWeb && Platform.isAndroid) {
      // 用户自定义目录优先；没设置就用系统「下载」目录。
      final custom = DownloadSettings.instance.dir.trim();
      final candidates = <String>[
        if (custom.isNotEmpty) custom,
        if (custom.isEmpty) DownloadSettings.defaultDirPath,
        if (custom.isEmpty) DownloadSettings.legacyDirPath,
      ];
      for (final path in candidates) {
        try {
          final dir = Directory(path);
          await dir.create(recursive: true);
          // 真的写一次，确认「所有文件访问权限」已授予
          final probe = File('${dir.path}/.probe');
          await probe.writeAsString('1');
          await probe.delete();
          return _dirCache = dir;
        } catch (_) {
          // 没权限 / 目录不可写：试下一个
        }
      }
    }
    Directory dir;
    try {
      final base = await getApplicationDocumentsDirectory();
      dir = Directory('${base.path}/downloads');
    } catch (_) {
      // 桌面 / 缺 path_provider 实现的平台：落到用户目录，保证功能可用
      final home = Platform.environment['HOME'] ??
          Platform.environment['USERPROFILE'] ??
          Directory.systemTemp.path;
      dir = Directory('$home/栖音音乐');
    }
    await dir.create(recursive: true);
    return _dirCache = dir;
  }

  File get _indexFile => File('${_dirCache?.path ?? ''}/index.json');

  Future<void> _loadIndex() async {
    if (_indexLoaded) return;
    _indexLoaded = true;
    try {
      final dir = await targetDir();
      var f = File('${dir.path}/index.json');
      // 换了默认目录（Music → Download）后，老索引还在旧目录里：
      // 读不到就把旧索引合并进来，已下载的歌在列表里不会凭空消失。
      if (!await f.exists()) {
        final legacy = File('${DownloadSettings.legacyDirPath}/index.json');
        if (await legacy.exists() && legacy.path != f.path) {
          f = legacy;
        }
      }
      if (!await f.exists()) return;
      final raw = jsonDecode(await f.readAsString());
      if (raw is! List) return;
      for (final e in raw) {
        if (e is! Map) continue;
        final m = Map<String, dynamic>.from(e);
        final k = '${m['uid']}|${m['quality']}';
        _index[k] = m;
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _saveIndex() async {
    try {
      final f = _indexFile;
      final list = _index.values.toList();
      await f.writeAsString(jsonEncode(list));
    } catch (_) {}
  }

  /// 启动时预热（读索引），让播放页能显示「已下载」。
  Future<void> warmUp() async {
    await _loadIndex();
    _registerAll();
    // b2217 之前下好的歌没有封面 / 歌词：启动后静默补一次
    unawaited(_repairLegacy());
  }

  bool _repairing = false;

  /// 给旧版本的下载补封面与同名 .lrc（限 40 首，串行，别抢启动带宽）。
  Future<void> _repairLegacy() async {
    if (_repairing || _index.isEmpty) return;
    _repairing = true;
    var todo = 0;
    try {
      final dir = await targetDir();
      for (final m in _index.values.toList()) {
        if (todo >= 40) break;
        final file = '${m['file'] ?? ''}';
        if (file.isEmpty || !File(file).existsSync()) continue;
        final track = _trackOf(m);
        var changed = false;

        final oldCover = '${m['coverFile'] ?? ''}';
        if (oldCover.isEmpty || !File(oldCover).existsSync()) {
          final c = await _saveCover(track, dir);
          if (c != null) {
            m['coverFile'] = c;
            changed = true;
          }
          todo++;
        }

        final dot = file.lastIndexOf('.');
        final base = dot > 0 ? file.substring(0, dot) : file;
        final oldLrc = '${m['lrcFile'] ?? ''}';
        var lrcText = '';
        if (oldLrc.isEmpty || !File('$base.lrc').existsSync()) {
          final (l, text) = await _saveLrc(track, File(file));
          if (l != null) {
            m['lrcFile'] = l;
            lrcText = text ?? '';
            changed = true;
          }
        }
        // 旧版本下载的文件没有内嵌标签：顺手补一次（只补一次，失败不重试）
        if (m['tagged'] != true) {
          final cf = '${m['coverFile'] ?? ''}';
          await _embedTags(File(file), track, lrcText, cf);
          m['tagged'] = true;
          changed = true;
        }
        if (changed) _registerAll();
      }
      if (todo > 0) await _saveIndex();
    } catch (_) {
    } finally {
      _repairing = false;
    }
  }

  MusicTrack _trackOf(Map<String, dynamic> m) => MusicTrack(
        id: '${m['id'] ?? ''}',
        source: '${m['source'] ?? ''}',
        title: '${m['title'] ?? ''}',
        artist: '${m['artist'] ?? ''}',
        album: '${m['album'] ?? ''}',
        cover: '${m['cover'] ?? ''}',
        duration: (m['duration'] as num?)?.toInt() is int &&
                (m['duration'] as num?)!.toInt() > 0
            ? Duration(milliseconds: (m['duration'] as num).toInt())
            : null,
      );

  /// 把索引里的封面 / 干净标题交给本地音乐，避免下载的歌在列表里是灰块。
  void _registerAll() {
    final metas = <String, Map<String, dynamic>>{};
    for (final m in _index.values) {
      final file = '${m['file'] ?? ''}';
      if (file.isEmpty) continue;
      metas[file] = _metaOf(m);
    }
    LocalMusicService.instance.registerMeta(metas);
  }

  Map<String, dynamic> _metaOf(Map<String, dynamic> m) => <String, dynamic>{
        'title': m['title'],
        'artist': m['artist'],
        'album': m['album'],
        'duration': m['duration'],
        'cover': m['coverFile'],
      };

  // ---------------- 下载 ----------------

  /// 开始下载一首歌的指定音质。重复点不会重复入队。
  Future<DownloadTask> start(
    MusicTrack track,
    String quality,
    PluginManager manager,
  ) async {
    await _loadIndex();
    final key = '${track.uid}|$quality';
    final existing = _tasks[key];
    if (existing != null && existing.busy) return existing;
    if (existing != null && existing.state == DownloadState.done) {
      return existing;
    }

    final task = DownloadTask(track: track, quality: quality)
      ..state = DownloadState.running;
    _tasks[key] = task;
    notifyListeners();

    try {
      final url = await _urlFor(track, quality, manager);
      if (url.isEmpty) throw const _DownloadError('没有拿到下载地址');

      final dir = await targetDir();
      final ext = _extOf(url, quality);
      var file = File('${dir.path}/${_fileName(track, quality, ext)}');

      await _dio.download(
        url,
        file.path,
        deleteOnError: true,
        options: Options(
          followRedirects: true,
          receiveTimeout: const Duration(minutes: 6),
          headers: const {
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
            'Accept': '*/*',
          },
        ),
        onReceiveProgress: (received, total) {
          task.received = received;
          task.total = total;
          if (total > 0) {
            task.progress = (received / total).clamp(0.0, 1.0);
          }
          notifyListeners();
        },
      );

      if (!await file.exists() || await file.length() < 32 * 1024) {
        throw const _DownloadError('文件不完整，可能被音源拒绝');
      }

      // 直链经常没有后缀，光看 URL 猜出来的扩展名会把 flac 存成 mp3、
      // 把 m4a 存成 mp3 —— 播放器按扩展名解，直接放不出来。
      // 这里按文件头纠一次名，后续内嵌标签也按真实容器走。
      file = await _fixExtension(file);

      final realSize = await file.length();
      _sizeCache[key] = realSize;
      task
        ..state = DownloadState.done
        ..progress = 1
        ..path = file.path;
      // 音频流本身几乎不带封面与歌词：落地时一并取好，
      // 否则刚下好的歌在本地列表 / 播放页里只有灰块和「暂无歌词」。
      final coverFile = await _saveCover(track, dir);
      final (lrcFile, lrcText) = await _saveLrc(track, file);
      // 内嵌歌词 + 封面：发微信 / 拷 U 盘 / 换播放器都还在。
      // 放到独立 isolate 里做（要整份重写文件），不占 UI 线程。
      await _embedTags(file, track, lrcText, coverFile);
      _index[key] = <String, dynamic>{
        'uid': track.uid,
        'id': track.id,
        'source': track.source,
        'title': track.title,
        'artist': track.artist,
        'album': track.album,
        'cover': track.cover,
        'duration': track.duration?.inMilliseconds ?? 0,
        'quality': quality,
        'file': file.path,
        'size': realSize,
        'coverFile': coverFile,
        'lrcFile': lrcFile,
        'tagged': true,
        'at': DateTime.now().millisecondsSinceEpoch,
      };
      await _saveIndex();
      LocalMusicService.instance.registerMeta(
        <String, Map<String, dynamic>>{
          file.path: _metaOf(_index[key]!),
        },
      );
      notifyListeners();

      // 打通：把下载目录并进本地音乐，列表里马上能播
      unawaited(_indexIntoLibrary(dir));
      unawaited(_notifyDone(track, quality));
    } catch (e) {
      task
        ..state = DownloadState.failed
        ..error = _friendly(e);
      notifyListeners();
    }
    return task;
  }

  Future<void> _indexIntoLibrary(Directory dir) async {
    try {
      // 只扫下载目录并合并进本地库，不重扫整个媒体库（那要几十秒）
      await LocalMusicService.instance.scanDirectory(dir.path);
      LocalMusicService.instance.revision.value++;
    } catch (_) {}
  }

  Future<void> _notifyDone(MusicTrack track, String quality) async {
    try {
      await _native.invokeMethod<void>('notifyDownload', <String, dynamic>{
        'title': '下载完成',
        'text': quality.isEmpty
            ? '${track.title} - ${track.artist}'
            : '${track.title} - ${track.artist}（$quality）',
      });
    } catch (_) {
      // 桌面 / 未实现平台：静默
    }
  }

  /// 把在线封面存到下载目录的 covers/ 下，返回本地路径。
  Future<String?> _saveCover(MusicTrack track, Directory dir) async {
    final cover = (track.cover ?? '').trim();
    if (cover.isEmpty) return null;
    if (cover.startsWith('/') || cover.startsWith('file://')) return cover;
    try {
      final folder = Directory('${dir.path}/covers');
      await folder.create(recursive: true);
      final key = track.uid.hashCode.toUnsigned(32).toRadixString(16);
      final f = File('${folder.path}/$key.jpg');
      if (await f.exists() && await f.length() > 512) return f.path;
      await _dio.download(
        cover,
        f.path,
        options: Options(
          followRedirects: true,
          receiveTimeout: const Duration(seconds: 20),
          headers: const {
            'User-Agent': 'Mozilla/5.0',
            'Referer': 'https://music.163.com/',
            'Accept': 'image/*,*/*',
          },
        ),
      ).timeout(const Duration(seconds: 25));
      if (await f.exists() && await f.length() > 512) return f.path;
      try {
        await f.delete();
      } catch (_) {}
    } catch (_) {}
    return null;
  }

  /// 取歌词并写成与音频同名的 .lrc，本地歌词优先读同名文件，断网也有词。
  ///
  /// 返回 (lrc 路径, 歌词文本)：文本用来内嵌进音频标签，避免写两次网络请求。
  Future<(String?, String?)> _saveLrc(MusicTrack track, File audio) async {
    final svc = LyricService.current;
    if (svc == null) return (null, null);
    try {
      final lyrics =
          await svc.fetch(track).timeout(const Duration(seconds: 15));
      if (lyrics == null || lyrics.isEmpty) return (null, null);
      final text = _lrcText(lyrics);
      if (text.trim().isEmpty) return (null, null);
      final path = audio.path;
      final dot = path.lastIndexOf('.');
      final base = dot > 0 ? path.substring(0, dot) : path;
      final f = File('$base.lrc');
      await f.writeAsString(text, flush: true);
      return (f.path, text);
    } catch (_) {}
    return (null, null);
  }

  /// 把封面与歌词写进音频自身（mp3 / flac）。
  Future<void> _embedTags(
    File audio,
    MusicTrack track,
    String? lrcText,
    String? coverFile,
  ) async {
    if (lrcText == null && (coverFile == null || coverFile.isEmpty)) return;
    Uint8List? cover;
    if (coverFile != null && coverFile.isNotEmpty) {
      try {
        final f = File(coverFile);
        if (await f.exists()) cover = await f.readAsBytes();
      } catch (_) {}
    }
    final args = _TagArgs(
      path: audio.path,
      title: track.title,
      artist: track.artist,
      album: track.album,
      lyrics: lrcText,
      cover: cover,
    );
    try {
      await Isolate.run(() => TagWriter.embed(
            path: args.path,
            title: args.title,
            artist: args.artist,
            album: args.album,
            lyrics: args.lyrics,
            cover: args.cover,
          )).timeout(const Duration(seconds: 25));
    } catch (_) {}
  }

  String _lrcText(Lyrics l) {
    if (l.lines.isEmpty) return '';
    // 纯文本歌词（没时间轴）解析出来全是 00:00.00：整段打上同一个时间戳
    // 播放器只会显示一行。这种情况直接内嵌纯文本，至少歌词还在。
    final timed = l.lines.any((e) => e.time > Duration.zero);
    if (!timed) {
      return l.lines.map((e) => e.text).join('\n');
    }
    return l.lines
        .where((e) => e.text.trim().isNotEmpty)
        .map((e) {
          if (e.isTranslation) return e.text;
          final m = e.time.inMinutes.toString().padLeft(2, '0');
          final s = (e.time.inSeconds % 60).toString().padLeft(2, '0');
          final cs = ((e.time.inMilliseconds % 1000) ~/ 10)
              .toString()
              .padLeft(2, '0');
          return '[$m:$s.$cs]${e.text}';
        })
        .join('\n');
  }

  /// 按文件头判断真实容器，扩展名不对就改名（返回改名后的文件）。
  Future<File> _fixExtension(File file) async {
    String? real;
    try {
      final raf = await file.open(mode: FileMode.read);
      late final Uint8List head;
      try {
        head = await raf.read(12);
      } finally {
        await raf.close();
      }
      if (head.length >= 4) {
        if (head[0] == 0x66 &&
            head[1] == 0x4C &&
            head[2] == 0x61 &&
            head[3] == 0x43) {
          real = 'flac';
        } else if (head.length >= 8 &&
            head[4] == 0x66 &&
            head[5] == 0x74 &&
            head[6] == 0x79 &&
            head[7] == 0x70) {
          real = 'm4a';
        } else if (head.length >= 12 &&
            head[0] == 0x52 &&
            head[1] == 0x49 &&
            head[8] == 0x57) {
          real = 'wav';
        } else if (head[0] == 0x4F && head[1] == 0x67 && head[2] == 0x67) {
          real = 'ogg';
        } else if (head[0] == 0xFF && (head[1] & 0xF6) == 0xF0) {
          real = 'aac';
        } else if (head[0] == 0x49 && head[1] == 0x44 && head[2] == 0x33) {
          // ID3 开头可能是 mp3，也可能是带 ID3 的 aac：看后面是不是 ADTS
          real = 'mp3';
        }
      }
    } catch (_) {}
    if (real == null) return file;
    final lower = file.path.toLowerCase();
    if (lower.endsWith('.$real')) return file;
    final dot = file.path.lastIndexOf('.');
    final base = dot > 0 ? file.path.substring(0, dot) : file.path;
    // 汽水固定按官方 .m4a 命名，改扩展名时不要破坏它
    final target = '$base.$real';
    try {
      if (await File(target).exists()) await File(target).delete();
      return await file.rename(target);
    } catch (_) {
      return file;
    }
  }

  String _friendly(Object e) {
    if (e is _DownloadError) return e.message;
    if (e is DioException) {
      if (e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionTimeout) {
        return '下载超时，请重试';
      }
      final code = e.response?.statusCode;
      if (code != null && code >= 400) return '音源返回 $code，换个音质试试';
      return '网络异常，请重试';
    }
    return '下载失败：$e';
  }

  /// 扩展名：优先看直链，其次按音质推断。
  String _extOf(String url, String quality) {
    try {
      final uri = Uri.parse(url);
      final seg = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
      final dot = seg.lastIndexOf('.');
      if (dot > 0 && dot < seg.length - 1) {
        final ext = seg.substring(dot + 1).toLowerCase();
        if (RegExp(r'^(mp3|flac|m4a|aac|wav|ogg|opus|ape|mp4|m4v|mov|webm)$')
            .hasMatch(ext)) {
          return ext;
        }
      }
      final q = uri.queryParameters;
      for (final k in const ['ext', 'format', 'type']) {
        final v = q[k]?.toLowerCase();
        if (v != null && v.isNotEmpty && v.length <= 5) return v;
      }
    } catch (_) {}
    return const {'flac', 'hires', 'flac24bit', 'wav', 'master', 'atmos', 'atmos_plus'}
            .contains(quality)
        ? 'flac'
        : 'mp3';
  }

  String _fileName(MusicTrack track, String quality, String ext) {
    // 汽水：按官方下载页的文件格式命名（m4a）
    // 「Nice Body (With Loco) - HYOMIN & Loco (录音室音质).m4a」
    if (_isOwnQishui(track)) {
      return _qishuiFileName(track, quality);
    }
    final name = '${track.artist.isEmpty ? '未知歌手' : track.artist} - ${track.title}'
        ' [${_qualityTag(quality)}]';
    final safe = name
        .replaceAll(RegExp(r'[\\/:*?"<>|\n\r\t]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final clipped = safe.length > 90 ? safe.substring(0, 90) : safe;
    return '$clipped.${ext.isEmpty ? 'mp3' : ext}';
  }

  /// 汽水下载命名：歌名在前、歌手在后，圆括号中文音质标签，固定 .m4a。
  String _qishuiFileName(MusicTrack track, String quality) {
    final title = track.title.trim().isEmpty ? '未知歌曲' : track.title.trim();
    final artist = track.artist.trim().isEmpty ? '未知歌手' : track.artist.trim();
    final tag = switch (quality) {
      'atmos' => '超清全景声',
      'hires' => '录音室音质',
      'flac' => '无损',
      '320k' => '超高',
      '128k' => '标准',
      _ => '标准',
    };
    final name = '$title - $artist ($tag)';
    final safe = name
        .replaceAll(RegExp(r'[\\/:*?"<>|\n\r\t]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final clipped = safe.length > 90 ? safe.substring(0, 90) : safe;
    return '$clipped.m4a';
  }

  String _qualityTag(String quality) => switch (quality) {
        '128k' => '标准',
        '192k' => '较高',
        '320k' => '高品',
        'flac' => '无损',
        'flac24bit' => 'Hi-Res 24bit',
        'hires' => 'Hi-Res',
        'master' => '母带',
        'atmos' => '全景声',
        'atmos_plus' => '全景声 2.0',
        _ => quality,
      };

  /// 已下载曲目的数量（设置页 / 面板统计用）。
  int get completedCount => _index.length;
}

class _DownloadError implements Exception {
  const _DownloadError(this.message);
  final String message;
  @override
  String toString() => message;
}


/// 传给 isolate 的参数：只能是可发送的基本类型。
class _TagArgs {
  const _TagArgs({
    required this.path,
    this.title,
    this.artist,
    this.album,
    this.lyrics,
    this.cover,
  });

  final String path;
  final String? title;
  final String? artist;
  final String? album;
  final String? lyrics;
  final Uint8List? cover;
}
