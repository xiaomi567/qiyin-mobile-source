import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_quality.dart';
import '../models/music_track.dart';
import 'local_tag_reader.dart';

/// 一首本地歌曲（来自系统媒体库）。
class LocalSong {
  const LocalSong({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.uri,
    required this.fileName,
    required this.path,
    required this.durationMs,
    required this.size,
    required this.addedAt,
    this.modifiedAt = 0,
    this.cover,
    this.playCount = 0,
    this.sampleRate = 0,
    this.bitsPerSample = 0,
    this.bitrate = 0,
  });

  final String id;
  final String title;
  final String artist;
  final String album;

  /// content://media/external/audio/media/xx
  final String uri;
  final String fileName;
  final String path;
  final int durationMs;
  final int size;
  final int addedAt;
  final int modifiedAt;

  /// 播放次数（本地统计，用于「按播放次数」排序）
  final int playCount;

  /// 专辑封面（已导出到缓存的本地文件路径）
  final String? cover;

  /// 采样率（Hz）/ 位深（bit）：无损文件读 STREAMINFO 才有，读不到为 0
  final int sampleRate;
  final int bitsPerSample;

  /// 真实码率（kbps，系统媒体库或文件头给出的值），0 表示未知
  final int bitrate;

  /// 码率（kbps）：优先用系统读到的真实值，没有才用体积 ÷ 时长估算
  int get bitrateKbps {
    if (bitrate > 0) return bitrate;
    if (size <= 0 || durationMs <= 0) return 0;
    return (size * 8 / durationMs).round();
  }

  /// 音质等级（列表上的 Hi-Res / SQ / HQ 标识）
  LocalQuality get quality => MusicQuality.detect(
    ext: ext,
    bitrateKbps: bitrateKbps,
    sampleRate: sampleRate,
    bitsPerSample: bitsPerSample,
  );

  /// 展示用歌名：去掉下载时文件名带进来的音质后缀
  /// （「（标准）」「(标准)」「【标准】」这类），列表里只留真正的歌名。
  String get displayTitle => stripQualitySuffix(title);

  String get ext {
    final i = fileName.lastIndexOf('.');
    return i > 0 ? fileName.substring(i + 1).toLowerCase() : '';
  }

  String get folder {
    final i = path.lastIndexOf('/');
    return i > 0 ? path.substring(0, i) : '未知文件夹';
  }

  String get folderName {
    final f = folder;
    final i = f.lastIndexOf('/');
    return i > 0 ? f.substring(i + 1) : f;
  }

  Duration get duration => Duration(milliseconds: durationMs);

  String get durationText {
    if (durationMs <= 0) return '--:--';
    final d = duration;
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  String get sizeText {
    if (size <= 0) return '';
    const units = ['B', 'KB', 'MB', 'GB'];
    var v = size.toDouble();
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(v >= 100 || i == 0 ? 0 : 1)}${units[i]}';
  }

  String? get coverUrl =>
      (cover == null || cover!.isEmpty) ? null : 'file://$cover';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'uri': uri,
    'fileName': fileName,
    'path': path,
    'duration': durationMs,
    'size': size,
    'addedAt': addedAt,
    'modifiedAt': modifiedAt,
    'cover': cover,
    'bitrate': bitrate,
    'sampleRate': sampleRate,
    'bits': bitsPerSample,
  };

  /// 去掉歌名里的「（标准）」「(标准)」「【标准】」以及紧随其后的
  /// 空括号，收尾再去掉多余空格。只动音质后缀，不动歌名本身。
  static String stripQualitySuffix(String raw) {
    var s = raw;
    const patterns = <String>[
      r'\s*[（(]\s*标准\s*[)）]',
      r'\s*[【\[]\s*标准\s*[】\]]',
      r'\s*[-_]\s*标准\s*$',
    ];
    for (final p in patterns) {
      s = s.replaceAll(RegExp(p), '');
    }
    // 去掉仅剩「(1)」「（2）」这类空壳后缀
    s = s.replaceAll(RegExp(r'\s*[（(]\s*[)）]'), '');
    s = s.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
    return s.isEmpty ? raw : s;
  }

  static LocalSong fromJson(Map<String, dynamic> m) => LocalSong(
    id: '${m['id'] ?? ''}',
    title: '${m['title'] ?? ''}',
    artist: '${m['artist'] ?? ''}',
    album: '${m['album'] ?? ''}',
    uri: '${m['uri'] ?? ''}',
    fileName: '${m['fileName'] ?? ''}',
    path: '${m['path'] ?? ''}',
    durationMs: (m['duration'] as num?)?.toInt() ?? 0,
    size: (m['size'] as num?)?.toInt() ?? 0,
    addedAt: (m['addedAt'] as num?)?.toInt() ?? 0,
    modifiedAt: (m['modifiedAt'] as num?)?.toInt() ?? 0,
    cover: '${m['cover'] ?? ''}'.isEmpty ? null : '${m['cover']}',
    bitrate: (m['bitrate'] as num?)?.toInt() ?? 0,
    sampleRate: (m['sampleRate'] as num?)?.toInt() ?? 0,
    bitsPerSample: (m['bits'] as num?)?.toInt() ?? 0,
  );
}

/// 一次本地扫描的统计结果（扫描完成卡展示用）。
class LocalScanStats {
  const LocalScanStats({
    required this.total,
    required this.added,
    required this.updated,
    required this.removed,
    required this.at,
  });

  /// 扫描后曲库总首数
  final int total;

  /// 本次新增
  final int added;

  /// 本次有变动（大小 / 修改时间变了）
  final int updated;

  /// 已从设备上消失（本次清掉）
  final int removed;

  final DateTime at;
}

/// 本地音乐：通过原生 MediaStore 读取设备音频。
///
/// 不自己递归扫目录：一是慢（几万文件），二是拿不到标题/歌手/专辑标签，
/// 三是 Android 10+ 的分区存储下很多路径读不到。
class LocalMusicService {
  LocalMusicService._();

  static final LocalMusicService instance = LocalMusicService._();

  static const MethodChannel _channel = MethodChannel(
    'com.miumusic.miu_music/native',
  );

  List<LocalSong> _songs = <LocalSong>[];
  bool _loaded = false;
  bool _loading = false;
  String _error = '';

  List<LocalSong> get songs => _songs;
  bool get loaded => _loaded;
  bool get loading => _loading;
  String get error => _error;

  /// 上次真正扫完媒体库的时间（用于避免频繁重扫）
  DateTime? lastLoadedAt;

  /// 最近一次扫描的统计（扫描完成卡用）。
  LocalScanStats? lastScan;

  /// 下载器登记的元数据：文件路径 → 干净标题 / 歌手 / 专辑 / 封面 / 时长。
  /// 下载来的音频流基本不带内嵌封面和标签，靠这份数据补齐，
  /// 否则刚下好的歌在本地列表里只有灰块和「歌手 - 歌名 [无损]」这种文件名。
  final Map<String, Map<String, dynamic>> _extMeta =
      <String, Map<String, dynamic>>{};

  /// 被用户排除的文件夹（长按文件夹 → 排除）。存在这里而不是扫描时临时
  /// 过滤：排除是「长期策略」，不能每次重扫又冒出来。
  Set<String> _excluded = <String>{};
  bool _excludedLoaded = false;

  static const String _excludedKey = 'local.excludedFolders.v1';
  static const String _blacklistOnKey = 'local.blacklist.enabled.v1';

  /// 文件夹黑名单总开关：关掉后黑名单里的目录也会重新参与扫描
  /// （名单保留，方便随时再开）。
  bool _blacklistEnabled = true;
  bool get blacklistEnabled => _blacklistEnabled;

  Future<void> setBlacklistEnabled(bool on) async {
    if (_blacklistEnabled == on) return;
    _blacklistEnabled = on;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_blacklistOnKey, on);
    } catch (_) {}
    revision.value++;
  }

  /// 当前被排除的文件夹（路径，按加入顺序）。
  List<String> get excludedFolders => _excluded.toList(growable: false);

  /// 某路径是否落在被排除的文件夹里（含子目录）。
  bool isExcluded(String path) {
    if (!_blacklistEnabled) return false;
    if (path.isEmpty || _excluded.isEmpty) return false;
    for (final dir in _excluded) {
      if (path == dir || path.startsWith('$dir/')) return true;
    }
    return false;
  }

  Future<void> _loadExcluded() async {
    if (_excludedLoaded) return;
    _excludedLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_excludedKey);
      if (list != null) _excluded = list.toSet();
      _blacklistEnabled = prefs.getBool(_blacklistOnKey) ?? true;
    } catch (_) {}
  }

  Future<void> _saveExcluded() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_excludedKey, _excluded.toList());
    } catch (_) {}
  }

  /// 排除一个文件夹：立刻从曲库移除它下面的歌，并持久化，之后扫描不再进入。
  /// 返回被移除的歌曲数。
  Future<int> excludeFolder(String folder) async {
    final dir = folder.trim();
    if (dir.isEmpty) return 0;
    await _loadExcluded();
    if (!_excluded.add(dir)) return 0;
    await _saveExcluded();
    final before = _songs.length;
    _songs = _songs.where((s) => !isExcluded(s.path)).toList();
    _saveCache();
    revision.value++;
    return before - _songs.length;
  }

  /// 恢复一个被排除的文件夹（下次扫描 / 立即补扫会重新收录）。
  Future<void> includeFolder(String folder) async {
    await _loadExcluded();
    if (!_excluded.remove(folder.trim())) return;
    await _saveExcluded();
    revision.value++;
  }

  /// 登记（或更新）一批下载元数据。已在列表里的歌会立刻改写并刷新版本号。
  void registerMeta(Map<String, Map<String, dynamic>> metas) {
    if (metas.isEmpty) return;
    var touched = false;
    metas.forEach((path, m) {
      if (path.isEmpty) return;
      final old = _extMeta[path];
      if (old == null ||
          old['cover'] != m['cover'] ||
          old['title'] != m['title']) {
        _extMeta[path] = m;
        touched = true;
      }
    });
    if (_applyMeta() || touched) revision.value++;
  }

  /// 把登记的元数据套到列表对象上（封面、标题、歌手、专辑、时长）。
  /// 返回是否真的改动了列表。
  bool _applyMeta() {
    if (_extMeta.isEmpty || _songs.isEmpty) return false;
    var changed = false;
    for (var i = 0; i < _songs.length; i++) {
      final s = _songs[i];
      final m = _extMeta[s.path];
      if (m == null) continue;
      var cover = '${m['cover'] ?? ''}'.trim();
      if (cover.startsWith('file://')) cover = cover.substring(7);
      final title = '${m['title'] ?? ''}'.trim();
      final artist = '${m['artist'] ?? ''}'.trim();
      final album = '${m['album'] ?? ''}'.trim();
      final dur = (m['duration'] as num?)?.toInt() ?? 0;
      final newCover = cover.isEmpty ? s.cover : cover;
      final newTitle = title.isEmpty ? s.title : title;
      final newArtist = artist.isEmpty ? s.artist : artist;
      final newAlbum = album.isEmpty ? s.album : album;
      final newDur = dur > 0 ? dur : s.durationMs;
      if (newCover == s.cover &&
          newTitle == s.title &&
          newArtist == s.artist &&
          newAlbum == s.album &&
          newDur == s.durationMs) {
        continue;
      }
      _songs[i] = LocalSong(
        id: s.id,
        title: newTitle,
        artist: newArtist,
        album: newAlbum,
        uri: s.uri,
        fileName: s.fileName,
        path: s.path,
        durationMs: newDur,
        size: s.size,
        addedAt: s.addedAt,
        modifiedAt: s.modifiedAt,
        cover: newCover,
        playCount: s.playCount,
        sampleRate: s.sampleRate,
        bitsPerSample: s.bitsPerSample,
        bitrate: s.bitrate,
      );
      if (newCover != null && newCover.isNotEmpty) {
        _coverCache[s.id] = newCover;
      }
      changed = true;
    }
    return changed;
  }

  // ---------------- 上次结果缓存（秒开，不用每次等媒体库） ----------------

  static const String _cacheKey = 'local_songs_cache_v2';

  /// 用上次的结果先把列表铺出来，随后再静默刷新。
  /// 返回是否命中缓存。
  Future<bool> hydrate() async {
    if (_loaded && _songs.isNotEmpty) return true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey);
      if (raw == null || raw.isEmpty) return false;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return false;
      final list = <LocalSong>[];
      for (final e in decoded) {
        if (e is! Map) continue;
        final s = LocalSong.fromJson(Map<String, dynamic>.from(e));
        if (s.id.isNotEmpty) list.add(s);
      }
      if (list.isEmpty) return false;
      _songs = list;
      _loaded = true;
      _applyMeta();
      return true;
    } catch (_) {
      return false;
    }
  }

  void _saveCache({bool allowEmpty = false}) {
    if (_songs.isEmpty && !allowEmpty) return;
    Future<void>(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = jsonEncode(_songs.map((e) => e.toJson()).toList());
        await prefs.setString(_cacheKey, raw);
      } catch (_) {}
    });
  }

  // ---------------- 播放次数（「按播放次数」排序用） ----------------

  static const String _countsKey = 'local_play_counts';

  final Map<String, int> _playCounts = <String, int>{};
  bool _countsLoaded = false;

  Future<void> _ensureCounts() async {
    if (_countsLoaded) return;
    _countsLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_countsKey);
      if (raw == null || raw.isEmpty) return;
      final map = jsonDecode(raw);
      if (map is Map) {
        map.forEach((k, v) {
          final n = v is num ? v.toInt() : int.tryParse('$v');
          if (n != null && n > 0) _playCounts['$k'] = n;
        });
      }
    } catch (_) {}
  }

  int playCountOf(String id) => _playCounts[id] ?? 0;

  // ---------------- 封面（读文件内嵌图，完全不联网） ----------------

  final Map<String, String?> _coverCache = <String, String?>{};

  /// 取这首歌的封面：系统专辑图 → 文件内嵌图。
  /// 两者都没有就返回 null（页面显示占位图），不会发起任何网络请求。
  Future<String?> coverFor(LocalSong s) async {
    if (_coverCache.containsKey(s.id)) {
      final cached = _coverCache[s.id];
      // 缓存的封面文件可能被系统清缓存删掉了：文件不在就当没有，重新提取，
      // 否则整片列表会一直显示占位图（「封面全没了」的典型成因）。
      if (cached == null || cached.isEmpty || _coverAlive(cached)) {
        return cached;
      }
      _coverCache.remove(s.id);
    }
    if (s.cover != null && s.cover!.isNotEmpty) {
      if (_coverAlive(s.cover!)) return _coverCache[s.id] = s.cover;
      // 记录里的封面文件已不存在：继续往下走，重新从文件里抽取
    }
    String? out;
    try {
      out = await _channel.invokeMethod<String>(
        'extractCover',
        <String, String>{'path': s.path, 'id': s.id, 'uri': s.uri},
      );
    } catch (_) {}
    // 原生取不到（通道异常 / ROM 限制）→ 纯 Dart 解析文件内嵌图
    if ((out == null || out.isEmpty) && s.path.isNotEmpty) {
      final t = await LocalTagReader.read(s.path);
      if (t?.cover != null) out = await _saveCoverBytes(s.id, t!.cover!);
    }
    if (out != null && out.isEmpty) out = null;
    return _coverCache[s.id] = out;
  }

  /// 预先清掉某一首的缓存（换文件后重新取）。
  void forgetCover(String id) => _coverCache.remove(id);

  /// 封面文件是否还在（`file://` 或纯路径都支持；http 直接算有效）。
  bool _coverAlive(String path) {
    if (path.startsWith('http')) return true;
    final raw = path.startsWith('file://') ? path.substring(7) : path;
    try {
      return File(raw).existsSync();
    } catch (_) {
      return false;
    }
  }

  /// 给播放器用：直接从 track 的 extra.path 取封面（播放页封面兜底）。
  Future<String?> coverForTrack(MusicTrack t) async {
    final path = '${t.extra['path'] ?? ''}';
    if (path.isEmpty) return null;
    final cur = t.cover;
    if (cur != null && cur.isNotEmpty && _coverAlive(cur)) {
      return cur.startsWith('file://') ? cur.substring(7) : cur;
    }
    return coverFor(
      LocalSong(
        id: t.id,
        title: t.title,
        artist: t.artist,
        album: t.album,
        uri: '${t.extra['directUrl'] ?? ''}',
        fileName: '${t.extra['fileName'] ?? ''}',
        path: path,
        durationMs: t.duration?.inMilliseconds ?? 0,
        size: 0,
        addedAt: 0,
      ),
    );
  }

  // ---------------- 单曲探测：时长 / 标签 / 内嵌封面 ----------------
  //
  // 目录兜底扫描（没进系统媒体库的歌）拿不到标签，只能靠原生
  // MediaMetadataRetriever 逐个文件读。列表滚动到哪就补到哪，
  // 不阻塞首屏，也不会一次解上千个文件。

  final Map<String, LocalSong> _probed = <String, LocalSong>{};
  final Set<String> _probing = <String>{};

  /// 探测一首歌的时长 / 标题 / 歌手 / 专辑 / 内嵌封面。
  /// 成功则把 `_songs` 里对应的那首替换成带标签的新对象并返回；
  /// 失败或无需探测返回 null。同一首只探测一次。
  Future<LocalSong?> probeSong(LocalSong s) async {
    // 下载器登记的元数据（标题 / 封面 / 时长）已经齐全，
    // 再探测只会用文件名把干净的标题和封面盖回去。
    if (_extMeta.containsKey(s.path)) return null;
    if (_probed.containsKey(s.id)) return null;
    if (_probing.contains(s.id)) return null;
    if (s.path.isEmpty && s.uri.isEmpty) return null;
    _probing.add(s.id);
    try {
      Map<String, dynamic>? m;
      try {
        m = await _channel.invokeMapMethod<String, dynamic>(
          'probeAudio',
          <String, String>{'path': s.path, 'id': s.id, 'uri': s.uri},
        );
      } catch (_) {
        // 原生通道不可用时走纯 Dart 解析，功能不能因此整块失效
        m = null;
      }
      var dur = (m?['duration'] as num?)?.toInt() ?? 0;
      var title = '${m?['title'] ?? ''}'.trim();
      var artist = '${m?['artist'] ?? ''}'.trim();
      var album = '${m?['album'] ?? ''}'.trim();
      var cover = '${m?['cover'] ?? ''}'.trim();
      var sampleRate = (m?['sampleRate'] as num?)?.toInt() ?? 0;
      var bitsPerSample = (m?['bitsPerSample'] as num?)?.toInt() ?? 0;
      if (sampleRate <= 0) sampleRate = s.sampleRate;
      if (bitsPerSample <= 0) bitsPerSample = s.bitsPerSample;
      final bitrate = (m?['bitrate'] as num?)?.toInt() ?? s.bitrate;

      // 原生没给全（通道异常 / 无专辑图）：直接解析文件标签兜底。
      // 无损文件即使标签齐全也要读一次文件头，否则判断不出 Hi-Res。
      final needStream = MusicQuality.needsStreamInfo(s.ext) && sampleRate <= 0;
      if (s.path.isNotEmpty &&
          (cover.isEmpty || title.isEmpty || dur <= 0 || needStream)) {
        final t = await LocalTagReader.read(s.path);
        if (t != null) {
          if (title.isEmpty) title = (t.title ?? '').trim();
          if (artist.isEmpty) artist = (t.artist ?? '').trim();
          if (album.isEmpty) album = (t.album ?? '').trim();
          if (cover.isEmpty && t.cover != null) {
            cover = await _saveCoverBytes(s.id, t.cover!) ?? '';
          }
          if (t.sampleRate > 0) sampleRate = t.sampleRate;
          if (t.bitsPerSample > 0) bitsPerSample = t.bitsPerSample;
        }
      }

      if (dur <= 0 && title.isEmpty && artist.isEmpty && cover.isEmpty) {
        return null;
      }
      final updated = LocalSong(
        id: s.id,
        title: title.isEmpty ? s.title : title,
        artist: artist.isEmpty ? s.artist : artist,
        album: album.isEmpty ? s.album : album,
        uri: s.uri,
        fileName: s.fileName,
        path: s.path,
        durationMs: dur > 0 ? dur : s.durationMs,
        size: s.size,
        addedAt: s.addedAt,
        modifiedAt: s.modifiedAt,
        cover: cover.isEmpty ? s.cover : cover,
        playCount: s.playCount,
        sampleRate: sampleRate,
        bitsPerSample: bitsPerSample,
        bitrate: bitrate,
      );
      final i = _songs.indexWhere((e) => e.id == s.id);
      if (i >= 0) _songs[i] = updated;
      _probed[s.id] = updated;
      if (cover.isNotEmpty) _coverCache[s.id] = cover;
      return updated;
    } finally {
      _probing.remove(s.id);
    }
  }

  /// 把内嵌封面字节落到缓存目录，返回文件路径（Flutter 侧用 Image.file 画）。
  Future<String?> _saveCoverBytes(String id, Uint8List bytes) async {
    try {
      final dir = await getTemporaryDirectory();
      final folder = Directory('${dir.path}/dartart');
      if (!await folder.exists()) await folder.create(recursive: true);
      final key = id.hashCode.toUnsigned(24).toRadixString(16);
      final file = File('${folder.path}/$key.jpg');
      // 内容没变就不重复写盘
      if (await file.exists() && await file.length() == bytes.length) {
        return file.path;
      }
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// 播一首就记一次（失败静默，不影响播放）。
  Future<void> bumpPlayCount(String id) async {
    if (id.isEmpty) return;
    await _ensureCounts();
    _playCounts[id] = (_playCounts[id] ?? 0) + 1;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_countsKey, jsonEncode(_playCounts));
    } catch (_) {}
  }

  /// 本进程内是否已经弹过一次系统权限框。
  /// 反复弹会导致「权限说明弹窗刚出现 1 秒就被下一个请求关掉」，
  /// 小米上表现最明显（一次进入页面触发多次 load）。
  static bool _permAsked = false;

  /// 确保「音乐和音频」权限（供扫描设置页在跳系统页前调用）。
  Future<bool> ensureAudioPermission() => _ensurePermission();

  Future<bool> _ensurePermission() async {
    try {
      var status = await Permission.audio.status;
      if (status.isGranted || status.isLimited) return true;
      if (!_permAsked) {
        _permAsked = true;
        status = await Permission.audio.request();
        // 系统框还没关就继续查询会拿到空结果，等一个极短间隔让授权落地。
        if (status.isGranted || status.isLimited) {
          await Future<void>.delayed(const Duration(milliseconds: 220));
        }
      }
      if (status.isGranted || status.isLimited) return true;
      // Android 12 及以下没有 READ_MEDIA_AUDIO，退回存储权限
      var legacy = await Permission.storage.status;
      if (!legacy.isGranted) legacy = await Permission.storage.request();
      return legacy.isGranted;
    } catch (_) {
      // 权限插件异常时不要卡死：直接尝试查询，失败会走空列表分支
      return true;
    }
  }

  Future<List<LocalSong>> load({bool force = false}) async {
    if (_loading) return _songs;
    if (_loaded && !force) return _songs;
    // 扫描前快照：既用来算「新增 / 更新 / 删除」，也用来保住之前
    // 手动扫描进来的歌。小米 / HyperOS 的媒体库常不索引下载目录，
    // 一次 load 不能把这些歌覆盖掉（旧版「扫到 70 首回页面变 0 首」的根因）。
    final before = <String, LocalSong>{for (final s in _songs) _keyOf(s): s};
    _loading = true;
    _error = '';
    var granted = true;
    try {
      // 权限没批也继续往下试：部分 ROM 的权限状态回报不准，
      // 直接拦在这里会让用户明明点过授权却一首歌都看不到。
      granted = await _ensurePermission();

      final media = <LocalSong>[];
      try {
        final raw = await _channel.invokeListMethod<dynamic>('queryAudio');
        for (final e in raw ?? const <dynamic>[]) {
          if (e is! Map) continue;
          final m = Map<String, dynamic>.from(e);
          final id = '${m['id'] ?? ''}';
          if (id.isEmpty) continue;
          final title = '${m['title'] ?? ''}'.trim();
          media.add(
            LocalSong(
              id: id,
              title: title.isEmpty ? '${m['fileName'] ?? '未知歌曲'}' : title,
              artist: '${m['artist'] ?? ''}'.trim(),
              album: '${m['album'] ?? ''}'.trim(),
              uri: '${m['uri'] ?? ''}',
              fileName: '${m['fileName'] ?? ''}',
              path: '${m['path'] ?? ''}',
              durationMs: (m['duration'] as num?)?.toInt() ?? 0,
              size: (m['size'] as num?)?.toInt() ?? 0,
              addedAt: (m['addedAt'] as num?)?.toInt() ?? 0,
              modifiedAt: (m['modified'] as num?)?.toInt() ?? 0,
              cover: '${m['cover'] ?? ''}'.isEmpty ? null : '${m['cover']}',
              bitrate: (m['bitrate'] as num?)?.toInt() ?? 0,
            ),
          );
        }
      } on MissingPluginException {
        // 原生通道没注册（或系统限制）：继续走纯 Dart 目录扫描
      } on PlatformException {
        // 某些 ROM 直接查询会抛错，同样不整页打死
      }

      // 目录扫描不再以「所有文件访问」为前提：Android 11+ 的公共目录
      // （Music / Download / Documents / Android/media）只要有「音乐和音频」
      // 权限就能读。小米媒体库只索引一部分，这一步才是把歌捞全的主力。
      final dir = await _scanWithFallback();
      await _loadExcluded();
      // 被用户排除的文件夹不参与曲库：媒体库 / 目录扫描 / 历史缓存都可能
      // 再带回这些歌，统一在合并出口处剔掉。
      final merged = _combine(
        media,
        dir,
        before.values,
      ).where((s) => !isExcluded(s.path)).toList();

      // 「不扫描 1 分钟以下的音频」默认开启：提示音、铃声、语音条会混进来。
      // 目录扫到的歌时长为 0，保留；只有媒体库明确报了短时长才过滤。
      List<LocalSong> keep = merged;
      try {
        final prefs = await SharedPreferences.getInstance();
        final skip = prefs.getBool('settings.scanSkipShort') ?? true;
        if (skip) {
          keep = merged
              .where((e) => e.durationMs <= 0 || e.durationMs >= 60000)
              .toList();
        }
      } catch (_) {}
      keep.sort(
        (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      );
      _songs = keep;
      _loaded = true;
      lastLoadedAt = DateTime.now();
      _saveCache();

      // 目录扫到的歌顺手让媒体库收录，下次扫描就能拿到标签与封面
      if (dir.isNotEmpty) unawaited(_indexIntoMediaStore(dir));

      if (keep.isEmpty) {
        _error = granted
            ? '没找到音频文件：到「扫描设置」点「全盘扫描」或选择音乐文件夹'
            : '没有读取音频的权限，请在系统设置里允许「音乐和音频」';
      }
    } on PlatformException catch (e) {
      _error = e.message ?? '读取本地音乐失败';
    } catch (e) {
      _error = '读取本地音乐失败：$e';
    } finally {
      _loading = false;
      _applyMeta();
      _recordScan(before);
    }
    // 媒体库只索引一部分时，后台再补一次整盘扫描（有节流，不会每次进页面都扫）
    unawaited(mergeDirectoryScan());
    return _songs;
  }

  /// 记录本次扫描的新增 / 更新 / 删除（扫描完成卡展示用）。
  void _recordScan(Map<String, LocalSong> before) {
    final now = <String, LocalSong>{for (final s in _songs) _keyOf(s): s};
    if (now.isEmpty && before.isEmpty) return;
    var added = 0;
    var updated = 0;
    var removed = 0;
    for (final e in now.entries) {
      final old = before[e.key];
      if (old == null) {
        added++;
        continue;
      }
      if (old.modifiedAt != e.value.modifiedAt || old.size != e.value.size) {
        updated++;
      }
    }
    for (final k in before.keys) {
      if (!now.containsKey(k)) removed++;
    }
    lastScan = LocalScanStats(
      total: now.length,
      added: added,
      updated: updated,
      removed: removed,
      at: DateTime.now(),
    );
  }

  // ---------------------------------------------------------------
  // 兜底扫描：原生 MediaStore 不可用时直接遍历常见音乐目录
  // ---------------------------------------------------------------

  static const Set<String> _audioExts = {
    '.mp3',
    '.flac',
    '.m4a',
    '.aac',
    '.wav',
    '.ogg',
    '.opus',
    '.wma',
    '.ape',
    '.dsf',
    '.dff',
    '.aif',
    '.aiff',
    '.m4b',
  };

  /// 常见音乐目录（快扫）。
  /// 小米 / HyperOS 的媒体库常常只索引 Music 目录，下载目录、其它 App
  /// 保存的 flac/mp3 不进库；这些目录必须先走一遍，避免「明明有歌却 0 首」。
  static const List<String> _commonRoots = <String>[
    '/storage/emulated/0/Music',
    '/storage/emulated/0/music',
    '/storage/emulated/0/Download',
    '/storage/emulated/0/Downloads',
    '/storage/emulated/0/Documents',
    '/storage/emulated/0/MIUI/music',
    '/storage/emulated/0/MIUI/Music',
    '/storage/emulated/0/netease/cloudmusic/Music',
    '/storage/emulated/0/Netease/Cloudmusic/Music',
    '/storage/emulated/0/qqmusic/song',
    '/storage/emulated/0/QQMusic/Music',
    '/storage/emulated/0/kgmusic/download',
    '/storage/emulated/0/Kugou',
    '/storage/emulated/0/kugou',
    '/storage/emulated/0/Kuwo',
    '/storage/emulated/0/Migu',
    '/storage/emulated/0/咪咕音乐',
    '/storage/emulated/0/Android/media',
    '/storage/emulated/0/Tencent/MicroMsg/Download',
    '/storage/emulated/0/WeiXin',
    '/storage/emulated/0/Telegram',
    '/storage/emulated/0/Pictures/Telegram',
    '/storage/emulated/0/Recordings',
    '/storage/emulated/0/recordings',
    '/storage/emulated/0/Record',
    '/storage/emulated/0/Recorder',
    '/storage/emulated/0/Sounds',
    '/storage/emulated/0/My Recordings',
    '/storage/emulated/0/Download/Music',
    '/storage/emulated/0/Movies',
  ];

  /// 整盘扫描时要跳过的目录：不可读（Android/data、obb）或纯缓存。
  /// 注意不要把 Android/media 跳掉——很多音乐 App 的下载目录就在那儿，
  /// 而且分区存储下这个目录是可读的。
  static bool _skipDir(String lower) {
    // 目录本身不带尾斜杠，子目录才带，所以两种都要挡住
    if (lower.contains('/android/data') || lower.contains('/android/obb')) {
      return true;
    }
    if (lower.contains('/.thumbnails') ||
        lower.contains('/lost.dir') ||
        lower.contains('/.android_secure') ||
        lower.contains('/recycle')) {
      return true;
    }
    return lower.contains('/cache/') || lower.endsWith('/cache');
  }

  /// 存储卷：内置存储 + SD 卡（/storage/XXXX-XXXX）。
  /// 只扫 `/storage/emulated/0` 会漏掉插卡用户的整张卡。
  Future<List<String>> _storageVolumes() async {
    final out = <String>['/storage/emulated/0'];
    try {
      await for (final e in Directory('/storage').list(followLinks: false)) {
        final p = e.path;
        if (p == '/storage/emulated' ||
            p == '/storage/self' ||
            p.endsWith('/emulated')) {
          continue;
        }
        if (e is Directory && !out.contains(p)) out.add(p);
      }
    } catch (_) {}
    return out;
  }

  /// 先扫常见目录（快）；一首都没扫到、或明确要求深度扫描时再整盘扫。
  /// 整盘结果与快扫结果会合并去重，避免扫描预算被打断后反而丢歌。
  Future<List<LocalSong>> _scanWithFallback({bool deep = false}) async {
    final quick = await _scanByDart();
    if (!deep && quick.isNotEmpty) return quick;
    final volumes = await _storageVolumes();
    final full = await _scanByDart(roots: volumes, deep: true);
    final merged = <String, LocalSong>{for (final s in quick) _keyOf(s): s};
    for (final s in full) {
      final k = _keyOf(s);
      final old = merged[k];
      merged[k] = old == null ? s : _upgrade(old, s);
    }
    final out = merged.values.toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return out;
  }

  /// 合并用的稳定键：优先文件路径，兼容 content:// 记录。
  String _keyOf(LocalSong s) {
    var p = s.path.trim();
    if (p.startsWith('file://')) p = p.substring(7);
    if (p.isEmpty) p = s.uri.trim();
    if (p.isEmpty) p = s.id;
    return p;
  }

  /// 以 a 为主，把 b 里更完整的字段补进来（不覆盖已有标签）。
  LocalSong _upgrade(LocalSong a, LocalSong b) => LocalSong(
    id: a.id.isNotEmpty ? a.id : b.id,
    title: a.title.trim().isEmpty ? b.title : a.title,
    artist: a.artist.trim().isEmpty ? b.artist : a.artist,
    album: a.album.trim().isEmpty ? b.album : a.album,
    uri: a.uri.isNotEmpty ? a.uri : b.uri,
    fileName: a.fileName.isNotEmpty ? a.fileName : b.fileName,
    path: a.path.isNotEmpty ? a.path : b.path,
    durationMs: a.durationMs > 0 ? a.durationMs : b.durationMs,
    size: a.size > 0 ? a.size : b.size,
    addedAt: a.addedAt > 0 ? a.addedAt : b.addedAt,
    modifiedAt: a.modifiedAt > 0 ? a.modifiedAt : b.modifiedAt,
    cover: (a.cover != null && a.cover!.isNotEmpty) ? a.cover : b.cover,
    playCount: a.playCount > 0 ? a.playCount : b.playCount,
    sampleRate: a.sampleRate > 0 ? a.sampleRate : b.sampleRate,
    bitsPerSample: a.bitsPerSample > 0 ? a.bitsPerSample : b.bitsPerSample,
    bitrate: a.bitrate > 0 ? a.bitrate : b.bitrate,
  );

  /// 文件是否还在（content:// 记录没有路径时保守保留）。
  bool _songAlive(LocalSong s) {
    final p = s.path;
    if (p.isEmpty || p.startsWith('content://') || p.startsWith('file://')) {
      return true;
    }
    try {
      return File(p).existsSync();
    } catch (_) {
      return true;
    }
  }

  /// 合并媒体库 / 目录扫描 / 历史结果，按路径去重。
  /// 媒体库记录带标签、封面、时长，优先级最高；历史里手动扫描进来的歌
  /// 即使这次媒体库没索引到也保留，不会再被一次 load 全部覆盖掉。
  List<LocalSong> _combine(
    List<LocalSong> media,
    List<LocalSong> dir,
    Iterable<LocalSong> previous,
  ) {
    final map = <String, LocalSong>{};
    for (final s in previous) {
      if (_songAlive(s)) map[_keyOf(s)] = s;
    }
    for (final s in dir) {
      final k = _keyOf(s);
      final old = map[k];
      map[k] = old == null ? s : _upgrade(old, s);
    }
    for (final s in media) {
      final k = _keyOf(s);
      final old = map[k];
      map[k] = old == null ? s : _upgrade(s, old);
    }
    return map.values.toList();
  }

  /// 把目录扫到的歌丢回系统媒体库，下次就能直接拿到标签与专辑封面。
  /// 失败无所谓（用户没给所有文件访问时会被系统拒绝）。
  Future<void> _indexIntoMediaStore(List<LocalSong> songs) async {
    final paths = songs
        .map((e) => e.path)
        .where((p) => p.startsWith('/'))
        .take(800)
        .toList();
    if (paths.isEmpty) return;
    try {
      await _channel.invokeMethod('indexFiles', <String, dynamic>{
        'paths': paths,
      });
    } catch (_) {}
  }

  /// 逐层遍历目录：每层单独 try/catch，遇到小米 / HyperOS 的无权限目录
  /// 只跳过该目录，不再像 `list(recursive: true)` 那样一抛异常就整盘中断
  /// （这正是「权限都给了却一首都扫不到」的典型成因）。
  /// Android 11+ 的公共目录（Music / Download / Documents / Android/media）
  /// 只要有「音乐和音频」权限就能读，不需要「所有文件访问」。
  Future<List<LocalSong>> _scanByDart({
    List<String>? roots,
    bool deep = false,
  }) async {
    await _loadExcluded();
    final scanRoots = roots ?? _commonRoots;
    final out = <LocalSong>[];
    final seen = <String>{};
    final visitedDirs = <String>{};
    // 广度优先：先扫完每个根目录的直接子项，避免一头扎进某个
    // 图片/缓存大目录把时间预算耗光，反而漏掉别的音乐目录。
    final queue = <String>[...scanRoots];
    var cursor = 0;
    final deadline = DateTime.now().add(
      Duration(milliseconds: deep ? 18000 : 7000),
    );
    const maxFiles = 60000;
    var visitedFiles = 0;

    while (cursor < queue.length &&
        out.length < 3000 &&
        visitedFiles < maxFiles) {
      if (DateTime.now().isAfter(deadline)) break;
      final dirPath = queue[cursor++];
      if (!visitedDirs.add(dirPath)) continue;
      final dir = Directory(dirPath);
      List<FileSystemEntity> entries;
      try {
        if (!await dir.exists()) continue;
        entries = await dir.list(followLinks: false).toList();
      } catch (_) {
        // 单个目录读不了（权限 / 挂载点）不影响其它目录继续扫
        continue;
      }
      for (final ent in entries) {
        if (out.length >= 3000 || visitedFiles >= maxFiles) break;
        visitedFiles++;
        final path = ent.path;
        final lower = path.toLowerCase();
        if (ent is Directory) {
          if (_skipDir(lower)) continue;
          // 用户排除的文件夹：整棵子树都不进（不读目录，也就不耗时）
          if (isExcluded(path)) continue;
          queue.add(path);
          continue;
        }
        if (ent is! File) continue;
        if (!_audioExts.any(lower.endsWith)) continue;
        if (isExcluded(path)) continue;
        if (!seen.add(path)) continue;

        final fileName = path.split('/').last;
        var base = fileName.replaceAll(RegExp(r'\.[A-Za-z0-9]{2,5}$'), '');
        base = base
            .replaceAll(RegExp(r'^\d{1,3}[\.\-_ ]+'), '')
            .replaceAll('_', ' ')
            .trim();
        var artist = '';
        var title = base;
        final m = RegExp(r'^(.{1,26}?)\s*[-–—]\s*(.+)$').firstMatch(base);
        if (m != null) {
          final left = m.group(1)!.trim();
          final right = m.group(2)!.trim();
          // 汽水下载命名是「歌名 - 歌手 (录音室音质)」，与常规的
          // 「歌手 - 歌名」相反；带中文音质后缀时把两侧换回来。
          final qishuiTag = RegExp(r'\((?:超清全景声|录音室音质|无损|超高|高品|标准)(?:音质)?\)$');
          if (qishuiTag.hasMatch(right)) {
            title = left;
            artist = right.replaceAll(qishuiTag, '').trim();
          } else {
            artist = left;
            title = right;
          }
        }

        var size = 0;
        var modified = 0;
        try {
          size = await ent.length();
          modified = (await ent.lastModified()).millisecondsSinceEpoch;
        } catch (_) {}

        out.add(
          LocalSong(
            id: path,
            title: title.isEmpty ? fileName : title,
            artist: artist,
            album: '',
            uri: Uri.file(path).toString(),
            fileName: fileName,
            path: path,
            durationMs: 0,
            size: size,
            addedAt: modified ~/ 1000,
            modifiedAt: modified ~/ 1000,
          ),
        );
      }
    }
    out.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return out;
  }

  // ---------------------------------------------------------------
  // 扫描设置：所有文件访问 + 指定目录扫描（打通本地目录）
  // ---------------------------------------------------------------

  /// 是否已授予「所有文件访问权限」。
  Future<bool> hasAllFilesAccess() async {
    try {
      return await _channel.invokeMethod<bool>('hasAllFiles') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 打开系统「所有文件访问权限」设置页。返回是否成功拉起（false 时前端提示）。
  Future<bool> requestAllFilesAccess() async {
    try {
      return await _channel.invokeMethod<bool>('requestAllFiles') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 合并一批新扫到的歌：按路径去重、补齐字段、排序、落盘缓存，
  /// 并通知页面刷新。旧版只改内存不落盘、不发通知，
  /// 所以会出现「扫描设置显示新增 70 首，回本地音乐页还是 0 首」。
  int _mergeSongs(List<LocalSong> found) {
    if (found.isEmpty) return 0;
    final merged = <String, LocalSong>{for (final s in _songs) _keyOf(s): s};
    var added = 0;
    for (final s in found) {
      final k = _keyOf(s);
      final old = merged[k];
      if (old == null) {
        merged[k] = s;
        added++;
      } else {
        merged[k] = _upgrade(old, s);
      }
    }
    final list = merged.values.toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    _songs = list;
    _loaded = true;
    _applyMeta();
    _saveCache();
    if (added > 0) revision.value++;
    return added;
  }

  /// 扫描用户指定的目录（扫描设置里选的文件夹），把新歌合并进来。
  /// 适合「音乐没进媒体库」「想连同目录里的 .lrc 一起读」的场景。返回新增数。
  ///
  /// [overwrite] = true 时为「覆盖扫描」：先把这个目录（含子目录）下
  /// **已有的扫描结果全部清掉**，再重新扫一遍。铃声残留、改名后的旧记录、
  /// 已删除文件留下的空条目都靠它清理——增量扫描只增不减，永远清不掉。
  Future<int> scanDirectory(String root, {bool overwrite = false}) async {
    if (root.isEmpty || !root.startsWith('/')) return 0;
    await _loadExcluded();
    lastScanRemoved = 0;
    if (overwrite) {
      final before = _songs.length;
      _songs = _songs.where((s) => !_underRoot(s.path, root)).toList();
      lastScanRemoved = before - _songs.length;
      // 播放次数也一起清掉，否则同名新文件会继承旧计数（看着像没扫干净）
      await _ensureCounts();
      final keep = _songs.map((s) => s.id).toSet();
      _playCounts.removeWhere((id, _) => !keep.contains(id));
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_countsKey, jsonEncode(_playCounts));
      } catch (_) {}
      _saveCache(allowEmpty: true);
      if (lastScanRemoved > 0) revision.value++;
    }
    final found = await _scanByDart(roots: <String>[root], deep: true);
    return _mergeSongs(found);
  }

  /// 某路径是否在 [root] 目录（含子目录）里。
  bool _underRoot(String path, String root) {
    final r = root.endsWith('/') ? root.substring(0, root.length - 1) : root;
    return path == r || path.startsWith('$r/');
  }

  /// 最近一次「覆盖扫描」清掉了多少条旧记录（扫描设置页展示用）。
  int lastScanRemoved = 0;

  /// 上次整盘扫描时间：后台补扫做节流，避免每次进页面都全盘走一遍。
  DateTime? _lastDeepScanAt;
  bool _directoryScanning = false;

  /// 后台补扫目录：把媒体库没索引到的歌合并进来。
  /// 不再要求「所有文件访问」——小米 / HyperOS 上这个开关常常拿不到，
  /// 但公共目录（Download / Music / Android/media）本来就能读。
  /// 返回新增数；没有新歌时静默返回 0。
  Future<int> mergeDirectoryScan({bool force = false}) async {
    if (_loading || _directoryScanning) return 0;
    final t = _lastDeepScanAt;
    if (!force &&
        t != null &&
        DateTime.now().difference(t) < const Duration(minutes: 8)) {
      return 0;
    }
    _directoryScanning = true;
    try {
      final volumes = await _storageVolumes();
      final found = await _scanByDart(roots: volumes, deep: true);
      _lastDeepScanAt = DateTime.now();
      if (found.isEmpty) return 0;
      return _mergeSongs(found);
    } catch (_) {
      return 0;
    } finally {
      _directoryScanning = false;
    }
  }

  /// 全盘扫描共享存储：遍历内置存储与所有 SD 卡卷，返回新增数。
  Future<int> scanAllStorage() async {
    final volumes = await _storageVolumes();
    final found = await _scanByDart(roots: volumes, deep: true);
    _lastDeepScanAt = DateTime.now();
    return _mergeSongs(found);
  }

  /// 文件被删掉后的通知（下载器用来清索引，避免「删了还显示已下载」）。
  static void Function(String path)? onDeleted;

  /// 删除一首本地歌曲：先走原生（清文件 + 媒体库记录），失败再用 Dart 删文件。
  /// 同名 `.lrc` 一起删掉，避免残留歌词让用户以为没删干净。
  Future<bool> deleteSong(LocalSong s) async {
    var ok = false;
    try {
      ok =
          await _channel.invokeMethod<bool>('deleteAudio', <String, String>{
            'path': s.path,
            'id': s.id,
          }) ??
          false;
    } catch (_) {}
    if (!ok && s.path.isNotEmpty) {
      try {
        final f = File(s.path);
        if (await f.exists()) {
          await f.delete();
          ok = true;
        }
      } catch (_) {}
    }
    if (!ok) return false;
    if (s.path.isNotEmpty) {
      final dot = s.path.lastIndexOf('.');
      final base = dot > 0 ? s.path.substring(0, dot) : s.path;
      for (final ext in const ['lrc', 'LRC', 'txt']) {
        try {
          final f = File('$base.$ext');
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
    }
    _songs.removeWhere((e) => e.id == s.id);
    _extMeta.remove(s.path);
    _coverCache.remove(s.id);
    _probed.remove(s.id);
    _probing.remove(s.id);
    _saveCache();
    revision.value++;
    onDeleted?.call(s.path);
    return true;
  }

  /// 批量删除，返回成功条数。
  Future<int> deleteSongs(Iterable<LocalSong> list) async {
    var n = 0;
    for (final s in list.toList()) {
      if (await deleteSong(s)) n++;
    }
    return n;
  }

  /// 曲库版本号：重新扫描后 +1，页面据此清掉自己的封面缓存。
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// 重新扫描媒体库（清缓存后重新 load），返回总曲目数。
  Future<int> rescanMediaStore() async {
    try {
      await _channel.invokeMethod('clearCoverCache');
    } catch (_) {}
    _coverCache.clear();
    _probed.clear();
    _probing.clear();
    _loaded = false;
    await load(force: true);
    revision.value++;
    return _songs.length;
  }

  MusicTrack toTrack(LocalSong s) => MusicTrack(
    id: s.id,
    source: 'local',
    title: s.displayTitle,
    artist: s.artist.isEmpty ? '未知歌手' : s.artist,
    album: s.album.isEmpty ? '未知专辑' : s.album,
    cover: s.coverUrl,
    duration: s.duration,
    extra: <String, dynamic>{
      // 播放器直接复用这条直链，不再走插件解析
      'directUrl': s.uri,
      'local': true,
      'fileName': s.fileName,
      'path': s.path,
      'quality': '本地',
    },
  );
}
