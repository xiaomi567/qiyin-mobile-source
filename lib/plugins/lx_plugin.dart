import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/bundled_js.dart';
import '../core/app_config.dart';
import '../core/js_sandbox.dart';
import '../models/music_track.dart';
import '../models/platform_quality.dart';
import '../services/apple_music_direct.dart';
import '../services/http_service.dart';
import 'lx_search.dart';
import 'music_plugin.dart';

/// LX Music 自定义音源适配器。
///
/// 工作方式：
///   1. 从 [scriptUrl] 拉取 LX 脚本；
///   2. 在 QuickJS 沙箱里以 LX 运行时（assets/js/lx_runtime.js）执行，
///      读取 `inited` 事件里声明的音源与音质；
///   3. 取流时调用插件的 `request` 处理器（action = musicUrl）；
///   4. 搜索由宿主通过 [LxSearchService] 完成，再把结果拼成 LX 的 musicInfo。
class LxPlugin implements MusicPlugin {
  LxPlugin({
    required this.http,
    this.scriptUrl,
    this.scriptCode,
    this.label,
    this.idOverride,
    this.sourcePrefix = '',
    this.sourceNameSuffix = '',
    this.extraSources = const <PluginSource>[],
    this.sdSearch,
  });

  /// 多个 LX 脚本同时存在时区分用（默认仍为 'lx'，保持旧行为）。
  final String? idOverride;

  /// 音源 id 前缀：同一份脚本以「备用音源」并存时，避免与主脚本的
  /// source id（wy/tx/kg…）撞车导致取流被抢。宿主侧曲目 source 会带前缀，
  /// 调脚本前再用 [_rawSource] 去掉。
  final String sourcePrefix;

  /// 宿主补充的音源（脚本本身只声明取流，搜索/取流由宿主接管）。
  ///
  /// Master脚本内部只声明了 tx/wy/kg/kw/mg，汽水完全没露面；
  /// 这里把「汽水音乐」补进去，搜索交给内置汽水插件，取流走汽水兜底链，
  /// 于是「回避音源」也能搜到并播放汽水的歌。
  final List<PluginSource> extraSources;

  /// 汽水搜索委托（回避脚本没有汽水接口，用它转给内置汽水插件）。
  final Future<List<MusicTrack>> Function(String keyword, int page)? sdSearch;

  /// 音源显示名后缀（如「· Master」），用于区分同名来源的 chip。
  final String sourceNameSuffix;

  /// 实际显示用的后缀：搜索框 chip 统一为「平台名称 · 音源名称」。
  /// 内置Master → 「· Master」；导入的脚本 → 「· 插件名」。
  /// 显式传了 sourceNameSuffix（备用回避实例）时以显式值为准。
  String get _resolvedSuffix {
    if (sourceNameSuffix.isNotEmpty) return sourceNameSuffix;
    var l = displayName.trim();
    if (l.isEmpty) return '';
    if (l == 'LX 音源') return '';
    // 脚本自报名常带运营尾巴：「ikun音源[赞助][永久]」「XX音源（会员）」
    // 直接截前 8 个字会变成「ikun音源[赞」，先把括号内容整段去掉。
    l = l
        .replaceAll(RegExp(r'\[[^\]]*\]'), '')
        .replaceAll(RegExp(r'【[^】]*】'), '')
        .replaceAll(RegExp(r'[（(][^）)]*[）)]'), '');
    // 「全豆要音源」「LX 音源 2」这类后缀去掉「音源」二字更像音源名。
    l = l.replaceAll('音源', '').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (l.isEmpty) return '';
    if (l.length > 8) l = l.substring(0, 8);
    return ' · $l';
  }

  /// 导入脚本的独立源前缀（形如 `lx2:`）。
  ///
  /// 以前导入的脚本直接复用 wy / tx / kg 这些内置 id，会和内置落雪源、
  /// 以及小易 / 小酷抢同一个 source：搜索出来的网易云歌点开时被派给导入
  /// 脚本取流（id 体系不同），于是「放不出 / 放成别的歌 / 音质档位乱套」。
  /// 给每个导入实例自己的前缀后，两边彻底隔离。
  String get _srcPrefix {
    if (sourcePrefix.isNotEmpty) return sourcePrefix;
    final me = idOverride;
    if (me != null && me.isNotEmpty && me != 'lx') return '$me:';
    return '';
  }

  String _rawSource(String id) {
    final p = _srcPrefix;
    if (p.isEmpty) return id;
    if (id.startsWith(p)) return id.substring(p.length);
    // 兼容 `lx2_wy` 这种下划线写法
    final alt = p.substring(0, p.length - 1);
    if (id.startsWith('${alt}_')) return id.substring(alt.length + 1);
    return id;
  }

  /// 把脚本声明的裸 id（wy）补成本实例的独立 id（lx2:wy）。
  String _scoped(String rawId) {
    final p = _srcPrefix;
    if (p.isEmpty) return rawId;
    if (rawId.startsWith(p)) return rawId;
    return '$p$rawId';
  }

  /// 自定义显示名（内置的用「LX 音源」，导入的加序号区分）。
  final String? label;

  final HttpService http;

  /// 远程脚本地址；本地导入时为 null。
  final String? scriptUrl;

  /// 直接给定的脚本内容（本地导入 / 已下载的文本）。
  final String? scriptCode;

  JsSandbox? _sandbox;
  /// 取流全部失败后置位：下次取流前重建沙箱（甩掉卡死的 Promise）。
  bool _needReset = false;

  /// 按音源熔断：连续「不同的歌」失败 3 次后 30 秒内直接快速失败。
  /// 一个源（如 QQ）坏掉时不再进沙箱排队，别的源才能照常取流。
  ///
  /// [_lastFailUid] 记录每个源最近一次失败的曲目：同一首的重复失败
  /// （首次 + 二次重试 + 兜底）不累加。否则一首 VIP / 下架歌的重试就能
  /// 把整个源打进熔断，后面正常歌曲全被快速失败——正是「一首歌失败
  /// 连累其他正常曲目」的成因之一。
  final Map<String, int> _failStreak = <String, int>{};
  final Map<String, String> _lastFailUid = <String, String>{};
  final Map<String, DateTime> _cooldownUntil = <String, DateTime>{};
  static const int _failLimit = 3;
  // 冷却从 30 秒收到 8 秒：歌单里连着一批会员曲失败时，30 秒的整源熔断
  // 会把后面本来能播的歌也一起判死（用户看到的就是「一首失败，后面全不播」）。
  static const Duration _cooldown = Duration(seconds: 8);

  bool _inCooldown(String src) {
    final until = _cooldownUntil[src];
    return until != null && DateTime.now().isBefore(until);
  }
  LxSearchService? _search;

  /// 连续失败次数：脚本没有 search 动作时每次都会等超时，
  /// 记住后直接走宿主内置搜索，搜索不再卡十几秒。
  int _searchFailures = 0;

  /// 脚本在 `inited` 里声明的能力（source → actions）。
  /// Master这类脚本只声明了 `musicUrl`，没有 `search`，
  /// 之前每次搜索都要先调一次不存在的 search 动作、白等 8 秒超时，
  /// 检测 / 搜索看起来就像「插件识别失败」。这里记下来直接跳过。
  final Map<String, Set<String>> _sourceActions = {};

  final List<PluginSource> _sources = [];

  PluginStatus _status = PluginStatus.idle;
  String _statusMessage = '未加载';
  String _name = 'LX 音源';
  String _version = '';
  String _author = '';

  @override
  String get id => idOverride ?? 'lx';

  @override
  String get displayName {
    final l = (label ?? '').trim();
    // 导入时 label 只是「LX 音源 2」这种序号，脚本自报的名字才是它的真名。
    if (l.isEmpty || l.startsWith('LX 音源')) {
      final n = _name.trim();
      if (n.isNotEmpty && n != 'LX 音源') return _shortName(n);
    }
    return _shortName(l.isEmpty ? 'LX 音源' : l);
  }

  /// 内置聚合脚本统一叫「栖音聚」：
  /// 脚本自报名是「栖音聚合源V8」，直接显示又长又像版本号，
  /// 音源配置 / 状态卡 / 移除确认里统一收敛成「栖音聚」。
  static String _shortName(String name) {
    if (name.contains('栖音聚')) return '栖音聚';
    if (name.contains('栖音聚合')) return '栖音聚';
    return name;
  }

  @override
  String get description =>
      [_version.isEmpty ? '' : 'v$_version', _author].where((e) => e.isNotEmpty).join(' · ');

  @override
  PluginStatus get status => _status;

  @override
  String get statusMessage => _statusMessage;

  /// 脚本自报版本号（检测更新用）。
  String get version => _version;

  /// 已停用的音源：波点音乐（bd）与 JOOX（jo / joox / gdjoox）。
  /// 聚合脚本还声明着它们，但用户要求整条产品线里不再出现 ——
  /// 音源配置卡片、搜索 chips、音质面板、下载页都不显示。
  static bool _retired(String id) {
    final b = id.contains(':') ? id.split(':').last : id;
    if (b == 'bd' || b == 'bodian') return true;
    return b == 'jo' || b == 'joox' || b == 'gdjoox';
  }

  /// 是否是 CIT 聚合脚本（惜缘惜梦那套 /cit/v1 接口）。
  ///
  /// 这类脚本后端额外支持 `source=am`：拿 Apple Music 的 trackId 直接回
  /// 128k / 320k / 无损整首。脚本自己的 sources 表里没写 Apple Music，
  /// 这里给宿主补一条，搜索走 iTunes、取流交给宿主直链桥。
  bool get _citScript {
    final code = scriptCode ?? '';
    if (code.contains('anime.xisb.cn') ||
        code.contains('/cit/v1') ||
        code.contains('/cit/lx')) {
      return true;
    }
    final url = scriptUrl ?? '';
    if (url.contains('anime.xisb.cn') ||
        url.contains('/cit/v1') ||
        url.contains('/cit/lx')) {
      return true;
    }
    final n = _name.toLowerCase();
    return n.startsWith('cit') || n.contains('lx-cit');
  }

  /// 是否是 ikun 那套脚本（c.wwwweb.top）。
  ///
  /// 它同样在自己后端实现了 `source=am`，但只回 Apple 官方 HLS
  /// （cbcs 加密），宿主靠直链桥换成可播直链。
  bool get _ikunScript {
    final code = scriptCode ?? '';
    if (code.contains('c.wwwweb.top')) return true;
    final url = scriptUrl ?? '';
    if (url.contains('wwwweb.top') || url.contains('ikun')) return true;
    return _name.toLowerCase().contains('ikun');
  }

  /// 供 PluginManager 识别 CIT 聚合源：这类源宣称支持全平台全歌曲，
  /// 取流链比普通脚本长，外层竞速窗口要单独放宽（详见 _resolveViaImportedPlatform）。
  bool get isCitScript => _citScript;

  /// 这个脚本是否值得补一条 Apple Music 源。
  bool get _amScript => _citScript || _ikunScript;

  /// 宿主补的 Apple Music 源在搜索栏里的名字。
  ///
  /// 带上脚本出处，一眼分清这条胶囊是谁给的 Apple Music：
  /// CIT 那套仍是「AppleMusic-cit五千」，ikun 这套叫「AppleMusic-ikun」。
  String get _appleChipName =>
      _ikunScript && !_citScript ? 'AppleMusic-ikun' : 'AppleMusic-cit五千';

  /// 宿主补的 Apple Music 源：脚本没声明时自动出现。
  static const String _citAppleName = 'AppleMusic-cit五千';
  static const PluginSource _appleSource = PluginSource(
    id: 'am',
    name: _citAppleName,
    // 顺序即面板顺序：无损 → 320K → 128K（也保证全局音质设成母带 /
    // Hi-Res 时，降级链的第一顺位是 flac，而不是掉到 128k）。
    qualities: ['flac', '320k', '128k'],
    qualityLabels: {'flac': '无损', '320k': '320K', '128k': '128K'},
  );

  @override
  List<PluginSource> get sources {
    // 内置「栖音聚」按用户要求移除「酷狗音乐 / 网易云音乐」两个子源：
    // 这两个平台统一交给用户自己导入的音源插件（气泡水等）去取流，
    // 避免内置聚合源和导入源在同一平台互相抢竞速、白占 JS 沙箱。
    // 只对内置栖音聚（构造时 label 就是「栖音聚」）生效，导入脚本声明的
    // wy / kg 一律照常保留。
    final hideKgWy = (label ?? '').trim() == '栖音聚';
    bool hidden(String id) {
      if (!hideKgWy) return false;
      final b = id.contains(':') ? id.split(':').last : id;
      return b == 'kg' || b == 'wy';
    }

    final out = <PluginSource>[
      for (final e in _sources)
        if (!_retired(e.id) && !hidden(e.id)) e,
    ];
    for (final extra in extraSources) {
      if (_retired(extra.id) || hidden(extra.id)) continue;
      if (!out.any((e) => e.id == extra.id)) out.add(extra);
    }
    // CIT / ikun：脚本没声明 Apple Music，但后端支持，补一条让搜索栏 /
    // 音质面板都能出现「AppleMusic-xxx · 无损 / 320K / 128K」。
    if (_amScript) {
      final chip = _appleChipName;
      final i = out.indexWhere(
        (e) => e.id == 'am' || e.id == 'apple' || _rawSource(e.id) == 'am',
      );
      if (i < 0) {
        // 和脚本自己的源一样带本实例前缀（lx2:am），避免和别的脚本的
        // am 抢同一个 source id；取流时 _rawSource 会还原成 am。
        out.add(
          PluginSource(
            id: _scoped('am'),
            name: chip,
            qualities: _appleSource.qualities,
            qualityLabels: _appleSource.qualityLabels,
          ),
        );
      } else if (out[i].name != chip) {
        // 脚本自己也声明了 Apple Music：只改展示名，档位沿用脚本声明的。
        final old = out[i];
        out[i] = PluginSource(
          id: old.id,
          name: chip,
          qualities: old.qualities.isEmpty
              ? _appleSource.qualities
              : old.qualities,
          qualityLabels: old.qualityLabels.isEmpty
              ? _appleSource.qualityLabels
              : old.qualityLabels,
        );
      }
    }
    return List.unmodifiable(out);
  }

  /// CIT 的 Apple Music 专辑搜索（搜索页「专辑」tab 用）。
  Future<List<AppleAlbum>> searchAppleAlbums(String keyword) async {
    final svc = _search;
    if (svc == null) return const <AppleAlbum>[];
    return svc.appleAlbums(keyword);
  }

  /// CIT 的 Apple Music 专辑曲目（点开专辑时用）。
  Future<List<MusicTrack>> appleAlbumTracks(
    String collectionId, {
    String source = 'am',
  }) async {
    final svc = _search;
    if (svc == null) return const <MusicTrack>[];
    return svc.appleAlbumTracks(collectionId, source: source);
  }

  /// 并发保护：起播时的「按需就绪」和启动 bootstrap 可能同时点亮同一个脚本，
  /// 两个 QuickJS 运行时同时创建在部分机型会直接闪退——合并成同一个 Future。
  Future<void>? _initFuture;

  @override
  Future<void> initialize() {
    final running = _initFuture;
    if (running != null) return running;
    // 初始化整体加硬超时：任何一步（拉脚本 / 建沙箱 / 等 inited）卡住，
    // 15 秒后强制收口并把 _initFuture 清空，保证下一次点歌还能重建。
    // 以前没有这层保护，一次卡死就让 `_initFuture` 永远挂着 —— 之后所有
    // initialize() 都直接返回这个不完成的 Future，插件彻底失效，只能重启 App。
    final future = _initialize().timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        _status = PluginStatus.error;
        _statusMessage = '音源初始化超时，请重试';
      },
    );
    _initFuture = future.whenComplete(() {
      _initFuture = null;
    });
    return _initFuture!;
  }

  Future<void> _initialize() async {
    _searchFailures = 0;
    _status = PluginStatus.loading;
    _statusMessage = '正在拉取音源脚本…';
    _sources.clear();
    // 旧沙箱**异步**释放即可：JsSandbox.dispose 现在立即生效、不再排队，
    // 新沙箱与它彼此独立，没必要在这里 await（旧实现正是等它把插件卡死）。
    final dead = _sandbox;
    _sandbox = null;
    if (dead != null) unawaited(dead.dispose().catchError((Object _) {}));

    try {
      final remote = scriptUrl;
      String code;
      // 提速关键：本地已有脚本缓存就**先用缓存点亮**（毫秒级），
      // 远程脚本放到后台静默刷新，下次启动生效。
      // 以前每次启动都要先等一次网络下载，用户看到的就是「识别音源插件」转圈。
      final cachedCode = await _readCachedCode();
      if (scriptCode != null) {
        code = scriptCode!;
      } else if (cachedCode != null && cachedCode.isNotEmpty) {
        code = cachedCode;
        if (remote != null && remote.isNotEmpty) {
          unawaited(_refreshCacheInBackground(remote));
        }
      } else if (remote != null && remote.isNotEmpty) {
        code = await http.getText(
          remote,
          headers: {
            'User-Agent': 'lx-music-mobile/2.0.0',
            'Content-Type': 'application/json',
          },
        );
      } else {
        code = '';
      }
      if (code.trim().isEmpty) {
        throw PluginException('音源脚本为空');
      }
      if (code.trimLeft().startsWith('{')) {
        throw PluginException('音源接口返回异常：${code.length > 120 ? code.substring(0, 120) : code}');
      }

      _cachedCode = code;
      final meta = _parseMeta(code);
      _name = (meta['name'] as String?)?.trim().isNotEmpty == true
          ? meta['name'] as String
          : 'LX 音源';
      _version = (meta['version'] as String?) ?? '';
      _author = (meta['author'] as String?) ?? '';
      _homepage = '${meta['homepage'] ?? ''}';

      // —— 秒开：上次成功解析过「音源清单」，直接用它点亮 ——
      //
      // 建沙箱 + 等 inited 是识别阶段最贵的一步（冷启动 300ms~1s）。
      // 清单里已经存了脚本声明的 source / 音质 / 动作，够搜索与音质
      // 面板用了；沙箱在后台静默建好，等真正取流时已经就绪。
      // 清单缺失（首次安装 / 刚更新脚本）才走完整解析。
      //
      // 关键：清单必须跟「这一份脚本内容」绑定。导入同名 / 同 id 的新脚本
      // 时，旧清单（版本号、音源表）会被误用，表现就是「导入的是 v3.2.20，
      // 卡片却显示 v1.3.2、音源列表也对不上」。清单里带内容指纹，不一致
      // 就丢弃、重新完整解析。
      final manifest = await _readManifest();
      if (manifest != null &&
          '${manifest['sig'] ?? ''}' == _codeSig(code) &&
          _applyManifest(manifest)) {
        _status = PluginStatus.ready;
        _statusMessage = '已加载 ${_sources.length} 个音源';
        if (remote != null && remote.isNotEmpty) {
          unawaited(_writeCachedCode(code));
        }
        unawaited(_warmSandboxInBackground(code));
        return;
      }

      final sandbox = await _createSandbox(code);
      final inited = await _readInited(sandbox);
      if (inited is! Map || inited['sources'] is! Map) {
        await sandbox.dispose();
        throw PluginException('脚本未返回 inited 音源信息（不是标准落雪协议）');
      }
      if (inited['status'] == false) {
        final msg = '${inited['message'] ?? ''}'.trim();
        await sandbox.dispose();
        throw PluginException(
          msg.isEmpty ? '脚本声明自身不可用（status: false）' : msg,
        );
      }

      _sourceActions.clear();
      _sources
        ..clear()
        ..addAll(_parseSources(inited['sources'] as Map));
      _sources.sort((a, b) =>
        _sourceRank(_rawSource(a.id)).compareTo(_sourceRank(_rawSource(b.id))));

      _sandbox = sandbox;
      _search = LxSearchService(http);
      _status = PluginStatus.ready;
      _statusMessage = '已加载 ${_sources.length} 个音源';
      if (remote != null && remote.isNotEmpty) {
        unawaited(_writeCachedCode(code));
      }
      // 清单落盘：下次启动直接秒开
      unawaited(_writeManifest());
    } catch (e) {
      _status = PluginStatus.error;
      _statusMessage = '$e';
      await _sandbox?.dispose();
      _sandbox = null;
    }
  }

  /// 当前脚本内容（沙箱预热 / 重建时复用，不再二次读盘）。
  String _cachedCode = '';

  /// 脚本声明的 homepage（写进 `__LX_META__`，部分脚本会读）。
  String _homepage = '';
  Future<void>? _warmFuture;

  /// 后台建沙箱：识别阶段不等它，取流时再等（`_sandboxForPlay`）。
  Future<void> _warmSandboxInBackground(String code) {
    return _warmFuture ??= () async {
      try {
        final sandbox = await _createSandbox(code);
        // 换代检查：期间用户可能重新 initialize 过
        if (_cachedCode != code) {
          await sandbox.dispose();
          return;
        }
        final old = _sandbox;
        _sandbox = sandbox;
        if (old != null) unawaited(old.dispose().catchError((Object _) {}));
      } catch (e) {
        // 沙箱建不起来不影响「已识别」：搜索走宿主内置，取流会明确报错
        _statusMessage = '音源沙箱初始化失败：$e';
      } finally {
        _warmFuture = null;
      }
    }();
  }

  /// 建沙箱并加载运行时 + 脚本（不含 inited 解析）。
  Future<JsSandbox> _createSandbox(String code) async {
    final sandbox = JsSandbox(
      httpHandler: http.handleBridge,
      debugLabel: 'lx',
    );
    // 三段内置运行时脚本并行解码（BundledJs 有内存缓存，首次也只解一次），
    // 建沙箱与解码同时进行：以前是「boot → 等 zlib → 等 runtime → 等 code」
    // 全串行，冷启动导入要白等三段 asset 读取 + 异或解码。
    final bootFuture = sandbox.boot();
    final scriptsFuture = Future.wait(<Future<String>>[
      BundledJs.load('lx_zlib'),
      BundledJs.load('lx_runtime'),
    ]);
    await bootFuture;
    final bundles = await scriptsFuture;
    await sandbox.evaluateStringAsync(
      'globalThis.__LX_META__ = ${jsonEncode({
        'name': _name,
        'version': _version,
        'author': _author,
        'homepage': _homepage,
        'rawScript': '',
      })};',
    );
    // zlib 单独一份（pako，约 47KB）：只有落雪协议会用到，
    // 内置引擎 / MusicFree 沙箱不必付这份解析成本。
    await sandbox.loadScriptAsync(bundles[0]);
    await sandbox.loadScriptAsync(bundles[1]);
    await sandbox.loadScriptAsync(code);
    return sandbox;
  }

  /// 等脚本吐出 `inited`（兼容先拉配置 / 校验 token 的异步脚本）。
  Future<dynamic> _readInited(JsSandbox sandbox) async {
    dynamic inited;
    // 识别提速 v3：**前 40 次纯 pump 不 sleep**（事件循环一跑完就立刻读），
    // 绝大多数脚本（尤其末尾同步 `send(inited)` 的聚合源脚本）在头几次
    // pump 内就返回，识别从「至少 12ms」变成「几乎 0ms」；
    // 之后按 6ms 间隔等待（原 8ms），慢脚本（先拉配置 / 校验 token 再 inited）
    // 仍保有约 1.6s 的完整窗口，不会因为收紧被误判成识别失败。
    for (var i = 0; i < 300; i++) {
      inited = await sandbox.callSyncAsync('__lxMeta()');
      if (inited is Map && inited['sources'] is Map) return inited;
      await sandbox.pumpAsync();
      if (i >= 40) {
        await Future<void>.delayed(const Duration(milliseconds: 6));
      }
    }
    return inited;
  }

  /// 把 `inited.sources` 解析成 PluginSource 列表（同时补 _sourceActions）。
  List<PluginSource> _parseSources(Map rawSources) {
    final out = <PluginSource>[];
    rawSources.forEach((key, value) {
      final data = value is Map ? value.cast<String, dynamic>() : <String, dynamic>{};
      // actions 里既可能是字符串（'sizes'）也可能是对象
      // （{action:'search', name:'搜索'}）——只转 '$e' 会把对象整串
      // 转成 "{action: search, ...}"，永远匹配不到 'search'，
      // 于是插件明明支持搜索却被当成不支持，落到内置搜索的
      // default 分支报「qs5 暂未提供搜索」。
      final actions = (data['actions'] as List?)
              ?.map((e) {
                if (e is Map) return '${e['action'] ?? ''}'.toLowerCase();
                return '$e'.toLowerCase();
              })
              .where((s) => s.isNotEmpty)
              .toSet() ??
          <String>{};
      final scopedId = _scoped(key);
      _sourceActions[scopedId] = actions;
      _sourceActions[key] = actions;
      // 落雪规范写 `qualitys`，部分脚本写 `qualities`；元素既可能是
      // 字符串也可能是 {name:'flac'} / {key:'320k'}，统一取字符串再归一。
      final rawQualities = data['qualitys'] ?? data['qualities'];
      var qualities = (rawQualities as List?)
              ?.map((e) {
                if (e is Map) {
                  return '${e['name'] ?? e['key'] ?? e['id'] ?? e['type'] ?? ''}';
                }
                return '$e';
              })
              .map(normalizeQualityKey)
              .where((e) => e.isNotEmpty)
              .toList() ??
          const <String>['128k', '320k'];
      if (qualities.isEmpty) qualities = const <String>['128k', '320k'];
      // 音质按高 → 低排列，统一走 [sortQualityKeys]：
      // 与音质面板 / 下载页 / JOOX 平台表同一套权重，脚本声明什么就
      // 原样读出来（hires / flac24bit / atmos_plus / master 都认）。
      qualities = sortQualityKeys(qualities);
      final labelsRaw = data['gzQualityLabels'];
      final labels = <String, String>{};
      if (labelsRaw is Map) {
        labelsRaw.forEach((k, v) => labels['$k'] = '$v');
      }
      out.add(
        PluginSource(
          id: scopedId,
          name: '${AppConfig.sourceName(key)}$_resolvedSuffix',
          qualities: qualities,
          qualityLabels: labels,
          // 声明了 search 动作，或宿主自己就能搜（wy/tx/kg/sd…）才放进
          // 搜索栏。两者都没有时（例如只声明取流的 `git`）点进去必然空结果，
          // 显示出来只会像「导入的源错乱」。歌单里带该 id 的歌仍可正常取流。
          searchable: actions.contains('search') ||
              actions.contains('searchmusic') ||
              LxSearchService.supports(key),
        ),
      );
    });
    return out;
  }

  // ------------------------------------------------------------- 清单缓存

  Future<File?> _manifestFile() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final cacheDir = Directory('${dir.path}/builtin_plugins');
      await cacheDir.create(recursive: true);
      return File('${cacheDir.path}/lx-$id.manifest.json');
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeManifest() async {
    try {
      final file = await _manifestFile();
      if (file == null) return;
      final data = <String, dynamic>{
        'sig': _codeSig(_cachedCode),
        'name': _name,
        'version': _version,
        'author': _author,
        'sources': <Map<String, dynamic>>[
          for (final s in _sources)
            <String, dynamic>{
              'id': s.id,
              'name': s.name,
              'qualities': s.qualities,
              'labels': s.qualityLabels,
              'actions': (_sourceActions[s.id] ?? const <String>{}).toList(),
            },
        ],
      };
      await file.writeAsString(jsonEncode(data), flush: true);
    } catch (_) {}
  }

  /// 脚本内容指纹：清单只在「同一份脚本」上复用。
  static String _codeSig(String code) {
    if (code.isEmpty) return '';
    return sha256.convert(utf8.encode(code)).toString();
  }

  Future<Map<String, dynamic>?> _readManifest() async {    try {
      final file = await _manifestFile();
      if (file == null || !await file.exists()) return null;
      final text = await file.readAsString();
      if (text.trim().isEmpty) return null;
      final map = jsonDecode(text);
      return map is Map ? map.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  /// 用清单点亮音源；清单损坏 / 为空返回 false（退回完整解析）。
  bool _applyManifest(Map<String, dynamic> manifest) {
    final list = manifest['sources'];
    if (list is! List || list.isEmpty) return false;
    final out = <PluginSource>[];
    _sourceActions.clear();
    for (final raw in list.whereType<Map>()) {
      final m = raw.cast<String, dynamic>();
      var id = '${m['id'] ?? ''}';
      if (id.isEmpty) continue;
      // 旧清单里存的是裸 id（wy）：升级后补上本实例前缀，避免继续抢占内置源。
      id = _scoped(id);
      final qualities = ((m['qualities'] as List?) ?? const <dynamic>[])
          .map((e) => normalizeQualityKey('$e'))
          .where((e) => e.isNotEmpty)
          .toList();
      final labels = <String, String>{};
      final lm = m['labels'];
      if (lm is Map) lm.forEach((k, v) => labels['$k'] = '$v');
      final actions = ((m['actions'] as List?) ?? const <dynamic>[])
          .map((e) => '$e')
          .where((e) => e.isNotEmpty)
          .toSet();
      final rawId = _rawSource(id);
      _sourceActions[id] = actions;
      _sourceActions[rawId] = actions;
      // 清单里的 name 是上次拼好的（已含「 · 插件名」），再拼一次会变成
      // 「网易云音乐 · ikun · ikun」，所以只在缺后缀时补。
      var nm = '${m['name'] ?? ''}'.trim();
      if (nm.isEmpty) nm = AppConfig.sourceName(rawId);
      final sfx = _resolvedSuffix;
      if (sfx.isNotEmpty && !nm.endsWith(sfx)) nm = '$nm$sfx';
      out.add(
        PluginSource(
          id: id,
          name: nm,
          qualities: qualities.isEmpty
              ? const <String>['128k', '320k']
              : sortQualityKeys(qualities),
          qualityLabels: labels,
          searchable: actions.contains('search') ||
              actions.contains('searchmusic') ||
              LxSearchService.supports(rawId),
        ),
      );
    }
    if (out.isEmpty) return false;
    final name = '${manifest['name'] ?? ''}'.trim();
    if (name.isNotEmpty && _name == 'LX 音源') _name = name;
    final version = '${manifest['version'] ?? ''}'.trim();
    if (version.isNotEmpty) _version = version;
    _sources
      ..clear()
      ..addAll(out);
    _sources.sort((a, b) =>
        _sourceRank(_rawSource(a.id)).compareTo(_sourceRank(_rawSource(b.id))));
    _search ??= LxSearchService(http);
    return true;
  }

  /// 远程 LX 脚本的本地缓存（按 id 区分，内置与导入互不覆盖）。
  Future<File?> _cacheFile() async {
    final remote = scriptUrl;
    if (remote == null || remote.isEmpty) return null;
    try {
      final dir = await getApplicationSupportDirectory();
      final cacheDir = Directory('${dir.path}/builtin_plugins');
      await cacheDir.create(recursive: true);
      return File('${cacheDir.path}/lx-$id.js');
    } catch (_) {
      return null;
    }
  }

  /// 后台刷新远程脚本（不阻塞识别，也不占用当前取流通道）。
  Future<void> _refreshCacheInBackground(String url) async {
    try {
      final fresh = await http
          .getText(
            url,
            headers: {
              'User-Agent': 'lx-music-mobile/2.0.0',
              'Content-Type': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 20));
      if (fresh.trim().isEmpty || fresh.trimLeft().startsWith('{')) return;
      final old = await _readCachedCode();
      if (old != fresh) await _writeCachedCode(fresh);
    } catch (_) {}
  }

  Future<void> _writeCachedCode(String code) async {
    try {
      final file = await _cacheFile();
      if (file == null || code.trim().isEmpty) return;
      await file.writeAsString(code, flush: true);
    } catch (_) {}
  }

  Future<String?> _readCachedCode() async {
    try {
      final file = await _cacheFile();
      if (file == null || !await file.exists()) return null;
      final code = await file.readAsString();
      return code.trim().isEmpty ? null : code;
    } catch (_) {
      return null;
    }
  }

  int _sourceRank(String id) {
    const order = ['kg', 'tx', 'wy', 'kw', 'sd', 'mg'];
    final index = order.indexOf(id);
    return index < 0 ? 99 : index;
  }

  Map<String, dynamic> _parseMeta(String code) {
    final meta = <String, dynamic>{};
    final head = code.length > 4000 ? code.substring(0, 4000) : code;
    for (final line in head.split('\n')) {
      final match = RegExp(r'@(\w+)\s+(.+)').firstMatch(line);
      if (match == null) continue;
      final key = match.group(1)!;
      var value = match.group(2)!
          .replaceAll('*/', '')
          .replaceAll('\uFEFF', '')
          .replaceAll(RegExp(r'[\u0000-\u001F]'), '')
          .trim();
      if (['name', 'version', 'author', 'description', 'homepage'].contains(key)) {
        meta[key] = value;
      }
    }
    return meta;
  }

  PluginSource? sourceById(String sourceId) {
    // 用 sources（含宿主补的 Apple Music / extraSources）：CIT 的 am 源
    // 不在脚本声明里，但它的三档音质要参与取流降级，否则设成母带会先
    // 打一发必然失败的 master 再降级。
    final all = sources;
    for (final source in all) {
      if (source.id == sourceId) return source;
    }
    // 导入脚本的 id 带独立前缀（lx2:wy），而调用方常传裸 id（wy）：
    // 按「去掉前缀后的裸 id」再比一次，否则声明的档位取不到，
    // 取流会去尝试脚本根本没声明的高音质档位（白等一轮再降级）。
    final raw = _rawSource(sourceId);
    for (final source in all) {
      if (source.id == raw || _rawSource(source.id) == raw) return source;
    }
    return null;
  }

  @override
  Future<List<MusicTrack>> search(
    String sourceId,
    String keyword, {
    int page = 1,
  }) async {
    if (_status != PluginStatus.ready) {
      // 未就绪就先加载（合并并发），别再直接抛——否则切到这个源后第一次
      // 搜索必失败，用户只能退出 App 重进才「识别上插件」。
      try {
        await initialize();
      } catch (_) {}
      if (_status != PluginStatus.ready) {
        throw PluginException('LX 音源尚未就绪：$_statusMessage');
      }
    }
    // 0) 宿主补的汽水源：脚本没有这个平台，直接转给内置汽水插件搜
    if (_rawSource(sourceId) == 'sd' &&
        !_sources.any((e) => _rawSource(e.id) == 'sd') &&
        sdSearch != null) {
      final list = await sdSearch!(keyword, page);
      if (_srcPrefix.isEmpty) return list;
      return list
          .map(
            (e) => e.copyWith(
              source: sourceId,
              extra: <String, dynamic>{...e.extra, 'source': sourceId},
            ),
          )
          .toList();
    }
    final raw = _rawSource(sourceId);
    // Apple Music 是宿主补的源（脚本只声明取流）：直接走 iTunes 搜索，
    // 别先去调脚本里不存在的 search 动作白等 8 秒超时。
    final isApple = raw == 'am' || raw == 'apple';
    // 1) 脚本显式声明了 search / searchMusic 动作才交给它，
    //    否则直接走宿主内置搜索（少一次必然失败的沙箱调用 + 8 秒等待）。
    final acts = _sourceActions[sourceId] ?? _sourceActions[raw];
    final canPluginSearch = !isApple &&
        (acts == null ||
            acts.isEmpty ||
            acts.contains('search') ||
            acts.contains('searchmusic'));
    if (canPluginSearch) {
      final viaPlugin = await _searchViaPlugin(sourceId, keyword, page);
      if (viaPlugin != null) return viaPlugin;
    }
    // 2) 插件只会取流：走宿主内置搜索
    //    宿主搜索返回的曲目 source 是裸平台 id（wy）。对导入脚本必须改写成本
    //    实例的独立 id（lx2:wy），否则点歌时又会被路由回内置插件（或反过来
    //    被本脚本抢走），出现「搜索能看见、点开放的是另一个源」的错乱。
    final viaHost = await _search!.search(raw, keyword, page: page);
    if (_srcPrefix.isEmpty) return viaHost;
    return viaHost
        .map(
          (e) => e.copyWith(
            source: sourceId,
            extra: <String, dynamic>{...e.extra, 'source': sourceId},
          ),
        )
        .toList();
  }

  /// 调用插件自身的 `search` 动作。不支持（抛错 / 返回空结构）时返回 null。
  Future<List<MusicTrack>?> _searchViaPlugin(
    String sourceId,
    String keyword,
    int page,
  ) async {
    final sandbox = _sandbox;
    if (sandbox == null) return null;
    if (_searchFailures >= 1) return null; // 已知不支持，别再加延迟
    try {
      final result = await sandbox.evalAsync(
        '__lxInvoke(${jsonEncode({
          'source': _rawSource(sourceId),
          'action': 'search',
          'info': {'keyword': keyword, 'page': page, 'limit': 50},
        })})',
        timeout: const Duration(seconds: 6),
      );
      final list = result is Map
          ? (result['list'] ?? result['data'] ?? result['songs'])
          : result;
      if (list is! List || list.isEmpty) return null;

      final tracks = <MusicTrack>[];
      for (final item in list.whereType<Map>()) {
        final raw = item.cast<String, dynamic>();
        // 聚合源脚本返回的是 artist（不是 singer），不认就会整列丢歌手。
        final artists =
            raw['singer'] ?? raw['artist'] ?? raw['artists'] ?? raw['ar'];
        var artist = '';
        if (artists is List) {
          artist = artists
              .map((e) => e is Map ? '${e['name'] ?? ''}' : '$e')
              .where((e) => e.isNotEmpty)
              .join(' / ');
        } else if (artists is String) {
          artist = artists;
        }
        final albumRaw = raw['albumName'] ?? raw['album'] ?? raw['al'];
        final album = albumRaw is Map
            ? '${albumRaw['name'] ?? ''}'
            : '${albumRaw ?? ''}';
        final id = '${raw['songmid'] ?? raw['id'] ?? raw['hash'] ?? raw['rid'] ?? ''}';
        if (id.isEmpty) continue;
        final interval = raw['interval'] ?? raw['duration'];
        int? ms;
        if (interval is num) {
          ms = interval > 10000 ? interval.toInt() : (interval * 1000).toInt();
        } else if (interval is String && interval.contains(':')) {
          // 插件常用 "03:45" 这种字符串
          final parts = interval.split(':');
          if (parts.length == 2) {
            final m = int.tryParse(parts[0]) ?? 0;
            final s = int.tryParse(parts[1]) ?? 0;
            ms = (m * 60 + s) * 1000;
          } else if (parts.length == 3) {
            final h = int.tryParse(parts[0]) ?? 0;
            final m = int.tryParse(parts[1]) ?? 0;
            final s = int.tryParse(parts[2]) ?? 0;
            ms = ((h * 60 + m) * 60 + s) * 1000;
          }
        }
        tracks.add(
          MusicTrack(
            id: id,
            source: sourceId,
            title: '${raw['songname'] ?? raw['name'] ?? raw['title'] ?? '未知歌曲'}',
            artist: artist,
            album: album,
            cover: _coverOf(raw),
            duration: ms == null ? null : Duration(milliseconds: ms),
            // 原样带回给插件取流（LX 的 musicInfo 结构）
            extra: {...raw, 'source': sourceId},
          ),
        );
      }
      return tracks.isEmpty ? null : tracks;
    } catch (_) {
      // 插件没有 search 动作 / 接口报错：交给宿主内置搜索兜底
      _searchFailures++;
      return null;
    }
  }

  String? _coverOf(Map<String, dynamic> raw) {
    for (final key in ['img', 'pic', 'cover', 'artwork']) {
      final value = raw[key];
      if (value is String && value.trim().isNotEmpty) {
        final url = value.trim();
        return url.startsWith('http://')
            ? url.replaceFirst('http://', 'https://')
            : url;
      }
    }
    final album = raw['album'] ?? raw['al'];
    if (album is Map) {
      final pic = album['picUrl'] ?? album['pic'];
      if (pic is String && pic.isNotEmpty) {
        return pic.startsWith('http://')
            ? pic.replaceFirst('http://', 'https://')
            : pic;
      }
    }
    return null;
  }

  /// 实际取到的音质（母带无权限时会降到下一档）：供播放页显示真实档位。
  String? lastResolvedQuality;

  /// 最近一次取流时，脚本在直链里夹带的「音频真实时长」。
  /// LX 的约定是 `url#秒`：井号后面不是地址，客户端必须拆掉再播，
  /// 否则播放器会拿着 `...mp3#245` 去请求，直接 404（看着就像「插件不能播」）。
  /// 拆出来的秒数用来对齐进度条，试听片段 / 视频源也不会跑偏。
  Duration? lastResolvedDuration;

  /// 直链（已拆掉 #）→ 脚本夹带的真实时长。
  /// 按 url 绑定而不是只留一个 [lastResolvedDuration]：多个导入的 LX 插件、
  /// 并行竞速的两个档位同时取流时，彼此不会把对方的时长覆盖掉；
  /// 播放器也能用「实际拿去播的那条 url」精确查到它自己的时长。
  final Map<String, Duration> _durationByUrl = {};

  /// 用实际播放的直链查这次取流的真实时长（LX 的 `url#秒`）。
  Duration? durationForUrl(String url) {
    if (url.isEmpty) return null;
    var d = _durationByUrl[url];
    if (d != null) return d;
    // 兼容调用方传进来的是还带着 #尾巴 的原始串
    final hash = url.lastIndexOf('#');
    if (hash > 0) d = _durationByUrl[url.substring(0, hash)];
    return d;
  }

  void _rememberDuration(String url, Duration d) {
    if (url.isEmpty || d <= Duration.zero) return;
    if (_durationByUrl.length > 120) _durationByUrl.clear();
    _durationByUrl[url] = d;
  }

  /// 取一个可用的沙箱：如果上一次重建失败把它弄丢了，就现场再初始化一次。
  ///
  /// 以前这里直接抛「LX 沙箱未初始化」，等于**一首歌**的重建失败会让后面
  /// 每一首都播不了，只能重启 App——正是「一处失败全局连锁」的成因。
  Future<JsSandbox> _sandboxForPlay() async {
    final current = _sandbox;
    if (current != null) return current;
    // 识别阶段走了「清单秒开」时，沙箱正在后台建：先等它，
    // 别在这里再跑一遍完整 initialize（那会重复加载脚本）。
    final warm = _warmFuture;
    if (warm != null) {
      try {
        await warm.timeout(const Duration(seconds: 6));
      } catch (_) {}
      final warmed = _sandbox;
      if (warmed != null) return warmed;
    }
    try {
      // 再兜一层超时：即使 initialize 被某个历史 Future 拖住，也不能让
      // 这一次取流永远等下去（等不到就抛，交给上层换源 / 接续）。
      await initialize().timeout(
        const Duration(seconds: 8),
        onTimeout: () {},
      );
    } catch (_) {}
    // initialize 只点亮了清单、没建沙箱时，这里补建一次。
    var after = _sandbox;
    if (after == null && _cachedCode.isNotEmpty) {
      try {
        await _warmSandboxInBackground(_cachedCode).timeout(
          const Duration(seconds: 8),
        );
      } catch (_) {}
      after = _sandbox;
    }
    if (after == null) throw PluginException('LX 沙箱未初始化');
    return after;
  }

  @override
  Future<String?> resolveUrl(MusicTrack track, String quality) async {
    // 每次取流先清掉上一首的兜底时长；精确值一律走 _durationByUrl，
    // 避免上一首 / 别的插件的残留值把进度条带偏。
    lastResolvedDuration = null;
    // 这个源正在熔断：立刻失败，别占沙箱。
    final srcKey = _rawSource(track.source);
    if (_inCooldown(srcKey)) {
      throw PluginException('「$srcKey」连续取流失败，已暂时跳过');
    }
    // 上一轮取流全部失败过：先把可能卡死的沙箱换掉再取。
    // 不 await dispose —— 它可能永远等在一个不返回的求值后面。
    if (_needReset) {
      _needReset = false;
      final dead = _sandbox;
      _sandbox = null;
      if (dead != null) {
        unawaited(dead.dispose().catchError((Object _) {}));
      }
      try {
        // 重建同样不能无限等：卡住的初始化不该把这一首歌拖死。
        await initialize().timeout(
          const Duration(seconds: 6),
          onTimeout: () {},
        );
      } catch (_) {}
    }
    final sandbox = await _sandboxForPlay();

    final musicInfo = Map<String, dynamic>.from(track.extra);
    // 宿主曲目 id 常带平台前缀（QQ 歌单是 `tx-<songmid>`、网盘是 `cloud-…`），
    // 脚本要的是**纯 id**。以前直接把 track.id 塞进 hash，脚本按
    // hash 取流时拿到 `tx-xxx` 必然失败 —— QQ 歌单「能看不能放」就是这个原因。
    String pureId(dynamic v) => '$v'.trim().replaceFirst(
          RegExp(
            r'^(tx|wy|kg|kw|mg|sd\d*|qq|qishui|cloud)[-_:]',
            caseSensitive: false,
          ),
          '',
        );
    final rawId = pureId(track.id);
    // extra 里已有的平台专用 id（搜索结果 / 脚本返回的 hash）往往比
    // track.id 更贴近上游曲库：CIT / 聚合 20 这类按 hash 取流的源，部分
    // 歌曲就是因为被 track.id 覆盖成另一个值，服务端查不到而「播不了」，
    // 聆澜那种兼容数字 id 的源却没事。优先保留 extra 里的原值，只在缺失
    // 时才退回 track.id；两个来源都统一剥掉宿主前缀。
    final existingHash = pureId(musicInfo['hash'] ?? '');
    musicInfo['hash'] = existingHash.isNotEmpty ? existingHash : rawId;
    musicInfo['source'] = _rawSource(track.source);
    // QQ / 网易云这类按 mid 取流的源，hash 之外再补齐常见字段名
    if (musicInfo['songmid'] == null || '${musicInfo['songmid']}'.isEmpty) {
      musicInfo['songmid'] = rawId;
    }
    if (musicInfo['mid'] == null || '${musicInfo['mid']}'.isEmpty) {
      musicInfo['mid'] = rawId;
    }
    if (musicInfo['id'] == null || '${musicInfo['id']}'.isEmpty) {
      musicInfo['id'] = rawId;
    }

    // 高音质（母带 / Hi-Res）在没会员或曲库缺档时会取不到：
    // 逐级回退，保证能出声，同时记下实际档位。
    final candidates = <String>[quality];
    if (quality == 'master') {
      candidates.addAll(['flac', '320k']);
    } else if (quality == 'hires') {
      candidates.addAll(['flac', '320k']);
    } else if (quality == 'flac') {
      candidates.add('320k');
    } else if (quality == 'atmos' ||
        quality == 'atmos_plus' ||
        quality == 'flac24bit') {
      candidates.addAll(['flac', '320k']);
    }
    // 最多 3 档：再多也只是把卡的时间拉长，最后都会降到 320k 出声
    final tryList = candidates.toSet().toList();
    if (tryList.length > 3) tryList.removeRange(3, tryList.length);
    // 只保留「脚本里这个源真的声明过」的档位：导入的脚本（em 等）声明的是
    // hires / flac / 320k，用户全局设成「母带」时先打一发必然失败的 master
    // 纯属白等。全部对不上时退到该源声明里的最高档。
    final declared = sourceById(_rawSource(track.source))?.qualities ?? const <String>[];
    if (declared.isNotEmpty) {
      final fitted = tryList.where(declared.contains).toList();
      tryList
        ..clear()
        ..addAll(fitted.isEmpty ? <String>[declared.first] : fitted);
    }
    // CIT / 聚合源宣称全平台全歌曲：它后端对同一个 source 往往能按 128k
    // 这类通用档兜底出整首，哪怕声明表里没列。以前只保留「声明过的档位」，
    // 用户选 master / hires 时 declared 过滤后只剩一档、该档又没版权就直接
    // 判死跳过 —— 这里给 CIT 追加 128k 作为最后兜底档，尽最大努力出声。
    if (_citScript && !tryList.contains('128k')) {
      tryList.add('128k');
    }

    Object? lastError;

    // Apple Music 先把活交给宿主直链桥。
    //
    // CIT / ikun 这类脚本后端对 `source=am` 只回 Apple 官方 HLS（cbcs 加密
    // + FairPlay 密钥），播放器根本解不开，表现就是「搜得到、点了没声」。
    // 直链桥换回来的是服务端解密后签发的 play.php 直链：能播、能拖进度、
    // 下载页也能按 Content-Length 算准三档体积。桥失败再退回脚本原有路径。
    if (_rawSource(track.source) == 'am') {
      final hit = await AppleMusicDirect.resolve(
        '${musicInfo['hash'] ?? rawId}',
        tryList,
      );
      if (hit != null) {
        lastResolvedQuality = hit.quality;
        _failStreak[srcKey] = 0;
        _lastFailUid.remove(srcKey);
        _cooldownUntil.remove(srcKey);
        return hit.url;
      }
    }

    /// 取单档。失败不抛，统一记到 lastError，交给上层决定。
    Future<String?> tryOne(String candidate) async {
      final payload = <String, dynamic>{
        'source': _rawSource(track.source),
        'action': 'musicUrl',
        'info': <String, dynamic>{
          'type': candidate,
          'musicInfo': musicInfo,
        },
      };
      try {
        final result = await sandbox.evalAsync(
          '__lxInvoke(${jsonEncode(payload)})',
          // 单档 3.5 秒：脚本对「下架 / 无版权」会立刻返回，但聚合源
          // （墨澜这类）一档要串行问好几个远端后端，2.2 秒经常卡在
          // 「后端刚返回、结果还没送回沙箱」的缝里，表现就是整张歌单
          // 连续失败、再被熔断 30 秒。放到 3.5 秒，慢的情况能等到。
          timeout: const Duration(milliseconds: 3500),
        );
        final url = _extractUrl(result);
        if (url != null && url.isNotEmpty && _encryptedContainer(url)) {
          // QQ 的 baimusic 后端回的是加密容器（.mgg / .mflac）：能取到链，
          // 但 just_audio 打不开 —— 「QQ 歌单点了不放」就是它比网关快、
          // 竞速赢了之后拿这条链去播。这里当成取流失败，让网关那条路接手。
          lastError = PluginException('该后端只给了加密容器（.mgg / .mflac），已跳过');
          return null;
        }
        if (url != null && url.isNotEmpty) {
          // 脚本把时长放在返回对象里（而不是 url#秒）时，按这条 url 记下来。
          // 竞速的两个档位各自写各自的 url，不会互相覆盖。
          if (result is Map) {
            final d = result['duration'] ?? result['interval'];
            if (d is num && d > 0) {
              final dur = Duration(
                milliseconds: (d > 10000 ? d : d * 1000).round(),
              );
              _rememberDuration(url, dur);
              lastResolvedDuration ??= dur;
            }
          }
          lastResolvedQuality = candidate;
          _failStreak[srcKey] = 0;
          _lastFailUid.remove(srcKey);
          _cooldownUntil.remove(srcKey);
          return url;
        }
      } on JsSandboxException catch (e) {
        lastError = e;
      } catch (e) {
        lastError = e;
      }
      return null;
    }

    // 前两档并行竞速：大量源上「首选档没版权、次档有」，串行等于白等一轮。
    // 谁先给出可用直链就用谁，后面的档位只在都失败时才继续试。
    if (tryList.length > 1) {
      // 首选档先给一个极短的「抢跑窗口」再让低档并发。
      //
      // 以前是首选档与次档同时发车、谁先回用谁：无损 / 母带这类高档在
      // 服务端往往要额外校验版权、生成大得多的文件（CIT 的 flac 是 56MB，
      // 320k 只有 8MB），低档几乎必然先回包 —— 于是「无损」实际取到的是
      // 320k 的直链，下载页出现「无损 8.0MB、320K 9.8MB」这种倒挂，
      // 播放页也把 mp3 当无损显示。
      // 现在首选档先单独等 900ms：真有无损时通常 1 秒内就回，拿到的就是
      // 真无损；确实没版权时脚本会立刻返回 null，不进这 900ms 的等待。
      final first = tryOne(tryList[0]);
      final head = await first.timeout(
        const Duration(milliseconds: 900),
        onTimeout: () => null,
      );
      if (head != null && head.isNotEmpty) return head;
      final winner = await _firstUrlOf([first, tryOne(tryList[1])]);
      if (winner != null) return winner;
      for (final candidate in tryList.skip(2)) {
        final u = await tryOne(candidate);
        if (u != null && u.isNotEmpty) return u;
      }
    } else {
      for (final candidate in tryList) {
        final u = await tryOne(candidate);
        if (u != null && u.isNotEmpty) return u;
      }
    }
    final err = lastError;
    // 只有「沙箱本身出错」（超时 / JS 异常）才标记待重建。
    // 脚本正常返回「没版权 / 下架」（null）时运行时是健康的，重建
    // 只会让下一首歌多等一次冷启动——等于用一首坏歌连累所有歌。
    if (err is JsSandboxException) _needReset = true;
    // 熔断按「不同的歌」计数：同一首反复失败只算一次。
    if (_lastFailUid[srcKey] != track.uid) {
      _lastFailUid[srcKey] = track.uid;
      final f = (_failStreak[srcKey] ?? 0) + 1;
      _failStreak[srcKey] = f;
      if (f >= _failLimit) {
        _cooldownUntil[srcKey] = DateTime.now().add(_cooldown);
        debugPrint('「$srcKey」连续 $f 首取流失败，熔断 8 秒');
      }
    }
    if (err is JsSandboxException) {
      throw PluginException('取流失败：${err.message}');
    }
    if (err != null) throw PluginException('取流失败：$err');
    return null;
  }

  /// 通用动作调用：把任意 action + info 交给脚本的 request 处理器。
  /// 脚本未实现该动作时会抛异常，由调用方兜底。
  Future<dynamic> invoke(
    String action,
    Map<String, dynamic> info, {
    String? sourceId,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final sandbox = _sandbox;
    if (sandbox == null) {
      throw PluginException('LX 沙箱未初始化');
    }
    final result = await sandbox.evalAsync(
      '__lxInvoke(${jsonEncode({
        'source': sourceId == null
            ? (_sources.isNotEmpty ? _rawSource(_sources.first.id) : '')
            : _rawSource(sourceId),
        'action': action,
        'info': info,
      })})',
      timeout: timeout,
    );
    return result;
  }

  /// 多个取流 Future 竞速：第一个非空结果获胜，全失败返回 null。
  static Future<String?> _firstUrlOf(List<Future<String?>> fs) {
    final c = Completer<String?>();
    var left = fs.length;
    void miss() {
      left--;
      if (left <= 0 && !c.isCompleted) c.complete(null);
    }

    for (final f in fs) {
      f.then((v) {
        if (v != null && v.isNotEmpty && !c.isCompleted) {
          c.complete(v);
        } else {
          miss();
        }
      }, onError: (Object _) => miss());
    }
    return c.future;
  }

  /// 这条直链是不是「加密容器」而不是能直接播的音频。
  ///
  /// QQ 音乐有一部分接口（墨澜里的 baimusic 后端就是）只给 `.mgg` / `.mflac`：
  /// 拿得到链、请求也 200，但正文是 QMC 加密过的字节流，播放器解不了，
  /// 表现就是「点了没声 / 直接失败」。这种链一律当取流失败，交给
  /// 网关那条「vkey → 网易云同名」的通路，别让它靠速度赢下竞速。
  bool _encryptedContainer(String url) {
    final path = url.split('?').first.toLowerCase();
    const tails = [
      '.mgg',
      '.mflac',
      '.mmp4',
      '.qmc0',
      '.qmc2',
      '.qmc3',
      '.qmcflac',
      '.qmcogg',
      '.qmcra',
    ];
    return tails.any(path.endsWith);
  }

  String? _extractUrl(dynamic result) {
    String? raw;
    if (result is String) {
      raw = result;
    } else if (result is Map) {
      for (final key in ['url', 'data', 'src']) {
        final value = result[key];
        if (value is String && value.isNotEmpty) {
          raw = value;
          break;
        }
      }
    }
    if (raw == null || raw.isEmpty) return null;
    // LX 约定：`url#时长`。井号后面是时长而不是地址，**任何带 # 的都要拆**——
    // 以前只认「纯数字秒」，遇到 `#3:05` / `#245s` / `#245000ms` 就不拆，
    // 播放器拿着 `...mp3#3:05` 去请求直接 404，看着像「插件不能播」。
    final hash = raw.lastIndexOf('#');
    if (hash > 0) {
      final clean = raw.substring(0, hash);
      final tail = raw.substring(hash + 1).trim();
      final dur = _parseDurationTail(tail);
      if (dur != null && dur > Duration.zero) {
        _rememberDuration(clean, dur);
        lastResolvedDuration ??= dur;
      }
      // 即便井号后不是可解析的时长（如 #t=0 之类的时间戳），也必须拆掉
      return clean;
    }
    return raw;
  }

  /// 解析 `url#` 后面的时长尾巴，返回真实时长；不是时长就返回 null。
  /// 覆盖 LX / 落雪脚本常见的几种写法：
  ///   `245`（秒）、`245.5`（秒）、`245s`、`3:05`（分:秒）、
  ///   `1:02:30`（时:分:秒）、`245000` / `245000ms`（毫秒）。
  static Duration? _parseDurationTail(String tail) {
    if (tail.isEmpty) return null;
    var s = tail.trim().toLowerCase();
    // 尾部单位：s / 秒 → 秒；ms → 毫秒
    var asMillis = false;
    if (s.endsWith('ms')) {
      asMillis = true;
      s = s.substring(0, s.length - 2).trim();
    } else if (s.endsWith('s') || s.endsWith('sec') || s.endsWith('秒')) {
      s = s
          .replaceAll(RegExp(r'(sec|s|秒)$'), '')
          .trim();
    }
    if (s.isEmpty) return null;
    // 冒号分隔：分:秒 或 时:分:秒
    if (s.contains(':')) {
      final parts = s.split(':');
      double total = 0;
      for (final part in parts) {
        final v = double.tryParse(part.trim());
        if (v == null) return null;
        total = total * 60 + v;
      }
      if (total <= 0) return null;
      return Duration(milliseconds: (total * 1000).round());
    }
    final v = double.tryParse(s);
    if (v == null || v <= 0) return null;
    // 纯数值：显式 ms 或数值 > 10000 视为毫秒，否则按秒
    final ms = asMillis || v > 10000 ? v : v * 1000;
    return Duration(milliseconds: ms.round());
  }

  @override
  Future<String?> lyric(MusicTrack track) async {
    // 该音源脚本只声明了 musicUrl 动作，没有 lyric。
    return null;
  }

  @override
  Future<void> dispose() async {
    await _sandbox?.dispose();
    _sandbox = null;
    _status = PluginStatus.idle;
    _statusMessage = '已卸载';
  }
}
