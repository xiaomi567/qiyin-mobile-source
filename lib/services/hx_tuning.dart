import '../platform/app_form.dart';

/// 栖音调音Pro 品牌调音：用 5 段增益曲线近似各家「house sound」。
///
/// 曲线按低频 → 高频排列，取值 -1~1：
/// 正值按均衡器 maxDecibels 抬升，负值按 minDecibels 衰减，
/// 实际 dB 由设备返回的频段范围换算，因此不同机型听感量级一致。
///
/// 除曲线外还带三个「硬件级」参数（走原生 BassBoost / Virtualizer / LoudnessEnhancer）：
/// [bass] 低频下潜与量感、[virtual] 声场展宽（通透感）、[loudness] 响度补偿（dB）。
/// 手机上外放单元小，光靠均衡器抬 60Hz 基本听不出来，必须叠硬件低频增强才有「澎湃」。
class HxTuning {
  const HxTuning({
    required this.name,
    required this.brand,
    required this.description,
    required this.gains,
    this.bass = 0,
    this.virtual = 0,
    this.loudness = 0,
  });

  final String name;

  /// 卡片角标里的英文品牌
  final String brand;
  final String description;
  final List<double> gains;

  /// BassBoost 强度 0~1000
  final int bass;

  /// Virtualizer 强度 0~1000
  final int virtual;

  /// 响度补偿，dB（0~10）
  final double loudness;
}

/// 品牌调音占前 [kPhoneTuningStart] 项，其后为手机调音；两者共用同一索引空间，
/// 便于用单个 `hxTuning` 字段持久化当前选择。
const int kPhoneTuningStart = 6;

const List<HxTuning> kBrandTunings = [
  HxTuning(
    name: '原声直出',
    brand: 'FLAT',
    description: '不叠加任何曲线与音效，保留录音原貌',
    gains: [0, 0, 0, 0, 0],
  ),
  HxTuning(
    name: '苹果调音',
    brand: 'APPLE',
    description: '中性耐听，低频干净有弹性不轰头，人声结像清晰，高频通透不刺',
    gains: [0.22, 0.10, -0.02, -0.04, 0.12],
    bass: 200,
    virtual: 380,
    loudness: 4.0,
  ),
  HxTuning(
    name: 'Bose 调音',
    brand: 'BOSE',
    description: '低频氛围厚实、包裹感强，中频略靠后，高频收敛不刺激',
    gains: [0.60, 0.38, -0.06, -0.04, -0.06],
    bass: 560,
    virtual: 300,
    loudness: 5.0,
  ),
  HxTuning(
    name: 'JBL 调音',
    brand: 'JBL',
    description: '典型 V 型：鼓点冲击足、高频明亮开阔，适合流行与电音',
    gains: [0.62, 0.34, -0.08, 0.24, 0.40],
    bass: 480,
    virtual: 460,
    loudness: 5.5,
  ),
  HxTuning(
    name: 'DY 调音',
    brand: 'DOUYIN',
    description: '抖音同款味精味：低频厚实、人声前凸、高频提亮，小喇叭也饱满抓耳',
    gains: [0.58, 0.36, 0.14, 0.30, 0.36],
    bass: 520,
    virtual: 420,
    loudness: 6.0,
  ),
  HxTuning(
    name: 'Harman 调音',
    brand: 'HARMAN',
    description: '哈曼目标曲线思路：低频下潜 + 中高频适度提亮，最讨好耳朵',
    gains: [0.44, 0.26, 0.12, 0.20, 0.16],
    bass: 400,
    virtual: 380,
    loudness: 5.0,
  ),
];

/// 车机调音：同样的 6 个品牌，但按「车内声学」重写。
///
/// 为什么不能直接套手机曲线：
///   · 车内听距 1.5~2m，高频随距离衰减快，原曲线会听成「闷」；
///   · 车厢钣金与玻璃带来强驻波，60~120Hz 一抬就浑，低频要「收」不要「轰」；
///   · 路噪 / 风噪主要掩蔽 200~800Hz，中频需要顶上一点才听得清人声；
///   · 玻璃与硬塑料让 4k 以上反射尖锐，高频要轻微回收，否则长途刺耳。
/// 所以车机版整体：低频减量、中频 +、高频收、声场展宽略降（避免车内定位发飘）。
const List<HxTuning> kCarBrandTunings = [
  HxTuning(
    name: '原声直出',
    brand: 'FLAT',
    description: '不叠加任何曲线与音效，保留录音原貌（车机直通最中性）',
    gains: [0, 0, 0, 0, 0],
  ),
  HxTuning(
    name: '苹果调音',
    brand: 'APPLE',
    description: '车内近场监听取向：低频收紧有弹性，人声结像靠前，高频顺滑不刺耳',
    gains: [0.14, 0.10, 0.08, 0.02, 0.04],
    bass: 140,
    virtual: 240,
    loudness: 3.0,
  ),
  HxTuning(
    name: 'Bose 调音',
    brand: 'BOSE',
    description: '车厢包裹感：低频沉而不浑，中频厚实顶住路噪，高频收敛耐听',
    gains: [0.40, 0.28, 0.08, -0.04, -0.12],
    bass: 360,
    virtual: 200,
    loudness: 4.0,
  ),
  HxTuning(
    name: 'JBL 调音',
    brand: 'JBL',
    description: '车内 V 型：鼓点有冲击但不拖尾，高频明亮收边，适合高速与流行电音',
    gains: [0.44, 0.26, 0.00, 0.16, 0.14],
    bass: 320,
    virtual: 320,
    loudness: 4.5,
  ),
  HxTuning(
    name: 'DY 调音',
    brand: 'DOUYIN',
    description: '人声前凸 + 中频提亮：车内嘈杂时歌词依然清楚，小音量也有存在感',
    gains: [0.38, 0.24, 0.20, 0.22, 0.16],
    bass: 340,
    virtual: 300,
    loudness: 5.0,
  ),
  HxTuning(
    name: 'Harman 调音',
    brand: 'HARMAN',
    description: '哈曼车内目标曲线：低频下潜 + 中频托底 + 高频柔化，长途最不累',
    gains: [0.34, 0.22, 0.14, 0.12, 0.06],
    bass: 240,
    virtual: 280,
    loudness: 4.0,
  ),
];

/// 手机调音：按各机型外放的音色取向还原，低频量感与高频个性差异拉满。
const List<HxTuning> kPhoneTunings = [
  HxTuning(
    name: '小米10S',
    brand: 'MI 10S',
    description: '哈曼卡顿对称双扬：低频沉得下去、中频动态充足，声场横向明显更开',
    gains: [0.62, 0.38, 0.10, 0.14, 0.10],
    bass: 520,
    virtual: 420,
    loudness: 5.0,
  ),
  HxTuning(
    name: '黑鲨5Pro',
    brand: 'BS 5 PRO',
    description: 'DXO 音频榜机型：低频量感夸张、中频温暖饱满、高频开阔有空气感',
    gains: [0.78, 0.46, 0.06, 0.22, 0.30],
    bass: 620,
    virtual: 420,
    loudness: 6.0,
  ),
  HxTuning(
    name: '红米K90ProMax',
    brand: 'K90 PM',
    description: '2.1 声道 Bose 调校：独立低音炮下潜最深，鼓点沉实有下压感',
    gains: [0.86, 0.52, 0.02, 0.14, -0.02],
    bass: 700,
    virtual: 380,
    loudness: 6.5,
  ),
  HxTuning(
    name: '红米K90至尊版',
    brand: 'K90 ULTRA',
    description: '1115X 对称双扬 + NBass：低频量感足、横屏声场规整，人声居中',
    gains: [0.78, 0.48, 0.06, 0.18, 0.06],
    bass: 620,
    virtual: 440,
    loudness: 6.0,
  ),
  HxTuning(
    name: '荣耀Magic8',
    brand: 'MAGIC8',
    description: 'DTS:X Ultra 均衡通透：三频平稳、人声最突出，低频有弹性不抢戏',
    gains: [0.40, 0.22, 0.26, 0.20, 0.24],
    bass: 320,
    virtual: 560,
    loudness: 4.5,
  ),
  HxTuning(
    name: '苹果16ProMax',
    brand: 'IP16 PM',
    description: '空间音频取向：低频紧致干净、收放快，人声不染色，声像定位准',
    gains: [0.30, 0.16, 0.12, 0.10, 0.18],
    bass: 260,
    virtual: 460,
    loudness: 4.0,
  ),
  HxTuning(
    name: '苹果17ProMax',
    brand: 'IP17 PM',
    description: '杜比全景声 + 定制双扬：低频紧致有弹性不轰头，人声通透定位准',
    gains: [0.34, 0.18, 0.12, 0.12, 0.22],
    bass: 300,
    virtual: 480,
    loudness: 4.2,
  ),
];

/// 全量列表：前 6 项品牌调音，其后 7 项手机调音。
const List<HxTuning> kHxTunings = <HxTuning>[...kBrandTunings, ...kPhoneTunings];

/// 当前形态该用的调音表：车机走车内声学曲线，其余走通用 / 手机曲线。
/// 索引空间完全一致（前 6 品牌 + 后 7 手机），所以持久化的 hxTuning 无需迁移。
List<HxTuning> get hxTunings => DeviceForm.current == AppForm.car
    ? const <HxTuning>[...kCarBrandTunings, ...kPhoneTunings]
    : kHxTunings;
