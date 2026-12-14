import '../models/music_track.dart';
import '../services/huawei_api.dart';
import 'music_plugin.dart';

/// 华为音乐音源（内置接口，不依赖任何导入脚本）。
///
/// 只负责「搜索 + 曲目信息」，取流交给 [HuaweiApi]：
/// 未登录账号华为只下发 29 / 60 秒试听，所以真正的完整播放
/// 仍由 PluginManager 走「跨源补完整版」。
class HuaweiPlugin implements MusicPlugin {
  HuaweiPlugin();

  PluginStatus _status = PluginStatus.idle;
  String _message = '未检测';

  @override
  String get id => 'hw';

  @override
  String get displayName => '华为音乐';

  @override
  String get description => '华为官方接口 · 三榜 / 搜索 / 取流（免登录）';

  @override
  PluginStatus get status => _status;

  @override
  String get statusMessage => _message;

  @override
  List<PluginSource> get sources => const [
        PluginSource(
          id: 'hw',
          name: '华为音乐',
          // 华为未登录只下发 AQ 标准流；高品质 / 无损取决于账号与曲库，
          // 实际档位由 HuaweiApi 取流时识别，这里只声明可能档位。
          qualities: ['128k', '320k', 'flac'],
          qualityLabels: {
            '128k': '标准 128k',
            '320k': '高品质 320k',
            'flac': '无损 FLAC',
          },
        ),
      ];

  @override
  Future<void> initialize() async {
    _status = PluginStatus.loading;
    _message = '正在连接华为曲库…';
    try {
      final list = await HuaweiApi.instance.search('晴天', limit: 3);
      if (list.isEmpty) {
        _status = PluginStatus.error;
        _message = '接口无返回';
        return;
      }
      _status = PluginStatus.ready;
      _message = '已就绪';
    } catch (e) {
      _status = PluginStatus.error;
      _message = '连接失败：$e';
    }
  }

  @override
  Future<List<MusicTrack>> search(
    String sourceId,
    String keyword, {
    int page = 1,
  }) async {
    if (_status != PluginStatus.ready) {
      // 冷启动没探活也能直接搜，不把「未检测」当失败。
      _status = PluginStatus.ready;
      _message = '已就绪';
    }
    final list = await HuaweiApi.instance.search(
      keyword,
      limit: 30,
    );
    return [
      for (final s in list)
        MusicTrack(
          id: s.id,
          source: 'hw',
          title: s.name,
          artist: s.artist,
          album: s.album,
          cover: s.cover.isEmpty ? null : s.cover,
          duration:
              s.durationMs > 0 ? Duration(milliseconds: s.durationMs) : null,
        ),
    ];
  }

  @override
  Future<String?> resolveUrl(MusicTrack track, String quality) async {
    final info = await HuaweiApi.instance.playInfo(track.uid);
    return info.url;
  }

  @override
  Future<String?> lyric(MusicTrack track) async => null;

  @override
  Future<void> dispose() async {}
}
