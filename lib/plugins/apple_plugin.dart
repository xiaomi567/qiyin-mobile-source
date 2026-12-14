import 'dart:convert';

import 'package:dio/dio.dart';

import '../core/app_config.dart';
import '../models/music_track.dart';
import '../services/apple_gd_api.dart';
import 'music_plugin.dart';

/// Apple Music 音源（搜索走 Apple 官方 iTunes Search API）。
///
/// 为什么这样做：
///   Apple Music 的正式播放流是 FairPlay DRM 加密的，**任何第三方都拿不到
///   可直接播放的音频**（这也是市面上所谓「Apple Music 音源」的真实情况）。
///   所以这里分工明确：
///
///   - **搜索 / 曲库信息**：走 Apple 官方公开接口
///     `https://itunes.apple.com/search?term=xx&entity=song&country=tw`
///     免 Key、免登录，返回歌名、歌手、专辑、封面、时长、30 秒试听地址。
///   - **播放**：交给上层做「跨源匹配」——用歌名 + 歌手去其它已启用音源
///     （汽水 / 网易云 / 酷狗…）找到同一首歌播放，这样才是完整时长。
///     匹配不到时，退回 Apple 自己给的 30 秒 previewUrl。
///
/// 换句话说：**Apple 负责「找歌和确认是哪一首」，出声由别的源完成**。
/// 不对 DRM 做任何破解。
class ApplePlugin implements MusicPlugin {
  ApplePlugin({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  PluginStatus _status = PluginStatus.idle;

  String _statusMessage = '未加载';

  static const String _base = 'https://itunes.apple.com/search';

  /// 中文歌在 cn 区常搜不到，按 hk → jp → tw → us → cn 依次兜底。
  /// hk / jp 返回的是 GD 缓存同款 trackId（1721xxxxxx 段），优先用它们
  /// 才能对上「Apple 原声」缓存文件；tw 是旧 5xxxxx 段，只作搜索兜底。
  static const List<String> _regions = ['hk', 'jp', 'tw', 'us', 'cn'];

  @override
  String get id => 'apple';

  @override
  String get displayName => 'Apple Music';

  @override
  String get description => 'Apple 曲库搜索 · 跨源播放（官方 iTunes 接口，免 Key）';

  @override
  PluginStatus get status => _status;

  @override
  String get statusMessage => _statusMessage;

  @override
  List<PluginSource> get sources => const [
        PluginSource(
          id: 'apple',
          name: 'Apple Music',
          // 三档：标准 128K / 高品质 320K / 无损。
          // 无损优先走自建网关的 Apple 解密代理（能拿到就是原文件），
          // 拿不到再退回 GD 缓存的 256k 原声；128/320 由网关按同曲取真实码率。
          qualities: ['flac', '320k', '128k'],
          qualityLabels: {
            'flac': '无损',
            '320k': '高品质 320K',
            '128k': '标准 128K',
          },
        ),
      ];

  @override
  Future<void> initialize() async {
    _status = PluginStatus.loading;
    _statusMessage = '正在连接 Apple 曲库…';
    try {
      final list = await search('apple', 'love', page: 1);
      if (list.isEmpty) {
        _status = PluginStatus.error;
        _statusMessage = '接口无返回';
        return;
      }
      _status = PluginStatus.ready;
      _statusMessage = '已就绪';
    } catch (e) {
      _status = PluginStatus.error;
      _statusMessage = '连接失败：$e';
    }
  }

  @override
  Future<List<MusicTrack>> search(
    String sourceId,
    String keyword, {
    int page = 1,
  }) async {
    final term = keyword.trim();
    if (term.isEmpty) return const [];
    final offset = (page - 1) * 25;
    for (final region in _regions) {
      final list = await _query(term, region, offset);
      if (list.isNotEmpty) return list;
    }
    return const [];
  }

  Future<List<MusicTrack>> _query(String term, String region, int offset) async {
    try {
      final resp = await _dio.get<dynamic>(
        _base,
        queryParameters: {
          'term': term,
          'entity': 'song',
          'limit': 25,
          'offset': offset,
          'country': region,
        },
        options: Options(
          responseType: ResponseType.plain,
          headers: {'User-Agent': 'iTunes/12.11 (Macintosh; OS X 11.0)'},
        ),
      );
      final raw = resp.data;
      final text = raw is String ? raw : jsonEncode(raw);
      final decoded = jsonDecode(text);
      if (decoded is! Map) return const [];
      final results = decoded['results'];
      if (results is! List) return const [];
      final out = <MusicTrack>[];
      for (final item in results.whereType<Map>()) {
        final m = item.cast<String, dynamic>();
        final trackId = '${m['trackId'] ?? ''}';
        final title = '${m['trackName'] ?? ''}'.trim();
        if (trackId.isEmpty || title.isEmpty) continue;
        final cover = '${m['artworkUrl100'] ?? ''}';
        out.add(
          MusicTrack(
            id: trackId,
            source: 'apple',
            title: title,
            artist: '${m['artistName'] ?? ''}'.trim(),
            album: '${m['collectionName'] ?? ''}'.trim(),
            cover: cover.isEmpty
                ? null
                : cover.replaceAll('100x100', '300x300'),
            duration: m['trackTimeMillis'] is num
                ? Duration(milliseconds: (m['trackTimeMillis'] as num).toInt())
                : null,
            extra: <String, dynamic>{
              'preview': '${m['previewUrl'] ?? ''}',
              'region': region,
            },
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// 取流顺序：
  ///   1. 自建网关 `/lx/url?source=apple`：无损档先拿 am 站点已签名的原文件，
  ///      拿不到就按歌名 + 歌手取同曲真实档位（128k / 320k / 无损）；
  ///   2. GD 音乐台的 Apple 缓存（256k 原声完整版，免登录静态文件）；
  ///   3. Apple 官方 30 秒 preview，最后兜底。
  @override
  Future<String?> resolveUrl(MusicTrack track, String quality) async {
    final preview = '${track.extra['preview'] ?? ''}';
    final want = switch (quality) {
      'flac' || 'hires' || 'atmos' || 'lossless' => 'flac',
      '320k' || '256k' || 'higher' => '320k',
      _ => '128k',
    };
    final viaGateway = await _viaGateway(track, want);
    if (viaGateway != null) return viaGateway;
    // 注意：这里不再用 `AppleGdApi.enabled` 当门槛。
    // 那个开关只控制「音乐台」页面的入口，与取流无关；之前关掉它就
    // 永远只放 30 秒 preview，这才是「Apple Music 歌曲播放不完整」的根因。
    try {
      final info = await AppleGdApi.instance
          .playInfo(
            id: track.id,
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationMs: track.duration?.inMilliseconds ?? 0,
          )
          .timeout(const Duration(seconds: 8));
      if (info.url != null && info.url!.isNotEmpty) return info.url;
    } catch (_) {}
    return preview.isEmpty ? null : preview;
  }

  /// 自建网关取流：返回可直接播放的绝对地址，失败返回 null。
  Future<String?> _viaGateway(MusicTrack track, String quality) async {
    try {
      final resp = await _dio.get<dynamic>(
        AppConfig.lxGatewayUrl,
        queryParameters: {
          'source': 'apple',
          'songId': track.id,
          'quality': quality,
          'name': track.title,
          'artist': track.artist,
          'best': '1',
          if (AppConfig.shareCode.isNotEmpty) 'sharecode': AppConfig.shareCode,
        },
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 25),
        ),
      );
      final raw = resp.data;
      final text = raw is String ? raw : jsonEncode(raw);
      final j = jsonDecode(text);
      if (j is! Map || (j['code'] as num?)?.toInt() != 200) return null;
      final u = '${j['url'] ?? ''}';
      if (u.isEmpty) return null;
      return u.startsWith('http') ? u : Uri.parse(AppConfig.lxGatewayUrl).resolve(u).toString();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> lyric(MusicTrack track) async => null;

  @override
  Future<void> dispose() async {}
}
