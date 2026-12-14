/// 一个可播放的音乐条目。
///
/// [extra] 保存插件原始对象，取流 / 歌词时需要原样回传给插件。
class MusicTrack {
  const MusicTrack({
    required this.id,
    required this.source,
    required this.title,
    this.artist = '',
    this.album = '',
    this.cover,
    this.duration,
    this.extra = const <String, dynamic>{},
  });

  /// 平台内 ID：酷狗 hash / QQ songmid / 网易 id / 汽水 trackId。
  final String id;

  /// 音源标识：kg / kw / tx / wy / sd / mg。
  final String source;
  final String title;
  final String artist;
  final String album;
  final String? cover;
  final Duration? duration;

  /// 插件原始条目（MusicFree 的 musicItem / LX 的 musicInfo）。
  final Map<String, dynamic> extra;

  String get uid => '$source:$id';

  String get subtitle {
    if (artist.isEmpty) return album;
    if (album.isEmpty) return artist;
    return '$artist · $album';
  }

  MusicTrack copyWith({
    String? id,
    String? source,
    String? title,
    String? artist,
    String? album,
    String? cover,
    Duration? duration,
    Map<String, dynamic>? extra,
  }) {
    return MusicTrack(
      id: id ?? this.id,
      source: source ?? this.source,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      cover: cover ?? this.cover,
      duration: duration ?? this.duration,
      extra: extra ?? this.extra,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'source': source,
        'title': title,
        'artist': artist,
        'album': album,
        'cover': cover,
        'duration': duration?.inMilliseconds,
        'extra': extra,
      };

  factory MusicTrack.fromJson(Map<String, dynamic> json) {
    final ms = (json['duration'] as num?)?.toInt();
    return MusicTrack(
      id: '${json['id'] ?? ''}',
      source: '${json['source'] ?? ''}',
      title: '${json['title'] ?? '未知歌曲'}',
      artist: '${json['artist'] ?? ''}',
      album: '${json['album'] ?? ''}',
      cover: json['cover'] as String?,
      duration: ms == null ? null : Duration(milliseconds: ms),
      extra: (json['extra'] as Map?)?.cast<String, dynamic>() ?? const {},
    );
  }

  /// 把 MusicFree 插件的 musicItem 归一化成 [MusicTrack]。
  factory MusicTrack.fromMusicFree(
    Map<String, dynamic> raw,
    String platform,
  ) {
    final artistRaw = raw['artist'] ?? raw['singer'] ?? raw['artists'];
    String artist = '';
    if (artistRaw is String) {
      artist = artistRaw;
    } else if (artistRaw is List) {
      artist = artistRaw
          .map((e) => e is Map ? '${e['name'] ?? ''}' : '$e')
          .where((e) => e.isNotEmpty)
          .join(' / ');
    }

    final albumRaw = raw['album'] ?? raw['albumName'] ?? '';
    final album = albumRaw is Map ? '${albumRaw['name'] ?? ''}' : '$albumRaw';

    final durationRaw = raw['duration'] ?? raw['interval'];
    Duration? duration;
    if (durationRaw is num) {
      duration = durationRaw > 10000
          ? Duration(milliseconds: durationRaw.toInt())
          : Duration(seconds: durationRaw.toInt());
    }

    final coverRaw = raw['artwork'] ?? raw['cover'] ?? raw['pic'] ?? raw['img'];
    String? cover;
    if (coverRaw is String && coverRaw.isNotEmpty) cover = coverRaw;
    if (coverRaw is List && coverRaw.isNotEmpty) cover = '${coverRaw.first}';
    // 插件返回的封面多为 http://（网易云 p3.music.126.net 等），
    // 统一升级 https：部分机型明文加载不稳，https 一定可用。
    if (cover != null && cover.startsWith('http://')) {
      cover = cover.replaceFirst('http://', 'https://');
    }

    return MusicTrack(
      id: '${raw['id'] ?? raw['songmid'] ?? raw['hash'] ?? ''}',
      source: platform,
      title: '${raw['title'] ?? raw['name'] ?? raw['songname'] ?? '未知歌曲'}',
      artist: artist,
      album: album,
      cover: cover,
      duration: duration,
      extra: raw,
    );
  }
}

/// 音源声明（由 LX 插件 inited 事件或内置定义提供）。
class PluginSource {
  const PluginSource({
    required this.id,
    required this.name,
    this.qualities = const <String>['128k', '320k', 'flac'],
    this.qualityLabels = const <String, String>{},
    this.searchable = true,
  });

  final String id;
  final String name;
  final List<String> qualities;
  final Map<String, String> qualityLabels;

  /// 是否支持内置搜索（LX 音源由宿主搜索，部分平台没有公开接口）。
  final bool searchable;

  String labelOf(String quality) => qualityLabels[quality] ?? quality;
}
