import 'music_track.dart';

/// 导入的歌单。
class MusicSheet {
  const MusicSheet({
    required this.id,
    required this.title,
    this.author = '',
    this.cover,
    this.tracks = const <MusicTrack>[],
    this.source = 'sd',
  });

  final String id;
  final String title;
  final String author;
  final String? cover;
  final List<MusicTrack> tracks;
  final String source;

  int get count => tracks.length;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'author': author,
        'cover': cover,
        'source': source,
        'tracks': tracks.map((e) => e.toJson()).toList(),
      };

  factory MusicSheet.fromJson(Map<String, dynamic> json) {
    final rawTracks = json['tracks'];
    return MusicSheet(
      id: '${json['id'] ?? ''}',
      title: '${json['title'] ?? '未命名歌单'}',
      author: '${json['author'] ?? ''}',
      cover: json['cover'] as String?,
      source: '${json['source'] ?? 'sd'}',
      tracks: rawTracks is List
          ? rawTracks
              .whereType<Map>()
              .map((e) => MusicTrack.fromJson(e.cast<String, dynamic>()))
              .toList()
          : const [],
    );
  }
}
