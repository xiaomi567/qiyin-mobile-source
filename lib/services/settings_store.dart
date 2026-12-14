import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'qishui_direct.dart';

/// 应用设置：音质、汽水 sessionid。
///
/// 主题固定为深色（与 Miuix 视觉一致），不再受系统浅色模式影响。
/// 所有本地存储访问都做了降级保护：读写异常不会影响启动与播放。
class SettingsStore extends ChangeNotifier {
  static const _themeKey = 'settings.themeMode';
  static const _accentModeKey = 'settings.accentMode';
  static const _accentColorKey = 'settings.accentColor';
  static const _qualityKey = 'settings.quality';
  static const _sessionKey = 'settings.qishuiSessionId';
  static const _recModeKey = 'settings.qishuiRecMode';
  static const _qsDirectKey = 'settings.qsDirectEnabled';
  static const _cookieKey = 'settings.qishuiCookie';
  /// 上次在搜索栏选中的音源 id
  static const _searchSourceKey = 'settings.searchSource';
  static const _updateKey = 'settings.updateUrl';
  static const _shareAudioKey = 'settings.shareAudio';
  static const _outChannelKey = 'settings.outputChannel';
  static const _outBitDepthKey = 'settings.outputBitDepth';
  static const _outSampleRateKey = 'settings.outputSampleRate';
  static const _autoBackupKey = 'settings.autoBackup';
  static const _wallpaperKey = 'settings.wallpaper';
  static const _wallpaperBlurKey = 'settings.wallpaper.blur';
  static const _soundEffectKey = 'settings.soundEffect';
  static const _engineEnabledKey = 'settings.engineEnabled';
  static const _engineGainKey = 'settings.engineGain';
  static const _engineOutputKey = 'settings.engineOutput';
  static const _hxTuningKey = 'settings.hxTuning';
  static const _hxStrengthKey = 'settings.hxStrength';
  static const _rememberPlayKey = 'settings.rememberPlay';
  static const _lyricSizeKey = 'settings.lyricSize';
  static const _carLayoutKey = 'settings.carLayout';
  static const _preferTtmlKey = 'settings.preferTtml';
  static const _lyricTranslationKey = 'settings.lyricTranslation';
  static const _lyricStatusBarKey = 'settings.lyricStatusBar';
  static const _lyricOverlayKey = 'settings.lyricOverlay';
  static const _lyricXKey = 'settings.lyricX';
  static const _lyricYKey = 'settings.lyricY';
  static const _lyricWidthKey = 'settings.lyricWidth';
  static const _lyricColorKey = 'settings.lyricColor';
  static const _lyricOverlayFontKey = 'settings.lyricOverlayFont';
  static const _lyricOverlayLinesKey = 'settings.lyricOverlayLines';
  static const _lyricOverlayLockKey = 'settings.lyricOverlayLock';
  static const _lyricStatusBarNeteaseKey = 'settings.lyricStatusBarNetease';
  static const _autoSkipKey = 'settings.autoSkip';
  static const _preloadNextKey = 'settings.preloadNext';
  static const _autoPlayOnLaunchKey = 'settings.autoPlayOnLaunch';
  static const _crossfadeKey = 'settings.crossfade';
  static const _seamlessSwitchKey = 'settings.seamlessSwitch';
  static const _crossSourceKey = 'settings.crossSource';
  static const _neteaseFallbackKey = 'settings.neteaseFallback';
  static const _kugouFallbackKey = 'settings.kugouFallback';
  static const _crossSourceOrderKey = 'settings.crossSourceOrder';
  static const _qualityFallbackKey = 'settings.qualityFallback128';
  static const _dockNoShrinkKey = 'settings.dockNoShrink';
  static const _scanSkipShortKey = 'settings.scanSkipShort';
  static const _platformQualityKey = 'settings.platformQuality';

  ThemeMode _themeMode = ThemeMode.light;

  /// 强调色模式：cover（跟随封面自动取色）/ custom（自选固定色）。
  String _accentMode = 'cover';

  /// 自选强调色 ARGB；0 表示未选过。
  int _accentColor = 0;
  String _quality = '320k';

  /// 各平台各自选的音质：{wy: 'master', sd: 'flac', …}
  Map<String, String> _platformQuality = <String, String>{};
  String _qishuiSessionId = '';

  /// 汽水推荐算法模式：default（默认）/ familiar（熟悉）/ recommend（为你推荐）
  String _qishuiRecMode = 'default';

  /// 汽水直链取流开关（备用音源页的「汽水音乐·直链」行）
  bool _qsDirectEnabled = true;

  /// 上次在搜索栏选中的音源 id。
  String _searchSource = '';

  /// 汽水完整 Cookie（整段粘贴，取流 / 后续推荐接口都用它）
  String _qishuiCookie = '';
  String _updateUrl = '';
  bool _shareAudio = true;
  String _outputChannel = 'auto';
  String _outputBitDepth = 'auto';
  String _outputSampleRate = 'auto';
  bool _autoBackup = true;
  String _wallpaperPath = '';

  /// 自定义壁纸模糊程度（0-30，0 = 不模糊）
  double _wallpaperBlur = 0;
  int _soundEffect = 0;
  bool _engineEnabled = true;
  double _engineGain = 0;
  String _engineOutput = 'auto';
  int _hxTuning = 0;
  double _hxStrength = 1.0;
  bool _rememberPlay = true;

  /// 歌词字号档位：0 = 小，1 = 中（默认），2 = 大。
  int _lyricSize = 1;

  /// 车机导航布局：0 = 顶栏大页签（默认），1 = 左侧竖栏（双栏）。
  int _carLayout = 0;

  /// 在线音乐优先使用逐字歌词（TTML / QRC，插件返回的字级歌词）。
  bool _preferTtml = true;

  /// 逐行歌词支持翻译（双语歌词折叠成原文 + 小字译文），默认关。
  bool _lyricTranslation = false;

  /// 不缩小底栏：打开后向下滑动时底栏保持展开，不再收成一个圆。
  bool _dockNoShrink = false;

  /// 本地扫描时过滤 1 分钟以下的音频（提示音、铃声、语音条），默认开。
  bool _scanSkipShort = true;

  /// 歌词状态栏：在媒体通知里显示当前歌词行。
  bool _lyricStatusBar = true;

  /// 桌面歌词（悬浮窗）开关，默认关。
  bool _lyricOverlay = false;

  /// 悬浮歌词位置与外观（0~1 比例）。左右 0.5=居中，上下 0.16=靠上，宽度 0.86=占屏 86%
  double _lyricX = 0.5;
  double _lyricY = 0.022;
  double _lyricWidth = 0.86;
  int _lyricColor = 0xFFFFFFFF;
  /// 悬浮歌词字号（sp）与行数布局（2 = 双行 / 3 = 三行）。
  double _lyricOverlayFont = 16;
  int _lyricOverlayLines = 2;

  /// 状态栏 / 桌面歌词位置锁定：锁定后拖动不再改变位置。
  bool _lyricOverlayLock = false;

  /// 接入网易云歌词状态栏：状态栏歌词缺失时用网易云曲库按歌名/歌手补全。
  bool _lyricStatusBarNetease = true;

  /// 自动跳过无法播放的歌曲（取流失败 / 起播转圈卡住时自动切下一首）。
  /// 本轮起默认开启：播放页遇到坏链不该停在原地，否则用户只能手动切歌。
  bool _autoSkip = true;

  /// 供无 context 的播放链路读（默认开）。
  static bool autoSkipEnabled = true;

  /// 预加载下一首（提前解析播放地址），默认开启。
  bool _preloadNext = true;

  /// 自动播放：进入软件后直接播放上次的歌曲，默认开启（对齐气泡水Pro）。
  bool _autoPlayOnLaunch = true;

  /// 供无 context 的启动链路读（默认开）。
  static bool autoPlayOnLaunchEnabled = true;

  /// 切歌淡入淡出，默认开启。
  bool _crossfade = true;

  /// 无缝切换（双播放器交叉淡化 + 提前预加载），默认开启。
  bool _seamlessSwitch = true;

  /// 智能取链：播放失败时自动跨平台换源。默认关闭（按需求：接口备用音源默认关）。
  bool _crossSource = false;

  /// 网易云兜底：已按需求取消，永久关闭。
  bool _neteaseFallback = false;

  /// 酷狗兜底：已按需求取消，永久关闭。
  bool _kugouFallback = false;

  /// 跨平台换源的平台优先级。
  // 备用音源默认全部关闭，由用户按需开启
  /// 跨源备用顺序：网易云 → 酷狗 → QQ → 酷我 → 汽水。
  /// 四个常规平台全部默认开：旧默认漏了酷狗，用户看到的就是「勾了也没用」；
  /// 汽水放最后（汽水歌本身会跳过回汽水找同一条试听）。
  /// Apple Music / 汽水备① / 汽水备② / 咪咕 默认关闭（按需求）。
  List<String> _crossSourceOrder = const ['wy', 'kg', 'tx', 'kw', 'sd'];

  /// 高音质取不到时自动兜底 128k（全局静态镜像，供 PluginManager 无 context 读取）。
  static bool qualityFallback128 = false;
  /// 供无 context 的取流链路读（已取消，永久关闭）。
  static bool neteaseFallbackEnabled = false;

  /// 酷狗兜底（已取消，永久关闭）。
  static bool kugouFallbackEnabled = false;

  bool _qualityFallback128 = false;

  String get quality => _quality;

  /// 音质设置里可独立配置的平台（与 QualityPlatformPage 的平台表一致）。
  static const List<String> qualityPlatforms = <String>[
    'wy',
    'tx',
    'kg',
    'kw',
    'mg',
    'sd',
    'apple',
  ];

  /// 平台音质的内存镜像：播放链路没有 context，按平台取档位只能读它。
  static Map<String, String> platformQualityStatic = <String, String>{};

  /// 用户**主动在音质面板选过档位**的平台 key。
  /// 初始化时会给每个平台铺一份默认值，光看 platformQualityStatic 分不出
  /// 「用户选的」还是「默认值」；分不清就没法做到「按所选档位严格取流」。
  static const String _explicitQualityKey = 'settings.explicitQualityKeys';
  static final Set<String> explicitQualityKeys = <String>{};

  static bool qualityExplicitlySet(String source) =>
      explicitQualityKeys.contains(qualityKeyOf(source));

  /// 这一段字符串本身是不是「平台标识」（`qq` / `wy` / `custom1` 这种插件前缀不算）。
  static bool _isPlatformToken(String token) => const {
    'tx', 'qq', 'wy', 'netease', 'kg', 'kugou', 'kw', 'kuwo', 'mg', 'migu',
    'sd', 'qs', 'qishui', 'jo', 'joox', 'gdjoox', 'apple', 'bilibili',
  }.contains(token);

  /// 把各种 source 写法收敛成音质设置里的平台 key。
  /// `tx:abc` / `lx2:tx` → `tx`；`sd2` / `qishui_car` → `sd`；
  /// 聚合源里的 `qq` / `netease` 也归到设置页的 `tx` / `wy`。
  static String qualityKeyOf(String source) {
    var s = source.trim().toLowerCase();
    if (s.isEmpty) return 'sd';
    if (s.contains(':')) {
      // 两种写法都要认：
      //   · 单曲 source 是「平台在前」—— `tx:abcd` / `joox:mid`；
      //   · 多平台聚合脚本（米饭音源这类）的源 id 是「插件在前，平台在后」
      //     —— `custom1:qq` / `custom1:wy`。
      // 以前一律取 `split(':').first`，于是米饭源的六个平台全被折成同一个
      // key `custom1`，全档检测只出一张卡、音质面板也只认最后一个平台。
      final parts = s.split(':');
      final head = parts.first;
      final tail = parts.last;
      if (_isPlatformToken(tail) && !_isPlatformToken(head)) {
        s = tail;
      } else {
        s = head;
      }
    }
    // 导入脚本会给 source 加前缀（lx2_tx / mf_tx / qyjh_wy）。面板按归一后的
    // 平台写档位，取流却按原始 source 读 —— 两个 key 对不上就是「选了没生效」。
    // 这里与取流链路、音质面板共用同一套归一规则。只收敛已知平台后缀，
    // 避免把 qishui_car / sd2 这类自有写法误切。
    final prefix = RegExp(r'^[a-z][a-z0-9]*_([a-z]+)$').firstMatch(s);
    if (prefix != null) {
      final tail = prefix.group(1)!;
      if (const {
        'tx', 'qq', 'wy', 'kg', 'kw', 'mg', 'sd', 'qs', 'jo', 'joox',
        'netease', 'kugou', 'kuwo', 'migu', 'apple'
      }.contains(tail)) {
        s = tail;
      }
    }
    if (s.startsWith('sd') || s.startsWith('qs') || s.startsWith('qishui')) {
      return 'sd';
    }
    switch (s) {
      case 'qq':
      case 'tx':
        return 'tx';
      case 'jo':
      case 'joox':
      case 'gdjoox':
        return 'joox';
      case 'netease':
      case 'wy':
        return 'wy';
      case 'kugou':
      case 'kg':
        return 'kg';
      case 'kuwo':
      case 'kw':
        return 'kw';
      case 'migu':
      case 'mg':
        return 'mg';
      default:
        return s;
    }
  }

  /// 供无 context 的取流链路按平台读音质（各平台互不影响）。
  static String qualityOfSource(String source) {
    final key = qualityKeyOf(source);
    final q = platformQualityStatic[key];
    if (q != null && q.isNotEmpty) return q;
    // 汽水已按用户要求去掉「录音室音质 / 超清全景声」两档，默认改走
    // 剩下来最高的「无损」（flac）；用户单独选过就按选的走。
    return key == 'sd' ? 'flac' : '320k';
  }

  /// 播放器切档后同步内存镜像（落盘由 SettingsStore 负责）。
  static void rememberPlatformQuality(String source, String quality) {
    platformQualityStatic[qualityKeyOf(source)] = quality;
  }

  /// 某平台当前音质：平台单独设过就用它，否则用全局默认（历史数据兜底）。
  /// 汽水已去掉录音室 / 全景声，没设过时走「无损」（flac），与取流链路一致。
  String qualityFor(String platform) {
    final v = _platformQuality[platform];
    if (v != null && v.isNotEmpty) return v;
    return platform == 'sd' ? 'flac' : _quality;
  }

  Map<String, String> get platformQuality =>
      Map.unmodifiable(_platformQuality);
  String get qishuiSessionId => _qishuiSessionId;
  String get qishuiRecMode => _qishuiRecMode;
  bool get qsDirectEnabled => _qsDirectEnabled;
  String get searchSource => _searchSource;
  String get qishuiCookie => _qishuiCookie;
  String get updateUrl => _updateUrl;

  /// true = 不与其他应用一同播放（不抢占音频焦点）
  bool get shareAudio => _shareAudio;
  String get outputChannel => _outputChannel;
  String get outputBitDepth => _outputBitDepth;
  String get outputSampleRate => _outputSampleRate;

  /// 每天自动备份一次音乐库（收藏 / 最近播放 / 歌单）与设置。
  bool get autoBackup => _autoBackup;

  /// 自定义壁纸（本地图片绝对路径，空串表示无）。
  String get wallpaperPath => _wallpaperPath;

  /// 壁纸模糊程度
  double get wallpaperBlur => _wallpaperBlur;

  /// 声效预设索引（0 = 原声直出）。
  int get soundEffect => _soundEffect;

  /// SP 音频输出总开关。
  bool get engineEnabled => _engineEnabled;

  /// 响度增强增益（0~12 dB）。
  double get engineGain => _engineGain;

  /// 引擎输出通路：auto / audiotrack / aaudio / opensl / direct。
  String get engineOutput => _engineOutput;

  /// 栖音调音Pro 品牌调音索引（0 = 原声直出）。
  int get hxTuning => _hxTuning;

  /// 品牌调音强度（0~1）。
  double get hxStrength => _hxStrength;

  /// 记忆播放：重新打开软件后从上次播放的位置继续。
  bool get rememberPlay => _rememberPlay;

  /// 歌词字号档位（0/1/2）。
  int get lyricSize => _lyricSize;

  /// 在线音乐优先使用逐字歌词（TTML / QRC）。
  bool get preferTtml => _preferTtml;

  /// 逐行歌词支持翻译（默认关）。
  bool get lyricTranslation => _lyricTranslation;

  /// 不缩小底栏。
  bool get dockNoShrink => _dockNoShrink;

  /// 本地扫描跳过 1 分钟以下的音频。
  bool get scanSkipShort => _scanSkipShort;

  /// 歌词状态栏：媒体通知显示当前歌词行。
  bool get lyricStatusBar => _lyricStatusBar;
  bool get lyricOverlay => _lyricOverlay;
  double get lyricX => _lyricX;
  double get lyricY => _lyricY;
  double get lyricWidth => _lyricWidth;
  int get lyricColor => _lyricColor;
  /// 悬浮歌词字号（sp）。
  double get lyricOverlayFont => _lyricOverlayFont;
  /// 悬浮歌词行数：2 = 双行（原文 + 音译/翻译），3 = 三行（再加翻译）。
  int get lyricOverlayLines => _lyricOverlayLines;

  /// 歌词位置是否已锁定。
  bool get lyricOverlayLock => _lyricOverlayLock;

  /// 接入网易云歌词状态栏（缺失时按歌名 / 歌手从网易云曲库补全）。
  bool get lyricStatusBarNetease => _lyricStatusBarNetease;

  /// 自动跳过无法播放的歌曲。
  bool get autoSkip => _autoSkip;

  /// 预加载下一首。
  bool get preloadNext => _preloadNext;

  /// 自动播放：进入软件后直接播放上次的歌曲。
  bool get autoPlayOnLaunch => _autoPlayOnLaunch;

  /// 启动链路读自动播放开关：绕过异步加载竞态，直接看存档。
  ///
  /// 以前启动时读静态镜像，而 `load()` 是 unawaited 的 —— 首屏那一两秒里
  /// 镜像还是默认 false，于是「开了自动播放也不响」。
  static Future<bool> readAutoPlayOnLaunch() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_autoPlayOnLaunchKey) ?? autoPlayOnLaunchEnabled;
    } catch (_) {
      return autoPlayOnLaunchEnabled;
    }
  }

  /// 切歌淡入淡出。
  bool get crossfade => _crossfade;

  /// 无缝切换（双播放器交叉淡化）。
  bool get seamlessSwitch => _seamlessSwitch;

  /// 智能取链：跨平台换源。
  bool get crossSource => _crossSource;

  /// 网易云兜底（默认开）：汽水短片段自动由网易云接续整首。
  bool get neteaseFallback => _neteaseFallback;

  /// 酷狗兜底（默认开）：网易云兜底也播不了时由酷狗接续。
  bool get kugouFallback => _kugouFallback;

  /// 跨平台换源的平台优先级。
  List<String> get crossSourceOrder => List.unmodifiable(_crossSourceOrder);

  /// 高音质（flac / 320k / 母带 / 录音室 / 无损）取不到时，是否自动降级 128k。
  bool get qualityFallback128Enabled => _qualityFallback128;

  /// 车机导航布局：0 = 顶栏大页签，1 = 左侧竖栏。
  int get carLayout => _carLayout;

  /// 歌词字号缩放系数，作用于播放页 / 全屏歌词页的所有歌词文字。
  double get lyricScale {
    switch (_lyricSize) {
      case 0:
        return 0.82;
      case 2:
        return 1.22;
      default:
        return 1.0;
    }
  }

  /// 歌词档位展示名。
  String get lyricSizeLabel {
    switch (_lyricSize) {
      case 0:
        return '小';
      case 2:
        return '大';
      default:
        return '中';
    }
  }

  /// 仅支持深色 / 浅色两种，默认深色（不跟随系统，避免被系统刷白）。
  ThemeMode get themeMode => _themeMode;

  /// 强调色模式：cover = 跟随当前歌曲封面动态取色；custom = 自选固定色。
  String get accentMode => _accentMode;

  /// 自选强调色；0 表示还没选过（跟随封面）。
  int get accentColor => _accentColor;

  Future<void> setAccentMode(String mode) async {
    _accentMode = mode == 'custom' ? 'custom' : 'cover';
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setString(_accentModeKey, _accentMode);
    } catch (e) {
      debugPrint('保存强调色模式失败：$e');
    }
  }

  Future<void> setAccentColor(int argb) async {
    _accentColor = argb;
    _accentMode = 'custom';
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setInt(_accentColorKey, argb);
      await prefs.setString(_accentModeKey, 'custom');
    } catch (e) {
      debugPrint('保存强调色失败：$e');
    }
  }

  SharedPreferences? _prefs;

  /// 等待 load() 完成（供备份恢复等启动流程等待真实数据）。
  Future<void> get ready => _loadGate.future;

  /// load 完成前挂起所有写入，避免偶发空读时把设置清掉。
  Completer<void> _loadGate = Completer<void>();

  Future<SharedPreferences?> _instance() async {
    if (_prefs != null) return _prefs;
    try {
      _prefs = await SharedPreferences.getInstance();
    } catch (e) {
      debugPrint('本地存储不可用：$e');
      _prefs = null;
    }
    return _prefs;
  }

  Future<void> load() async {
    _loadGate = Completer<void>();
    final prefs = await _instance();
    if (prefs == null) {
      if (!_loadGate.isCompleted) _loadGate.complete();
      return;
    }
    try {
      // 默认浅色；明确选过深色 / 跟随系统才用对应模式
      final themeRaw = prefs.getString(_themeKey);
      _themeMode = themeRaw == 'dark'
          ? ThemeMode.dark
          : (themeRaw == 'system' ? ThemeMode.system : ThemeMode.light);
      _accentMode = prefs.getString(_accentModeKey) == 'custom'
          ? 'custom'
          : 'cover';
      _accentColor = prefs.getInt(_accentColorKey) ?? 0;
      _quality = prefs.getString(_qualityKey) ?? '320k';
      try {
        final raw = prefs.getString(_platformQualityKey);
        if (raw != null && raw.isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            _platformQuality = decoded.map(
              (k, v) => MapEntry('$k', '$v'),
            );
          }
        }
      } catch (_) {}
      // 各平台音质互相独立：老版本只有一个全局音质，升级时先把它铺到
      // 每个平台（用户原先的选择不会丢），之后各平台各记各的，改一个
      // 平台不再带动其它平台。
      //
      // 汽水（sd）例外：已去掉「录音室音质(hires)」「超清全景声(atmos)」两档，
      // 默认走「无损」（flac，见 qualityFor）。老用户存过这两档的一次性迁到
      // flac，避免出现「面板上没有、却按已删档位取流」的错乱；其余选过的保留。
      for (final id in qualityPlatforms) {
        if (id == 'sd') {
          final v = _platformQuality['sd'];
          if (v == null || v.isEmpty || v == _quality ||
              v == 'hires' || v == 'atmos') {
            _platformQuality.remove('sd');
          }
          continue;
        }
        _platformQuality.putIfAbsent(id, () => _quality);
      }
      platformQualityStatic = Map<String, String>.of(_platformQuality);
      try {
        final explicit = prefs.getStringList(_explicitQualityKey);
        if (explicit != null && explicit.isNotEmpty) {
          explicitQualityKeys.addAll(explicit);
        }
      } catch (_) {}
      _qishuiSessionId = prefs.getString(_sessionKey) ?? '';
      _qishuiRecMode = prefs.getString(_recModeKey) ?? 'default';
      _qsDirectEnabled = prefs.getBool(_qsDirectKey) ?? true;
      QishuiDirect.instance.enabled = _qsDirectEnabled;
      _qishuiCookie = prefs.getString(_cookieKey) ?? '';
      QishuiDirect.instance.cookie = _qishuiCookie;
      _searchSource = prefs.getString(_searchSourceKey) ?? '';
      _updateUrl = prefs.getString(_updateKey) ?? '';
      _shareAudio = prefs.getBool(_shareAudioKey) ?? true;
      _outputChannel = prefs.getString(_outChannelKey) ?? 'auto';
      _outputBitDepth = prefs.getString(_outBitDepthKey) ?? 'auto';
      _outputSampleRate = prefs.getString(_outSampleRateKey) ?? 'auto';
      _autoBackup = prefs.getBool(_autoBackupKey) ?? true;
      _wallpaperPath = prefs.getString(_wallpaperKey) ?? '';
      _wallpaperBlur = prefs.getDouble(_wallpaperBlurKey) ?? 0;
      _soundEffect = prefs.getInt(_soundEffectKey) ?? 0;
      _engineEnabled = prefs.getBool(_engineEnabledKey) ?? true;
      _engineGain = (prefs.getDouble(_engineGainKey) ?? 0).clamp(0.0, 12.0);
      _engineOutput = prefs.getString(_engineOutputKey) ?? 'auto';
      _hxTuning = prefs.getInt(_hxTuningKey) ?? 0;
      _hxStrength = (prefs.getDouble(_hxStrengthKey) ?? 1.0).clamp(0.0, 1.0);
      _rememberPlay = prefs.getBool(_rememberPlayKey) ?? true;
      _lyricSize = (prefs.getInt(_lyricSizeKey) ?? 1).clamp(0, 2);
      _carLayout = (prefs.getInt(_carLayoutKey) ?? 0).clamp(0, 1);
      _preferTtml = prefs.getBool(_preferTtmlKey) ?? true;
      _lyricTranslation = prefs.getBool(_lyricTranslationKey) ?? false;
      _dockNoShrink = prefs.getBool(_dockNoShrinkKey) ?? false;
      _scanSkipShort = prefs.getBool(_scanSkipShortKey) ?? true;
      _lyricStatusBar = prefs.getBool(_lyricStatusBarKey) ?? true;
      _lyricOverlay = prefs.getBool(_lyricOverlayKey) ?? false;
      _lyricX = prefs.getDouble(_lyricXKey) ?? 0.5;
      _lyricY = prefs.getDouble(_lyricYKey) ?? 0.022;
      _lyricWidth = prefs.getDouble(_lyricWidthKey) ?? 0.86;
      _lyricColor = prefs.getInt(_lyricColorKey) ?? 0xFFFFFFFF;
      _lyricOverlayFont =
          (prefs.getDouble(_lyricOverlayFontKey) ?? 16).clamp(10.0, 34.0);
      _lyricOverlayLines = prefs.getInt(_lyricOverlayLinesKey) == 3 ? 3 : 2;
      _lyricOverlayLock = prefs.getBool(_lyricOverlayLockKey) ?? false;
      _lyricStatusBarNetease = prefs.getBool(_lyricStatusBarNeteaseKey) ?? true;
      // 1.52 本轮：自动播放默认开启（对齐气泡水Pro「重开自动续播」）。
      // 历史 v2 迁移曾把老用户强制关闭，现用 v3 一次性把所有存档打开；
      // 之后用户若手动关闭，尊重其选择不再覆盖。
      const autoPlayDefaultOnFlag = 'migration.autoPlayDefaultOn.v3';
      if (prefs.getBool(autoPlayDefaultOnFlag) != true) {
        await prefs.setBool(_autoPlayOnLaunchKey, true);
        await prefs.setBool(autoPlayDefaultOnFlag, true);
      }
      _autoSkip = prefs.getBool(_autoSkipKey) ?? true;
      autoSkipEnabled = _autoSkip;
      _preloadNext = prefs.getBool(_preloadNextKey) ?? true;
      _autoPlayOnLaunch = prefs.getBool(_autoPlayOnLaunchKey) ?? true;
      autoPlayOnLaunchEnabled = _autoPlayOnLaunch;
      _crossfade = prefs.getBool(_crossfadeKey) ?? true;
      _seamlessSwitch = prefs.getBool(_seamlessSwitchKey) ?? true;
      _crossSource = prefs.getBool(_crossSourceKey) ?? true;
      // 网易云 / 酷狗兜底已按需求取消：无论老用户之前存过什么，一律强制关闭。
      _neteaseFallback = false;
      neteaseFallbackEnabled = false;
      _kugouFallback = false;
      kugouFallbackEnabled = false;
      final crossOrder = prefs.getStringList(_crossSourceOrderKey);
      if (crossOrder != null && crossOrder.isNotEmpty) {
        // 一次性迁移：老用户顺序里带着 apple / sd2 / sd3 / mg，统一关掉
        const flag = 'migration.crossSource.defaultOff.v1';
        if (prefs.getBool(flag) != true) {
          _crossSourceOrder = crossOrder
              .where((e) => !{'apple', 'sd2', 'sd3', 'mg'}.contains(e))
              .toList(growable: false);
          await prefs.setBool(flag, true);
          await prefs.setStringList(
            _crossSourceOrderKey,
            List<String>.from(_crossSourceOrder),
          );
        } else {
          _crossSourceOrder = crossOrder;
        }
        // v2 迁移：旧默认没有酷狗 / 把 QQ 写成 qq 的，一次性补齐并去重。
        // 用户后来自己关掉的平台不会被强行加回来（只跑一次）。
        const flag2 = 'migration.crossSource.addAllPlatforms.v2';
        if (prefs.getBool(flag2) != true) {
          final fixed = <String>[];
          for (final id in _crossSourceOrder) {
            final v = id == 'qq' ? 'tx' : id;
            if (!fixed.contains(v)) fixed.add(v);
          }
          if (!fixed.contains('kg')) fixed.add('kg');
          _crossSourceOrder = fixed;
          await prefs.setBool(flag2, true);
          await prefs.setStringList(
            _crossSourceOrderKey,
            List<String>.from(_crossSourceOrder),
          );
        }
      }
      // 按需求彻底停用 128k 兜底：忽略历史偏好，始终 false。
      _qualityFallback128 = false;
      qualityFallback128 = _qualityFallback128;
    } catch (e) {
      debugPrint('读取设置失败：$e');
    }
    notifyListeners();
    if (!_loadGate.isCompleted) _loadGate.complete();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setString(
        _themeKey,
        mode == ThemeMode.dark
            ? 'dark'
            : (mode == ThemeMode.system ? 'system' : 'light'),
      );
    } catch (e) {
      debugPrint('保存主题失败：$e');
    }
  }

  Future<void> setQuality(String quality) async {
    _quality = quality;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setString(_qualityKey, quality);
    } catch (e) {
      debugPrint('保存音质失败：$e');
    }
  }

  /// 设置某个平台的音质，并立即作用到播放器（取流按平台走）。
  Future<void> setPlatformQuality(String platform, String quality) async {
    _platformQuality[platform] = quality;
    platformQualityStatic[platform] = quality;
    explicitQualityKeys.add(platform);
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setString(_platformQualityKey, jsonEncode(_platformQuality));
      await prefs.setStringList(
        _explicitQualityKey, explicitQualityKeys.toList(growable: false));
    } catch (e) {
      debugPrint('保存平台音质失败：$e');
    }
  }

  Future<void> setShareAudio(bool value) async {
    _shareAudio = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_shareAudioKey, value);
    } catch (e) {
      debugPrint('保存音频输出设置失败：$e');
    }
  }

  Future<void> setUpdateUrl(String value) async {
    _updateUrl = value.trim();
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setString(_updateKey, _updateUrl);
    } catch (e) {
      debugPrint('保存更新地址失败：$e');
    }
  }

  Future<void> setOutputOption(String key, String value) async {
    switch (key) {
      case _outChannelKey:
        _outputChannel = value;
      case _outBitDepthKey:
        _outputBitDepth = value;
      case _outSampleRateKey:
        _outputSampleRate = value;
    }
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setString(key, value);
    } catch (e) {
      debugPrint('保存音频输出设置失败：$e');
    }
  }

  /// 切换汽水推荐算法模式（默认 / 熟悉 / 为你推荐）。
  /// 记住当前搜索用的音源（不是设置项的开关）。
  Future<void> setSearchSource(String id) async {
    if (id == _searchSource) return;
    _searchSource = id;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setString(_searchSourceKey, id);
    } catch (_) {}
  }

  Future<void> setQsDirectEnabled(bool value) async {
    if (value == _qsDirectEnabled) return;
    _qsDirectEnabled = value;
    QishuiDirect.instance.enabled = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_qsDirectKey, value);
    } catch (e) {
      debugPrint('保存汽水直链开关失败：$e');
    }
  }

  /// 音乐漫游的合法模式：推荐 / 快乐时光 / 洗澡 / 通勤必听 / 夜晚 / Chill。
  /// 以前只放行前两个，其它一律归一成 default，导致新加的三个场景
  /// 点下去等于没点（模式没变，界面也纹丝不动）。
  static const _recModes = {
    'recommend',
    'familiar',
    'shower',
    'commute',
    'night',
    'default',
  };

  Future<void> setQishuiRecMode(String mode) async {
    final v = _recModes.contains(mode) ? mode : 'default';
    if (v == _qishuiRecMode) return;
    _qishuiRecMode = v;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setString(_recModeKey, v);
    } catch (e) {
      debugPrint('保存推荐模式失败：$e');
    }
  }

  Future<void> setQishuiCookie(String value) async {
    _qishuiCookie = value.trim();
    QishuiDirect.instance.cookie = _qishuiCookie;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setString(_cookieKey, _qishuiCookie);
    } catch (e) {
      debugPrint('保存汽水 Cookie 失败：$e');
    }
  }

  Future<void> setQishuiSessionId(String value) async {
    _qishuiSessionId = value.trim();
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setString(_sessionKey, _qishuiSessionId);
    } catch (e) {
      debugPrint('保存 sessionid 失败：$e');
    }
  }

  Future<void> setAutoBackup(bool value) async {
    _autoBackup = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_autoBackupKey, value);
    } catch (e) {
      debugPrint('保存自动备份开关失败：$e');
    }
  }

  Future<void> setRememberPlay(bool value) async {
    _rememberPlay = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_rememberPlayKey, value);
    } catch (e) {
      debugPrint('保存记忆播放开关失败：$e');
    }
  }

  Future<void> setCarLayout(int value) async {
    final v = value.clamp(0, 1);
    if (v == _carLayout) return;
    _carLayout = v;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setInt(_carLayoutKey, v);
    } catch (e) {
      debugPrint('保存车机布局失败：$e');
    }
  }

  Future<void> setSoundEffect(int index) async {
    _soundEffect = index;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setInt(_soundEffectKey, index);
    } catch (e) {
      debugPrint('保存声效失败：$e');
    }
  }

  Future<void> setEngineEnabled(bool value) async {
    _engineEnabled = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_engineEnabledKey, value);
    } catch (e) {
      debugPrint('保存音频引擎开关失败：$e');
    }
  }

  Future<void> setEngineGain(double db) async {
    final value = db.clamp(0.0, 12.0).toDouble();
    _engineGain = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setDouble(_engineGainKey, value);
    } catch (e) {
      debugPrint('保存音频引擎增益失败：$e');
    }
  }

  Future<void> setEngineOutput(String value) async {
    _engineOutput = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setString(_engineOutputKey, value);
    } catch (e) {
      debugPrint('保存音频引擎通路失败：$e');
    }
  }

  Future<void> setHxTuning(int index) async {
    _hxTuning = index;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setInt(_hxTuningKey, index);
    } catch (e) {
      debugPrint('保存品牌调音失败：$e');
    }
  }

  Future<void> setHxStrength(double value) async {
    final v = value.clamp(0.0, 1.0).toDouble();
    _hxStrength = v;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setDouble(_hxStrengthKey, v);
    } catch (e) {
      debugPrint('保存调音强度失败：$e');
    }
  }

  /// 设置歌词字号档位（0 小 / 1 中 / 2 大）。
  Future<void> setLyricSize(int value) async {
    final clamped = value.clamp(0, 2);
    if (clamped == _lyricSize) return;
    _lyricSize = clamped;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setInt(_lyricSizeKey, clamped);
    } catch (e) {
      debugPrint('保存歌词字号失败：$e');
    }
  }

  /// 在线音乐优先使用逐字歌词（TTML / QRC）。
  Future<void> setPreferTtml(bool value) async {
    if (value == _preferTtml) return;
    _preferTtml = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_preferTtmlKey, value);
    } catch (e) {
      debugPrint('保存逐字歌词开关失败：$e');
    }
  }

  /// 逐行歌词支持翻译（默认关）。
  Future<void> setLyricTranslation(bool value) async {
    if (value == _lyricTranslation) return;
    _lyricTranslation = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_lyricTranslationKey, value);
    } catch (e) {
      debugPrint('保存歌词翻译开关失败：$e');
    }
  }

  /// 不缩小底栏：打开后滑动不再把底栏收成圆。
  Future<void> setDockNoShrink(bool value) async {
    if (value == _dockNoShrink) return;
    _dockNoShrink = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_dockNoShrinkKey, value);
    } catch (e) {
      debugPrint('保存底栏开关失败：$e');
    }
  }

  /// 本地扫描跳过 1 分钟以下的音频。
  Future<void> setScanSkipShort(bool value) async {
    if (value == _scanSkipShort) return;
    _scanSkipShort = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_scanSkipShortKey, value);
    } catch (e) {
      debugPrint('保存扫描过滤开关失败：$e');
    }
  }

  /// 歌词状态栏（媒体通知显示当前歌词行）。
  Future<void> setLyricStatusBar(bool value) async {
    if (value == _lyricStatusBar) return;
    _lyricStatusBar = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_lyricStatusBarKey, value);
    } catch (e) {
      debugPrint('保存歌词状态栏开关失败：$e');
    }
  }

  /// 接入网易云歌词状态栏（缺失时从网易云曲库补全）。
  Future<void> setLyricOverlay(bool value) async {
    if (value == _lyricOverlay) return;
    _lyricOverlay = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_lyricOverlayKey, value);
    } catch (_) {}
  }

  Future<void> setLyricLayout({
    double? x,
    double? y,
    double? width,
    int? color,
    double? fontSize,
    int? lines,
    bool? lock,
  }) async {
    if (x != null) _lyricX = x;
    if (y != null) _lyricY = y;
    if (width != null) _lyricWidth = width;
    if (color != null) _lyricColor = color;
    if (fontSize != null) _lyricOverlayFont = fontSize.clamp(10.0, 34.0);
    if (lines != null) _lyricOverlayLines = lines == 3 ? 3 : 2;
    if (lock != null) _lyricOverlayLock = lock;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      if (x != null) await prefs.setDouble(_lyricXKey, x);
      if (y != null) await prefs.setDouble(_lyricYKey, y);
      if (width != null) await prefs.setDouble(_lyricWidthKey, width);
      if (color != null) await prefs.setInt(_lyricColorKey, color);
      if (fontSize != null) {
        await prefs.setDouble(_lyricOverlayFontKey, _lyricOverlayFont);
      }
      if (lines != null) {
        await prefs.setInt(_lyricOverlayLinesKey, _lyricOverlayLines);
      }
      if (lock != null) {
        await prefs.setBool(_lyricOverlayLockKey, _lyricOverlayLock);
      }
    } catch (_) {}
  }

  Future<void> setLyricStatusBarNetease(bool value) async {
    if (value == _lyricStatusBarNetease) return;
    _lyricStatusBarNetease = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_lyricStatusBarNeteaseKey, value);
    } catch (e) {
      debugPrint('保存网易云歌词状态栏开关失败：$e');
    }
  }

  /// 自动跳过无法播放的歌曲。
  Future<void> setAutoSkip(bool value) async {
    if (value == _autoSkip) return;
    _autoSkip = value;
    autoSkipEnabled = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_autoSkipKey, value);
    } catch (e) {
      debugPrint('保存自动跳过开关失败：$e');
    }
  }

  /// 预加载下一首。
  Future<void> setPreloadNext(bool value) async {
    if (value == _preloadNext) return;
    _preloadNext = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_preloadNextKey, value);
    } catch (e) {
      debugPrint('保存预加载开关失败：$e');
    }
  }

  /// 自动播放：进入软件后直接播放上次的歌曲。
  Future<void> setAutoPlayOnLaunch(bool value) async {
    if (value == _autoPlayOnLaunch) return;
    _autoPlayOnLaunch = value;
    autoPlayOnLaunchEnabled = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_autoPlayOnLaunchKey, value);
    } catch (e) {
      debugPrint('保存自动播放开关失败：$e');
    }
  }

  /// 智能取链：跨平台换源开关。
  Future<void> setCrossSource(bool value) async {
    if (value == _crossSource) return;
    _crossSource = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_crossSourceKey, value);
    } catch (e) {
      debugPrint('保存跨平台换源开关失败：$e');
    }
  }

  /// 网易云兜底已取消：开关永久关闭，忽略任何传入值。
  Future<void> setNeteaseFallback(bool value) async {
    _neteaseFallback = false;
    neteaseFallbackEnabled = false;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_neteaseFallbackKey, false);
    } catch (e) {
      debugPrint('保存网易云兜底设置失败：$e');
    }
  }

  /// 酷狗兜底已取消：开关永久关闭，忽略任何传入值。
  Future<void> setKugouFallback(bool value) async {
    _kugouFallback = false;
    kugouFallbackEnabled = false;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_kugouFallbackKey, false);
    } catch (e) {
      debugPrint('保存酷狗兜底设置失败：$e');
    }
  }

  /// 设置跨平台换源的平台优先级。
  Future<void> setCrossSourceOrder(List<String> order) async {
    _crossSourceOrder = List<String>.from(order);
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setStringList(_crossSourceOrderKey, _crossSourceOrder);
    } catch (e) {
      debugPrint('保存跨平台换源平台失败：$e');
    }
  }

  /// 高音质取不到时自动兜底 128k（默认开启，全音源通用）。
  Future<void> setQualityFallback128(bool value) async {
    if (value == _qualityFallback128) return;
    _qualityFallback128 = value;
    qualityFallback128 = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_qualityFallbackKey, value);
    } catch (e) {
      debugPrint('保存 128k 兜底开关失败：$e');
    }
  }

  /// 切歌淡入淡出。
  Future<void> setCrossfade(bool value) async {
    if (value == _crossfade) return;
    _crossfade = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_crossfadeKey, value);
    } catch (e) {
      debugPrint('保存淡入淡出开关失败：$e');
    }
  }

  /// 无缝切换。
  Future<void> setSeamlessSwitch(bool value) async {
    if (value == _seamlessSwitch) return;
    _seamlessSwitch = value;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setBool(_seamlessSwitchKey, value);
    } catch (e) {
      debugPrint('保存无缝切换开关失败：$e');
    }
  }

  Future<void> setWallpaperBlur(double value) async {
    final v = value.clamp(0.0, 30.0);
    if (_wallpaperBlur == v) return;
    _wallpaperBlur = v;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setDouble(_wallpaperBlurKey, v);
    } catch (e) {
      debugPrint('保存壁纸模糊设置失败：$e');
    }
  }

  Future<void> setWallpaper(String path) async {
    _wallpaperPath = path;
    notifyListeners();
    final prefs = await _instance();
    if (prefs == null) return;
    if (!_loadGate.isCompleted) await _loadGate.future;
    try {
      await prefs.setString(_wallpaperKey, path);
    } catch (e) {
      debugPrint('保存壁纸失败：$e');
    }
  }

  /// 导出为备份 JSON 的 settings 段（键损坏/缺失的字段直接跳过）。
  Map<String, dynamic> toJson() => {
    'themeMode': _themeMode == ThemeMode.dark
        ? 'dark'
        : (_themeMode == ThemeMode.system ? 'system' : 'light'),
    'quality': _quality,
    'qishuiSessionId': _qishuiSessionId,
    'qishuiRecMode': _qishuiRecMode,
    'updateUrl': _updateUrl,
    'shareAudio': _shareAudio,
    'outputChannel': _outputChannel,
    'outputBitDepth': _outputBitDepth,
    'outputSampleRate': _outputSampleRate,
    'autoBackup': _autoBackup,
    'soundEffect': _soundEffect,
    'rememberPlay': _rememberPlay,
    'lyricSize': _lyricSize,
    'preferTtml': _preferTtml,
    'dockNoShrink': _dockNoShrink,
    'scanSkipShort': _scanSkipShort,
    'lyricStatusBar': _lyricStatusBar,
    'lyricOverlay': _lyricOverlay,
    'lyricStatusBarNetease': _lyricStatusBarNetease,
    'autoSkip': _autoSkip,
    'kugouFallback': _kugouFallback,
  };

  /// 从备份 JSON 恢复 settings 段。逐字段校验类型，
  /// 单字段异常不影响其他字段，也不影响启动。
  Future<void> applyJson(Map<String, dynamic> json) async {
    final theme = json['themeMode'];
    if (theme is String &&
        (theme == 'dark' || theme == 'light' || theme == 'system')) {
      await setThemeMode(
        theme == 'dark'
            ? ThemeMode.dark
            : (theme == 'system' ? ThemeMode.system : ThemeMode.light),
      );
    }
    final quality = json['quality'];
    if (quality is String && quality.isNotEmpty) {
      await setQuality(quality);
    }
    final session = json['qishuiSessionId'];
    if (session is String) await setQishuiSessionId(session);
    final recMode = json['qishuiRecMode'];
    if (recMode is String) await setQishuiRecMode(recMode);
    final url = json['updateUrl'];
    if (url is String) await setUpdateUrl(url);
    final share = json['shareAudio'];
    if (share is bool) await setShareAudio(share);
    for (final entry in const {
      'outputChannel': _outChannelKey,
      'outputBitDepth': _outBitDepthKey,
      'outputSampleRate': _outSampleRateKey,
    }.entries) {
      final value = json[entry.key];
      if (value is String) await setOutputOption(entry.value, value);
    }
    final auto = json['autoBackup'];
    if (auto is bool) await setAutoBackup(auto);
    final fx = json['soundEffect'];
    if (fx is num) await setSoundEffect(fx.toInt());
    final remember = json['rememberPlay'];
    if (remember is bool) await setRememberPlay(remember);
    final lyric = json['lyricSize'];
    if (lyric is num) await setLyricSize(lyric.toInt());
    final ttml = json['preferTtml'];
    if (ttml is bool) await setPreferTtml(ttml);
    final lyricTrans = json['lyricTranslation'];
    if (lyricTrans is bool) await setLyricTranslation(lyricTrans);
    final statusBar = json['lyricStatusBar'];
    if (statusBar is bool) await setLyricStatusBar(statusBar);
    final statusBarNe = json['lyricStatusBarNetease'];
    if (statusBarNe is bool) await setLyricStatusBarNetease(statusBarNe);
    final autoSkip = json['autoSkip'];
    if (autoSkip is bool) await setAutoSkip(autoSkip);
    final kugouFb = json['kugouFallback'];
    if (kugouFb is bool) await setKugouFallback(kugouFb);
  }
}
