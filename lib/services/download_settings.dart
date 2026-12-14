import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 下载相关设置：保存目录 + 每个音源平台各自的下载音质。
///
/// 与播放音质分开记：播放可以随时换档试听，下载是一次性落盘，
/// 用户往往希望「网易云下无损、汽水下 320k」，所以按平台各存一份。
class DownloadSettings extends ChangeNotifier {
  DownloadSettings._();

  static final DownloadSettings instance = DownloadSettings._();

  static const String _dirKey = 'download.dir';
  static const String _qualityKey = 'download.quality';

  /// 支持单独设置下载音质的平台（与「音质设置」里的平台一致）。
  static const List<String> platforms = <String>[
    'wy',
    'tx',
    'kg',
    'kw',
    'mg',
    'sd',
    'apple',
    'joox',
  ];

  String _dir = '';
  final Map<String, String> _quality = <String, String>{};

  /// 自定义目录；空字符串 = 用系统下载目录。
  String get dir => _dir;
  bool get custom => _dir.trim().isNotEmpty;

  /// 默认保存位置：系统「下载」目录下的 栖音音乐 文件夹。
  static const String defaultDirPath =
      '/storage/emulated/0/Download/栖音音乐';

  /// 老版本默认目录（已下好的歌都在这里，读索引时要兼容）。
  static const String legacyDirPath = '/storage/emulated/0/Music/栖音音乐';

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _dir = prefs.getString(_dirKey) ?? '';
      final raw = prefs.getString(_qualityKey);
      if (raw != null && raw.isNotEmpty) {
        final parts = raw.split(',');
        for (final item in parts) {
          final i = item.indexOf(':');
          if (i <= 0) continue;
          _quality[item.substring(0, i)] = item.substring(i + 1);
        }
      }
    } catch (_) {}
    notifyListeners();
  }

  /// 音源 source → 音质表里的平台 id（sd2 / sd3 / qt:sd 都归到 sd）。
  static String platformOf(String source) {
    var key = source.split(':').last.trim().toLowerCase();
    if (key.isEmpty) return 'wy';
    if (key.startsWith('sd')) return 'sd';
    if (key.startsWith('qs') || key.startsWith('qishui')) return 'sd';
    if (key.startsWith('wy')) return 'wy';
    if (key.startsWith('tx') || key == 'qq') return 'tx';
    if (key.startsWith('kg')) return 'kg';
    if (key.startsWith('kw')) return 'kw';
    if (key.startsWith('mg') || key == 'migu') return 'mg';
    // JOOX：内置 gdjoox / LX 脚本的 jo、joox 都归到同一个下载音质键。
    if (key == 'jo' || key == 'joox' || key == 'gdjoox') return 'joox';
    // GD / 音乐台的三个源：gdwy / gdjoox 归到对应平台，Apple 归 apple
    if (key == 'gdwy') return 'wy';
    if (key == 'gdapple' || key == 'apple') return 'apple';
    return key;
  }

  String qualityFor(String source) =>
      _quality[platformOf(source)] ?? '320k';

  Future<void> setQuality(String platform, String quality) async {
    _quality[platform] = quality;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _qualityKey,
        _quality.entries.map((e) => '${e.key}:${e.value}').join(','),
      );
    } catch (_) {}
  }

  Future<void> setDir(String path) async {
    _dir = path.trim();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_dirKey, _dir);
    } catch (_) {}
  }

  Future<void> resetDir() => setDir('');
}
