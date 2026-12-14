/// 本地歌曲音质等级（用于列表上的 HQ / SQ / Hi-Res 标识）。
///
/// 判定顺序：音频格式（扩展名）→ 采样率 / 位深 → 码率。
/// 采样率、位深能读到就以它们为准；读不到（还没探测过）时，
/// 无损格式一律先按「无损」显示，避免把带大封面的 FLAC 误标成 Hi-Res。
enum LocalQuality {
  /// 高解析无损：24bit 及以上，或 96kHz 及以上，或 DSD
  hiRes,

  /// 无损压缩 / 无损 PCM（FLAC / APE / WAV / AIFF / ALAC）
  lossless,

  /// 有损高品质：码率 ≥ 320kbps（AAC / Opus 按 256k）
  hq,

  /// 标准音质：有损格式的常规码率（128 ~ 256k）
  standard,

  /// 无法判断（连格式都认不出来），不在列表上显示标识
  unknown,
}

extension LocalQualityLabel on LocalQuality {
  /// 标签文字。
  /// 无损统一叫 Hi-Res（用户习惯），有损高品质叫 HQ，其余叫标准。
  String get label => switch (this) {
        LocalQuality.hiRes => 'Hi-Res',
        LocalQuality.lossless => 'Hi-Res',
        LocalQuality.hq => 'HQ',
        LocalQuality.standard => '标准',
        LocalQuality.unknown => '',
      };

  bool get visible => this != LocalQuality.unknown;
}

/// 音质判定工具。
class MusicQuality {
  MusicQuality._();

  /// 无损格式（含未压缩 PCM）。
  static const Set<String> losslessExts = <String>{
    'flac',
    'ape',
    'wav',
    'wave',
    'aiff',
    'aif',
    'aifc',
    'alac',
    'wv',
    'tak',
    'tta',
  };

  /// DSD：码率极高，一律算 Hi-Res。
  static const Set<String> dsdExts = <String>{'dsf', 'dff'};

  /// 可能是无损、也可能是有损 AAC 的容器，只有读到位深才敢判定。
  static const Set<String> ambiguousExts = <String>{'m4a', 'm4b', 'mp4'};

  /// 需要额外读文件头才能判断是否 Hi-Res 的格式。
  /// 目前只有 FLAC 的 STREAMINFO 能稳定读到采样率与位深。
  static bool needsStreamInfo(String ext) => ext.toLowerCase() == 'flac';

  static LocalQuality detect({
    required String ext,
    int bitrateKbps = 0,
    int sampleRate = 0,
    int bitsPerSample = 0,
  }) {
    final e = ext.toLowerCase();
    if (e.isEmpty) return LocalQuality.unknown;
    if (dsdExts.contains(e)) return LocalQuality.hiRes;

    final hiResByTag = sampleRate >= 96000 || bitsPerSample >= 24;

    if (losslessExts.contains(e)) {
      if (hiResByTag) return LocalQuality.hiRes;
      // 没读到采样率：WAV 的码率就是真实 PCM 码率，可以直接判断；
      // FLAC / APE 的体积里含封面，码率会虚高，宁可只标无损。
      if (sampleRate <= 0 &&
          (e == 'wav' || e == 'wave' || e == 'aiff' || e == 'aif' || e == 'aifc') &&
          bitrateKbps >= 1500) {
        return LocalQuality.hiRes;
      }
      return LocalQuality.lossless;
    }

    if (ambiguousExts.contains(e)) {
      // ALAC 才会带 16bit+ / 44.1k+ 的明确位深；AAC 读不到这些值
      if (bitsPerSample >= 16 && sampleRate >= 44100) {
        return hiResByTag ? LocalQuality.hiRes : LocalQuality.lossless;
      }
      // AAC 256k 已属高品质（Apple Music 下载就是这个档）
      return bitrateKbps >= 256 ? LocalQuality.hq : LocalQuality.standard;
    }

    // 有损格式：MP3 认 320k，AAC / Opus 认 256k
    const efficient = <String>{'aac', 'ogg', 'oga', 'opus', 'caf', 'wma'};
    final threshold = efficient.contains(e) ? 256 : 320;
    if (bitrateKbps >= threshold) return LocalQuality.hq;
    // 有损格式一律至少是「标准」，否则 128k / 192k 的歌整排没有标识，
    // 看起来就像音质识别没生效。
    return LocalQuality.standard;
  }
}
