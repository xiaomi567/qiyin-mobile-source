import 'dart:convert';

import 'package:dio/dio.dart';

import '../models/music_track.dart';

/// 咪咕音乐（mg）宿主直连接口：搜索 + 取流。
///
/// 搜索走 MIGUM2.0 的 search_all，取流走 listenSong（302 → 音频直链）。
/// 两个接口都免登录、免签名，因此不依赖任何脚本音源即可完成搜索与播放。
class MiguApi {
  MiguApi._();

  static final MiguApi instance = MiguApi._();

  static const String _ua =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 10),
      headers: {'User-Agent': _ua},
    ),
  );

  /// 搜索。「咪咕音乐」的搜索结果里 contentId / copyrightId 是取流必需的。
  Future<List<MusicTrack>> search(String keyword, {int page = 1}) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const <MusicTrack>[];
    try {
      final resp = await _dio.get<dynamic>(
        'https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/search_all.do',
        queryParameters: {
          'text': kw,
          'pageNo': page,
          'pageSize': 20,
          'isCopyright': 1,
          'searchSwitch': '{"song":1}',
        },
        options: Options(
          responseType: ResponseType.json,
          validateStatus: (_) => true,
        ),
      );
      final data = resp.data;
      if (data is! Map) return const <MusicTrack>[];
      final body = data['songResultData'];
      if (body is! Map) return const <MusicTrack>[];
      final list = body['result'];
      if (list is! List) return const <MusicTrack>[];
      final tracks = <MusicTrack>[];
      for (final e in list) {
        if (e is! Map) continue;
        final contentId = '${e['contentId'] ?? ''}'.trim();
        if (contentId.isEmpty) continue;
        final copyrightId = '${e['copyrightId'] ?? ''}'.trim();
        final singers = (e['singers'] is List)
            ? (e['singers'] as List)
                  .map((s) => '${(s is Map ? s['name'] : '') ?? ''}')
                  .where((s) => s.isNotEmpty)
                  .join(' / ')
            : '';
        final albums = e['albums'];
        final album = (albums is List && albums.isNotEmpty && albums.first is Map)
            ? '${(albums.first as Map)['name'] ?? ''}'
            : '';
        String? cover;
        String? smallest;
        final imgs = e['imgItems'];
        if (imgs is List) {
          for (final it in imgs) {
            if (it is Map) {
              final u = '${it['img'] ?? ''}';
              if (u.isEmpty) continue;
              smallest ??= u;
              // 咪咕同首歌给 01/02/03 三档图，03 是 800px 大图（100KB+），
              // 列表里 48px 也用它，慢网络直接超时 → 封面整片消失。
              // 优先 02（中等档，够清晰且体积小），没有就退回第一张。
              if ('${it['imgSizeType'] ?? ''}' == '02') cover = u;
            }
          }
        }
        cover ??= smallest;
        tracks.add(
          MusicTrack(
            id: contentId,
            source: 'mg',
            title: '${e['name'] ?? ''}'.trim(),
            artist: singers,
            album: album,
            cover: cover,
            extra: {
              'copyrightId': copyrightId,
              'contentId': contentId,
              'lyricUrl': '${e['lyricUrl'] ?? ''}',
            },
          ),
        );
      }
      return tracks;
    } catch (_) {
      return const <MusicTrack>[];
    }
  }

  /// 取流：listenSong 返回 302，Location 即音频直链。
  Future<String?> stream(MusicTrack track, String quality) async {
    var copyrightId = '${track.extra['copyrightId'] ?? ''}'.trim();
    final contentId = '${track.extra['contentId'] ?? track.id}'.trim();
    if (contentId.isEmpty) return null;
    // 老数据可能只留了 contentId：现场搜一次补齐 copyrightId。
    if (copyrightId.isEmpty) {
      final hits = await search(track.title, page: 1);
      for (final h in hits) {
        if (h.id == contentId) {
          copyrightId = '${h.extra['copyrightId'] ?? ''}';
          break;
        }
      }
    }
    if (copyrightId.isEmpty) return null;
    for (final tone in _tonesFor(quality)) {
      final url = await _listen(copyrightId, contentId, tone);
      if (url != null && url.isNotEmpty) return url;
    }
    return null;
  }

  List<String> _tonesFor(String quality) {
    switch (quality) {
      case 'flac':
      case 'hires':
      case 'master':
      case 'atmos':
        return const ['SQ', 'HQ', 'PQ'];
      case '320k':
      case '192k':
        return const ['HQ', 'PQ'];
      default:
        return const ['PQ', 'HQ'];
    }
  }

  Future<String?> _listen(
    String copyrightId,
    String contentId,
    String tone,
  ) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/sub/listenSong.do',
        queryParameters: {
          'toneFlag': tone,
          'netType': '00',
          'userId': '',
          'ua': '',
          'channel': '0146951',
          'copyrightId': copyrightId,
          'contentId': contentId,
          'resourceType': 2,
        },
        options: Options(
          followRedirects: false,
          validateStatus: (_) => true,
          responseType: ResponseType.plain,
        ),
      );
      final location = resp.headers.value('location');
      if (location != null && location.isNotEmpty) return location;
      // 部分曲目 / 音质档不返回 302，而是 200 + JSON（含 url 或 audioUrl）。
      var data = resp.data;
      if (data is String) {
        final t = data.trim();
        if (t.startsWith('{')) {
          try {
            data = jsonDecode(t);
          } catch (_) {}
        }
      }
      if (data is Map) {
        final fromRoot = '${data['url'] ?? data['audioUrl'] ?? ''}';
        if (fromRoot.startsWith('http')) return fromRoot;
        final inner = data['data'];
        if (inner is Map) {
          final u = '${inner['url'] ?? inner['audioUrl'] ?? inner['playUrl'] ?? ''}';
          if (u.startsWith('http')) return u;
        }
      }
    } catch (_) {}
    return null;
  }
}
