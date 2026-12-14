import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';

import 'listen_time.dart';
import 'log_service.dart';
import 'monitor_service.dart';
import 'media_service.dart';
import 'audio_engine.dart';
import 'song_cache.dart';
import 'stats_service.dart';
import 'qishui_car.dart';
import 'qishui_direct.dart';
import 'qishui_cit_direct.dart';
import 'guazi_api.dart';
import 'cloud_drive_service.dart';
import 'cloud_music_service.dart';
import 'local_music_service.dart';
import 'cloud_proxy.dart';
import '../core/exception_reporter.dart';
import '../core/app_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_track.dart';
import '../plugins/music_plugin.dart';
import '../platform/app_form.dart';
import '../plugins/plugin_manager.dart';
import 'license_service.dart';
import 'settings_store.dart';

/// 播放器：负责取流（交给插件）、播放队列与进度状态。
class PlayerService extends ChangeNotifier {
  PlayerService(this.plugins) {
    armBootSilent();
    _bindStreams();
  }

  /// 绑定播放器状态流。抽成方法是为了 [AudioPlayer] 坏态自愈重建后能重新绑定，
  /// 避免「一次坏链卡死 ExoPlayer 后必须重启应用」。
  void _bindStreams() {
    _subscriptions.add(
      _player.positionStream.listen((position) {
        _position = position;
        // 共存版：恢复「10% 预加载 + 双播放器交叉淡化」，与气泡水Pro式
        // 单播放器无缝（换源不留静音空档 + 直链缓存命中即播）双保险。
        _tickSeamless(position);
        // 已经真的出声了：进度在走就等于这一代已经起播成功，
        // 立刻收掉播放键的转圈。
        //
        // 之前只由 `_loadCurrent` 的 finally 收尾：取流链路后半段（兜底探测、
        // 音质预热、跨源竞速）没跑完时，进度条明明已经在走、声音也在放，
        // 中间那颗按钮却还转十几秒 —— 视频里 0:04 / 0:09 仍在转圈就是它。
        if (_loading &&
            _loadStartTs > 0 &&
            position > const Duration(milliseconds: 600) &&
            DateTime.now().millisecondsSinceEpoch - _loadStartTs > 1200) {
          _markAudible();
        }
        // 进度条按秒刷新即可：positionStream 每秒会来多次，
        // 每次都 notifyListeners 会让整棵底栏/播放页重建，白白耗电发热。
        final sec = position.inSeconds;
        // 听歌时长：只统计「真在播 + 有歌」时前进的秒数。跳转/缓冲的大跳变
        // 由 ListenTime.add 自己夹掉，不会把一次拖进度条算成几百秒。
        if (_playing && _current != null && sec > _lastNotifiedSec) {
          ListenTime.instance.add(sec - _lastNotifiedSec);
        }
        if (sec == _lastNotifiedSec) return;
        _lastNotifiedSec = sec;
        // 记忆播放：每 10 秒落一次盘（写入很轻，但 SharedPreferences
        // 异步写盘会带来 IO 抖动，5 秒一次在长播时会有周期性微卡）
        if (rememberPosition &&
            _playing &&
            _current != null &&
            DateTime.now().difference(_lastPosSave).inSeconds >= 10) {
          _lastPosSave = DateTime.now();
          unawaited(_savePosition());
        }
        notifyListeners();
      }),
    );
    _subscriptions.add(
      _player.durationStream.listen((duration) {
        if (duration != null) {
          // 直链带了真实时长（url#秒）时以它为准：just_audio 对导入的
          // 外部源常先上报 0 或上一首的残值，直接覆盖会让进度条一直
          // 对不上真实时长。播放器报出有效值且明显更长时才更新。
          final hint = _urlHintDuration;
          if (hint != null && hint > Duration.zero) {
            if (duration > hint) _duration = duration;
          } else {
            _duration = duration;
          }
          // 网易云整首接续的唯一入口：只认播放器实测时长落在 30~52 秒
          // 的汽水试听片段，命中后才就地接整首，不切歌 / 不暂停。
          _maybeContinueShortClip(duration);
          notifyListeners();
        }
      }),
    );
    // 音频会话一建立就把原生 DSP 挂上去（切歌 / 重建会话都会重新给 id）
    _subscriptions.add(
      _player.androidAudioSessionIdStream.listen((id) {
        if (id != null && id > 0) unawaited(SaltFxEngine.attachSession(id));
      }),
    );
    unawaited(SaltFxEngine.attachSession(_player.androidAudioSessionId));
    _subscriptions.add(
      _player.playerStateStream.listen((state) {
        // 冷启动保持暂停：系统（车机 / 蓝牙 / 部分 ROM）重建上次媒体会话时
        // 会自己下发一次 play，不拦就是「一打开软件就自动唱歌」。这里直接
        // 压回暂停；用户自己点播放会先 releaseBootHold，不受影响。
        final blocked = state.playing && _bootHold;
        if (blocked) {
          LogService.instance.write('info', '[启动] 拦下自动播放');
          unawaited(_player.pause().catchError((_) {}));
        }
        final playingNow = state.playing && !blocked;
        final prevPlaying = _playing;
        // 用户刚点过播放/暂停：原生状态还没追上时，按钮继续跟随手指，
        // 不让晚到的一帧旧状态把图标闪回去（点击延迟的观感根源）。
        final intent = _intentActive ? _playIntent : null;
        if (intent != null) {
          if (playingNow == intent) {
            _clearPlayIntent(); // 原生已追上，交还真实状态
            _playing = playingNow;
          } else {
            _playing = intent;
          }
        } else {
          _playing = playingNow;
        }
        final changed = prevPlaying != playingNow;
        // 播放长时间转圈检测：从点歌到真正出声超过阈值，上报「spinning」。
        if (playingNow && _loadStartTs > 0) {
          final waited = DateTime.now().millisecondsSinceEpoch - _loadStartTs;
          if (waited >= 8000) {
            ExceptionReporter.instance.report(
              'spinning',
              '播放起播耗时过长（${waited}ms）：${_current?.title ?? ''}',
              extra: 'source=${_current?.source}',
            );
          }
          _loadStartTs = 0;
        }
        // 播放器已经进入播放态且缓冲就绪：这一代确实起播了，转圈立刻收掉，
        // 不再等 `_loadCurrent` 后半段（兜底 / 预热）跑完才收尾。
        if (playingNow &&
            _loading &&
            state.processingState == ProcessingState.ready) {
          _markAudible();
        }
        if (state.processingState == ProcessingState.completed) {
          _onCompleted();
        }
        // 播放/暂停状态一变就刷新通知栏。
        //
        // 这是「通知栏点播放没反应」的真正根因：暂停时如果通知没被重推，
        // 它会一直停在「暂停」按钮 + playing=true。用户再点，系统发出去的
        // 还是 pause 命令，等于原地空转，看起来就是点了没反应。
        if (changed) _media?.sync(this, force: true);
        notifyListeners();
      }),
    );
  }

  final PluginManager plugins;
  // 非 final：ExoPlayer 在坏链 / 过期直链上会卡进 loading 状态永不回调，
  // 一旦卡死该实例之后所有 setUrl 都排队等死（表现就是「必须重启应用」）。
  // 检测到这种进程级坏态时，整只 AudioPlayer 换掉即可原地自愈。
  AudioPlayer _player = _createPlayer();
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  /// 安全创建播放器：音效管线在部分设备上构造会抛
  /// 「PlatformException: Cannot initialize effect engine」，这里兜底退回
  /// 无音效的裸播放器，保证任何设备都能起播（调音没了也比放不出声强）。
  static AudioPlayer _createPlayer() {
    try {
      return AudioPlayer(
        audioPipeline: SaltFxEngine.pipeline(),
        audioLoadConfiguration: _loadConfig,
      );
    } catch (_) {
      return AudioPlayer(audioLoadConfiguration: _loadConfig);
    }
  }

  // 气泡水Pro式在线流缓冲调优 + 1.52 点歌即播：显式给 ExoPlayer 配缓冲参数。
  // 起播门槛从 3500ms 降到 700ms —— 这是「点下歌要等 3 秒多才出声」最直接
  // 的物理原因：ExoPlayer 必须缓冲满 bufferForPlaybackDuration 才肯起播。
  // 降到 700ms 后首帧几乎立刻出来（直链本身 300~800ms 就返回）。
  // 重缓冲 6s→2s 同理，断了之后更快接上。
  // 保留 maxBuffer 60s / minBuffer 15s / backBuffer 4s：首帧之后的继续缓冲
  // 窗口不变，网络波动仍被大缓冲吃掉，不会因起播快了就变得「播着卡一下」。
  static AudioLoadConfiguration get _loadConfig => AudioLoadConfiguration(
        androidLoadControl: const AndroidLoadControl(
          minBufferDuration: Duration(seconds: 15),
          maxBufferDuration: Duration(seconds: 60),
          bufferForPlaybackDuration: Duration(milliseconds: 700),
          bufferForPlaybackAfterRebufferDuration: Duration(seconds: 2),
          prioritizeTimeOverSizeThresholds: true,
          backBufferDuration: Duration(seconds: 4),
        ),
      );

  /// 连续坏链卡死计数（setUrl 超时 / 看门狗超时累加，成功起播清零）。
  int _stuckCount = 0;
  bool _rebuilding = false;

  /// 连续加载失败次数（成功起播清零）。
  ///
  /// 用来决定重建播放器时要不要继续挂 DSP 管线：连挂三首都失败，说明
  /// 可能正是音效管线 / 原生会话这一层把播放器弄死的——这时重建一个
  /// **不带音效**的裸播放器，先把声音放出来（宁可暂时没有调音，也绝不
  /// 让整个 App 进入「所有歌都放不了」的锁死态）。
  int _loadFailStreak = 0;

  /// 强制重建底层播放器，脱离 ExoPlayer 的坏态（不改上层任何引用）。
  /// 关键：实例替换在**本方法内同步完成**、不 await，调用方（切歌关键路径）
  /// 拿到的立即就是新实例；旧实例的 stop/dispose 一律丢后台，绝不阻塞切歌。
  /// 幂等 + 防重入。
  void _rebuildPlayer({bool withFx = true}) {
    if (_rebuilding) return;
    _rebuilding = true;
    try {
      final old = _player;
      for (final s in _subscriptions) {
        try {
          unawaited(s.cancel());
        } catch (_) {}
      }
      _subscriptions.clear();
      // 同步换实例 + 重绑流：从这一行起所有 _player.xxx 都落在干净实例上。
      // withFx=false：连败自救时先不要音效管线，优先保证能出声。
      _player = withFx
          ? _createPlayer()
          : AudioPlayer(audioLoadConfiguration: _loadConfig);
      _bindStreams();
      _stuckCount = 0;
      // 旧实例清理全部后台化：它可能正卡在坏链上，stop/dispose 都不能等。
      unawaited(() async {
        try {
          await old.stop().timeout(const Duration(milliseconds: 400));
        } catch (_) {}
        try {
          await old.dispose().timeout(const Duration(seconds: 2));
        } catch (_) {}
      }());
      unawaited(SaltFxEngine.attachSession(_player.androidAudioSessionId));
      debugPrint('播放器坏态已自愈重建（无需重启应用）');
      ExceptionReporter.instance.report(
        'other',
        '播放器坏态已自动重建（连续切歌卡死）',
        extra: 'seq=$_loadSeq',
      );
    } catch (_) {
    } finally {
      _rebuilding = false;
    }
  }

  final List<MusicTrack> _queue = [];

  /// 播放列表上限：一次播放的队列最多支持一千首。
  static const int maxQueue = 1000;
  int _index = -1;
  MusicTrack? _current;
  String _quality = '320k';

  /// 播放页音质标识：按当前歌曲所属平台自动识别的实际音质。
  String _effectiveQuality = '320k';

  /// 汽水漫游期间用户**手动切过**的档位。
  ///
  /// 漫游默认走「录音室音质」，但平台持久化的档位是 128k（标准），
  /// 以前一进漫游就被它按回标准音质。现在漫游只认这份「本会话覆盖」：
  /// 用户没切过就一直录音室，切过就严格按切过的来；离开漫游（播到
  /// 非漫游曲目）自动清空。
  String? _roamQualityOverride;

  /// 供音质面板显示当前漫游实际生效的档位。
  String? get roamQualityOverride => _roamQualityOverride;

  /// 实际取流平台（换源后为备用平台）：播放页据此显示对应平台的音质名。
  String _effectiveSource = '';
  bool _loading = false;

  /// 上一首**真正成功 setUrl** 的曲目 uid。冷启动恢复 / 上次取流失败时为空，
  /// 这时再点同一首歌必须重新取流，不能只调 play()（点了没声音 → 要点两次）。
  String? _loadedUid;

  /// 加载看门狗：无论取流链路卡在哪一步（插件沙箱 / 死接口 / 断网），
  /// 最多转 5 秒就必须停下来给结论，绝不无限转圈。
  Timer? _loadWatchdog;
  String? _error;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  /// 本次起播的直链携带的真实时长（LX `url#秒` / 脚本 duration 字段）。
  /// 按「实际播放的 url」精确查到，作为进度条的权威值：播放器对外部源
  /// 常先报 0 / 上一首残值，不能让它把已知的真实时长冲掉。
  /// 切歌时清空，避免带到下一首。
  Duration? _urlHintDuration;
  bool _playing = false;

  /// 用户是否明确「暂停」过（true=用户要停）。
  ///
  /// 这跟 [_playIntent] 不同：[_playIntent] 只压 3 秒的按钮图标闪动，
  /// 而这里的语义是**长期意图**——只要用户点了暂停，后续任何异步链路
  /// （取流完成后的起播、2 秒兜底重播、断流恢复、酷狗接续、卡死兜底、
  /// 无缝交接）都不允许自己再把声音放出来。
  ///
  /// 之前没有这个标志，正好解释了用户反馈的三连：
  ///   · 取流中途点暂停——`toggle()` 在 `_loading` 时直接 return，暂停被丢弃；
  ///   · 取流完成后 `_loadCurrent` 无条件 `play()` —— 声音突然自己出来；
  ///   · 2 秒兜底 / 断流恢复又各 `play()` 一次 —— 「莫名其妙又自己播放了」。
  bool _userPaused = false;

  /// 用户最近一次「播放 / 暂停」意图（true=要播，false=要停）。
  ///
  /// just_audio 的 playerStateStream 在部分机型 / 蓝牙 / 车机上会晚一拍，
  /// 甚至在 pause() 之后还补发一帧 playing=true。若直接把流里的状态写回
  /// _playing，界面就会「点暂停 → 图标闪回暂停中 → 半秒后才真的停」，
  /// 用户感知就是「点了要等一下才响应」。这里用意图标记压住这段窗口：
  /// 意图未达成期间界面只跟随手指，直到原生状态追上来（或超时兜底）。
  bool? _playIntent;
  DateTime? _playIntentAt;
  static const Duration _playIntentTtl = Duration(milliseconds: 3000);

  void _setPlayIntent(bool v) {
    _playIntent = v;
    _playIntentAt = DateTime.now();
  }

  bool get _intentActive {
    final at = _playIntentAt;
    if (_playIntent == null || at == null) return false;
    if (DateTime.now().difference(at) > _playIntentTtl) {
      _playIntent = null;
      _playIntentAt = null;
      return false;
    }
    return true;
  }

  void _clearPlayIntent() {
    _playIntent = null;
    _playIntentAt = null;
  }

  bool _shuffle = false;

  /// 随机播放记忆：一轮内记录已经播过的下标，避免同一首反复出现。
  /// 全部播完后自动开启新一轮（保留当前这首，其余清空）。
  final Set<int> _shufflePlayed = <int>{};

  /// 随机模式下挑下一首：优先没播过的，避开当前这首；
  /// 一轮播完则重置记忆并重新开一轮，保证「记忆播放」既不重复也不卡死。
  ///
  /// [commit]=false 时只「预览」不写记忆（预取 _seamlessNextIndex 用），
  /// 真正切歌时再以 commit=true 定下来，避免预取把记忆提前消费掉。
  int _nextShuffleIndex({bool commit = true}) {
    final n = _queue.length;
    if (n <= 1) return _index;
    final played = Set<int>.from(_shufflePlayed);
    if (_index >= 0 && _index < n) played.add(_index);
    // 一轮播完：只保留当前这首，其余清空，重新开一轮
    if (played.length >= n) {
      played
        ..clear()
        ..add(_index);
    }
    final remaining = <int>[];
    for (var i = 0; i < n; i++) {
      if (!played.contains(i)) remaining.add(i);
    }
    if (remaining.isEmpty) return _index;
    final pick =
        remaining[DateTime.now().microsecondsSinceEpoch % remaining.length];
    if (commit) {
      _shufflePlayed
        ..clear()
        ..addAll(played)
        ..add(pick);
    }
    return pick;
  }

  /// 默认「顺序播放」（播完一整张列表再停，不卡在单曲循环）。
  /// 用户仍可在外壳的播放列表里手动切到单曲循环，切换状态会落盘。
  bool _repeat = false;
  double _volume = 1.0;

  /// 车机端默认「CarPlay」版式（苹果 CarPlay 大封面），其余端默认 Apple Music。
  String _skin = DeviceForm.current == AppForm.car ? 'carplay' : 'apple';

  /// 横屏专属模式（目前只有 'wave' 光波），null = 关闭。
  ///
  /// 它**不占用** [skin]：光波只是叠加在「当前播放页皮肤」上的一层横屏模式，
  /// 退出横屏就回到 [_skin] 本身，用户选过的经典 / 星澜等不会被 wave 覆盖掉。
  String? _landscapeMode;

  String? get landscapeMode => _landscapeMode;

  bool get landscapeOn => _landscapeMode != null;

  /// 真正拿去渲染的皮肤：横屏模式优先，其余就是用户选的 [skin]。
  String get effectiveSkin => _landscapeMode ?? skin;

  /// 开关横屏专属（null = 关闭）。关闭后回到当前播放页皮肤，不做任何改写。
  void setLandscapeMode(String? mode) {
    if (_landscapeMode == mode) return;
    _landscapeMode = mode;
    notifyListeners();
    SharedPreferences.getInstance()
        .then((p) {
          if (mode == null) return p.remove('player.landscapeMode');
          return p.setString('player.landscapeMode', mode);
        })
        .catchError((_) => false);
  }

  /// 预加载下一首（提前解析地址，切歌秒开）。
  /// 恢复为 true：切歌秒开靠它提前把下一首直链抓回来命中缓存。
  bool preloadNext = true;

  /// 队列续接：播到队尾前自动补一批（汽水推荐流用它续 20 首）。
  Future<List<MusicTrack>> Function()? queueExtender;

  /// 每首歌真正开始时回调：用于把「真实播放」写进听歌历史，
  /// 让推荐画像和「听过的歌不重推」用的是全量播放记录，而不只是搜索页点过的歌。
  void Function(MusicTrack track)? onTrackStarted;
  bool _extending = false;

  /// 正在补队列的 Future：后台补歌还没结束时用户点「下一首」，
  /// 复用同一个 Future 等它出结果，而不是被 _extending 挡回 0 卡住。
  Future<int>? _extendFuture;

  /// 手动补一批到队尾，返回实际新增条数。
  Future<int> extendQueueNow() {
    final running = _extendFuture;
    if (running != null) return running;
    late final Future<int> fut;
    fut = _extendQueueNowInner().whenComplete(() {
      _extendFuture = null;
    });
    _extendFuture = fut;
    return fut;
  }

  Future<int> _extendQueueNowInner() async {
    final fn = queueExtender;
    if (fn == null || _extending) return 0;
    _extending = true;
    try {
      final more = await fn();
      final existing = _queue.map((e) => e.uid).toSet();
      final fresh = more.where((t) => !existing.contains(t.uid)).toList();
      if (fresh.isEmpty) return 0;
      // 同样守住 1000 首上限
      final room = maxQueue - _queue.length;
      if (room > 0) _queue.addAll(fresh.take(room));
      // 续上的歌也要进存档：重启后往下听不会断在续播处
      unawaited(_saveQueue());
      notifyListeners();
      return fresh.length;
    } catch (_) {
      return 0;
    } finally {
      _extending = false;
    }
  }

  /// 当前曲目是否由「网易云兜底接续」整首播放。
  /// 播放页据此在歌名旁显示「网易云兜底」，只有真接续才为 true。
  bool _neteaseFallbackActive = false;
  bool get neteaseFallbackActive => _neteaseFallbackActive;

  /// 当前曲目是否由「可用音源·酷狗」接续整首（汽水试听片段 / 播放失败）。
  /// 播放页据此在歌名旁显示「酷狗兜底」。
  bool _kugouFallbackActive = false;
  bool get kugouFallbackActive => _kugouFallbackActive;

  /// 已经就短片段做过一次网易云接续的曲目，避免换上的链接又触发一次。
  final Set<String> _clipContinued = {};

  /// 切歌淡入淡出（双播放器交叉淡化）。共存版恢复默认开启。
  bool crossfade = true;

  /// 共存版：恢复「10% 预加载 + 双播放器交叉淡化 + 起播后预取」，
  /// 已缓存直链时 700ms 快速交叉淡化接上，消除切歌静音空档；
  /// 单播放器的直链缓存命中即播与 700ms 起播缓冲也一并保留，双保险。
  bool seamlessSwitch = true;

  /// 备用播放器：10% 起就存在（已 setUrl 缓冲、音量 0、未 play），
  /// 交接完成后顶替主播放器。
  AudioPlayer? _seamlessPlayer;

  /// 目标歌曲与已解析直链；uid 用来判断预加载是不是当前这首要的。
  String _seamlessUid = '';
  String _seamlessUrl = '';

  /// 直链解析 / 缓冲是否正在进行（防止同一首重复发起）。
  bool _seamlessResolving = false;
  /// 备用播放器是否已经缓冲到位（setUrl 成功、静音、可随时 play）。
  bool _seamlessReady = false;
  /// 交叉淡化是否正在进行（_onCompleted 据此忽略旧播放器的结束事件）。
  bool _seamlessFading = false;
  /// 当前这首是否已经触发过交接（防止同一首反复触发）。
  bool _seamlessDone = false;

  /// 生成号：任何一次 abort / 正常加载都会自增，正在跑的解析与淡化据此作废。
  int _seamlessGen = 0;

  /// 上一次预加载失败的时间（失败后短暂冷却再重试）。
  DateTime? _seamlessFailAt;
  /// 队尾补队列的节流时间戳。
  DateTime? _seamlessExtendAt;
  /// 交接完成后的保护窗口：期间忽略旧播放器迟到的 completed。
  DateTime? _seamlessHandoffUntil;

  /// 正在进行的预加载（防止重复解析同一首）。
  String? _prefetchingUid;
  Timer? _fadeTimer;
  MiuAudioHandler? _media;

  /// 由 MediaService 初始化后挂载；为空表示通知不可用。
  void attachMedia(MiuAudioHandler handler) {
    _media = handler;
    handler.sync(this, force: true);
  }

  Timer? _durTimer;

  /// 短轮询补时长：只在播放器还没报 duration 时跑，拿到就停。
  /// 外部歌曲（导入的 LX 音源、在线歌单）最容易遇到「时长一直为空」。
  void _pollDuration() {
    _durTimer?.cancel();
    var tries = 0;
    _durTimer = Timer.periodic(const Duration(milliseconds: 400), (t) {
      final d = _player.duration;
      if (d != null && d > Duration.zero) {
        // 直链已带真实时长时，只有播放器报出更长的有效值才更新，
        // 不让 0 / 偏短的残值把进度条带偏。
        final hint = _urlHintDuration;
        final effective = (hint != null && hint > Duration.zero && d <= hint)
            ? hint
            : d;
        if (effective != _duration) {
          _duration = effective;
          notifyListeners();
        }
        t.cancel();
        return;
      }
      if (++tries >= 20) t.cancel();
    });
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    _media?.sync(this);
  }

  bool _shareAudio = true;
  DateTime? _sleepAt;
  Timer? _sleepTimer;
  static const _lastKey = 'player.last';
  static const _posKey = 'player.lastPos';

  /// 整条播放队列（顺序 + 当前下标）：进程被杀后重启，列表原样回来。
  static const _queueKey = 'player.queue';

  /// 落盘上限：推荐流会一直续歌，队列可能有几千首，没必要全存。
  static const _queueMax = 400;

  /// 记忆播放开关（由设置页 / 启动流程写入）：为 false 时不记录进度。
  bool rememberPosition = true;

  /// 自动跳过无法播放的歌曲（取流失败 / 起播长时间转圈时自动切下一首，
  /// 连续失败 3 首后停止，避免网络异常时无限切歌）。
  /// 默认开启：坏链不该让播放页停在 0:00 一直转圈或干脆不动。
  bool autoSkip = true;
  int _skipStreak = 0;

  /// 实际是否允许自动跳过：实例开关 × 设置值。
  /// （实例字段由设置页写入；静态值是启动加载时的持久化结果，
  ///  两者取与，避免「重启后设置里的关没生效」）
  bool get _autoSkipOn => autoSkip && SettingsStore.autoSkipEnabled;

  /// 取流世代号。
  ///
  /// 每次 [_loadCurrent] 自增；任何异步结果（解析直链 / 缓存下载 / setUrl）
  /// 回来时，只要世代号已经变了，说明用户已经切到别的歌了 —— 立刻丢弃，
  /// 绝不能再把上一首的音频源塞进播放器。
  /// 这是「快速切下一首结果播的还是上一首」（对不上歌）的根因修正。
  int _loadSeq = 0;

  /// 点歌起播时间戳：用于「播放长时间转圈」检测（起播到真正出声超过阈值即上报）。
  int _loadStartTs = 0;

  /// 真的出声了：收掉转圈与 10s 看门狗。
  ///
  /// 转圈只该表示「还在取流 / 还没出声」。一旦播放器进度开始推进（或
  /// playing=true 且已就绪），再转下去就是骗人 —— 用户看到的是「明明在放，
  /// 按钮还在转」。看门狗也一起撤掉：它只为「一直没出声」兜底。
  void _markAudible() {
    _loadStartTs = 0;
    _loadWatchdog?.cancel();
    _loadWatchdog = null;
    if (!_loading) return;
    _loading = false;
    notifyListeners();
  }

  /// 本次点歌来自哪个入口通道：'search'（搜索框）/ 'playlist'（歌单等）。
  /// 传给 PluginManager.resolveUrl 用来隔离 in-flight，两个通道互不复用
  /// 对方的取流 Future，一个卡住不会连累另一个。
  String _playChannel = 'playlist';

  /// 启动时待恢复的进度（取流成功后 seek 过去）。
  Duration? _pendingSeek;
  String? _pendingSeekUid;

  /// 本次加载实际恢复过的进度（2 秒保险块用来校验 seek 是否生效，
  /// 绝不能对它重新 setUrl——那会把进度抹回 0）。
  String? _restoredSeekUid;
  Duration? _restoredSeekTarget;
  DateTime _lastPosSave = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastNotifiedSec = -1;

  List<MusicTrack> get queue => List.unmodifiable(_queue);
  MusicTrack? get current => _current;

  /// 网盘曲目在后台补全（封面 / 匹配 id）后，把队列里的同一首换成新版本。
  void replaceInQueue(MusicTrack track) {
    final i = _queue.indexWhere((e) => e.uid == track.uid);
    if (i >= 0) _queue[i] = track;
    if (_current?.uid == track.uid) {
      _current = track;
      notifyListeners();
    }
  }

  /// 本地歌曲的封面兜底：封面地址为空 / 指向的文件已被清理时，
  /// 直接从音频文件里再抽一次内嵌图，抽到就替换队列项刷新界面。
  Future<void> _healLocalMeta(MusicTrack track) async {
    if (track.source != 'local') return;
    if ('${track.extra['path'] ?? ''}'.isEmpty) return;
    try {
      final path = await LocalMusicService.instance.coverForTrack(track);
      if (path == null || path.isEmpty) return;
      if (_current?.uid != track.uid) return;
      final url = 'file://$path';
      if (track.cover == url) return;
      replaceInQueue(track.copyWith(cover: url));
    } catch (_) {}
  }

  String get quality => _quality;

  /// 播放页音质标识：按当前歌曲所属平台自动识别的实际音质。
  String get effectiveQuality => _effectiveQuality;

  /// 实际取流平台：换到备用源后返回备用平台 id（音质名跟随该平台）。
  String get effectiveSource =>
      _effectiveSource.isEmpty ? (_current?.source ?? '') : _effectiveSource;

  /// 应用声效预设（Android 均衡器，失败静默）。
  /// 走引擎统一入口：引擎关闭时不会偷偷把均衡器打开。
  Future<void> applySoundEffect(int index) =>
      SaltFxEngine.configure(presetIndex: index);

  /// 应用 SP 音频输出设置（总开关 + 响度增强增益）。
  Future<void> applyAudioEngine({
    required bool enabled,
    required double gainDb,
  }) => SaltFxEngine.configure(enabled: enabled, gainDb: gainDb);

  /// 应用栖音调音Pro 品牌调音（苹果 / Bose / JBL / Harman）。
  Future<void> applyHxTuning(int index, double strength) =>
      SaltFxEngine.configure(hxTuning: index, hxStrength: strength);
  bool get isLoading => _loading;
  String? get error => _error;
  Duration get position => _position;
  Duration get duration => _duration;
  /// 播放按钮图标用这个值。
  ///
  /// 用户刚点过播放 / 暂停、原生还在路上时，**必须跟随手指**：
  /// 以前这里只读 `_playing`，部分机型 / 蓝牙 / 车机的 pause 回调会晚
  /// 一帧甚至不回调，于是「声音已经停了，按钮还挂着暂停图标，要点第二下
  /// 才翻过来」。现在意图有效期内直接返回用户点的那个状态。
  bool get isPlaying => _intentActive ? (_playIntent ?? _playing) : _playing;

  /// 1.51g：是否「用户已经点过歌 / 播过」——用于外壳 showMini。
  ///
  /// 1.51f 曾用 [_loadedUid]!=null（取流成功）判断，结果首页点汽水榜单 /
  /// 漫游 / 精选歌单的歌曲时，取流还在跑或一时失败，[_loadedUid] 一直为空，
  /// 迷你播放条就「不出现」。用户点歌的意图已经明确，迷你条应当**立即**
  /// 出现（哪怕还在转圈 / 稍后失败），而不是等取流成功。
  ///
  /// 现在改用 [_userPlayed]：任何一次用户主动播放（点歌 / 播放键 / 切歌 /
  /// 通知栏 / 队列点歌，统一都走 [releaseBootHold]）都会把它置 true，
  /// 迷你条随之出现。冷启动 restoreLast 只恢复上次歌曲显示歌名，
  /// 走的是 bootHold 路径、不调 releaseBootHold，[_userPlayed] 仍为 false，
  /// 于是「首次进软件不播放就不出迷你条」的既有需求继续成立。
  bool get hasPlayback => _userPlayed || _loadedUid != null;

  /// 用户是否主动发起过播放（见 [hasPlayback]）。冷启动恢复不算。
  bool _userPlayed = false;

  bool get shuffle => _shuffle;
  bool get repeat => _repeat;
  double get volume => _volume;

  /// 不同音源的直链对 Referer / UA 有要求，缺了会被 CDN 拒绝（表现为无声）。
  static Map<String, String> headersFor(
    String source, {
    Map<String, dynamic>? extra,
  }) {
    // 导入的 LX 音源会给平台 id 加前缀（lx2:kg / lx2_wy / mf_tx …
    // 以及米饭这类「插件在前、平台在后」的 custom1:wy）。直链本身仍是
    // 各平台 CDN，照样校验 Referer / UA —— 以前这里拿原始 source 去 switch，
    // 带前缀的一律落到 default 返回空头，ExoPlayer 直接 403，表现就是
    // 「导入音源后汽水 / 酷狗 / QQ / 网易云有一部分歌播放不了」。
    // 统一走音质面板同一套归一规则，带前缀的写法也能命中平台头。
    source = SettingsStore.qualityKeyOf(source);
    switch (source) {
      case 'cloud':
        // 网盘直链：夸克 CDN 校验 PC UA + Referer，123 认手机 UA；
        // 缺头会被 CDN 403（表现为「加载出文件但播放失败」）。
        // 注意 CloudProvider.key 对 123 是 '123'，不是 'pan123'。
        return ('${extra?['cloudProvider'] ?? ''}' == '123')
            ? const {
                'User-Agent':
                    'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
                    '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36',
                'Referer': 'https://www.123pan.com/',
                'Origin': 'https://www.123pan.com',
              }
            : const {
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
                    '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
                'Referer': 'https://pan.quark.cn/',
                'Origin': 'https://pan.quark.cn',
              };
      case 'sd':
      case 'qishui_car':
        return const {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
          'Referer': 'https://www.douyin.com/',
          'Origin': 'https://www.douyin.com',
        };
      case 'kg':
        return const {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
          'Referer': 'https://www.kugou.com/',
        };
      case 'wy':
        return const {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
          'Referer': 'https://music.163.com/',
        };
      case 'tx':
        // QQ 音乐：部分聚合脚本返回的直链对 Referer / UA 敏感，
        // 空头时 CDN 会回 403「加载成功但没声」。
        return const {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
          'Referer': 'https://y.qq.com/',
        };
      case 'kw':
        return const {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
          'Referer': 'https://www.kuwo.cn/',
        };
      case 'mg':
        return const {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
          'Referer': 'https://music.migu.cn/',
        };
      case 'bilibili':
      case 'bili':
        // B 站音频直链校验 UA + Referer，缺了会 403 无声
        return const {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36',
          'Referer': 'https://www.bilibili.com/',
          'Origin': 'https://www.bilibili.com',
        };
      default:
        return const {};
    }
  }

  /// 是否汽水系音源（sd/sd2/sd3/qs）：统一走网关直链取完整版音频。
  static bool _isQishuiSource(String source) {
    // 用和音质设置同一套归一：`qyjh_qs` / `lx2_sd` / `qishui_car` 这类
    // 带前缀的写法也认得出来。以前只判 sd / qs 前缀，导入脚本的汽水源
    // 会被当成「普通平台」，于是不走网关、档位也被脚本默认值压回 128k。
    if (source.trim().isEmpty) return false;
    return SettingsStore.qualityKeyOf(source) == 'sd';
  }

  /// 是否与其他应用共享音频输出（不抢占音频焦点）。
  Future<void> setShareAudio(bool value) async {
    _shareAudio = value;
    await _applyAudioSession();
  }

  bool _sessionReady = false;

  /// Android 音频会话 id（流光律动用它绑定系统 Visualizer）。
  int? get androidAudioSessionId => _player.androidAudioSessionId;

  Stream<int?> get androidAudioSessionIdStream =>
      _player.androidAudioSessionIdStream;

  Future<void> _applyAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(
        AudioSessionConfiguration(
          avAudioSessionCategory: AVAudioSessionCategory.playback,
          androidAudioAttributes: const AndroidAudioAttributes(
            contentType: AndroidAudioContentType.music,
            usage: AndroidAudioUsage.media,
          ),
          // 共享模式：只是让其他应用轻微降低音量，不打断它们，也不被它们打断
          androidAudioFocusGainType: _shareAudio
              ? AndroidAudioFocusGainType.gainTransientMayDuck
              : AndroidAudioFocusGainType.gain,
          androidWillPauseWhenDucked: false,
        ),
      );
      _sessionReady = true;
    } catch (e) {
      debugPrint('音频会话配置失败：$e');
    }
  }

  /// 播放页皮肤：classic（默认）/ apple（Apple Music 风格）。
  ///
  /// 未激活会员的设备只放行 [freeSkin]（流光）：存档里即便是别的皮肤，
  /// 也一律按流光渲染，避免「没激活却能用付费皮肤」。
  String get skin {
    if (DeviceForm.current != AppForm.car && !LicenseService.instance.premium) {
      return freeSkin;
    }
    return _skin;
  }

  /// 未激活卡密时只给「流光」皮肤（flow），其余皮肤不展示。
  static const String freeSkin = 'flow';

  /// 退出横屏专属后回到的皮肤 = 当前播放页皮肤本身。
  ///
  /// 光波不再占用 [skin]（改成 [landscapeMode]），所以这里永远拿得到
  /// 用户真正选过的那套；万一存档里还是旧的 wave，回落流光。
  String get skinBeforeWave => _skin == 'wave' ? freeSkin : _skin;

  void setSkin(String value) {
    // 手机端的「光波」是横屏模式而不是一套皮肤：走横屏通道，
    // 原来的播放页皮肤原样保留，退出横屏直接回它（未激活就是流光）。
    if (value == 'wave' && DeviceForm.current != AppForm.car) {
      setLandscapeMode('wave');
      return;
    }
    _skin = value;
    // 手动换皮肤 = 已经离开横屏专属：顺手把横屏模式关掉并落盘
    if (_landscapeMode != null) {
      _landscapeMode = null;
      SharedPreferences.getInstance()
          .then((p) => p.remove('player.landscapeMode'))
          .catchError((_) => false);
    }
    notifyListeners();
    // 选中即记住：下次启动恢复同一皮肤
    SharedPreferences.getInstance()
        .then((p) => p.setString('player.skin', value))
        .catchError((_) => false);
  }

  DateTime? get sleepAt => _sleepAt;

  Duration? get sleepRemaining {
    final at = _sleepAt;
    if (at == null) return null;
    final left = at.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// 睡眠定时：null 表示关闭。
  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (duration == null) {
      _sleepAt = null;
      notifyListeners();
      return;
    }
    _sleepAt = DateTime.now().add(duration);
    _sleepTimer = Timer(duration, () async {
      try {
        await _player.pause();
      } catch (_) {}
      _playing = false;
      _sleepAt = null;
      notifyListeners();
    });
    notifyListeners();
  }

  int get index => _index;

  /// 平台归一（与 PluginManager 同一套规则）：跨音源切歌时用来隔离坏态。
  static String _platformOf(String source) {
    var v = source.trim().toLowerCase();
    if (v.contains(':')) v = v.split(':').last;
    final m = RegExp(r'^[a-z][a-z0-9]*_([a-z]+)$').firstMatch(v);
    if (m != null) v = m.group(1)!;
    const alias = <String, String>{
      'tx': 'qq',
      'qqmusic': 'qq',
      'netease': 'wy',
      'kugou': 'kg',
      'kuwo': 'kw',
      'migu': 'mg',
      'qs': 'sd',
      'qishui': 'sd',
    };
    return alias[v] ?? v;
  }

  Future<void> playTrack(
    MusicTrack track, {
    List<MusicTrack>? queue,
    String channel = 'playlist',
  }) async {
    _playChannel = channel;
    _skipStreak = 0;
    // 跨音源切歌：上一平台的坏态计数不带到新音源。以前 QQ 歌单里一首
    // 失败把播放器判成坏态后，切到网易云 / 酷狗仍沿用那套坏态（0:00、
    // 播放键不亮、不再发起取流），这就是「跨音源连锁」的最后一段。
    if (_platformOf(_current?.source ?? '') != _platformOf(track.source)) {
      _stuckCount = 0;
      _loadFailStreak = 0;
    }
    releaseBootHold(); // 用户主动点歌：解除启动保持暂停
    _userPaused = false; // 用户主动点歌 = 要播，解除长期暂停意图
    // 点的就是当前这首：不重新取流（网盘会重新签发直链、界面还会卡一下），
    // 直接从 0 重播 —— 「再点一次」的直觉就是从头放。
    // 只有「当前这首确实加载过音源、且没有失败残留」才走下面的直接续播。
    // 冷启动恢复（bootHold）/ 上次取流失败时 _loadedUid 为空，必须重新取流
    // —— 以前无条件命中 same 就 return，第一次点击只打开播放页、要再点一次
    // 才出声，这就是「需要点击两次才能播放」的根因。
    final same =
        _current?.uid == track.uid && _loadedUid == track.uid && _error == null;
    if (queue != null && queue.isNotEmpty) {
      // 播放列表上限 1000 首：超出的直接丢弃，避免超大歌单拖垮内存 / 落盘
      _queue
        ..clear()
        ..addAll(queue.length > maxQueue ? queue.sublist(0, maxQueue) : queue);
      _shufflePlayed.clear();
      _index = _queue.indexWhere((e) => e.uid == track.uid);
      if (_index < 0) {
        _queue.insert(0, track);
        _index = 0;
      }
    } else if (!_queue.any((e) => e.uid == track.uid)) {
      if (_queue.length < maxQueue) _queue.add(track);
      _index = _queue.isEmpty ? 0 : _queue.length - 1;
    } else {
      _index = _queue.indexWhere((e) => e.uid == track.uid);
    }
    // 队列一变就落盘：被系统杀掉后重开，列表还是这一串（含后续待播）
    unawaited(_saveQueue());

    if (same) {
      // 点的就是当前这首：跟随当前播放进度，不重新取流、不回到 0
      // （网盘会重新签发直链、本地会重开文件，界面还会白闪一下）。
      _error = null;
      _loading = false;
      notifyListeners();
      try {
        if (!_player.playing) {
          await _player.play();
          _playing = true;
        }
        _media?.sync(this, force: true);
        unawaited(_healLocalMeta(track));
        return;
      } catch (_) {
        // 音频源已被回收：退回到重新取流
      }
    }

    await _loadCurrent();
  }

  /// 试一次「同源二次取流 + 重新 setUrl + 起播」，成功返回 true。
  /// 只重取**同一个音源**的直链：不换源、不动队列、不跳下一首。
  Future<bool> _retryAndPlay(
    MusicTrack track,
    String quality,
    bool Function() alive,
  ) async {
    final again = await _retryUrlFor(
      track,
      quality,
    ).timeout(const Duration(seconds: 8), onTimeout: () => null);
    if (again == null || again.isEmpty) return false;
    if (!alive()) return false;
    final retryUrl = _absolutePlayUrl(again);
    final h = <String, String>{
      ...headersFor(track.source, extra: track.extra),
      ...?plugins.lastResolvedHeaders,
    };
    try {
      await _player
          .setUrl(retryUrl, headers: h.isEmpty ? null : h)
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      // 换了一条新链还失败：去掉自定义头再试一次（部分机型 / CDN 对头敏感）
      if (h.isEmpty) return false;
      try {
        await _player.setUrl(retryUrl).timeout(const Duration(seconds: 8));
      } catch (_) {
        return false;
      }
    }
    if (!alive()) return false;
    try {
      await _player.play();
    } catch (_) {
      return false;
    }
    if (!alive()) return false;
    _clearPlayIntent(); // 重试已起播：旧的暂停意图作废
    _error = null;
    _playing = true;
    _loadedUid = track.uid;
    if (plugins.consumeKugouCarryOn(track.uid)) {
      _kugouFallbackActive = true;
    }
    _skipStreak = 0;
    _stuckCount = 0; // 新链能播：播放器是健康的，坏态计数清零
    _loadFailStreak = 0;
    notifyListeners();
    return true;
  }

  /// 同源二次取流：第一次取流 / setUrl 失败后，用**同一个音源**再解析一次。
  ///
  /// 大部分失败都是瞬时的——网关抖了一下 502、cookie 刚刷新、CDN 的 token
  /// 正好落在过期边界、JS 沙箱第一次唤醒超时。重试一次命中率高得多，
  /// 而且不改变队列、不换源（换源可能换成另一版伴奏），用户几乎无感。
  /// 返回 null 表示这次也没拿到，交给后面的换源 / 自动跳过兜底。
  Future<String?> _retryUrlFor(MusicTrack track, String quality) async {
    try {
      // 直链缓存必须作废，否则「重试」拿回来的还是刚播失败的那条旧链。
      plugins.invalidateUrl(track, quality);
      if (track.source == 'cloud') {
        final fresh = await CloudDriveService.instance.directUrlForTrack(
          track.extra,
        );
        if (fresh == null || fresh.isEmpty) return null;
        track.extra['directUrl'] = fresh;
        return await CloudProxy.instance.wrap(
          fresh,
          '${track.extra['cloudProvider'] ?? ''}' == '123'
              ? CloudProvider.pan123
              : CloudProvider.quark,
        );
      }
      if (track.source == 'cloudmusic') {
        final provider = '${track.extra['cloudProvider'] ?? ''}' == 'kg'
            ? CloudMusicProvider.kugou
            : CloudMusicProvider.netease;
        final fresh = await CloudMusicService.instance.directUrl(
          provider,
          CloudSong(
            id: '${track.extra['cloudId'] ?? track.id}',
            title: track.title,
            artist: track.artist,
            album: track.album,
            sizeBytes: int.tryParse('${track.extra['cloudSize'] ?? 0}') ?? 0,
            durationMs: track.duration?.inMilliseconds ?? 0,
            addedAt: 0,
            albumId: '${track.extra['cloudAlbumId'] ?? ''}',
            raw: <String, dynamic>{
              if ('${track.extra['cloudAlbumAudioId'] ?? ''}'.isNotEmpty)
                'album_audio_id': '${track.extra['cloudAlbumAudioId']}',
              if ('${track.extra['cloudAudioId'] ?? ''}'.isNotEmpty)
                'audio_id': '${track.extra['cloudAudioId']}',
            },
          ),
        );
        if (fresh == null || fresh.isEmpty) return null;
        track.extra['directUrl'] = fresh;
        return fresh;
      }
      // 汽水系 / 车机汽水（含漫游）：先让网关重新签发一条
      // （旧链可能正好过期）
      if (_isQishuiSource(track.source) ||
          track.extra['qishuiRoam'] == true) {
        track.extra.remove('directUrl');
        final gatewayQ = QishuiCar.gatewayQuality(quality);
        final info = await QishuiCar.instance.audioInfo(
          track.id,
          quality: gatewayQ,
          strict: gatewayQ == 'hires',
        );
        final u = info.url;
        if (u != null && u.isNotEmpty) {
          track.extra['directUrl'] = u;
          return u;
        }
        return null; // 网关仍然不给：交给网易云 / 酷狗接续，别再进沙箱
      }
      // 其余在线音源：重新跑一次插件解析（缓存已作废）。
      // 直连曲的 directUrl 就是刚刚失败的那条旧链，绝不能原样复用，
      // 必须重新解析一条新的。
      final directOnly = '${track.extra['directOnly'] ?? ''}' == 'true';
      final direct = '${track.extra['directUrl'] ?? ''}'.trim();
      if (direct.isNotEmpty && !directOnly) return direct;
      final url = await plugins
          .resolveUrl(track, quality, channel: _playChannel)
          .timeout(
            // QQ / 酷我失败时 resolveUrl 内部还要走一次「可用音源·酷狗」
            // 兜底（含首次建沙箱 + 搜索 + 取流），预算给足，否则接续结果
            // 刚出来就被这里掐掉，表现就是「兜底不生效」。
            Duration(seconds: plugins.needsKugouCarryOn(track) ? 22 : 6),
            onTimeout: () => '',
          );
      return url.isEmpty ? null : url;
    } catch (e) {
      debugPrint('二次取流失败：$e');
      return null;
    }
  }

  /// 作废当前这一代取流（不改播放器实例，只让后续回调全部失效）。
  ///
  /// 用户点暂停 / 取消加载时调用：`_loadSeq++` 之后，正在 await 的
  /// `_loadCurrent` 会在每个 seq 守卫处自动退出，绝不会再起播。
  void _cancelLoad() {
    _loading = false;
    _loadStartTs = 0;
    _loadWatchdog?.cancel();
    _loadWatchdog = null;
    _loadSeq++;
  }

  Future<void> _loadCurrent({bool forQualitySwitch = false}) async {
    // 正常加载会重建整条播放链路：正在进行的无缝衔接必须立刻作废，
    // 否则备用播放器会继续出声，出现两首歌同时播。
    _abortSeamless();
    final track0 = _queue[_index];
    // 冷启动保持暂停：只把「上次听的那首」显示到底部播放栏，
    // **不取流、不建 JS 沙箱、不转圈**。
    // 以前这里照样走整条取流链路：底部播放栏一直转圈、还会顺带联网，
    // 用户体感就是「一进软件就在那转」。点播放键 / 点歌 / 切歌都会先
    // releaseBootHold()，所以不会影响正常播放。
    if (_bootHold) {
      _current = track0;
      _loadedUid = null; // 只显示了歌名，播放器里并没有音源
      _duration = track0.duration ?? Duration.zero;
      _loading = false;
      _error = null;
      _playing = false;
      notifyListeners();
      return;
    }
    final seq = ++_loadSeq;
    _loadedUid = null; // 新的一次加载：旧音源标记先作废，成功后才点亮
    // 新的一次取流：上一次的播放/暂停意图（可能要停）就此作废，
    // 否则它会在起播后压着界面，出现「有声音但按钮还是播放键」。
    _clearPlayIntent();
    _loadStartTs = DateTime.now().millisecondsSinceEpoch;
    final track = _queue[_index];
    // 切音质：记住当前进度，取流成功后原地续播（不淡出、不归零）
    final resumeAt = forQualitySwitch ? _player.position : Duration.zero;
    _restoredSeekUid = null;
    _restoredSeekTarget = null;
    _current = track;
    // 换到非漫游曲目：漫游期间手动切过的档位覆盖作废，回到平台自己的档位。
    if (track.extra['qishuiRoam'] != true) _roamQualityOverride = null;
    // 每首歌先复位兜底标签：只有本次真的接续了才会重新点亮，
    // 不会把上一首的「酷狗兜底」带到下一首。
    _neteaseFallbackActive = false;
    _kugouFallbackActive = false;
    // 切歌 / 自动续播都走这里：顺便把「听到第几首」写进队列存档
    unawaited(_saveQueue());
    // 网盘歌曲：切歌后后台自动识别（封面 / 歌词需要的平台 id）。
    // 不阻塞起播，补全完成后替换队列项并刷新界面。
    // 本地音乐不走这里：封面直接读文件内嵌图、歌词读同目录 .lrc，全程不联网。
    if (track.source == 'cloud' && '${track.extra['enriched']}' != 'true') {
      unawaited(() async {
        try {
          replaceInQueue(await CloudDriveService.instance.enrich(track));
        } catch (_) {}
      }());
    }
    // 本地歌曲：列表里的封面文件可能已被系统清掉，起播时补一次
    if (track.source == 'local') unawaited(_healLocalMeta(track));
    // 只在真正切歌时记一次，切音质不算「又听了一遍」
    if (!forQualitySwitch) onTrackStarted?.call(track);
    // 上一次起播如果卡死在坏态（setUrl 永不返回 / 看门狗超时），这次切歌
    // 先把播放器整只换掉再取流，别让新歌继续排队等那只坏实例 —— 这是
    // 「播几分钟后切下一首无响应、必须重启应用」的自愈入口，用户无感。
    if (_stuckCount > 0) {
      _rebuildPlayer(withFx: _loadFailStreak < 3);
    }
    _loading = true;
    _error = null;
    _loadWatchdog?.cancel();
    // 看门狗放到 setUrl 硬超时(8s)之后：先让超时 catch 走「重建 + 重取」，
    // 只有整条链真的卡住（如原生层完全不回调、取流一直挂起）才由它收口。
    // 收口的动作是「自动跳下一首」而不是只清 loading —— 停在 0:00 转圈
    // 或干脆不动，用户只能手动切歌，这正是这轮要修掉的体验。
    _loadWatchdog = Timer(const Duration(seconds: 10), () {
      if (!_loading || _loadSeq != seq) return;
      _loading = false;
      _loadStartTs = 0;
      ExceptionReporter.instance.report(
        'timeout',
        '取流加载超时（>10s）未出声：${track.title}',
        extra: 'source=${track.source} quality=$_quality',
      );
      // 队列里还有下一首：换掉坏实例后直接跳过去取流。
      // 这里不能等正在进行的那次 setUrl（它可能就是永不回调的那个），
      // 重建会把实例换掉，旧链路的后续 await 由 seq 守卫自动作废。
      // 上限放宽到 12 首：歌单里偶尔有连续几首 VIP / 下架，
      // 以前跳到第 3 首就彻底停住，用户看到的是「一首坏歌之后全都不播」。
      final canJump =
          _autoSkipOn &&
          track.source != 'local' &&
          _queue.length > 1 &&
          _skipStreak < 12;
      if (canJump) {
        _skipStreak++;
        _stuckCount++;
        _rebuildPlayer();
        _error = '《${track.title}》加载超时，已自动跳过';
        notifyListeners();
        unawaited(next(auto: true));
        return;
      }
      _error = '加载超时，请重试或换源';
      notifyListeners();
    });
    if (!forQualitySwitch) _position = Duration.zero;
    // 每首歌先清掉上一次的直链真实时长，避免带到下一首；
    // setUrl 成功后会按本次 url 重新精确设置。
    _urlHintDuration = null;
    _duration = track.duration ?? Duration.zero;
    // 播放页音质标识：默认显示请求值，取流成功后更新为该平台实际音质
    _effectiveQuality = _quality;
    // 先刷新 UI（歌名 / 封面 / 高亮立即切换），再做音频淡出：
    // 原来先等 180ms 淡出才更新界面，点歌会有「点了没反应」的卡顿感。
    notifyListeners();
    // 起播前把音量归位：上一首失败时淡出可能把音量停在了 0（没走到淡入），
    // 结果「一首歌失败之后，后面所有歌都能加载但没声音」——这是最容易被
    // 误判成「全局播放故障」的连锁问题。每次起播先把音量恢复成用户音量。
    try {
      if (_player.volume < _volume - 0.01) {
        await _player.setVolume(_volume);
      }
    } catch (_) {}
    // 切歌淡出：把音量平滑降到 0，再换源。
    // 切音质不淡出——淡出会让声音先断，听感就是「卡了一下」。
    // 这里**不 await**：淡出（180ms）和下面的取流（网络 + JS）并行跑，
    // 真正要换源前等它一下即可——切歌至少省掉 180ms 的干等。
    final fadeFuture = forQualitySwitch ? null : _fadeOutIfNeeded();

    // 1.51g 提速：预取下一首从 1.2 秒提前到 450ms。
    // 原来 1.2 秒是为「给当前这首抢首帧」留的保守值，但实测首帧 200~300ms
    // 就出声了，剩下近一秒纯属浪费——用户很快点「下一首」时下一首还没备好，
    // 切歌就卡。450ms 时当前歌早已稳定出声，预热下一首对听感零影响，
    // 却把「下一首就绪」整整提前 750ms。
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 450), () {
        if (seq != _loadSeq || _userPaused) return;
        _prefetchNext();
        // 汽水：起播后就把下一首的直链先抓回来（纯 HTTP，不抢沙箱）。
        _prefetchNextTrack(_queue[_index]);
      }),
    );

    var usingCache = false;
    // 本次加载是否真的给播放器喂过地址（setUrl）。失败收口时用它决定
    // 要不要重建播放器实例：**取流层失败（VIP / 下架 / 接口报错）根本没碰
    // 过播放器**，旧实例是健康的——以前无条件重建，等于让一首坏歌把整套
    // 音频会话 / DSP / 通知通道重置一遍，正常歌曲的连续播放反而被连累。
    var attemptedSetUrl = false;
    try {
      if (!_sessionReady) await _applyAudioSession();
      // 本地音乐是设备上的文件，不需要任何在线音源参与
      final isLocal = track.source == 'local';
      if (isLocal) {
        // 播放次数统计（「按播放次数」排序用），失败不影响播放
        unawaited(LocalMusicService.instance.bumpPlayCount(track.id));
      } else {
        // 音质按平台独立：这首歌属于哪个平台，就用**那个平台自己的**档位。
        // 以前全 App 只有一个音质值，在网易云里选了「母带」，切到汽水 / QQ
        // 也会按母带去取流（多数直接取不到，只能降级或失败），
        // 这也是「音质设置会串到别的平台」的根因。
        // 切音质这一次不覆盖：setQuality 刚把所选档位写进 _quality，
        // 再按平台记录读一遍会把用户的选择冲掉（尤其前缀 source 归一前）。
        if (!forQualitySwitch) {
          final platformQuality = SettingsStore.qualityOfSource(track.source);
          if (platformQuality.isNotEmpty && platformQuality != _quality) {
            _quality = platformQuality;
            _effectiveQuality = platformQuality;
          }
        }
      }
      // 汽水漫游：默认「录音室音质」（hires）起播。
      //
      // 这里的判据是**本次漫游会话**，不是平台的历史档位：
      // 汽水平台持久化档位默认是 128k（标准），以前漫游只要撞上
      // 「该平台选过档」就被按回标准音质 —— 用户看到的就是
      // 「默认录音室不生效，自己跳回标准」。现在改成：
      //   · 没手动切过 → 一律按漫游默认档（hires）；
      //   · 本次漫游里手动切过 → 严格按切过的那一档（setQuality 写入）；
      //   · 播到非漫游曲目 → 覆盖清空，回到平台自己的档位。
      final isRoam = !isLocal && track.extra['qishuiRoam'] == true;
      // 漫游曲目可能来自导入脚本（source 形如 custom3:sd / qyjh_qs），
      // 归一后不一定被 _isQishuiSource 认成汽水；漫游本身就是汽水歌，
      // 一律按汽水通道取流，否则会退回插件默认档（128k）。
      final qishuiRoute = !isLocal && (_isQishuiSource(track.source) || isRoam);
      var quality = isLocal
          ? 'local'
          : (qishuiRoute ||
                    forQualitySwitch ||
                    SettingsStore.qualityExplicitlySet(track.source)
                ? _quality
                : plugins.preferredQuality(track.source, _quality));
      if (isRoam && !forQualitySwitch) {
        final roamQ = _roamQualityOverride ??
            '${track.extra['roamDefaultQuality'] ?? ''}'.trim();
        if (roamQ.isNotEmpty) {
          quality = roamQ;
          // 同步内存档位：音质面板 / 胶囊都以它为当前档。
          _quality = roamQ;
          _effectiveQuality = roamQ;
        }
      }
      // 已自带直达直链的歌曲（搜索结果 / 网盘 / 汽水预取）：直链是纯 HTTP，
      // 直接 setUrl 即可，无需等 JS 沙箱——既减少转圈，也避免沙箱某次卡死
      // 把搜索 / 网盘 / 汽水播放一并拖垮（连锁播放故障的触发点之一）。
      // 真正需要插件时才在 resolveUrl 内部按需唤醒沙箱，不重复等待。
      final hasDirectUrl =
          '${track.extra['directUrl'] ?? ''}'.trim().isNotEmpty ||
          track.source == 'cloud';
      // 音源按需初始化：启动阶段完全不建 JS 运行时（白屏的根源）。
      // 起播时不再整包等待：只等这首歌要用的那一个音源就绪
      // （以前要点完整套 bootstrap，冷启动点歌单第一首要干等 2~5 秒）。
      if (!isLocal && !qishuiRoute && !hasDirectUrl) {
        // bootstrap 是幂等的：进行中会复用同一个 Future，没进行就启动
        unawaited(plugins.bootstrap());
        // 只给「音源就绪」一个很短的时间盒（900ms）。
        // 以前默认等 6 秒：冷启动点歌要先干等 JS 沙箱建完，
        // 这就是「切换插件后播放要等半天」的主因。现在超时就直接进取流，
        // 由插件内部 _ensureSandbox() 继续把沙箱建好（不重复等待）。
        await plugins.ensureReadyFor(
          track.source,
          // 点击立即触发取流：插件未就绪时只给 180ms，超时就进取流，
          // 由 resolveUrl 内部按需唤醒沙箱，不让第一次点击干等。
          timeout: const Duration(milliseconds: 180),
        );
      }
      // 汽水系（sd/sd2/sd3/qs）走网关直链取流，不需要 JS 沙箱——
      // 跳过 bootstrap / ensureReadyFor 省掉 900ms 干等，播放页转圈更少。
      // 失败兜底时再按需唤醒插件（plugins.resolveUrl 内部会自举沙箱）。
      // 标识跟随接口平台：平台不支持请求音质时显示实际会取到的音质
      plugins.lastResolvedSource = null;
      plugins.lastResolvedQuality = null;
      _effectiveQuality = isLocal
          ? '本地'
          : (qishuiRoute
                ? quality
                : plugins.effectiveQualityFor(track.source, quality));
      _effectiveSource = track.source;
      notifyListeners();
      // 网盘歌单：直链有时效（123 尤其短），每次起播都重新取，避免用过期链接
      if (track.source == 'cloud') {
        try {
          final cloudUrl = await CloudDriveService.instance.directUrlForTrack(
            track.extra,
          );
          if (cloudUrl != null && cloudUrl.isNotEmpty) {
            track.extra['directUrl'] = cloudUrl;
          }
        } catch (_) {}
      }
      // 云盘歌单（网易云 / 酷狗）：直链有时效，起播前现取一次
      if (track.source == 'cloudmusic') {
        try {
          final provider = '${track.extra['cloudProvider'] ?? ''}' == 'kg'
              ? CloudMusicProvider.kugou
              : CloudMusicProvider.netease;
          final fresh = await CloudMusicService.instance.directUrl(
            provider,
            CloudSong(
              id: '${track.extra['cloudId'] ?? track.id}',
              title: track.title,
              artist: track.artist,
              album: track.album,
              sizeBytes: int.tryParse('${track.extra['cloudSize'] ?? 0}') ?? 0,
              durationMs: track.duration?.inMilliseconds ?? 0,
              addedAt: 0,
              albumId: '${track.extra['cloudAlbumId'] ?? ''}',
              // 云盘取链要用到原始返回里的 album_audio_id / audio_id
              raw: <String, dynamic>{
                if ('${track.extra['cloudAlbumAudioId'] ?? ''}'.isNotEmpty)
                  'album_audio_id': '${track.extra['cloudAlbumAudioId']}',
                if ('${track.extra['cloudAudioId'] ?? ''}'.isNotEmpty)
                  'audio_id': '${track.extra['cloudAudioId']}',
              },
            ),
          );
          if (fresh != null && fresh.isNotEmpty) {
            track.extra['directUrl'] = fresh;
          }
        } catch (_) {}
      }
      // 直连音源（多平台网关）：track 自带直达 URL 时跳过插件解析
      final directUrl = '${track.extra['directUrl'] ?? ''}';
      final cachedQuality = '${track.extra['quality'] ?? ''}';
      // 汽水车机：只有「用户主动切音质且档位变了」才重新取流；
      // 普通播放（切歌 / 首次点播）直接复用已有直链，避免取流失败导致播不响。
      // 切音质一律重新取流：旧直链是**旧档位**，复用它等于「选了无损还在放
      // 128k」。以前这里只对 qishui_car 校验档位、汽水系（sd/qs/导入汽水源）
      // 仍然无条件复用 —— 于是「漫游默认录音室」一碰到早前按标准档取过的
      // 直链就掉回标准音质。现在所有汽水源都必须档位一致才复用。
      // 【汽水整首修复 2026-11-27】汽水搜索/推荐页点播时把网关试听链写进
      // directUrl（multi_search_page.dart），若在这里复用就会命中 60 秒试听片段，
      // 直接绕过下面 CIT 第一优先分支 —— 表现就是「装了含 CIT 的新包
      // 却仍只播 1 分钟」。汽水系（sd/qs/漫游，qishuiRoute=true）一律不复用
      // 搜索页 directUrl，强制走 CIT 取整首；qishui_car 与其他音源保持原样。
      final reuseDirect =
          directUrl.isNotEmpty &&
          !forQualitySwitch &&
          (!(qishuiRoute || track.source == 'qishui_car') ||
              (!qishuiRoute && cachedQuality == quality));
      if (reuseDirect && cachedQuality.isNotEmpty) {
        _effectiveQuality = cachedQuality;
        notifyListeners();
      }
      // 缓存优先：命中本地缓存就不用再向插件取流，
      // 二次播放省掉一次 JS 调用 + 网络往返（体感就是「点下就出声」）。
      // 只查一次目录探测，几十毫秒内返回，比网络快一个量级。
      String? cachedPath;
      // 切音质时本地缓存文件也不能用：它是按旧档位下载的。
      if (track.source != 'local' &&
          track.source != 'cloud' &&
          !reuseDirect &&
          !forQualitySwitch) {
        try {
          cachedPath = await SongCache.instance
              .hitPath(track)
              .timeout(
                const Duration(milliseconds: 120),
                onTimeout: () => null,
              );
        } catch (_) {}
      }
      String url = '';
      // 这次取流是不是命中「原生 H5 直链」：抖音 CDN 对无 Referer 的请求
      // 会回 403，起播时必须把 playbackHeaders 一起带上，否则就是
      // 「直链拿到了、播放器一 setUrl 就失败」。
      var qishuiDirectHit = false;
      if (cachedPath != null) {
        url = '';
      } else if (reuseDirect) {
        url = directUrl;
      } else if (track.source == 'qishui_car') {
        final gatewayQ = QishuiCar.gatewayQuality(quality);
        // 4 秒硬超时：网关偶尔抽风时会一直挂着，这里不设上限就等于
        // 「切歌卡住、转圈半天」，后面的直链 / 插件兜底也排不上。
        final info = await QishuiCar.instance
            .audioInfoEx(
              track.id,
              quality: gatewayQ,
              strict: gatewayQ == 'hires' || gatewayQ == 'lossless',
            )
            .timeout(
              const Duration(seconds: 6),
              onTimeout: () => (
                url: null,
                quality: '',
                preview: false,
                error: 'timeout',
              ),
            );
        url = info.url ?? '';
        // 会员曲：官方只给 30~52 秒试听时，显式换整首；换不到就清空试听链，
        // 交给下面的插件 / 备用源兜底，绝不把 1 分钟片段喂给播放器。
        if (info.preview) {
          String? full;
          try {
            full = await QishuiCar.instance
                .fullAudio(track.id, quality: gatewayQ)
                .timeout(const Duration(seconds: 6), onTimeout: () => null);
          } catch (_) {}
          if (full != null && full.isNotEmpty) {
            url = full;
            debugPrint('汽水试听片段已换成整首：${track.title}');
          } else {
            url = '';
            track.extra.remove('directUrl');
            plugins.invalidateUrl(track, quality);
            debugPrint('汽水仅试听片段且网关无整首（车机），改走插件取流：${track.title}');
          }
        }
        // 【固定音质不乱跳】网关实际档位常因降级变化（保底链会被认成标准），
        // 不再回写 extra['quality'] 和 _effectiveQuality，胶囊恒显示用户所选档；
        // 真实档位只单独记一份供插件判档参考。
        if (info.quality.isNotEmpty) {
          final actual = QishuiCar.appQualityKey(info.quality);
          if (actual.isNotEmpty) track.extra['gatewayQuality'] = actual;
        }
        // 网关拿不到直链（歌单里的歌 / 别人收藏的抖音歌单最常见）。
        // 先问原生 H5 直链：freely 免登录免签名、不建 JS 沙箱，而且当
        // 曲目 id 其实是「音乐视频 id」时，它会按歌名 + 歌手找回同曲音轨
        // —— 抖音收藏歌单里这类条目最多，插件拿着错的 id 只能一直失败。
        if (url.trim().isEmpty) {
          try {
            url =
                await QishuiDirect.instance
                    .mediaUrl(
                      track.uid,
                      title: track.title,
                      artist: track.artist,
                    )
                    .timeout(
                      const Duration(seconds: 6),
                      onTimeout: () => null,
                    ) ??
                '';
            qishuiDirectHit = url.startsWith('http');
          } catch (_) {
            url = '';
          }
        }
        // 直链也拿不到 → 交给汽水插件取流。
        //
        // 这里改成「直链 + 插件同时发，谁先回链用谁」：串行时最坏要等
        // 直链 6s + 三个插件各 6s = 24s，切歌直接卡死；并行后最坏 8s，
        // 正常情况直链 300~800ms 就出声，插件那一跳根本不用等。
        if (url.trim().isEmpty) {
          final winner = Completer<String>();
          var directWon = false;
          void settle(String? u) {
            if (u != null && u.startsWith('http') && !winner.isCompleted) {
              winner.complete(u);
            }
          }

          unawaited(() async {
            try {
              final d = await QishuiDirect.instance
                  .mediaUrl(
                    track.uid,
                    title: track.title,
                    artist: track.artist,
                  )
                  .timeout(
                    const Duration(seconds: 6),
                    onTimeout: () => null,
                  );
              if (d != null && d.startsWith('http')) {
                directWon = true;
                settle(d);
              }
            } catch (_) {}
          }());

          unawaited(() async {
            for (final id in const <String>['sd', 'sd2', 'sd3']) {
              final p = plugins.pluginForSource(id);
              if (p == null) continue;
              try {
                final u = await p
                    .resolveUrl(track.copyWith(source: id), quality)
                    .timeout(
                      const Duration(seconds: 6),
                      onTimeout: () => null,
                    );
                if (u != null && u.startsWith('http')) {
                  settle(u);
                  return;
                }
              } catch (_) {
                continue;
              }
            }
          }());

          url = await winner.future.timeout(
            const Duration(seconds: 8),
            onTimeout: () => '',
          );
          // 只有「直链赢」才补抖音 Referer：插件链自己的 CDN 不需要，
          // 带错头反而可能被拒。
          if (url.isNotEmpty && directWon) qishuiDirectHit = true;
        }
      } else if (track.source == 'cloud') {
        // 网盘歌曲只能播它自己的直链：绝不能落到插件解析（那边是另一首歌）
        url = directUrl;
      } else if (track.source == 'cloudmusic') {
        // 云盘歌曲同理：只认自己取到的直链
        url = directUrl;
        if (url.trim().isEmpty) {
          final why = CloudMusicService.instance.lastKugouError;
          throw CloudException(
            '云盘取流失败${why.isEmpty ? '' : '（$why）'}：'
            '请在「云盘歌单」页重新登录后再试',
          );
        }
      } else {
        // 汽水系（sd/sd2/sd3/qs）统一先走网关直链（登录态完整版音频），
        // 与歌单播放共用同一音源通道：推荐页 / 歌单页的同一首歌（如
        // 「你的每一秒我都想占有」）都拉到完整版，而不是插件的 30~60s 试听片段。
        // 网关不建 JS 沙箱、纯 HTTP，取流比插件快得多，转圈圈明显变少。
        // 网关未登录 / cookie 过期 / 当前账号取不到时，才退回下面的插件解析。
        final isQishui = qishuiRoute;
        if (isQishui) {
          // 汽水 songId（去掉可能的前缀，只留末尾纯数字）
          final sid = RegExp(r'(\d{6,})$')
                  .firstMatch(track.id.trim())
                  ?.group(1) ??
              track.id.trim();

          // ===== ① 网关整首直链第一优先（殊途同归 / 服务端同曲兜底）=====
          // 用户要求：所有音源取流统一走公网网关整首直链（/lx/url?source=sd
          // &best=1），服务端做同曲兜底（_qs_same_song_full：QQ 真 FLAC /
          // 酷狗 CIT 无损 / 星海 FLAC / 网易 320k），客户端拿到完整音频，
          // 不在端上跑 JS 边播边解。网关是唯一主通道，CIT/官方直连降级兜底。
          try {
            final best = await GuaziApi.instance
                .sodaBest(
                  sid,
                  quality: quality,
                  name: track.title,
                  artist: track.artist,
                )
                .timeout(
                  const Duration(seconds: 10),
                  onTimeout: () => null,
                );
            if (best != null && best.url.trim().isNotEmpty) {
              url = best.url.trim();
              if (best.quality.isNotEmpty) {
                track.extra['gatewayQuality'] =
                    QishuiCar.appQualityKey(best.quality);
              }
              debugPrint('汽水网关整首直链：${track.title} / ${best.quality}');
            }
          } catch (_) {}

          // 下面这些兜底只在网关没拿到整首时才会走。
          if (url.trim().isEmpty) {
            final prefetched = '${track.extra['directUrl'] ?? ''}'.trim();
            // 预取直链只有在「档位和本次要播的一致」时才能复用：
            // 漫游默认录音室，而预取 / 上次播放留下的可能是标准档直链，
            // 直接复用就会「一进歌就掉回标准音质」。
            final prefetchedQ = '${track.extra['quality'] ?? ''}'.trim();
            final prefetchedAt =
                int.tryParse('${track.extra['directUrlAt'] ?? 0}') ?? 0;
            final prefetchFresh =
                prefetchedAt == 0 ||
                DateTime.now().millisecondsSinceEpoch - prefetchedAt < 180000;
            final prefetchOk = prefetchFresh &&
                (prefetchedQ == quality ||
                    (prefetchedQ.isEmpty && track.extra['qishuiRoam'] != true));
            if (prefetched.isNotEmpty && !forQualitySwitch && prefetchOk) {
              url = prefetched;
            } else {
              // 兜底 A：CIT 第三方直连（anime.xisb.cn）——仍能拿整首，
              // 只是不再抢在网关前面；网关失败时才启用。
              try {
                final cit = await QishuiCitDirect.resolve(
                      sid,
                      quality: quality,
                      name: track.title,
                      artist: track.artist,
                    )
                    .timeout(
                      const Duration(seconds: 12),
                      onTimeout: () => null,
                    );
                if (cit != null && cit.url.trim().isNotEmpty) {
                  url = cit.url.trim();
                  track.extra['gatewayQuality'] =
                      QishuiCar.appQualityKey(cit.quality);
                  debugPrint('汽水 CIT 直连兜底取整首：${track.title} / ${cit.quality}');
                }
              } catch (_) {}
              // 兜底 B：自建网关 strict 解密通道。
              // 绝不把试听链当完整版落盘——preview 片段换不到整首就清空。
              if (url.trim().isEmpty) {
                try {
                  final gatewayQ = QishuiCar.gatewayQuality(quality);
                  final info = await QishuiCar.instance
                      .audioInfoEx(
                        track.id,
                        quality: gatewayQ,
                        strict: gatewayQ == 'hires' || gatewayQ == 'lossless',
                      )
                      .timeout(
                        const Duration(seconds: 6),
                        onTimeout: () => (
                          url: null,
                          quality: '',
                          preview: false,
                          error: 'timeout',
                        ),
                      );
                  url = info.url ?? '';
                  if (info.preview) {
                    String? full;
                    try {
                      full = await QishuiCar.instance
                          .fullAudio(track.id, quality: gatewayQ)
                          .timeout(
                            const Duration(seconds: 6),
                            onTimeout: () => null,
                          );
                    } catch (_) {}
                    if (full != null && full.isNotEmpty) {
                      url = full;
                    } else {
                      url = '';
                      track.extra.remove('directUrl');
                      plugins.invalidateUrl(track, quality);
                    }
                  }
                  if (info.quality.isNotEmpty) {
                    final actual = QishuiCar.appQualityKey(info.quality);
                    if (actual.isNotEmpty) {
                      track.extra['gatewayQuality'] = actual;
                    }
                  }
                } catch (_) {
                  url = '';
                }
              }
            }
          }
          if (url.trim().isNotEmpty) {
            track.extra['directUrl'] = url;
            track.extra['directUrlAt'] = DateTime.now().millisecondsSinceEpoch;
            // 完整版直链落盘：档位锁到用户所选，重启后 prefetchOk 命中即复用，
            // 不再重新走取流拿到试听片段。
            track.extra['quality'] = quality;
          }
        }
        // 边听边存命中：直接用本地文件起播，这一步不再联网 —— 断网 /
        // 飞行模式也能放已经缓存的歌。以前虽然探测到了缓存，却仍然走
        // 一遍取流，离线时必然报错，缓存等于白存。
        if (cachedPath == null && url.trim().isEmpty) {
          // 不再进 JS 沙箱跑一遍插件（这一跳通常 200~1500ms）。
          // 起播切歌只认 90 秒内的缓存：预取是在「上一首起播 2 秒后」把
          // 下一首直链存进来的，听几分钟再切歌时那条链早已放置很久、CDN
          // token 已失效，命中它就会让 setUrl 卡死（切下一首无响应）。
          // 超过 90 秒一律现场重取，宁可多花 200ms 也不喂半死链。
          // 切音质**不许命中缓存**：那条链很可能是上一次降级留下的
          // （例如无损取不到时回推到 320k 并存在 flac 这个键上），复用它
          // 就会出现「选了无损、听到的还是 320k」。宁可多花几百毫秒重取，
          // 也要保证切档是真的按新档位重新解析。
          final cachedUrl = forQualitySwitch
              ? null
              : plugins.cachedUrlFor(
                  track,
                  quality,
                  // 真正切歌 / 点播收紧到 90 秒，避免喂到快过期的 token。
                  maxAge: const Duration(seconds: 90),
                );
          // 汽水总开关：缓存命中也要过一次闸门，否则关掉后还能把缓存那首放完。
          final gateOk = cachedUrl == null || cachedUrl.isEmpty
              ? true
              : await plugins.qishuiGateAllows(track);
          if (!gateOk) {
            throw PluginException('汽水音源已关闭，请在控制台开启后重试');
          }
          if (cachedUrl != null && cachedUrl.isNotEmpty) {
            url = cachedUrl;
          } else {
            try {
              url = await plugins.resolveUrl(
                track,
                quality,
                channel: _playChannel,
              );
            } catch (e) {
              // 搜索框点歌：第一次经常正好撞上导入脚本的冷启动（沙箱还在
              // 建），竞速窗口里没出链就报错，用户只能再点一次。这里隔
              // 350ms 重取一次 —— 沙箱已经热了，第二次基本必成。
              var recovered = false;
              if (_playChannel == 'search') {
                try {
                  await Future<void>.delayed(
                    const Duration(milliseconds: 350),
                  );
                  final again = await plugins.resolveUrl(
                    track,
                    quality,
                    channel: _playChannel,
                  );
                  if (again.trim().isNotEmpty) {
                    url = again;
                    recovered = true;
                    debugPrint('搜索点歌首次取流失败，已自动重取成功：${track.title}');
                  }
                } catch (_) {}
              }
              if (!recovered && qishuiRoute) {
                // 汽水系：插件拿着「视频 id / 别的歌单内的私有 id」时拉不到
                // 流（抖音收藏歌单整单都是这种情况），先试原生直链 ——
                // seo_track 查不到会按歌名 + 歌手换成本曲的真实音轨。
                try {
                  final direct = await QishuiDirect.instance
                      .mediaUrl(
                        track.uid,
                        title: track.title,
                        artist: track.artist,
                      )
                      .timeout(
                        const Duration(seconds: 6),
                        onTimeout: () => null,
                      );
                  if (direct != null && direct.startsWith('http')) {
                    url = direct;
                    qishuiDirectHit = true;
                    recovered = true;
                    debugPrint('汽水插件取流失败，已改用直链：${track.title}');
                  }
                } catch (_) {}
              }
              if (!recovered) {
                // 会员曲（汽水免签只给 30~60 秒）/ 未登录 / 曲库缺档：
                // 一律先按「歌名 + 歌手」去别的平台换源，能出声比弹错误有用。
                // 收藏的汽水歌单换到没登录的设备时，网关会直接拒绝取流，
                // 以前只对几类文案兜底，其余直接报错，表现就是「点了播不了」。
                final backup = await plugins
                    .backupResolve(track, quality)
                    .timeout(const Duration(seconds: 6), onTimeout: () => null);
                if (backup == null || backup.isEmpty) rethrow;
                url = backup;
                final alt = plugins.lastResolvedSource;
                if (alt != null && alt.isNotEmpty && alt != track.source) {
                  _effectiveSource = alt;
                  _effectiveQuality = plugins.lastResolvedQuality ?? quality;
                  notifyListeners();
                }
                debugPrint('原音源取不到整首，已换到备用平台：${track.title} → $alt');
              }
            }
          }
        }
      }
      // 汽水全链路都没拿到流：给一句人话，别让播放器去 setUrl('')
      // —— 那样只会静默卡在「正在播放」转圈，或者直接跳到下一首。
      if (qishuiRoute && url.trim().isEmpty && cachedPath == null) {
        throw PluginException(
          '这首歌在汽水拿不到音频（可能是会员曲 / 视频条目 / 歌单失效）：'
          '${track.title}',
        );
      }
      // 网盘直链没拿到：直接给明确错误，别让播放器去试空地址
      if (track.source == 'cloud' && url.trim().isEmpty) {
        throw const CloudException('网盘直链获取失败：请到网盘页重新登录后再试（链接过期也会这样）');
      }
      // 起播前已判定为短片段并换成网易云整首：点亮歌名旁标签
      if (plugins.isNeteaseFallbackUrl(url)) {
        _neteaseFallbackActive = true;
        _clipContinued.add(track.uid);
      }
      // 换到了备用平台：音质标识改为备用平台实际档位（自动识别对齐）
      final usedSource = plugins.lastResolvedSource;
      if (usedSource != null && usedSource != track.source) {
        _effectiveSource = usedSource;
        _effectiveQuality = plugins.lastResolvedQuality ?? _effectiveQuality;
        notifyListeners();
      } else if (!qishuiRoute) {
        // 同一平台内的降级（QQ 点了无损只给 128k 很常见）也要回写：
        // 以前只在「换源」时更新，播放页胶囊会一直挂着用户选的高档位，
        // 和音质面板勾选的实际档位对不上。
        // 【汽水例外】用户要求汽水音质固定：best=1 取整首时服务端回的档位
        // 时有起伏，回写会让胶囊在无损 / 超高 / 标准之间乱跳，故汽水跳过。
        final usedQ = plugins.lastResolvedQuality;
        if (usedQ != null && usedQ.isNotEmpty && usedQ != _effectiveQuality) {
          _effectiveQuality = usedQ;
          notifyListeners();
        }
      }
      // 音源遥测：不阻塞播放（原来 await 会多等一个网络往返才出声）
      if (!isLocal) {
        StatsService.instance.reportPlay(
          plugins.statsBucketFor(track.source),
          quality,
          ok: true,
          song: track.title,
        );
      }
      var headers = headersFor(track.source, extra: track.extra);
      // 插件带回来的请求头（汽水音乐的视频直链必须有 Referer / UA，
      // 否则抖音 CDN 直接 403，表现就是「点了没声音」）。
      final pluginHeaders =
          plugins.headersForUrl(url) ?? plugins.lastResolvedHeaders;
      if (pluginHeaders != null && pluginHeaders.isNotEmpty) {
        headers = <String, String>{...headers, ...pluginHeaders};
      }
      // 原生直链（seo_track / 视频条目）必须带抖音侧的 Referer 与 UA：
      // 不带时 CDN 直接 403，表现就是「列表有歌、点下去没声」。
      if (qishuiDirectHit) {
        headers = <String, String>{...headers, ...QishuiDirect.playbackHeaders};
      }
      var proxyProvider = CloudProvider.quark;
      // 网盘直链再带上 Cookie：夸克 CDN 对无凭证请求会 403，
      // 这就是「文件列表能出来、点播放却失败」的常见原因。
      if (track.source == 'cloud') {
        try {
          proxyProvider = '${track.extra['cloudProvider'] ?? ''}' == '123'
              ? CloudProvider.pan123
              : CloudProvider.quark;
          final ck = await CloudDriveService.instance.cookie(proxyProvider);
          if (ck.isNotEmpty) {
            headers = <String, String>{...headers, 'Cookie': ck};
          }
        } catch (_) {}
      }
      // 歌曲缓存：命中则播本地文件（秒开、不吃流量）；
      // 未命中仍走在线流，后台悄悄缓存一份，绝不阻塞出声。
      var playUrl = url;
      var playHeaders = headers.isEmpty ? null : headers;
      // 本地文件没必要再进「在线缓存」链路（content:// 也没法用 Dio 下）；
      // 网盘直链多为一次性，后台缓存会和播放抢同一个链接，直接跳过。
      if (track.source != 'local' &&
          track.source != 'cloud' &&
          !PluginManager.isQishuiVideo(track)) {
        try {
          // 取流成功后只给缓存探测 300ms：慢盘 / 目录被占用时宁可走在线流，
          // 也不让已经拿到直链的这一下卡在磁盘 IO 上（减少起播卡顿）。
          final cached = cachedPath ??
              await SongCache.instance
                  .hitPath(track, url: url)
                  .timeout(
                    const Duration(milliseconds: 300),
                    onTimeout: () => null,
                  );
          if (cached != null) {
            playUrl = Uri.file(cached).toString();
            playHeaders = null;
            usingCache = true;
          } else {
            unawaited(
              SongCache.instance.store(
                track,
                url,
                headers: headers.isEmpty ? null : headers,
              ),
            );
          }
        } catch (_) {}
      }
      // 网盘源：改走本地代理。直链基本都会 302 到 CDN，播放器跟随时会
      // 丢 UA / Referer / Cookie，结果就是 403「加载成功但放不出来」。
      if (track.source == 'cloud' && !usingCache) {
        try {
          playUrl = await CloudProxy.instance.wrap(url, proxyProvider);
          playHeaders = null;
        } catch (_) {}
      }
      // 淡出还在跑就等它收尾（正常情况下早就结束了，等于零成本）
      if (fadeFuture != null) {
        try {
          await fadeFuture;
        } catch (_) {}
      }
      // 世代校验：取流期间用户已经切到别的歌了，这份结果必须丢掉。
      // 以前这里不看世代，上一首的 setUrl 会把刚切过去的那首顶掉，
      // 表现就是「界面显示 B，声音还在放 A」——即「切下一首对不上歌」。
      if (seq != _loadSeq) return;
      // 1.52 修复「操作出了点小问题：Invalid argument(s): No host specified in
      // URI /lxa/file/7709...」：服务端对高档（无损 / 录音室）返回的派生文件
      // 是相对路径 /lxa/file/xxx（没有 scheme 和 host），个别取流分支（sodaBest /
      // CIT 兜底 / 缓存命中）不经过 plugins.resolveUrl 的绝对化，直接流到这里
      // 喂给 ExoPlayer 就会抛这个错。统一出口补全 host，绝不让裸路径进播放器。
      playUrl = _absolutePlayUrl(playUrl);
      attemptedSetUrl = true;
      try {
        // 硬超时：ExoPlayer 在过期 / 403 / 半死链上 setUrl 会永不返回，
        // 那次 _loadCurrent 的 finally 就永远不执行、_loading 永远 true，
        // 之后每次切歌都排队等死 —— 这正是「播几分钟后切下一首无响应、
        // 必须重启应用」的根因。给 setUrl 设上限，卡住就抛错走换源兜底。
        await _player
            .setUrl(playUrl, headers: playHeaders)
            .timeout(
              const Duration(seconds: 8),
              onTimeout: () {
                _stuckCount++;
                throw PluginException('加载地址超时（8s），播放器可能已进入坏态');
              },
            );
      } catch (e) {
        // 搜索直连曲：直链是刚才现场取到的，还失败说明这条流本身不可播
        // （版权 / 地区 / CDN 拒绝）。这里只把这一个坏实例换掉、就地把
        // 这首歌判死，绝不进插件重试 / 跨平台换源 —— 那会长时间占住
        // JS 沙箱的执行队列，把用户随后点的汽水 / 酷狗 / 网易云一起
        // 拖成「一直转圈」，只能重启才恢复。
        if ('${track.extra['directOnly'] ?? ''}' == 'true') {
          _stuckCount++;
          _rebuildPlayer();
          _playing = false;
          _error = '《${track.title}》当前音源无法播放，可换其他音源再试';
          notifyListeners();
          rethrow;
        }
        // setUrl 卡死说明 ExoPlayer 已进入坏态，旧实例后续 setUrl 会继续排队等死。
        // 这里先整只换掉播放器，下面兜底链路里的所有 _player.setUrl 就都落到
        // 干净的新实例上 —— 这一次切歌即可恢复，不必重启应用。
        final rebuilt = _stuckCount > 0;
        if (rebuilt) {
          _rebuildPlayer();
          _error = null;
        }
        // 直链过期 / CDN 拒绝（汽水抖音 token 很短，连播时最容易撞上）：
        // 清缓存重新取一次再播，别就这样停在原地不出声。
        plugins.invalidateUrl(track, quality);
        String? retryUrl;
        try {
          retryUrl = await plugins
              .resolveUrl(track, quality, channel: _playChannel)
              // 重试也必须快失败：12s 的插件超时叠在 8s 的 setUrl 超时后面，
              // 一首坏歌能转圈 20 秒，用户以为「彻底卡死」。
              .timeout(const Duration(seconds: 5), onTimeout: () => '');
        } catch (_) {}
        if (seq != _loadSeq) return;
        if (retryUrl != null && retryUrl.isNotEmpty) {
          retryUrl = _absolutePlayUrl(retryUrl);
        }
        // 播放器刚重建过：即使取回的是同一条 URL，也要在新实例上重新 setUrl
        // （旧实例那次 setUrl 已经卡死作废），否则会直接 rethrow 跳过这首。
        if (retryUrl != null &&
            retryUrl.isNotEmpty &&
            (retryUrl != playUrl || rebuilt)) {
          try {
            await _player
                .setUrl(retryUrl, headers: playHeaders)
                .timeout(const Duration(seconds: 8));
          } catch (_) {
            if (playHeaders != null) {
              await _player
                  .setUrl(retryUrl)
                  .timeout(const Duration(seconds: 8));
            } else {
              rethrow;
            }
          }
        } else if (track.source == 'qishui_car' && playHeaders != null) {
          // 部分机型 / 播放器对自定义头敏感：去掉头再试一次
          await _player.setUrl(playUrl).timeout(const Duration(seconds: 8));
        } else {
          rethrow;
        }
      }
      if (seq != _loadSeq) return;
      _loadedUid = track.uid; // 音源确实加载成功：同曲再点可直接续播
      // 这条直链是不是「可用音源·酷狗」刚接上的？QQ / 酷我的接续发生在
      // 插件层（resolveUrl 内部静默接管），播放器只能靠这个标记得知，
      // 不消费就一直不亮「酷狗兜底」。
      if (plugins.consumeKugouCarryOn(track.uid)) {
        _kugouFallbackActive = true;
        notifyListeners();
      }
      _skipStreak = 0;
      // 成功 setUrl：说明播放器是健康的，清掉坏态计数（正常播放不该积累）。
      _stuckCount = 0;
      _loadFailStreak = 0; // 这一首能播：连败计数清零，下一首仍带 DSP
      // 直链里带的真实时长（LX `url#秒` / 脚本 duration）：按「实际播放的
      // 这条 url」精确查，多个导入插件 / 并行竞速都不会串，也不会把上一首
      // 的残留带过来。进度条从第一帧就按真实时长对齐。
      final hint =
          plugins.durationForUrl(playUrl) ?? plugins.lastResolvedDuration;
      _urlHintDuration = (hint != null && hint > Duration.zero) ? hint : null;
      // 播放器给的是上一首残留的 0 时，别用它把已知时长冲掉
      final realDur = _player.duration;
      _duration = (realDur != null && realDur > Duration.zero)
          ? realDur
          : (_urlHintDuration ?? _duration);
      // 外部歌曲（导入音源 / 在线歌单）在部分机型上 ExoPlayer 迟迟不回调时长，
      // 进度条就一直是 0 / 不动。这里短轮询补一次，拿到就停。
      _pollDuration();
      // 共存版：恢复起播后立刻预加载下一首（双播放器无缝），与单播放器
      // 的 _prefetchNext 并行——两条链路谁先备好谁生效，切歌更快。
      _maybePrimeSeamlessAfterStart();
      // 切音质：回到切换前的进度继续播
      if (forQualitySwitch && resumeAt > const Duration(milliseconds: 300)) {
        try {
          await _player.seek(resumeAt);
          _position = resumeAt;
        } catch (_) {}
      }
      // 记忆播放：取流成功后跳到上次的位置
      if (_pendingSeek != null && _pendingSeekUid == track.uid) {
        final target = _pendingSeek!;
        _pendingSeek = null;
        _pendingSeekUid = null;
        _restoredSeekUid = track.uid;
        _restoredSeekTarget = target;
        try {
          await _player.seek(target);
        } catch (_) {}
      }
      // 注意：just_audio 的 play() 会一直等到播放结束才 complete，
      // 不能 await，否则 _loading 永远为 true（播放键一直转圈）。
      if (_bootHold) {
        // 冷启动恢复出来的歌只预加载、不出声：用户点播放立即出声（无需再取流）
        _playing = false;
        LogService.instance.write('info', '[启动] 预加载完成，保持暂停');
      } else if (_userPaused) {
        // 用户在取流途中点过暂停：音源已经准备好，但绝不自己起播。
        // 下次点播放直接出声（无需再取流），这才是「暂停就该安静」。
        _playing = false;
        notifyListeners();
        LogService.instance.write('info', '[播放] 取流完成，但用户已暂停，保持静音');
      } else {
        // 起播淡入消除爆音：无论「无缝切歌」开关如何，都从 0 平滑升到
        // 用户音量（小音量下点播放时，瞬间满幅冲击尤其明显）。
        // 先把音量归零再起播，避免沿用上一首残留音量造成爆音 / 炸麦。
        // setVolume(0) 失败时重试一次：以前直接吞异常，个别机型上归零没生效，
        // 淡入又读 _player.volume 当起点，结果满幅起播首帧就是一声爆音。
        try {
          await _player.setVolume(0);
        } catch (_) {
          try {
            await Future<void>.delayed(const Duration(milliseconds: 30));
            await _player.setVolume(0);
          } catch (_) {}
        }
        // play() 在部分机型会在缓冲未就绪时抛原生异常；不 catch 的话
        // 异常被静默吞掉，界面就停在 0:00 三角键 —— 看着就是「点了不放」。
        unawaited(() async {
          // 音频焦点 / 会话激活**并行发出，不再挡在 play() 前面**：
          // 取流成功后要立刻出声，setActive 在部分 ROM 上要等 100~400ms，
          // 以前串行 await 它，用户看到的就是「转圈停了还要愣一下才响」。
          // 重点：焦点该申请还得申请（上次播放失败可能把焦点还给系统，
          // 部分 ROM 不会自动重申请，表现是「加载成功但没声音」），
          // 只是不再让它阻塞起播这一下。
          unawaited(() async {
            try {
              final session = await AudioSession.instance;
              await session.setActive(true);
            } catch (_) {}
          }());
          try {
            await _player.play();
            _playing = true;
          } catch (e) {
            debugPrint('play 启动失败，重试一次：$e');
            try {
              await Future<void>.delayed(const Duration(milliseconds: 200));
              await _player.play();
              _playing = true;
            } catch (e2) {
              debugPrint('play 重试仍失败：$e2');
            }
          }
          // 淡入必须在 play() 之后启动（静音状态下起播 → 首帧为 0 → 平滑升到
          // 用户音量）。以前淡入与 play 并行，首帧可能落在满幅上导致爆音。
          // fromZero 强制起点为 0，即使前面的 setVolume(0) 没生效也安全。
          unawaited(_fadeTo(_volume, const Duration(milliseconds: 150),
              fromZero: true));
          notifyListeners();
        }());
      }
      _media?.sync(this, force: true);
      // 取流成功才记住这首歌：失败的不写，重启后不会又停在同一首坏歌上
      unawaited(_saveLast(track));
      // 1.448 的做法：起播后什么额外请求都不发。
      // 以前这里每首歌都去预热 3 个音质档（2 路并发），汽水插件单档就要
      // 1.5~4s，连播时这些请求把下一次切歌的连接占满 —— 体感就是「越播越卡」。
      // 音质只在用户真的点「切换音质」时才解析，平时一个请求都不发。
      if (preloadQualities) _prefetchQualities(track, quality);
      // 连播卡死兜底：汽水 / 抖音直链 token 很短，连到下一首常出现
      // 「进度不动、没声音、界面卡住」。这里持续盯住进度，救不回来就跳过。
      unawaited(_stallGuard(track, seq));
      // 起播成功后预热服务端同歌全档直链：切音质直接命中缓存（不阻塞出声）
      GuaziApi.instance.warmTiers(
        track.source,
        track.id,
        name: track.title,
        artist: track.artist,
      );

      // 保险：部分 CDN / 解码器会静默失败（表现为进度不走、没有声音）。
      // 2 秒后仍停在 0 就换一种方式重试一次。
      unawaited(
        Future<void>.delayed(const Duration(seconds: 2), () async {
          if (_current?.uid != track.uid) return;
          // 用户在起播后点过暂停：这一整套「救一下让它响」的兜底全部作废。
          // 以前这里不看用户意图，暂停两秒后声音又自己出来，
          // 正是「莫名奇妙又自己播放了」最典型的一条路径。
          if (_userPaused) return;
          // 恢复过进度的歌曲：位置没推进就再 seek 一次。
          // 绝不能重新 setUrl——那会把恢复的进度抹回 0（记忆播放不生效的成因）。
          final restore = _restoredSeekTarget;
          if (restore != null && _restoredSeekUid == track.uid) {
            if (_player.position <
                restore - const Duration(milliseconds: 500)) {
              try {
                await _player.seek(restore);
                debugPrint('恢复进度未生效，已重新定位：${track.title}');
              } catch (_) {}
            }
            return;
          }
          if (_player.position > const Duration(milliseconds: 300)) {
            // 已经播起来了，但可能「播着播着断流」（汽水/抖音直链 token
            // 只有几分钟，连播切歌最容易撞上）。不靠 _playing 标志，
            // 直接采样两次进度：还在推进就是正常，卡住就恢复/重取。
            if (_bootHold || _userPaused) return;
            final posA = _player.position;
            await Future<void>.delayed(const Duration(milliseconds: 1200));
            if (_current?.uid != track.uid || _userPaused) return;
            if (_player.position - posA > const Duration(milliseconds: 300)) {
              return; // 进度在走，正常
            }
            try {
              await _player.play();
              _playing = true;
              notifyListeners();
            } catch (_) {
              try {
                plugins.invalidateUrl(track, quality);
                final fresh = await plugins.resolveUrl(
                  track,
                  quality,
                  channel: _playChannel,
                );
                if (fresh != null && fresh.isNotEmpty) {
                  final fh = plugins.lastResolvedHeaders;
                  await _player.setUrl(
                    fresh,
                    headers: (fh != null && fh.isNotEmpty)
                        ? fh
                        : (headers.isEmpty ? null : headers),
                  );
                  await _player.play();
                  _playing = true;
                  notifyListeners();
                  debugPrint('断流已重取直链并恢复：${track.title}');
                }
              } catch (e) {
                debugPrint('断流恢复失败：$e');
              }
            }
            return;
          }
          // 直链无效 / 平台拒绝（酷狗、QQ、网易云歌单常见）：
          // 先用备用音源重新解析，再重试播放。
          var retryUrl = url;
          Map<String, String>? retryHeaders = headers.isEmpty ? null : headers;
          if (track.source == 'cloud') {
            // 网盘：换音源会变成另一首歌，只能重新取一次直链再走代理
            try {
              final fresh = await CloudDriveService.instance.directUrlForTrack(
                track.extra,
              );
              if (fresh != null && fresh.isNotEmpty) {
                retryUrl = await CloudProxy.instance.wrap(
                  fresh,
                  '${track.extra['cloudProvider'] ?? ''}' == '123'
                      ? CloudProvider.pan123
                      : CloudProvider.quark,
                );
                retryHeaders = null;
                track.extra['directUrl'] = fresh;
                debugPrint('网盘直链已刷新并重试：${track.title}');
              }
            } catch (e) {
              debugPrint('网盘直链刷新失败：$e');
            }
          } else {
            try {
              final backup = await plugins
                  .backupResolve(track, quality)
                  .timeout(const Duration(seconds: 6), onTimeout: () => null);
              if (backup != null && backup.isNotEmpty && backup != url) {
                retryUrl = backup;
                // 备用直链同样可能要请求头：优先用插件刚给的，
                // 没有就沿用本音源的（抖音视频链缺 Referer 会 403）。
                final bh = plugins.lastResolvedHeaders;
                retryHeaders = (bh != null && bh.isNotEmpty)
                    ? bh
                    : (headers.isEmpty ? null : headers);
                debugPrint('直链无效，已切换备用音源：${track.title}');
              }
            } catch (_) {}
          }
          try {
            if (_userPaused) return;
            await _player.setUrl(retryUrl, headers: retryHeaders);
            unawaited(_player.play());
            debugPrint('播放未推进，已重试一次：${track.title}');
          } catch (e) {
            debugPrint('播放重试失败：$e');
          }
        }),
      );
    } catch (e) {
      // 用户已经切歌（例如在线歌失败后点了本地音乐）：立刻放弃本次失败的
      // 整条兜底 / 换源 / 自动跳过链路。这些操作都是异步的，跑完时若不加
      // 守卫，会把刚点开的新歌 setUrl 覆盖、停掉播放器，甚至自动跳到队列
      // 下一首 —— 这就是「在线播放失败后，本地音乐也直接播放不了」的根因。
      // `_userPaused` 同样算「不要再动」：用户点了暂停，就别在后台换源、
      // 重取、甚至自动跳下一首，否则听起来就是「暂停了还在自己折腾」。
      bool alive() =>
          seq == _loadSeq && _current?.uid == track.uid && !_userPaused;
      if (!alive()) return;
      _loadedUid = null; // 这首没播成：下次点它必须重新取流
      // 失败当场就把转圈关掉：后面还有同源重试 / 换源 / 跳下一首，
      // 全程可能再花几秒。以前只由 finally 收尾，用户会盯着按钮转圈
      // 十几秒，以为整个 App 卡死了 —— 这也是「加载转圈无法及时关闭」
      // 最直接的成因。重试成功会重新置 true。
      _loading = false;
      _error = '$e';
      _playing = false;
      notifyListeners();
      // 本地音乐是设备上的文件，与在线音源完全不沾边：失败就老实报错，
      // 不换源、不兜底、不复位播放器、更不自动跳过下一首。
      if (track.source == 'local') {
        _error = '本地文件无法播放，请检查文件是否已移动或删除';
        notifyListeners();
        return;
      }
      // 搜索直连曲失败：不进插件换源 / 跨平台兜底（避免长时间占住 JS 队列，
      // 把后面点的其他音源一起拖成转圈），但按「自动跳过」设置直接去下一首——
      // 失败只影响这一首，后续任何音源的歌都照常取流，无需重启。
      if ('${track.extra['directOnly'] ?? ''}' == 'true') {
        // 直连曲（搜索结果等自带直链的歌）也先做一次同源二次取流：
        // 首播失败多是「直链刚好过期 / CDN 这次拒了」，重新签一条往往就好，
        // 不该第一下就判死。这一步是纯 HTTP 重取，不会占住 JS 沙箱，
        // 因此不会把后面点的其他音源拖成转圈。
        _rebuildPlayer();
        final retried = await _retryAndPlay(
          track,
          plugins.preferredQuality(track.source, _quality),
          alive,
        );
        if (!alive()) return;
        if (retried) {
          _media?.sync(this, force: true);
          unawaited(_saveLast(track));
          unawaited(_stallGuard(track, seq));
          StatsService.instance.reportPlay(
            plugins.statsBucketFor(track.source),
            _quality,
            ok: true,
            song: track.title,
          );
          debugPrint('直连曲二次取流成功：${track.title}');
          return;
        }
        final hasNext = _shuffle
            ? _queue.length > 1
            : (_index < _queue.length - 1 || _repeat);
        if (_autoSkipOn && hasNext && _skipStreak < 12) {
          _skipStreak++;
          _error = null;
          notifyListeners();
          await next(auto: true);
        } else {
          _error = '《${track.title}》当前音源无法播放，可换其他音源再试';
          notifyListeners();
        }
        return;
      }
      // 主取流已失败：只有**真的给播放器喂过地址**（setUrl 被拒 / 卡死）
      // 时底层 ExoPlayer 才可能进入坏态，需要整只换掉再走兜底链路。
      // 纯取流失败（VIP / 下架 / 接口报错）根本没碰过播放器，实例还是
      // 健康的——无条件重建会让一首坏歌把音频会话 / DSP / 通知通道全部
      // 重置一遍，把「原本能正常播放的歌」也连累出问题。
      _loadFailStreak++;
      if (attemptedSetUrl) {
        // 连挂三首：怀疑是音效管线 / 原生会话这一层把播放器弄死的，
        // 重建一个不带 DSP 的裸播放器先把声音放出来，避免全局锁死。
        _rebuildPlayer(withFx: _loadFailStreak < 3);
      }
      var recovered = false;
      // ❶ 同源二次重试（本轮新增）：第一次取流 / setUrl 失败，先用同一个
      //    音源再取一条新链重放一次。多数失败是瞬时的（网关抖一下、cookie
      //    刚刷新、CDN token 边界、沙箱首次唤醒超时），重试一次就能正常
      //    出声——比直接换源 / 跳过体验好得多。耗时上限 8 秒，超时就往下走
      //    原来的兜底链路，不会把一首坏歌拖成「一直转圈」。
      if (!recovered) {
        try {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (!alive()) return;
          recovered = await _retryAndPlay(
            track,
            plugins.preferredQuality(track.source, _quality),
            alive,
          );
          if (!alive()) return;
          if (recovered) {
            _media?.sync(this, force: true);
            unawaited(_saveLast(track));
            unawaited(_stallGuard(track, seq));
            StatsService.instance.reportPlay(
              plugins.statsBucketFor(track.source),
              _quality,
              ok: true,
              song: track.title,
            );
            debugPrint('首次取流失败，二次重试成功：${track.title}');
            return;
          }
        } catch (e) {
          debugPrint('二次重试异常：$e');
        }
      }
      // 汽水「音乐视频」条目：抖音给的 mp4 直链在部分网络 / 机型上会被拒
      // （表现为 setUrl 直接抛错）。改用「按标题映射同曲音轨」再放一次，
      // 与其报错跳过，不如先把音乐放出来。
      // ⓪ 汽水歌播不了：由插件层「可用音源·酷狗」（QuickJS）同曲接续整首。
      //    这一步独立于「智能取链」开关——关掉智能取链不等于关掉兜底，
      //    否则用户看到的就是「直接跳下一首 / 自动暂停」。
      if (!recovered && plugins.isSodaTrack(track)) {
        // 星海酷狗兜底已按用户要求取消（原 /lx/search?source=kg +
        // /lx/url?source=kg 网关星海后端那条快通道不再调用）。
        // 汽水播不了时直接走插件层「可用音源·酷狗」。
        if (!recovered) {
          try {
            final u = await plugins
                .kugouFallback(track, _quality)
                .timeout(const Duration(seconds: 5), onTimeout: () => null);
            if (!alive()) return;
            if (u != null && u.isNotEmpty) {
              plugins.adoptKugouFallback(track, _quality, u);
              await _player.setUrl(u);
              await _player.play();
              _error = null;
              _playing = true;
              recovered = true;
              _kugouFallbackActive = true;
              _media?.sync(this, force: true);
              debugPrint('汽水歌播不了，已由插件酷狗接续：${track.title}');
            }
          } catch (e) {
            // 音源切换报错采集（管理后台「音源切换报错」分类）
            ExceptionReporter.instance.report(
              'source_switch',
              '汽水歌酷狗接续失败：${track.title}',
              stack: e.toString(),
            );
          }
        }
      }
      // ⓪b 酷狗也接不上时不再回落网易云：整首接续只由酷狗负责，
      //     失败就交给后面的备用音源 / 自动跳过，避免又绕回网易云。
      // ⓪c QQ / 酷我：直链取到了但**播不了**（CDN 403、只剩试听片段、
      //     token 边界、坏链）时，插件层的「取流失败兜底」根本没机会触发
      //    ——取流本身是成功的。这里是真正「播放失败」的位置，就地由
      //    「可用音源·酷狗」按歌名 + 歌手接续整首，不换队列、不跳下一首。
      if (!recovered &&
          !plugins.isSodaTrack(track) &&
          plugins.needsKugouCarryOn(track)) {
        try {
          final u = await plugins
              .kugouCarryOn(track, _quality)
              .timeout(const Duration(seconds: 16), onTimeout: () => null);
          if (!alive()) return;
          if (u != null && u.isNotEmpty) {
            final hdrs = <String, String>{
              ...headersFor(track.source, extra: track.extra),
              ...?plugins.lastResolvedHeaders,
            };
            await _player
                .setUrl(u, headers: hdrs.isEmpty ? null : hdrs)
                .timeout(const Duration(seconds: 8));
            await _player.play();
            _error = null;
            _playing = true;
            recovered = true;
            _kugouFallbackActive = true;
            _media?.sync(this, force: true);
            notifyListeners();
            unawaited(_saveLast(track));
            unawaited(_stallGuard(track, seq));
            debugPrint('QQ/酷我播放失败，已由「可用音源·酷狗」接续：${track.title}');
          }
        } catch (e) {
          ExceptionReporter.instance.report(
            'source_switch',
            'QQ/酷我酷狗接续失败：${track.title}',
            stack: e.toString(),
          );
        }
      }
      // ① 再走一次备用音源：汽水会员曲 / 直链被拒时，`resolveUrl` 或
      //    `setUrl` 会直接抛错，旧逻辑在这里就「自动跳过」了 ——
      //    用户看到的就是「兜底没生效、直接跳下一首」。
      //    真正的换源应该发生在这儿，而不是等 2 秒后的卡死检测。
      if (!recovered && plugins.crossSourceEnabled) {
        try {
          final alt = await plugins
              .backupResolve(track, _quality)
              .timeout(const Duration(seconds: 6), onTimeout: () => null);
          if (!alive()) return;
          if (alt != null && alt.isNotEmpty) {
            final ah = plugins.lastResolvedHeaders;
            final hdrs = <String, String>{
              ...headersFor(track.source, extra: track.extra),
              ...?ah,
            };
            await _player.setUrl(alt, headers: hdrs.isEmpty ? null : hdrs);
            await _player.play();
            _error = null;
            _playing = true;
            recovered = true;
            if (plugins.isNeteaseFallbackUrl(alt)) {
              _neteaseFallbackActive = true;
            }
            debugPrint('取流失败，已换源播放：${track.title}');
          }
        } catch (e2) {
          debugPrint('换源重试失败：$e2');
          // 音源切换报错采集（管理后台「音源切换报错」分类）
          ExceptionReporter.instance.report(
            'source_switch',
            '备用音源切换失败：${track.title}',
            stack: e2.toString(),
            extra: 'source=${track.source}',
          );
        }
      }
      // 汽水源一律给一次「换同曲音轨」的机会：抖音收藏歌单里的条目
      // 常常是视频 id，extra 里也没有 is_video 标记，只认 isQishuiVideo
      // 会漏掉它们，表现就是「点了没声、直接跳到下一首」。
      final qishuiRecover =
          PluginManager.isQishuiVideo(track) || _isQishuiSource(track.source);
      if (!recovered && !usingCache && qishuiRecover) {
        try {
          final alt = await QishuiDirect.instance
              .mediaUrl(track.uid, title: track.title, artist: track.artist)
              .timeout(const Duration(seconds: 6), onTimeout: () => null);
          if (!alive()) return;
          if (alt != null && alt.isNotEmpty) {
            final altHeaders = <String, String>{
              ...headersFor(track.source, extra: track.extra),
              ...?plugins.headersForUrl(alt),
              if (PluginManager.isQishuiVideo(track))
                ...QishuiDirect.playbackHeaders,
            };
            await _player.setUrl(
              alt,
              headers: altHeaders.isEmpty ? null : altHeaders,
            );
            await _player.play();
            _error = null;
            _playing = true;
            recovered = true;
            debugPrint('汽水视频直链不可播，已改用同曲音轨：${track.title}');
          }
        } catch (_) {}
      }
      // ② 换源地址也播不了时，退回「被判成试听前的那条原始直链」。
      //    宁可只放 30 秒，也比直接跳过、整首歌消失强。
      if (!recovered) {
        final orig = plugins.trialOriginalFor(track);
        if (orig != null && orig.isNotEmpty) {
          try {
            await _player.setUrl(
              orig,
              headers: headersFor(track.source, extra: track.extra).isEmpty
                  ? null
                  : headersFor(track.source, extra: track.extra),
            );
            await _player.play();
            _error = null;
            _playing = true;
            recovered = true;
            debugPrint('已退回原始直链播放：${track.title}');
          } catch (_) {}
        }
      }
      // 本地缓存文件损坏（下载被截断 / 编码不兼容）会把这首歌永久卡死：
      // 播放失败时删掉缓存，下次重新取流。
      if (usingCache) {
        unawaited(SongCache.instance.remove(track));
      }
      // 音源遥测：取流失败也记录（用于统计各音源成功率）。
      StatsService.instance.reportPlay(
        plugins.statsBucketFor(track.source),
        _quality,
        ok: false,
      );
      // 播放器复位：一条坏链（汽水 / 抖音短 token）会让 ExoPlayer 停在
      // 错误态，之后连续几首「加载成功但不出声」，连上一首也放不出声音。
      if (!recovered && alive()) {
        try {
          await _player.stop();
        } catch (_) {}
      }
      // 自动跳过无法播放的歌曲：队列里还有下一首就接着播，
      // 连续失败 3 首后停手，避免网络异常时无限循环切歌。
      // 只在「还是刚才那首失败的歌」时才跳：期间用户点了本地音乐 /
      // 手动切歌，就绝不能替用户跳走。本地音乐不参与自动跳过。
      final hasNext = _shuffle
          ? _queue.length > 1
          : (_index < _queue.length - 1 || _repeat);
      if (!recovered &&
          alive() &&
          _autoSkipOn &&
          hasNext &&
          track.source != 'local' &&
          _skipStreak < 12) {
        _skipStreak++;
        // 留一句可见的提示：以前这里把 error 清成 null，界面既不出声
        // 也没有任何说明，看起来就是「卡住了 / 这首之后全坏」。
        _error = '《${track.title}》无法播放，已自动跳过';
        notifyListeners();
        await next(auto: true);
      }
    } finally {
      // 兜底：播放失败时淡出可能把音量留在了 0，恢复用户音量
      try {
        if (_player.volume < _volume - 0.01) {
          await _player.setVolume(_volume);
        }
      } catch (_) {}
      // 世代守卫：只有「这一代仍是当前加载」才收尾。
      // 旧链路（超时 / 兜底 / 自动跳过）跑完时若不判定，会：
      //  ① 把刚切过去的新歌 loading 清成「未播放」（转圈莫名消失）；
      //  ② 取消新歌刚设的看门狗（新歌卡住后再没人兜底）。
      // 这两条正是「切歌后状态错乱、卡住不自动跳」的隐性成因。
      if (seq == _loadSeq) {
        _loadWatchdog?.cancel();
        _loadWatchdog = null;
        _loading = false;
        notifyListeners();
        // 加载期间用户切过音质：现在补一次重载（不阻塞调用方）
        if (_qualityReloadPending) {
          _qualityReloadPending = false;
          unawaited(_loadCurrent(forQualitySwitch: true));
        }
      }
    }
  }

  /// 单曲序列化：插件条目里偶尔带不可序列化对象，退化成基础字段。
  Map<String, dynamic> _encodeTrack(MusicTrack track) {
    try {
      return track.toJson();
    } catch (_) {
      return {
        'id': track.id,
        'source': track.source,
        'title': track.title,
        'artist': track.artist,
        'album': track.album,
        'cover': track.cover,
        'duration': track.duration?.inMilliseconds,
      };
    }
  }

  /// 落盘整条队列（顺序 + 当前下标 + 当前曲目）。
  ///
  /// 之前只存「最后一首」，被系统杀掉（或切后台被回收）后重开，
  /// 播放列表就剩一首，后面的歌全丢了。这里把队列整条存下来，
  /// 超过 [_queueMax] 时保留「当前曲目往前 40 首」的窗口，
  /// 保证重启后既能看到播放历史，也能继续往下听。
  Future<void> _saveQueue() async {
    try {
      if (_queue.isEmpty) return;
      var start = 0;
      var end = _queue.length;
      if (end > _queueMax) {
        start = (_index - 40).clamp(0, end - _queueMax);
        end = start + _queueMax;
      }
      final items = <Map<String, dynamic>>[
        for (var i = start; i < end; i++) _encodeTrack(_queue[i]),
      ];
      final payload = jsonEncode({
        'i': (_index - start).clamp(0, items.length - 1),
        'q': items,
        't': DateTime.now().millisecondsSinceEpoch,
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_queueKey, payload);
    } catch (_) {}
  }

  /// 立即落盘当前播放进度（退到后台 / 被划掉前调用）。
  Future<void> savePositionNow() async {
    unawaited(_saveQueue());
    await _savePosition();
  }

  /// 记住上次播放，下次启动可在播放页恢复。
  Future<void> _saveLast(MusicTrack track) async {
    try {
      String raw;
      try {
        raw = jsonEncode(track.toJson());
      } catch (_) {
        // 插件原始条目里偶尔带不可序列化对象：退化为只存底栏需要的基础字段，
        // 至少保证下次打开能看到播放栏，而不是整条记录丢失。
        raw = jsonEncode({
          'id': track.id,
          'source': track.source,
          'title': track.title,
          'artist': track.artist,
          'album': track.album,
          'cover': track.cover,
          'duration': track.duration?.inMilliseconds,
        });
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_lastKey, raw);
    } catch (_) {}
  }

  /// 记录当前播放进度（记忆播放）。
  Future<void> _savePosition() async {
    final track = _current;
    if (track == null || !rememberPosition) return;
    if (_position <= const Duration(seconds: 2)) return;
    // 接近结尾不保存：否则重启后会停在同一首的尾声，听完立刻跳 next
    if (_duration > Duration.zero &&
        _position >= _duration - const Duration(seconds: 3)) {
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _posKey,
        jsonEncode({'uid': track.uid, 'ms': _position.inMilliseconds}),
      );
    } catch (_) {}
  }

  /// 恢复上次播放的歌曲 + 整条队列（不自动播放）。
  ///
  /// 合并成同一个 Future：main 里首帧前那次调用可能被 300ms 超时打断，
  /// 界面首帧后再调一次，两次并发读同一份 JSON 会互相覆盖队列，
  /// 这里让第二次直接复用第一次的结果。
  Future<void> restoreLast() => _restoreFuture ??= _doRestoreLast();
  Future<void>? _restoreFuture;

  Future<void> _doRestoreLast() async {
    if (_current != null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      // 循环模式跟人走：上次是单曲循环，重启后仍是
      final savedRepeat = prefs.getBool('player.repeat');
      if (savedRepeat != null) _repeat = savedRepeat;
      // 随机播放模式也跟人走，并从当前这首重新开一轮记忆
      final savedShuffle = prefs.getBool('player.shuffle');
      if (savedShuffle != null) _shuffle = savedShuffle;
      if (_shuffle) {
        _shufflePlayed
          ..clear()
          ..add(_index);
      }
      // 皮肤跟人走：上次选的播放页皮肤，重启后保持
      final savedSkin = prefs.getString('player.skin');
      if (savedSkin != null && savedSkin.isNotEmpty) _skin = savedSkin;
      // 横屏专属（光波）是独立开关，跟皮肤分开存：关掉就回 _skin 本身
      final savedLandscape = prefs.getString('player.landscapeMode');
      if (savedLandscape != null && savedLandscape.isNotEmpty) {
        _landscapeMode = savedLandscape;
      }
      // 上一版把 wave 直接存进了 player.skin：迁成横屏模式，
      // 皮肤回落到进横屏前那套（没记录就用流光），否则退出横屏会无处可退。
      if (_skin == 'wave') {
        final before = prefs.getString('player.skin.beforeWave');
        _skin = (before != null && before.isNotEmpty && before != 'wave')
            ? before
            : freeSkin;
        _landscapeMode = 'wave';
        await prefs.setString('player.skin', _skin);
        await prefs.setString('player.landscapeMode', 'wave');
      }
      // 黑胶皮肤已下线：老存档迁到横屏默认皮肤，并写回，别让皮肤名
      // 一直显示一个已经选不了的选项。
      if (_skin == 'vinyl') {
        _skin = DeviceForm.current == AppForm.car ? 'carplay' : 'apple';
        await prefs.setString('player.skin', _skin);
      }
      // 车机一次性迁移：老版本默认存的是「栖音Car专属」，改成 CarPlay 版式。
      // 用户之后手动切回其它皮肤不会被再覆盖（只迁一次）。
      if (DeviceForm.current == AppForm.car) {
        final done = prefs.getBool('player.carplayDefault');
        if (done != true) {
          if (_skin == 'car' || savedSkin == null) _skin = 'carplay';
          await prefs.setBool('player.carplayDefault', true);
        }
      }
      // ① 先按整条队列恢复：被杀 / 被系统回收后重开，播放列表还是原来那一串
      final restored = _restoreQueue(prefs);
      MusicTrack? track = restored;
      // ② 没有队列存档（老版本升级上来 / 队列被清空）：退回「最后一首」
      if (track == null) {
        final raw = prefs.getString(_lastKey);
        if (raw == null || raw.isEmpty) return;
        final data = jsonDecode(raw);
        if (data is! Map) return;
        track = MusicTrack.fromJson(data.cast<String, dynamic>());
        if (track.id.isEmpty) return;
        _queue
          ..clear()
          ..add(track);
        _index = 0;
      }
      _current = track;
      _duration = track.duration ?? Duration.zero;
      // 启动保持暂停：系统可能已把上次的会话恢复成 playing，这里压回暂停，
      // 保证「打开软件不出声」。用户点播放时 releaseBootHold 后照常起播。
      try {
        if (_player.playing) await _player.pause();
      } catch (_) {}
      // 记忆播放：同一首歌才恢复进度
      if (rememberPosition) {
        final rawPos = prefs.getString(_posKey);
        if (rawPos != null && rawPos.isNotEmpty) {
          final pos = jsonDecode(rawPos);
          if (pos is Map && '${pos['uid']}' == track.uid) {
            final ms = (pos['ms'] as num?)?.toInt() ?? 0;
            if (ms > 2000) {
              _pendingSeek = Duration(milliseconds: ms);
              _pendingSeekUid = track.uid;
            }
          }
        }
      }
      // 用户开了「自动播放」：恢复出上一首后由 UI 侧（shell）触发起播。
      // 这里只打标记，不能在恢复阶段直接播 —— 音频会话 / 播放器可能还没就绪。
      _autoPlayPending = SettingsStore.autoPlayOnLaunchEnabled && _current != null;
      notifyListeners();
    } catch (e) {
      debugPrint('恢复播放记录失败：$e');
    }
  }

  /// 从本地存档还原整条队列，返回当前曲目（没有存档返回 null）。
  ///
  /// 单条 JSON 损坏不影响整体：坏的那首直接跳过，其它照常恢复。
  MusicTrack? _restoreQueue(SharedPreferences prefs) {
    final raw = prefs.getString(_queueKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final data = jsonDecode(raw);
      if (data is! Map) return null;
      final list = data['q'];
      if (list is! List || list.isEmpty) return null;
      final tracks = <MusicTrack>[];
      for (final e in list) {
        if (e is! Map) continue;
        try {
          final t = MusicTrack.fromJson(e.cast<String, dynamic>());
          if (t.id.isEmpty) continue;
          tracks.add(t);
        } catch (_) {}
      }
      if (tracks.isEmpty) return null;
      var idx = (data['i'] as num?)?.toInt() ?? 0;
      if (idx < 0 || idx >= tracks.length) idx = tracks.length - 1;
      _queue
        ..clear()
        ..addAll(tracks);
      _index = idx;
      return tracks[idx];
    } catch (_) {
      return null;
    }
  }

  /// 汽水试听片段整首接续：仅认「真正识别到」的片段。
  /// 「真正识别到」= 播放器 durationStream 实测时长，且严格落在 30~66 秒
  /// （汽水试听片段的真实长度区间：官方给 30 / 52 / 60 秒三种试听，
  ///  60 秒就是用户说的「只播 1 分钟」，以前上限 52 秒接不上这一段，
  ///  才导致「搜索出来的汽水歌只播 1 分钟就停」）。起播前按文件大小的推测、
  ///  元数据时长、播放失败换源都不再触发整首接续，避免把正常整首歌误判成片段。
  /// 命中后由「可用音源·酷狗」把整首换上来，保持当前进度继续播，
  /// 绝不切歌 / 暂停。
  void _maybeContinueShortClip(Duration d) {
    final track = _current;
    if (track == null) return;
    // 汽水插件给的试听片段 + Apple Music 官方只给 30 秒 preview：
    // Apple 的完整音频拿不到时（GD 缓存未命中 / 跨源未匹配），
    // 这里同样用酷狗把整首接上，避免「听着听着就断了」。
    final isApple = track.source.toLowerCase() == 'apple';
    if (!isApple && !plugins.isSodaTrack(track)) return;
    final secs = d.inSeconds;
    // 上限从 52 放宽到 66：覆盖官方 60 秒（1 分钟）试听片段。
    // 只有试听片段才会落在这个区间，正常整首歌远大于 66 秒，不会误伤。
    if (secs < 30 || secs > 66) return;
    if (_kugouFallbackActive) return;
    if (_clipContinued.contains(track.uid)) return;
    if (!SettingsStore.kugouFallbackEnabled) return;
    _clipContinued.add(track.uid);
    if (_clipContinued.length > 60) _clipContinued.clear();
    unawaited(_continueWithKugou(track));
  }

  Future<void> _continueWithKugou(MusicTrack track) async {
    try {
      final url = await plugins
          .kugouFallback(track, _quality)
          .timeout(const Duration(seconds: 8), onTimeout: () => null);
      if (url == null || url.isEmpty) return;
      // 取流期间用户已经切歌了，这份结果必须丢掉。
      if (_current?.uid != track.uid) return;
      // 用户已经暂停：不许把整首接上来自己播（暂停就该一直安静）。
      // 直链仍记进缓存，下次点播放直接命中，不用重新取。
      if (_userPaused) {
        plugins.adoptKugouFallback(track, _quality, url);
        return;
      }
      final pos = _player.position;
      // 接续也必须有硬超时：否则坏链上的 setUrl 会把整个播放器拖成坏态，
      // 又回到「必须重启应用」的老问题。先成功换源再点亮标签，避免假亮。
      await _player.setUrl(url).timeout(const Duration(seconds: 8));
      plugins.adoptKugouFallback(track, _quality, url);
      _kugouFallbackActive = true;
      if (pos > Duration.zero) {
        try {
          await _player.seek(pos);
        } catch (_) {}
      }
      if (!_player.playing) await _player.play();
      _playing = true;
      _error = null;
      _media?.sync(this, force: true);
      notifyListeners();
      debugPrint('汽水试听片段已由酷狗接续整首：${track.title}');
    } catch (_) {}
  }

  void _onCompleted() {
    // 交叉淡化正在交接 / 刚刚交接完：这条 completed 来自被替换掉的旧播放器，
    // 再 next 一次会跳两首，无缝也白做。
    if (_seamlessFading) return;
    final handoff = _seamlessHandoffUntil;
    if (handoff != null && DateTime.now().isBefore(handoff)) return;
    if (_repeat) {
      // 单曲循环重播：seek/play 在个别机型上会在缓冲未就绪时抛原生异常，
      // 直接抛出会让整个界面闪退，这里兜住，失败就按正常顺序往下走。
      unawaited(() async {
        try {
          await _player.seek(Duration.zero);
          await _player.play();
        } catch (_) {
          next(auto: true);
        }
      }());
      return;
    }
    next(auto: true);
  }

  Future<void> pause() async {
    // 暂停时把正在交叉淡化的备用播放器一起收掉，否则它会独立播下去。
    _abortSeamless();
    // 长期意图：用户要停。后续任何异步链路都不许自己再出声。
    _userPaused = true;
    // 先把按钮状态切过来：just_audio 的 playerStateStream 在部分机型 /
    // 蓝牙 / 车机上会晚一拍（甚至暂停成功也不回调），以前就是
    // 「声音停了，按钮还停在暂停」。这里乐观更新，失败再回滚。
    final wasPlaying = _playing;
    if (wasPlaying) {
      _setPlayIntent(false); // 压住晚到的旧状态，图标不要闪回去
      _playing = false;
      notifyListeners();
    }
    try {
      // 无条件发一次 pause：某些机型上 `_player.playing` 还没翻过来
      // 就被判断成「已经停了」而跳过，音频其实还在播 / 图标不更新。
      await _player.pause();
    } catch (_) {
      if (wasPlaying && _player.playing) {
        _setPlayIntent(true);
        _playing = true;
        notifyListeners();
      }
    }
    unawaited(_savePosition());
    // 不刷新通知的话图标会一直停在「暂停」：再点一次还是发暂停，
    // 表现就是「点播放没反应」。这里强制同步一次。
    _media?.sync(this, force: true);
  }

  Future<void> toggle() async {
    releaseBootHold(); // 用户点了播放/暂停键
    // 手动点播放 = 用户还想听这首：重置连续失败计数，给这次重试一个干净
    // 的机会（否则自动跳过 3 首停住后，点播放也不再有跳过兜底）。
    if (!_player.playing && !_playing) _skipStreak = 0;

    // 以「界面当前显示的状态」为准判断这次要点成什么。
    // 必须直接跟随 isPlaying（按钮图标读的也是它）：首次起播时 _setPlayIntent(true)
    // 已让图标翻成「暂停」，但 _playing 要等异步 play()/状态流回填才置 true，
    // 这段窗口里若用 _playing 判断，就会把「点暂停」误判成「要点播放」，
    // 表现就是第一次点暂停没反应、要点第二次——正是用户反馈的问题。
    // 意图超时后 isPlaying 会自动退回 _playing，所以长期状态依旧准确。
    final wasPlaying = isPlaying;

    if (wasPlaying) {
      // 暂停：先切图标、再停音频，中间不 await 任何东西。
      // 正在交叉淡化的备用播放器也要一起收掉，否则它会独自播下去。
      _abortSeamless();
      _userPaused = true;
      _setPlayIntent(false);
      _playing = false;
      notifyListeners();
      if (_loading) {
        // 取流中按暂停：立刻停掉这一次加载（作废旧世代），
        // 不让用户对着转圈干等 10 秒看门狗——那也是「点了没反应」。
        _cancelLoad();
        try {
          await _player.stop();
        } catch (_) {}
        unawaited(_savePosition());
        _media?.sync(this, force: true);
        return;
      }
      try {
        await _player.pause();
      } catch (_) {
        if (_player.playing) {
          _setPlayIntent(true);
          _playing = true;
          notifyListeners();
        }
      }
      // 播放/暂停键是最常用的入口：这里补一次落盘，
      // 否则点暂停后立刻杀进程会丢最多 5 秒进度。
      unawaited(_savePosition());
      _media?.sync(this, force: true);
      return;
    }

    // 正在取流中（按钮位置显示转圈）：用户再点一次 = 取消这次加载，保持暂停。
    // 以前这里直接 return，点击被吞掉，而取流完成后 `_loadCurrent` 照样
    // 无条件 play() —— 表现就是「点了暂停没停，过一会儿自己又播了」。
    if (_loading) {
      _userPaused = true;
      _cancelLoad();
      try {
        await _player.stop();
      } catch (_) {}
      unawaited(_savePosition());
      _media?.sync(this, force: true);
      return;
    }

    // 用户点了播放：从这一刻起解除「暂停」意图，允许后续链路出声。
    _userPaused = false;

    // 启动恢复出来的歌曲还没有取流（processingState == idle），
    // 直接 play() 不会有任何声音，这里补一次加载。
    if (_current != null && _player.processingState == ProcessingState.idle) {
      await _loadCurrent();
      return;
    }
    // 上一次取流失败（错误仍挂着）：点播放键就是「再试一次」，
    // 直接重走取流。否则对着一个没有源的播放器 play()，表现就是
    // 「点了播放没反应」，用户只能重启或手动切歌。
    if (_current != null && _error != null) {
      await _loadCurrent();
      return;
    }
    if (_player.processingState == ProcessingState.completed ||
        _current == null) {
      if (_current != null) {
        _setPlayIntent(true);
        await _player.seek(Duration.zero);
        _playing = true;
        notifyListeners();
        unawaited(_player.play());
      } else if (_queue.isNotEmpty) {
        // 队列里有歌、但当前曲目还是空（冷启动 / 刚清空过）：
        // 以前这里什么都不做，点播放键完全没反应。现在补一次加载。
        if (_index < 0 || _index >= _queue.length) _index = 0;
        await _loadCurrent();
      }
      return;
    }
    // 恢复播放：先把图标点亮，再去做会话激活这类可能耗时几百毫秒的原生
    // 调用。顺序反了就是「点了播放，图标要等半天才变」。
    _setPlayIntent(true);
    _playing = true;
    notifyListeners();
    // 同通知栏：恢复音量 + 补申请音频焦点，避免「点了没反应 / 没声音」
    try {
      final session = await AudioSession.instance;
      await session.setActive(true);
    } catch (_) {}
    if (_player.volume < _volume - 0.01) {
      try {
        await _player.setVolume(_volume);
      } catch (_) {}
    }
    unawaited(
      _player.play().catchError((_) {
        _setPlayIntent(false);
        _playing = false;
        notifyListeners();
      }),
    );
  }

  /// 把一首歌插到「下一首」的位置，不打断当前播放。
  Future<void> playNext(MusicTrack track) async {
    if (_queue.isEmpty) {
      await playTrack(track);
      return;
    }
    final exists = _queue.indexWhere((e) => e.uid == track.uid);
    if (exists >= 0) {
      final t = _queue.removeAt(exists);
      if (exists <= _index) _index -= 1;
      final at = (_index + 1).clamp(0, _queue.length);
      _queue.insert(at, t);
    } else {
      _queue.insert((_index + 1).clamp(0, _queue.length), track);
    }
    unawaited(_saveQueue());
    notifyListeners();
  }

  Future<void> next({bool auto = false}) async {
    // 用户手动切歌：把「连续失败计数」清零，否则跳过 3 首后
    // 不管点哪首都还会被当成「连坏」直接停住。
    if (!auto) _skipStreak = 0;
    // 用户手动切歌 = 要接着听；但自动连播不该解除暂停（暂停时本来就不会播完）。
    if (!auto) _userPaused = false;
    // 自动连播 / 自动跳过：用户已暂停就一律不做，保持安静。
    if (auto && _userPaused) return;
    // 已经播到「切下一首」就说明会话是活的：冷启动保持暂停不该再生效，
    // 否则自动切过去的那一首会停在暂停且不取流（识别不出音源）。
    releaseBootHold();
    if (_queue.isEmpty) return;
    // 到了最后一首：必须补歌才有下一首，这里只能等一次。
    // 补不到就停住 —— 绝不能 wrap 回第 1 首（那是「播完又从头开始」的成因）。
    if (queueExtender != null && _index >= _queue.length - 1) {
      final added = await extendQueueNow();
      if (added > 0 && _index < _queue.length - 1) {
        _index += 1;
        if (await _trySeamlessLoad(allowEnded: auto)) return;
        await _loadCurrent();
        return;
      }
    } else if (queueExtender != null && _index >= _queue.length - 3) {
      // 快播到队尾：补队列扔后台跑。
      // 原来这里 await，在线音源补一次推荐歌要网络往返 1~3 秒，
      // 锁屏点「下一首」就会卡住这么久——现在是先切歌，队列在背后慢慢补。
      unawaited(extendQueueNow());
    }
    if (_shuffle && _queue.length > 1) {
      // 随机播放记忆：一轮内不重复，播完自动开新一轮
      _index = _nextShuffleIndex();
    } else {
      if (_index >= _queue.length - 1) {
        // 队列到底了。
        // 推荐流（有 queueExtender）永远不 wrap：补不到新歌就停在这里，
        // 否则会「播完 20 首又回到第 1 首」，正是之前反馈的问题。
        // 普通歌单尊重用户的循环开关。
        if (queueExtender == null && _repeat) {
          _index = 0;
        } else {
          return;
        }
      } else {
        _index += 1;
      }
    }
    // 直链已经预取好时，用双播放器交叉淡化直接接上，消掉切歌的空白。
    if (await _trySeamlessLoad(allowEnded: auto)) return;
    await _loadCurrent();
  }

  /// 后台预取下一首的直链（失败静默，不影响播放）。
  void _prefetchNext() {
    // 恢复预取：气泡水Pro「点一下就播」正是靠下一首直链提前命中缓存。
    // 1.52 曾把这里短路成恒 return，导致切歌每次现场取流 3~5 秒、旧曲继续响。
    if (!preloadNext) return;
    try {
      if (_queue.length < 2) return;
      final i = _index + 1;
      if (i >= _queue.length) return;
      final t = _queue[i];
      if (t.source == 'local' ||
          t.source == 'cloud' ||
          t.source == 'cloudmusic') {
        return;
      }
      // 汽水系不走插件预取：插件要建 JS 沙箱，300ms 就发出去会和当前这首
      // 的取流抢同一个运行时，切歌反而更慢。汽水下一首交给 _prefetchNextTrack
      // 走网关（纯 HTTP）预取直链。
      if (_isQishuiSource(t.source) || t.extra['qishuiRoam'] == true) return;
      final quality = plugins.preferredQuality(t.source, _quality);
      if (plugins.cachedUrlFor(t, quality) != null) return;
      unawaited(plugins.prefetchUrl(t, quality).catchError((Object _) {}));
    } catch (_) {}
  }

  /// 取流统一出口：把网关返回的相对路径补成绝对地址。
  /// /lxa/file/xxx、/lx/xxx 这类派生文件没有 scheme/host，直接交 ExoPlayer
  /// 会抛「No host specified in URI」；本地文件 file:// 与 /storage/ 保持原样。
  String _absolutePlayUrl(String url) {
    final u = url.trim();
    if (u.isEmpty) return u;
    if (u.startsWith('http://') || u.startsWith('https://')) return u;
    if (u.startsWith('file://') || u.startsWith('/storage/')) return u;
    if (u.startsWith('/')) return '${AppConfig.serverBase}$u';
    return u;
  }

  Future<void> previous() async {
    releaseBootHold();
    _userPaused = false;
    if (_queue.isEmpty) return;
    if (_position.inSeconds > 4) {
      await _player.seek(Duration.zero);
      return;
    }
    _index = _index <= 0 ? _queue.length - 1 : _index - 1;
    if (await _trySeamlessLoad()) return;
    await _loadCurrent();
  }

  Future<void> seek(Duration position) async {
    await _player.seek(position);
  }

  /// 音量渐变实现（淡入 / 淡出共用）。只作用于本地播放器，不改用户音量值。
  Future<void> _fadeTo(
    double target,
    Duration duration, {
    bool restore = false,
    bool fromZero = false,
  }) async {
    _fadeTimer?.cancel();
    final steps = 12;
    final stepMs = (duration.inMilliseconds / steps).round();
    // 起播淡入用 fromZero 强制从 0 起：即便 setVolume(0) 在个别机型上没生效，
    // 也绝不会沿用上一首残留音量（满幅首帧正是「炸麦 / 爆音」的成因）。
    final start = fromZero ? 0.0 : _player.volume;
    for (var i = 1; i <= steps; i++) {
      try {
        await _player.setVolume(start + (target - start) * i / steps);
      } catch (_) {}
      if (i < steps) {
        await Future<void>.delayed(Duration(milliseconds: stepMs));
      }
    }
    if (restore) {
      try {
        await _player.setVolume(_volume);
      } catch (_) {}
    }
  }

  /// 连播卡死兜底。
  ///
  /// 汽水（以及抖音系直链）的播放地址 token 只有几分钟，连播切下一首时
  /// 最容易拿到一条「能 setUrl、但不推进」的地址：界面停在上一首的进度、
  /// 没有声音、点下一首也没反应。这里持续采样播放位置：
  ///   第 1 轮不动 → 清缓存重新取流 + 重设地址并播放；
  ///   第 2 轮还不动 → 直接跳过这首，绝不让界面卡死。
  Future<void> _stallGuard(MusicTrack track, int seq) async {
    for (var round = 0; round < 2; round++) {
      await Future<void>.delayed(
        Duration(milliseconds: round == 0 ? 2500 : 2000),
      );
      if (seq != _loadSeq || _current?.uid != track.uid) return;
      // 用户点了暂停：卡死兜底、重取直链、自动跳歌全部停下。
      if (_userPaused) return;
      // 用户主动按了暂停：不要插手。但「卡死在 0:00」时 player.playing
      // 也是 false，所以 idle / loading 这两种状态要继续救，
      // 否则表现就是「切下一首没声音、一直卡着」。
      final stuckState =
          _player.processingState == ProcessingState.idle ||
          _player.processingState == ProcessingState.loading;
      if (!_playing && !stuckState) return;
      final posA = _player.position;
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (seq != _loadSeq || _current?.uid != track.uid) return;
      final stillStuck =
          _player.processingState == ProcessingState.idle ||
          _player.processingState == ProcessingState.loading;
      if (!_playing && !stillStuck) return;
      if (_player.position - posA > const Duration(milliseconds: 250)) {
        return; // 进度在走，正常
      }
      if (round == 0) {
        // 直连歌曲（搜索 / 网盘 / 汽水预取）不走插件重取：直链失败说明
        // 上游这条流本身不可播，重取只会再占住 JS 队列，直接交给下面的跳歌。
        final directOnly = '${track.extra['directOnly'] ?? ''}' == 'true';
        if (!directOnly) {
          try {
            final q = plugins.preferredQuality(track.source, _quality);
            plugins.invalidateUrl(track, q);
            final fresh = await plugins
                .resolveUrl(track, q, channel: _playChannel)
                // 快失败：重取最多 5s，不能让一次卡顿把整个连播拖住。
                .timeout(const Duration(seconds: 5), onTimeout: () => '');
            if (seq != _loadSeq || _current?.uid != track.uid) return;
            if (fresh != null && fresh.isNotEmpty) {
              final fh = plugins.lastResolvedHeaders;
              await _player
                  .setUrl(
                    fresh,
                    headers: (fh != null && fh.isNotEmpty) ? fh : null,
                  )
                  .timeout(const Duration(seconds: 8));
              await _player.play();
              _playing = true;
              notifyListeners();
              debugPrint('连播卡住，已重取直链：${track.title}');
            }
          } catch (e) {
            debugPrint('连播重取失败：$e');
          }
        }
      }
    }
    if (seq == _loadSeq && _current?.uid == track.uid && _autoSkipOn) {
      // 连续多首都卡死（网络整体不可用）：别再无限跳歌，停在原地
      if (_skipStreak >= 12) {
        debugPrint('连续多首卡死，停止自动跳过');
        return;
      }
      _skipStreak += 1;
      debugPrint('连播卡死，自动跳过：${track.title}');
      await next(auto: true);
    }
  }

  // ------------------------------------------------------------- 无缝切换
  //
  // 这次重写是为了修掉「10% 预加载 + 双播放器交叉淡化」两版都不生效。
  // 根因不在淡化曲线，而在「歌尾之前根本没把下一首缓冲好」：
  //   * 旧版直到剩 4 秒才现场 setUrl，在线直链 setUrl 常要 1~3 秒，
  //     歌早就播完了 → 退回整首重载（听感就是断一下）。
  //   * 解析直链只给 6 秒，而插件主链路 9s + 重试 5s + 兜底 4s；超时后
  //     in-flight Future 还挂 25 秒，后续每次重试都复用同一条死 Future，
  //     整首歌都拿不到直链。
  //   * 解析与淡化共用 _seamlessBusy，解析没结束 _crossfadeTo 直接 return。
  //   * 歌自然结束时 _playing 已变 false，自动连播的 _trySeamlessLoad
  //     被开头的 !_playing 挡掉，只能走正常加载。
  // 现在：10% 就把直链 + 备用播放器缓冲全做完；歌尾只做 play + 音量渐变；
  // 解析 / 缓冲 / 淡化三套状态独立；自动连播允许在 ended 状态下交接。

  /// 下一首的队列下标（与 [next] 的选择规则一致；队尾返回 -1）。
  int _seamlessNextIndex() {
    if (_queue.isEmpty || _index < 0 || _index >= _queue.length) return -1;
    if (_shuffle) {
      // 与 next() 用同一套记忆规则；预取只预览、不消费记忆
      final i = _nextShuffleIndex(commit: false);
      return i == _index ? -1 : i;
    }
    return _index + 1 < _queue.length ? _index + 1 : -1;
  }

  String _seamlessQualityFor(MusicTrack t) {
    final prefQ = t.extra['qishuiRoam'] == true
        ? (_roamQualityOverride ?? '${t.extra['roamDefaultQuality'] ?? ''}'.trim())
        : '';
    if (prefQ.isNotEmpty) return prefQ;
    // 档位必须和「正常起播」（_loadCurrent）逐字一致：
    //   · 用户在该平台显式选过 → 用该平台的档位；
    //   · 没选过 → 用全局 _quality。
    // 以前预热直接用全局 _quality（常被设成母带 / 无损），汽水 / 网易云 /
    // 酷狗取不到那么高的档 → 预加载 Future 失败 → 这三个源永远退回硬切，
    // 听感就是「只有某几个源能无缝」。现在两边同一套规则，谁都预加载得动。
    final base = SettingsStore.qualityExplicitlySet(t.source)
        ? SettingsStore.qualityOfSource(t.source)
        : _quality;
    return plugins.preferredQuality(t.source, base);
  }

  Future<void> _disposeAux(AudioPlayer aux) async {
    try {
      await aux.stop().timeout(const Duration(milliseconds: 300));
    } catch (_) {}
    try {
      await aux.dispose().timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  /// 作废当前的无缝衔接（新的一次正常加载 / 暂停 / 用户切歌都会调用）。
  void _abortSeamless() {
    _seamlessGen++;
    final aux = _seamlessPlayer;
    _seamlessPlayer = null;
    _seamlessUid = '';
    _seamlessUrl = '';
    _seamlessDone = false;
    _seamlessResolving = false;
    _seamlessReady = false;
    _seamlessFading = false;
    _seamlessHandoffUntil = null;
    if (aux != null) unawaited(_disposeAux(aux));
  }

  /// 队尾时后台补队列（10 秒节流），让「下一首」在 10% 阶段就存在。
  void _maybeExtendForSeamless() {
    if (queueExtender == null) return;
    final now = DateTime.now();
    final last = _seamlessExtendAt;
    if (last != null && now.difference(last) < const Duration(seconds: 10)) return;
    _seamlessExtendAt = now;
    unawaited(extendQueueNow());
  }

  /// 10% 预加载：解析下一首直链，并立刻把备用播放器缓冲好。
  /// 全程后台，不阻塞进度回调；gen 变化（切歌 / 暂停）后结果自动丢弃。
  Future<void> _primeSeamless(MusicTrack t) async {
    final gen = _seamlessGen;
    _seamlessResolving = true;
    final q = _seamlessQualityFor(t);
    String url = '';
    Map<String, String>? h;
    // 本地歌曲没有「直链」，本体就是文件路径：直接交给备用播放器开文件。
    final localPath =
        t.source == 'local' ? '${t.extra['path'] ?? ''}'.trim() : '';
    try {
      if (localPath.isNotEmpty) url = localPath;
      // ① 零成本路径：网关直链已写回 / 取流缓存命中，直接进缓冲。
      final direct = '${t.extra['directUrl'] ?? ''}'.trim();
      if (url.isEmpty && direct.startsWith('http')) {
        url = direct;
      } else {
        final cached = plugins.cachedUrlFor(t, q);
        if (cached != null && cached.isNotEmpty) {
          url = cached;
          h = plugins.headersForUrl(url);
        }
      }
      // ② 现场解析：给足 18 秒。channel 带唯一后缀，绝不复用上一条
      //    卡在 _urlInflight 里的死 Future（旧版 25 秒内重试全部失效）。
      if (url.isEmpty) {
        final channel =
            'seamless_${gen}_${DateTime.now().microsecondsSinceEpoch}';
        // 全档兜底：以前只按首选档解析一次。汽水 / 网易云 / 酷狗 在首选档
        // 没版权、或上游不给这一档时，整条预加载直接失败 → 用户听到的永远
        // 是硬切。现在按「首选档 → 该平台其它档（高→低）→ 固定兜底链」
        // 逐档试，任何一档拿到直链都能无缝，预加载不再因为单档失败而放弃。
        final ladder = <String>[q];
        for (final c in plugins.qualitiesFor(t)) {
          if (c.isNotEmpty && !ladder.contains(c)) ladder.add(c);
        }
        for (final c in const ['flac', 'hires', '320k', '128k']) {
          if (!ladder.contains(c)) ladder.add(c);
        }
        final budget = Stopwatch()..start();
        for (final qq in ladder) {
          final left = 16000 - budget.elapsedMilliseconds;
          if (left < 1200) break;
          final wait = Duration(milliseconds: left < 5000 ? left : 5000);
          try {
            url = await plugins
                .resolveUrl(t, qq, channel: '$channel-$qq')
                .timeout(wait, onTimeout: () => '');
          } catch (_) {
            url = '';
          }
          if (url.isNotEmpty) {
            h = plugins.headersForUrl(url) ?? plugins.lastResolvedHeaders;
            if (qq != q) {
              debugPrint('[无缝]「$q」不可用，改用「$qq」预加载：${t.title}');
            }
            break;
          }
          try {
            plugins.invalidateUrl(t, qq);
          } catch (_) {}
        }
      }
      if (gen != _seamlessGen) return;
      if (url.isEmpty || (localPath.isEmpty && !url.startsWith('http'))) {
        _seamlessFailAt = DateTime.now();
        _seamlessUid = '';
        return;
      }
      _seamlessUrl = url;
      _seamlessFailAt = null;
      debugPrint('[无缝] 直链就绪：${t.title}');

      // 先落盘再取流：预取拿到直链后立刻把整首写进本地缓存（后台、不阻塞
      // 备用播放器缓冲）。这样用户真切到这一首时 SongCache 已经命中，
      // `_loadCurrent` 直接用本地文件起播，连网络往返都省了。
      // 汽水 / 抖音这类短 token 源不在缓存白名单里（片段会被判截断），
      // store 内部会自己跳过，这里不用额外判断。
      if (localPath.isEmpty) {
        unawaited(
          SongCache.instance
              .store(t, url, headers: h, preload: true)
              .catchError((Object _) {}),
        );
      }

      // ③ 立刻喂给备用播放器：setUrl 会预缓冲；音量 0、不 play。
      //    歌尾只剩 play + 音量渐变，几十毫秒就能接上。
      final aux = AudioPlayer(audioPipeline: SaltFxEngine.pipeline());
      _seamlessPlayer = aux;
      await aux.setUrl(url, headers: h).timeout(const Duration(seconds: 12));
      if (gen != _seamlessGen) {
        if (_seamlessPlayer == aux) _seamlessPlayer = null;
        _seamlessReady = false;
        unawaited(_disposeAux(aux));
        return;
      }
      await aux.setVolume(0);
      _seamlessReady = true;
      debugPrint('[无缝] 已预加载缓冲：${t.title}');
    } catch (e) {
      debugPrint('[无缝] 预加载失败：$e');
      if (gen == _seamlessGen) {
        _seamlessFailAt = DateTime.now();
        _seamlessUid = '';
        _seamlessReady = false;
      }
      final aux = _seamlessPlayer;
      _seamlessPlayer = null;
      if (aux != null) unawaited(_disposeAux(aux));
    } finally {
      if (gen == _seamlessGen) _seamlessResolving = false;
    }
  }

  /// 任何入口起播后立刻预加载下一首（不等进度走到 10%）。
  ///
  /// 以前只有 [_tickSeamless] 在播放进度回调里发起预加载：要求正在播放、
  /// 且要等 10% 进度。歌单 / 本地 / 每日推荐点开时若进度回调没走到，或
  /// 用户起播就暂停，预加载永远不启动 —— 体感就是「无缝只对搜索生效」。
  /// 现在下沉到起播成功处，入口之间不再有任何差别。
  void _maybePrimeSeamlessAfterStart() {
    // 共存版：恢复起播后立刻预加载下一首（不等进度走到 10%）。
    if (!seamlessSwitch && !preloadNext) return;
    final cur = _current;
    if (cur == null) return;
    final target = _seamlessNextIndex();
    if (target < 0) {
      _maybeExtendForSeamless();
      return;
    }
    final next = _queue[target];
    if (next.uid == cur.uid) return;
    if (_seamlessReady || _seamlessResolving) return;
    if (_seamlessUid == next.uid) return;
    _seamlessUid = next.uid;
    unawaited(_primeSeamless(next));
  }

  /// 交叉淡化并交接：备用播放器淡入、主播放器淡出，结束后换实例。
  /// [allowEnded] 用于自动连播：主播放器已 completed、_playing=false 时
  /// 仍然允许交接，避免被旧的 !_playing 判断挡回正常加载。
  Future<bool> _crossfadeTo(
    int targetIndex, {
    int fadeMs = 2200,
    bool allowEnded = false,
  }) async {
    if (_seamlessFading) return false;
    // 用户已暂停：绝不自动交接下一首（暂停中被无缝衔接带走声音，
    // 正是「明明按了暂停，过一会儿又响起来」）。
    if (_userPaused) return false;
    if (targetIndex < 0 || targetIndex >= _queue.length) return false;
    final next = _queue[targetIndex];
    if (_seamlessUid != next.uid || _seamlessUrl.isEmpty) return false;
    final gen = _seamlessGen;
    _seamlessFading = true;
    var promoted = false;
    try {
      // 预加载一般早就完成；万一还在解析/缓冲，最多等 1.2 秒。
      for (var i = 0;
          i < 12 && !_seamlessReady && _seamlessUid == next.uid;
          i++) {
        if (gen != _seamlessGen) return false;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final aux = _seamlessPlayer;
      if (aux == null || !_seamlessReady || gen != _seamlessGen) {
        debugPrint('[无缝] 备用播放器未就绪，放弃交接');
        return false;
      }

      // 先确认备用播放器真的出声，再动主播放器音量：
      // 直链失效 / 焦点被抢时用户还能把这首听完，不会突然静音。
      unawaited(aux.play().catchError((Object _) {}));
      var started = false;
      for (var i = 0; i < 20; i++) {
        if (gen != _seamlessGen) return false;
        if (aux.playing) {
          started = true;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (!started) {
        debugPrint('[无缝] 备用播放器未出声，放弃交接');
        if (gen == _seamlessGen) {
          _seamlessReady = false;
          _seamlessUid = '';
          _seamlessPlayer = null;
        }
        unawaited(_disposeAux(aux));
        return false;
      }

      const steps = 18;
      final stepMs = (fadeMs / steps).round().clamp(30, 300).toInt();
      for (var i = 1; i <= steps; i++) {
        if (gen != _seamlessGen) return false;
        if (!_playing && !allowEnded) break; // 用户中途暂停：直接交接
        try {
          await aux.setVolume(_volume * i / steps);
          await _player.setVolume(_volume * (1 - i / steps));
        } catch (_) {}
        await Future<void>.delayed(Duration(milliseconds: stepMs));
      }
      if (gen != _seamlessGen) return false;
      await _promoteSeamless(aux, targetIndex);
      promoted = true;
      return true;
    } catch (e) {
      debugPrint('[无缝] 交叉淡化失败：$e');
      if (gen == _seamlessGen) {
        _seamlessReady = false;
        _seamlessUid = '';
        final aux = _seamlessPlayer;
        _seamlessPlayer = null;
        if (aux != null) unawaited(_disposeAux(aux));
      }
      return false;
    } finally {
      if (gen == _seamlessGen) _seamlessFading = false;
      // 交接没成功就把主播放器音量还回去（淡化循环可能已把它压低）。
      if (!promoted && gen == _seamlessGen) {
        try {
          await _player.setVolume(_volume);
        } catch (_) {}
        // 歌尾触发的淡化失败时，completed 事件已经在淡化期间被忽略掉了，
        // 这里补一次正常切歌，否则播放会停在原地不动。
        // allowEnded 分支由 next() 自己接着 _loadCurrent，不能再补一次。
        if (!allowEnded &&
            _player.processingState == ProcessingState.completed &&
            !_player.playing) {
          unawaited(_resumeAfterFailedSeamless());
        }
      }
    }
  }

  /// 歌尾淡化失败后补一次正常切歌：completed 事件在淡化期间已被忽略，
  /// 不补就会停在原地。先等一帧，确认没有新的加载/交接正在进行。
  Future<void> _resumeAfterFailedSeamless() async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (_userPaused) return;
    if (_seamlessFading || _loading || _current == null) return;
    if (_player.playing) return;
    if (_player.processingState != ProcessingState.completed) return;
    await next(auto: true);
  }

  /// 备用播放器顶替主播放器：队列 / 状态 / 流订阅一起搬家。
  Future<void> _promoteSeamless(AudioPlayer aux, int targetIndex) async {
    final old = _player;
    final next = _queue[targetIndex];
    _loadSeq++;
    _loadWatchdog?.cancel();
    _loadWatchdog = null;
    for (final s in _subscriptions) {
      try {
        unawaited(s.cancel());
      } catch (_) {}
    }
    _subscriptions.clear();
    _player = aux;
    _seamlessPlayer = null;
    _index = targetIndex;
    _current = next;
    _loadedUid = next.uid;
    _loading = false;
    _error = null;
    _playing = true;
    _position = aux.position;
    _lastNotifiedSec = _position.inSeconds;
    final d = aux.duration;
    _duration = (d != null && d > Duration.zero)
        ? d
        : (next.duration ?? Duration.zero);
    _urlHintDuration = null;
    // 新的一首重新走 10% 预加载；旧状态全部归零。
    _seamlessUid = '';
    _seamlessUrl = '';
    _seamlessDone = false;
    _seamlessReady = false;
    _seamlessResolving = false;
    _seamlessFading = false;
    _seamlessHandoffUntil =
        DateTime.now().add(const Duration(seconds: 2));
    _skipStreak = 0;
    _stuckCount = 0;
    _loadFailStreak = 0;
    _bindStreams();
    try {
      await aux.setVolume(_volume);
    } catch (_) {}
    notifyListeners();
    _media?.sync(this, force: true);
    unawaited(_saveQueue());
    unawaited(_saveLast(next));
    onTrackStarted?.call(next);
    _prefetchNextTrack(next);
    unawaited(_disposeAux(old));
    LogService.instance.write('info', '[无缝] 已交叉淡化衔接：${next.title}');
  }

  /// 播放进度回调里的轻量判断：10% 预加载、剩 6 秒交叉淡化。
  void _tickSeamless(Duration pos) {
    // 共存版：恢复进度回调里的 10% 预加载 + 剩 6 秒交叉淡化。
    if (!seamlessSwitch || !_playing || _bootHold || _loading) return;
    if (_seamlessDone || _seamlessFading || _current == null) return;
    // 时长优先用已知值（含直链 hint），播放器实测明显更长时才覆盖：
    // 汽水试听片段 45 秒 + 酷狗续接整首时，别把 45 秒当成整首长度。
    final live = _player.duration;
    var dur = _duration;
    if (live != null &&
        (dur < const Duration(seconds: 12) ||
            live > dur + const Duration(seconds: 3))) {
      dur = live;
    }
    if (dur < const Duration(seconds: 12)) return;
    final target = _seamlessNextIndex();
    if (target < 0) {
      _maybeExtendForSeamless();
      return;
    }
    final next = _queue[target];
    if (next.uid == _current!.uid) return;
    // 本地文件与网盘直链以前被排除：本地切歌「本来就无停顿」、网盘担心
    // 两个播放器抢同一条带 cookie 的链接。但用户从本地音乐 / 每日推荐 /
    // 云端歌单点开的歌，正是这三类，结果「无缝只对搜索生效」。现在一律
    // 参与：本地直接开文件，网盘复用同一条直链（失败会退回硬切，不影响出声）。

    if (pos >= dur * 0.1) {
      final fail = _seamlessFailAt;
      final cooling = fail != null &&
          DateTime.now().difference(fail) < const Duration(seconds: 4);
      if (!cooling &&
          !_seamlessResolving &&
          !_seamlessReady &&
          _seamlessUid != next.uid) {
        _seamlessUid = next.uid; // 先锁目标，防止每帧重复发起
        unawaited(_primeSeamless(next));
      }
    }

    final remain = dur - pos;
    if (_seamlessUid == next.uid &&
        remain <= const Duration(seconds: 6) &&
        remain > const Duration(milliseconds: 400)) {
      _seamlessDone = true;
      // 淡入必须在歌结束前走完，给收尾留 700ms。
      final fade = (remain.inMilliseconds - 700).clamp(700, 3000).toInt();
      unawaited(() async {
        final ok = await _crossfadeTo(target, fadeMs: fade);
        if (!ok) _seamlessDone = false;
      }());
    }
  }

  /// 手动 / 自动切歌走无缝：复用 10% 时已缓冲好的备用播放器。
  Future<bool> _trySeamlessLoad({bool allowEnded = false}) async {
    // 共存版：恢复双播放器无缝交接——已缓存直链时 700ms 交叉淡化接上，
    // 消掉切歌时的静音空档。失败仍会退回 _loadCurrent，不影响出声。
    if (!seamlessSwitch || _bootHold || _loading) return false;
    if (!_playing && !allowEnded) return false;
    if (_seamlessFading) return false;
    if (_index < 0 || _index >= _queue.length) return false;
    final next = _queue[_index];
    final cur = _current;
    if (cur == null || cur.uid == next.uid) return false;
    if (_seamlessUid != next.uid || !_seamlessReady) {
      // 没预加载好（刚进队列 / 解析失败）：最多等 900ms。
      // 绝不在切歌这一刻现场解析直链 —— 那正是「点下一首卡一下」的来源。
      for (var i = 0; i < 9 && _seamlessResolving; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (_seamlessUid != next.uid || !_seamlessReady) return false;
    }
    return _crossfadeTo(_index, fadeMs: 700, allowEnded: allowEnded);
  }

  /// 切歌即停上一首（替代旧版淡入淡出）。
  ///
  /// 1.52 起移除音量渐变；这里改为「切歌立刻掐断上一首的声音」：
  /// 原实现恒 return，导致点下一首后旧曲会在取流的 3~5 秒空档里继续响。
  /// 本函数由 _loadCurrent 以 fire-and-forget 调用、并在 setUrl 前 await，
  /// 所以 stop() 一定在新曲换源前完成；切音质（forQualitySwitch）不调用它，
  /// 保留当前进度原地续播。冷启动 bootHold 分支在到达这里之前就已 return。
  Future<void> _fadeOutIfNeeded() async {
    try {
      await _player.stop();
    } catch (_) {}
  }

  /// 预取**全部**音质直链：任意档位切换都直接命中缓存，做到"秒切"。
  ///
  /// v1.45.3 优化：原来延迟 3 秒、只预取相邻两档、串行 await，切到隔档
  /// 或起播后马上切音质仍要现场取流。现在起播 600ms 后一次性并发发起
  /// 全部档位（限并发 3，避免和首缓冲抢带宽），并做曲目变更检查。
  /// 是否在起播后预热其它音质档。默认关闭：只在切音质时现取
  /// （1.448 的行为，播放全程零额外请求）。
  bool preloadQualities = false;

  void _prefetchQualities(MusicTrack track, String current) {
    if (!preloadNext) return;
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 1500), () async {
        if (_current?.uid != track.uid) return;
        final opts = plugins.qualitiesFor(track);
        // 当前档已解析过，其余全部预热；按「离当前档由近及远」排序，
        // 用户最可能切到的档位最先发出。
        final i = opts.indexOf(current);
        final rest = <String>[
          for (var k = 0; k < opts.length; k++)
            if (k != i) opts[k],
        ];
        if (i >= 0) {
          rest.sort(
            (a, b) => (opts.indexOf(a) - i).abs().compareTo(
              (opts.indexOf(b) - i).abs(),
            ),
          );
        }
        // 只预热「离当前档最近的 3 档」。
        // 之前是全档并发 3 路：一首歌起播后同时发 5~6 个取流请求，
        // 弱网 / 车机上会把下一次切歌的连接堵住，体感就是「越用越卡」。
        final queue = rest.take(3).toList(growable: false);
        var cursor = 0;
        Future<void> worker() async {
          while (cursor < queue.length) {
            if (_current?.uid != track.uid) return;
            final q = queue[cursor++];
            try {
              await plugins.prefetchUrl(track, q);
            } catch (_) {}
          }
        }

        await Future.wait([
          for (var w = 0; w < 2 && w < queue.length; w++) worker(),
        ]);
      }),
    );
  }

  /// 预加载下一首：提前解析 URL 写入插件缓存，切歌时直接命中。
  void _prefetchNextTrack(MusicTrack current) {
    // 恢复预取（切歌秒切的关键）：起播后 450ms 就把下一首直链后台抓回来。
    // 1.52 曾恒早退，导致切歌现场取流、旧曲拖 3~5 秒才切。
    if (!preloadNext) return;
    if (_queue.length < 2) return;
    final idx = _queue.indexWhere((e) => e.uid == current.uid);
    if (idx < 0) return;
    final nextIdx = _repeat
        ? (idx + 1) % _queue.length
        : (idx + 1 < _queue.length ? idx + 1 : -1);
    if (nextIdx < 0) return;
    final next = _queue[nextIdx];
    if (next.uid == current.uid) return;
    if (_prefetchingUid == next.uid) return;
    _prefetchingUid = next.uid;
    // 只预取「下一首」。
    // 之前一并预取下下首 / 下下下首（3 首并发），起播瞬间就发 3 个取流，
    // 弱网和车机上反而把「下一次切歌」的连接抢光了，越用越卡。
    final ahead = <MusicTrack>[next];
    unawaited(() async {
      try {
        // 1.51g 提速：去掉原来 100ms 的人为等待，外层调度已延后到起播后
        // 450ms（首帧已出声），这里立即发车即可。切歌时 resolveUrl 会复用
        // 这个正在进行的 Future（同 uid + 同音质），不再重复进 JS 沙箱。
        await Future.wait(
          ahead.map((t) async {
            if (t.uid == _current?.uid) return;
            try {
              // 先预热服务端各档（LX 类音源是现场转码解密的，先落盘再取流
              // 能省掉切歌时 3~8 秒的等待）；失败不影响下面的取流。
              // 不 await：预热和取流并行跑，取流不用排在预热后面 ——
              // 这就是「下一首准备得更早、切过去更快出声」的关键一步。
              unawaited(
                plugins
                    .warmTrackTiers(t)
                    .timeout(const Duration(seconds: 5), onTimeout: () {})
                    .catchError((Object _) {}),
              );
              // 预取档位必须和「真正播放时算出来的档位」一致，否则缓存的
              // 是 128k 直链、起播却要 hires —— 要么命中错误档位（听着就是
              // 标准音质），要么白预取。漫游曲目按漫游档取。
              final prefQ = t.extra['qishuiRoam'] == true
                  ? (_roamQualityOverride ??
                        '${t.extra['roamDefaultQuality'] ?? ''}'.trim())
                  : '';
              final q = prefQ.isNotEmpty
                  ? prefQ
                  : plugins.preferredQuality(t.source, _quality);
              // 汽水（含漫游）走网关预热：先把「录音室 / 无损」的解密
              // 任务在后台跑起来（首次一首要几秒），轮到时直接命中缓存，
              // 起播就是 24bit FLAC。这里不保存返回的直链——非 strict
              // 回包可能还是官方保底档，存进去反而会把音质带偏。
              if (t.extra['qishuiRoam'] == true || _isQishuiSource(t.source)) {
                // 汽水：起播走的就是网关直链，这里提前把音频解密 + 直链
                // 一起拿到，顺手写回曲目本身。轮到这首时 _loadCurrent
                // 直接复用（带 3 分钟时效校验），切歌就是「点下即响」。
                // 以前只预热解密、不存直链，切歌还要再等一次 audioInfo。
                final gatewayQ = QishuiCar.gatewayQuality(q);
                try {
                  final info = await QishuiCar.instance.audioInfo(
                    t.id,
                    quality: gatewayQ,
                    strict: gatewayQ == 'hires',
                  );
                  final u = (info.url ?? '').trim();
                  if (u.isNotEmpty) {
                    t.extra['directUrl'] = u;
                    t.extra['directUrlAt'] =
                        DateTime.now().millisecondsSinceEpoch;
                    t.extra['quality'] = q;
                  }
                } catch (_) {}
                debugPrint('预加载完成（网关预热）：${t.title}');
                return;
              }
              // 后台预加载走独立通道：失败/卡住不会污染搜索、歌单两个
              // 点歌入口的 in-flight。
              await plugins.resolveUrl(t, q, channel: 'prefetch');
              debugPrint('预加载完成：${t.title}');
            } catch (_) {
              // 单首失败跳过，不影响后面的预取
            }
          }),
        );
      } finally {
        if (_prefetchingUid == next.uid) _prefetchingUid = null;
      }
    }());
  }

  Future<void> setVolume(double value) async {
    _volume = value.clamp(0.0, 1.0).toDouble();
    await _player.setVolume(_volume);
    notifyListeners();
  }

  bool _qualityReloadPending = false;

  Future<void> setQuality(String quality) async {
    // 即使标识已经是这一档也要重载一次：播放器里很可能还挂着别的档位的
    // 直链（「选了没生效」的常见成因），不能只比字符串就 return。
    // 音质只作用在**当前这首歌所属的平台**上：把档位写进该平台自己的
    // 记录，其它平台下次取流仍用自己的档位（不再被一起改掉）。
    final cur = _current;
    if (cur != null) {
      SettingsStore.rememberPlatformQuality(cur.source, quality);
      // 漫游曲目：记住「本次漫游手动选的档位」，后续漫游曲目都按它取流，
      // 直到播到非漫游曲目才清空。
      if (cur.extra['qishuiRoam'] == true) _roamQualityOverride = quality;
      // 作废这一档的直链缓存，确保这次真的按所选档位重新解析。
      plugins.invalidateUrl(cur, quality);
    }
    // 不在点击时丢弃请求（原来的 600ms 防抖会让快速点击「没反应」）：
    // 标识立即跟随，正在取流时记一个 pending，结束后按最新音质重载一次。
    _quality = quality;
    _effectiveQuality = quality;
    _loadedUid = null;
    notifyListeners();
    if (_current == null) return;
    if (_loading) {
      _qualityReloadPending = true;
      return;
    }
    await _loadCurrent(forQualitySwitch: true);
  }

  /// 启动静默窗口截止时间。
  ///
  /// 冷启动时系统（尤其车机 / 蓝牙 / 部分国产 ROM）会重建上次的媒体会话，
  /// 并自动下发一次 play 命令——用户看到的就是「一打开软件就自己唱歌」。
  /// 启动后的这几秒里把这类自动指令直接丢掉；用户自己点播放不受影响。
  DateTime? _bootSilentUntil;

  /// 开启启动静默窗口（默认 10 秒）。
  void armBootSilent([Duration d = const Duration(seconds: 10)]) {
    _bootSilentUntil = DateTime.now().add(d);
  }

  /// 冷启动保持暂停：重开 App 只恢复歌曲与进度，**不自动出声**。
  /// 用户任何一次主动播放（点歌 / 点播放键 / 通知栏 / 下一首）都会解除。
  bool _bootHold = true;

  /// 启动自动播放标记：restoreLast 恢复出上一首且设置里已开启时置位，
  /// 由 shell 在首屏稳定后调 [maybeAutoPlayOnLaunch] 真正起播。
  bool _autoPlayPending = false;

  /// 进入软件自动播放（设置项开关控制，默认关）。
  ///
  /// 不走 `toggle()`：冷启动时系统可能已把会话恢复成 playing，toggle 会
  /// 把它判成「这次点击是暂停」，结果一进软件反而按了暂停。这里直接按
  /// 当前队列项重新加载并起播，行为确定。
  Future<void> autoPlayLastOnLaunch({bool? enabled}) async {
    final on = enabled ?? SettingsStore.autoPlayOnLaunchEnabled;
    if (!on) return;
    _autoPlayPending = false;
    if (_current == null || _loading) return;
    // 自动播放是用户明确开启的功能：清掉启动静默与「保持暂停」。
    _bootSilentUntil = null;
    releaseBootHold();
    if (_queue.isNotEmpty && _index >= 0) {
      await playQueueAt(_index);
    } else {
      await toggle();
    }
  }

  /// 用户已经主动操作过播放，解除启动保持。
  ///
  /// 所有用户主动播放入口（点歌 / 播放键 / 切歌 / 通知栏 / 队列点歌）都会
  /// 走到这里，因此顺手点亮 [_userPlayed]，让迷你播放条即时出现——
  /// 不必等取流成功。冷启动恢复上次歌曲走的是 bootHold 路径，不调本方法，
  /// 所以「不播放不出现迷你条」依旧成立。
  void releaseBootHold() {
    _bootHold = false;
    if (!_userPlayed) {
      _userPlayed = true;
      notifyListeners();
    }
  }

  /// 是否仍处于「启动保持暂停」状态。
  bool get bootHeld => _bootHold;

  bool get _bootSilent =>
      _bootSilentUntil != null && DateTime.now().isBefore(_bootSilentUntil!);

  /// 通知栏「播放」：确保进入播放态。
  ///
  /// 不用 toggle —— 通知栏与播放器状态偶尔不同步，toggle 会反向操作
  /// （点播放反而暂停），这正是「通知栏播放键失效」的成因。
  Future<void> playFromNotification() async {
    // 冷启动自动播：系统重建媒体会话时下发的那一次 play 直接忽略。
    if (_bootSilent) {
      LogService.instance.write('info', '[通知播放] 启动静默窗口内，忽略自动播放');
      return;
    }
    releaseBootHold(); // 通知栏点播放 = 用户主动
    _userPaused = false;
    final track = _current;
    if (track == null) {
      LogService.instance.write('warn', '[通知播放] 当前曲目为空，忽略');
      return;
    }
    final pos = _player.position;
    LogService.instance.write(
      'info',
      '[通知播放] 触发 state=${_player.processingState} '
          'playing=${_player.playing} vol=${_player.volume}',
    );
    MonitorService.instance.diag(
      '通知播放触发 state=${_player.processingState} '
      'playing=${_player.playing} vol=${_player.volume}',
    );

    // 通知栏「播放」同样先跟手：状态立刻翻成播放中，再去动音频。
    // 中间那几次音频会话 / 音量调用在部分机型要几百毫秒，不能让图标等它们。
    // idle（还没取流）不乐观翻转：那会把「正在取流」画成「正在播放」。
    if (_player.processingState != ProcessingState.idle) {
      _setPlayIntent(true);
      _playing = true;
      notifyListeners();
      _media?.sync(this, force: true);
    }

    // 1) 先恢复音量（后台时音频会话调用可能很慢，绝不能挡在 play 之前）
    try {
      if (_player.volume < _volume - 0.01) {
        await _player.setVolume(_volume);
      }
    } catch (_) {}

    // 2) 立刻播放，不 await 任何会话/焦点调用
    try {
      if (_player.processingState == ProcessingState.idle) {
        LogService.instance.write('info', '[通知播放] idle → 重新取流');
        await _loadCurrent();
        return;
      }
      if (_player.processingState == ProcessingState.completed) {
        await _player.seek(Duration.zero);
      }
      unawaited(
        _player.play().catchError((Object e) {
          LogService.instance.write('error', '[通知播放] play() 异常: $e');
        }),
      );
    } catch (e) {
      LogService.instance.write('error', '[通知播放] 立即播放异常: $e');
    }

    // 3) 焦点 / 会话放到后台补，超时也不影响播放
    unawaited(() async {
      try {
        await _applyAudioSession().timeout(const Duration(seconds: 2));
        final session = await AudioSession.instance;
        await session.setActive(true).timeout(const Duration(seconds: 2));
      } catch (_) {}
    }());

    // 4) 1.2 秒校验：还没播就整条重载
    var ok = false;
    for (var i = 0; i < 6; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (_player.playing) {
        ok = true;
        break;
      }
    }
    if (!ok) {
      LogService.instance.write(
        'warn',
        '[通知播放] 1.2s 未进入播放态（state=${_player.processingState}），重载',
      );
      try {
        await _loadCurrent();
        if (pos > Duration.zero) {
          await _player.seek(pos);
        }
      } catch (e) {
        LogService.instance.write('error', '[通知播放] 重载失败: $e');
      }
      // 最后兜底：直接用缓存直链重建音频源（不依赖插件再次取流）
      if (!_player.playing) {
        final cached = plugins.cachedUrlFor(track, _quality);
        LogService.instance.write(
          'info',
          '[通知播放] 缓存直链兜底: ${cached == null ? "无" : "有"}',
        );
        if (cached != null) {
          try {
            await _player.setUrl(cached);
            if (pos > Duration.zero) await _player.seek(pos);
            unawaited(_player.play().catchError((_) {}));
          } catch (e) {
            LogService.instance.write('error', '[通知播放] 缓存兜底失败: $e');
          }
        }
      }
    } else {
      LogService.instance.write('info', '[通知播放] 已恢复播放');
    }
    MonitorService.instance.diag(
      '通知播放结果 playing=${_player.playing} state=${_player.processingState}',
    );
    _media?.sync(this, force: true);
  }

  Future<void> pauseFromNotification() async {
    // 通知栏 / 锁屏 / 蓝牙点暂停：先把界面与通知栏的状态按「已暂停」翻过去，
    // 再去真正停音频。以前要等 `_player.pause()` 的往返（100~400ms，蓝牙和
    // 车机上更久）走完才回推状态，通知栏那颗按钮就一直「按了不动」。
    _userPaused = true;
    _abortSeamless();
    _setPlayIntent(false);
    _playing = false;
    notifyListeners();
    _media?.sync(this, force: true);
    try {
      await _player.pause();
    } catch (_) {}
    // 意图保留到原生状态追上来（playerStateStream 会自动交还真实状态）；
    // 万一 pause 失败，1.5s 后意图过期，界面也会自己纠正回「正在播放」。
    unawaited(_savePosition());
    _media?.sync(this, force: true);
  }

  void toggleShuffle() {
    _shuffle = !_shuffle;
    // 进入随机播放：清空旧记忆，把当前这首记为已播，从头开始不重复的一轮
    if (_shuffle) {
      _shufflePlayed
        ..clear()
        ..add(_index);
    }
    notifyListeners();
    // 状态落盘：退出重开仍保持当前模式（记忆播放）
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('player.shuffle', _shuffle);
      } catch (_) {}
    }());
  }

  void toggleRepeat() {
    _repeat = !_repeat;
    notifyListeners();
    // 状态落盘：退出重开仍保持当前模式
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('player.repeat', _repeat);
      } catch (_) {}
    }());
  }

  Future<void> playQueueAt(int index) async {
    if (index < 0 || index >= _queue.length) return;
    // 队列页点歌同样是用户主动播放：不解除启动保持的话 _loadCurrent 会
    // 直接 return（只显示歌名、不取流），用户得再点一次才出声。
    releaseBootHold();
    _skipStreak = 0;
    _index = index;
    await _loadCurrent();
  }

  void clearQueue() {
    _queue.clear();
    _index = -1;
    _current = null;
    _player.stop();
    // 队列存档一起清掉，否则下次启动又会把清空的列表恢复回来
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_queueKey);
        await prefs.remove(_lastKey);
        await prefs.remove(_posKey);
      } catch (_) {}
    }());
    notifyListeners();
  }

  @override
  void dispose() {
    _durTimer?.cancel();
    _durTimer = null;
    _sleepTimer?.cancel();
    _sleepTimer = null;
    unawaited(_savePosition());
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _player.dispose();
    // 无缝切换用的副播放器此前没释放：退到后台 / 页面销毁时，
    // 它会连带占着一份 AndroidX 媒体解码器与缓冲，是常驻内存的大头。
    final aux = _seamlessPlayer;
    _seamlessPlayer = null;
    if (aux != null) unawaited(aux.dispose());
    super.dispose();
  }
}
