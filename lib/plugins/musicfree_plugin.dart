import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/js_sandbox.dart';
import '../models/music_track.dart';
import '../services/http_service.dart';
import 'music_plugin.dart';

/// MusicFree 插件适配器。
///
/// 插件在 QuickJS 沙箱里以 CommonJS 方式加载，导出的
/// `search / getMediaSource / getLyric` 直接被调用。
class MusicFreePlugin implements MusicPlugin {
  MusicFreePlugin({
    required this.http,
    this.pluginUrl,
    this.pluginCode,
    required this.sourceKey,
    this.fallbackName = 'MusicFree 插件',
    this.forcedName,
    Map<String, String> userVariables = const {},
  }) : _userVariables = Map<String, String>.from(userVariables);

  final HttpService http;

  /// 远程插件地址；本地导入时为 null。
  final String? pluginUrl;

  /// 直接给定的插件内容。
  final String? pluginCode;

  /// 该插件对应的音源 key（如 sd / kg）。
  final String sourceKey;
  final String fallbackName;

  /// 强制音源名（内置插件统一命名，如 小Q / 小酷 / 小云）。
  final String? forcedName;
  final Map<String, String> _userVariables;

  /// 当前生效的插件变量（key 等），插件配置页读写用。
  Map<String, String> get userVariables => Map.unmodifiable(_userVariables);

  /// 热更新插件变量：重建沙箱并按新变量重新加载脚本。
  Future<void> applyUserVariables(Map<String, String> vars) async {
    _userVariables
      ..clear()
      ..addAll(vars);
    await _sandbox?.dispose();
    _sandbox = null;
    _status = PluginStatus.idle;
    _statusMessage = '配置已更新，正在重新加载…';
    _sources.clear();
    _searchCache.clear();
    _multiSource = false;
    await initialize();
  }

  /// 上次 `getMediaSource` 返回的请求头。
  ///
  /// 汽水（抖音）的曲目 —— 尤其是「音乐视频」条目 —— 直链是 mp4，CDN 会
  /// 校验 Referer / UA，缺头直接 403（表现为「点了没声音 / 一直转圈」）。
  /// MusicFree 播放器会把插件给的 headers 原样带上，我们先记下来，
  /// 播放时再交给播放器。
  Map<String, String>? lastHeaders;

  JsSandbox? _sandbox;
  /// 取流全部失败后置位：下次取流前先重建沙箱。
  /// QuickJS 里卡死的 Promise / 无限微任务是「一次失败拖垮所有音源」的
  /// 根源，重建（脚本有缓存，百来毫秒）是唯一能真正甩掉它的手段。
  bool _needReset = false;

  /// 熔断**按平台隔离**：同一个 MusicFree 聚合脚本可能同时给 QQ / 网易云 /
  /// 酷狗供源，用一组单变量计数时 QQ 连续失败会把整个脚本熔断，网易云、
  /// 酷狗歌单跟着一起不取流（跨音源连坐）。改成长 Map 后互不干扰。
  /// 计数口径仍是「不同的歌」：同一首反复失败只算一次。
  final Map<String, int> _failStreak = <String, int>{};
  final Map<String, String> _lastFailUid = <String, String>{};
  final Map<String, DateTime> _cooldownUntil = <String, DateTime>{};
  static const int _failLimit = 3;
  static const Duration _cooldown = Duration(seconds: 8);

  /// 曲目 source 归一到平台 key（与宿主 PluginManager 同一套规则）。
  static String _srcKey(String source) {
    var v = source.trim().toLowerCase();
    if (v.contains(':')) v = v.split(':').last;
    final m = RegExp(r'^[a-z][a-z0-9]*_([a-z]+)$').firstMatch(v);
    if (m != null) v = m.group(1)!;
    const alias = <String, String>{
      'tx': 'qq', 'qqmusic': 'qq', 'netease': 'wy', 'kugou': 'kg',
      'kuwo': 'kw', 'migu': 'mg', 'qs': 'sd', 'qishui': 'sd',
    };
    return alias[v] ?? v;
  }
  final List<PluginSource> _sources = [];

  /// 多源插件里某个平台对应的 source id；单源插件直接返回 sourceKey。
  /// 曲目 source 必须挂成这个 id，播放时才能按 source 找回本插件。
  String sourceIdFor(String platformKey, {List<String> aliases = const []}) {
    final want = <String>{platformKey.toLowerCase(), ...aliases};
    for (final s in _sources) {
      final id = s.id.split(':').last.toLowerCase();
      if (want.contains(id)) return s.id;
    }
    return sourceKey;
  }

  /// 按曲目 source 找它所属的音源（多源插件才有多个）。
  PluginSource? _sourceOf(String source) {
    for (final s in _sources) {
      if (s.id == source) return s;
    }
    return null;
  }

  /// 多源插件的档位中文名：按平台给官方那套叫法。
  static Map<String, String> _platformQualityLabels(String key) {
    switch (key) {
      case 'sd':
        return const {
          'atmos': '超清全景声',
          'hires': '录音室音质',
          'flac': '无损',
          '320k': '超高',
          '192k': '较高',
          '128k': '标准',
        };
      case 'wy':
        return const {
          'master': '超清母带 (Master)',
          'hires': '高解析度无损 (Hi-Res)',
          'flac': '无损 (SQ)',
          '320k': '极高 (HQ)',
          '128k': '标准',
        };
      default:
        return const {
          'master': '母带',
          'hires': 'Hi-Res',
          'flac': '无损',
          '320k': '高品',
          '192k': '较高',
          '128k': '标准',
        };
    }
  }

  /// 多平台聚合脚本（米饭音源这类）：一个脚本声明多个平台音源，
  /// 音源列表按平台展开成多行、各带官方图标。
  bool _multiSource = false;

  /// 聚合搜索短缓存：6 个平台音源会各自调一次 search，
  /// 第 1 次真搜全量，其余 5 次按 `_rice` 标记拆自己的那部分，
  /// 避免同一查询把 6 个源各打一遍（总耗时从 6 倍压回 1 次）。
  final Map<String, (DateTime, List<Map<String, dynamic>>)> _searchCache =
      <String, (DateTime, List<Map<String, dynamic>>)>{};

  /// 同一查询正在跑的那一次：6 个平台音源会同时进来，
  /// 必须共用一个 Future，否则会并发打 6 遍全量聚合。
  final Map<String, Future<List<Map<String, dynamic>>>> _searchInflight =
      <String, Future<List<Map<String, dynamic>>>>{};
  static const Duration _searchCacheTtl = Duration(seconds: 30);

  PluginStatus _status = PluginStatus.idle;
  String _statusMessage = '未加载';
  String _name = '';
  String _version = '';
  String _author = '';

  /// 是否「栖音」自营品牌（由 `isOwnBrand` 推导后写回，供宿主归属判定用）。
  ///
  /// 关键：导入的栖音汽水插件 `module.exports` 没有 `platform` 字段，
  /// 它的 `displayName` 会退化成「自定义音源」，不含“栖音”二字——
  /// 宿主按 `displayName.contains('栖音')` 判定就把它误判成第三方，
  /// 播放页/下载页于是套错档位、拿不到官方真实大小。这里把品牌结论显式
  /// 存下来，宿主直接按插件实例识别，不再依赖插件有没有写 platform。
  bool isQiYinBrand = false;

  @override
  String get id => 'mf:$sourceKey';

  @override
  String get displayName => forcedName ?? (_name.isEmpty ? fallbackName : _name);

  @override
  String get description => [
        if (_version.isNotEmpty) 'v$_version',
        if (_author.isNotEmpty) _author,
      ].join(' · ');

  @override
  PluginStatus get status => _status;

  @override
  String get statusMessage => _statusMessage;

  /// 清掉熔断与「需要重建沙箱」标记。
  /// 用户手动把音源关掉再打开，等于一次显式重置：不能还带着上次的
  /// 30 秒冷却继续快速失败，否则开关拨回来看起来「启用了也搜不到/放不了」。
  void resetCircuit() {
    _failStreak.clear();
    _lastFailUid.clear();
    _cooldownUntil.clear();
    _needReset = false;
  }

  /// 插件自报版本号（检测更新用）。
  String get version => _version;

  @override
  List<PluginSource> get sources => List.unmodifiable(_sources);

  /// 并发保护：多个入口同时 initialize 会重复建 JS 运行时，
  /// 原生层叠加重入容易直接闪退——这里合并成同一个 Future。
  Future<void>? _initFuture;

  /// 就绪广播：宿主（PluginManager）在构造时挂回调，插件 JS 加载完
  /// 档位/音源一就绪就通知 UI 刷新，用户不用退出重开才看到正确档位。
  static final List<void Function()> _readyHooks = <void Function()>[];
  static void addReadyHook(void Function() hook) => _readyHooks.add(hook);

  Completer<void>? _readyCompleter;

  /// 等待插件就绪（音质面板打开时若插件还在加载，先等它，
  /// 通常命中本地缓存毫秒级返回；超时则按当前状态渲染）。
  Future<void> waitReady([Duration timeout = const Duration(seconds: 2)]) {
    if (_status == PluginStatus.ready) return Future.value();
    return (_readyCompleter ??= Completer<void>()).future.timeout(timeout,
        onTimeout: () {});
  }

  @override
  Future<void> initialize() {
    final running = _initFuture;
    if (running != null) return running;
    final future = _initialize();
    _initFuture = future.whenComplete(() {
      _initFuture = null;
    });
    return _initFuture!;
  }

  Future<void> _initialize() async {
    if (_status == PluginStatus.ready) return;
    _status = PluginStatus.loading;
    _readyCompleter = Completer<void>();
    _statusMessage = '正在拉取插件…';
    _sources.clear();
    _searchCache.clear();
    _multiSource = false;
    await _sandbox?.dispose();
    _sandbox = null;

    JsSandbox? pending;
    try {
      final remote = pluginUrl;
      // 沙箱启动（原生 QuickJS 初始化）与脚本获取并行跑：
      // 原来「下载脚本 → 再建运行时」两段串行，切换新音源插件时要多等
      // 0.5~2 秒；现在两者重叠，识别速度基本等于其中较慢的那个。
      final sandbox = JsSandbox(
        httpHandler: http.handleBridge,
        debugLabel: 'mf-$sourceKey',
      );
      pending = sandbox;
      final bootFuture = sandbox.boot();
      String code;
      // 缓存优先：有本地脚本就直接用，不再等网络下载。
      // 冷启动时这一步能把「识别插件」从几秒压到几十毫秒，
      // 网络慢 / CDN 抽风也不影响插件就绪。
      String? fast;
      if (pluginCode == null && remote != null && remote.isNotEmpty) {
        fast = await _readCachedCode();
      }
      try {
        code = pluginCode ??
            (fast != null && fast.isNotEmpty
                ? fast
                : (remote == null || remote.isEmpty
                    ? ''
                    : await http.getText(
                        remote,
                        headers: {'User-Agent': 'MusicFree/0.6.0 (android)'},
                      )));
        // 用的是缓存：后台静默刷新一次，保证下次拿到新版脚本
        if (fast != null && fast.isNotEmpty && remote != null) {
          unawaited(() async {
            try {
              final fresh = await http.getText(
                remote,
                headers: {'User-Agent': 'MusicFree/0.6.0 (android)'},
              );
              if (fresh.trim().isNotEmpty &&
                  !fresh.trimLeft().startsWith('{') &&
                  fresh != fast) {
                await _writeCachedCode(fresh);
              }
            } catch (_) {}
          }());
        }
      } catch (_) {
        // 拉取失败（部分机型冷启动网络瞬断 / DNS 异常）：
        // 回退上次成功加载的本地缓存，避免「内置插件加载失败」。
        final cached = await _readCachedCode();
        if (cached == null || cached.isEmpty) rethrow;
        code = cached;
        _statusMessage = '插件地址暂不可达，已使用本地缓存';
      }
      if (code.trim().isEmpty) {
        throw PluginException('插件内容为空');
      }
      if (code.trimLeft().startsWith('{')) {
        throw PluginException('插件地址返回异常响应');
      }

      // 汽水隐藏 WAV 音质：插件 3.3.4 的映射表没暴露 wav，
      // 这里热补一条映射，让请求原样把 quality=wav 传给汽水接口；
      // 接口不支持时会自动回退到其它可用档，不会报错。
      if (sourceKey == 'sd' && code.contains('BAKA_QUALITY_TO_QISHUI')) {
        code = code.replaceFirst(
          'const BAKA_QUALITY_TO_QISHUI = {',
          'const BAKA_QUALITY_TO_QISHUI = { "wav": "wav",',
        );
      }

      await bootFuture;
      await sandbox.evaluateStringAsync(
        'globalThis.__MF_VARS = ${jsonEncode(_userVariables)};',
      );
      await sandbox.loadScriptAsync(code);

      final meta = await sandbox.callSyncAsync('__mfMetaOf()');
      if (meta is Map) {
        _name = '${meta['platform'] ?? ''}';
        _version = '${meta['version'] ?? ''}';
        _author = '${meta['author'] ?? ''}';
        var qualities = (meta['supportedQualities'] as List?)
                ?.map((e) => '$e')
                .toList() ??
            const <String>['128k', '320k'];
        var labels = const <String, String>{};
        // 自定义导入的汽水脚本 sourceKey 是 customN，不能只认 'sd'：
        // 按插件声明的平台名 / 特征常量判断，否则音质栏会显示成通用的
        // 「Hi-Res / 无损」，跟汽水官方的「录音室 / 无损 / 全景声」对不上。
        final looksQishui = '${meta['platform'] ?? ''}'.contains('汽水') ||
            code.contains('QISHUI_QUALITY_TO_BAKA') ||
            code.contains('qishui');
        // 【重要】只有「栖音」自家插件才套栖音的档位 / 中文名口径。
        // 外部第三方插件（比如汽水音乐 BakaMusic 3.3.5）的音质档位由它
        // 自己声明，跟我们完全不是一套；以前只要平台名带「汽水」或代码里
        // 出现 qishui 就强行改写，导致外部插件也显示「录音室 / 超清全景声」。
        // 现在一律看品牌归属，不是栖音就原样保留插件自己的档位。
        final brand = '${meta['platform'] ?? ''}';
        final isOwnBrand = brand.contains('栖音') ||
            fallbackName.contains('栖音') ||
            code.contains('栖音');
        // 把品牌结论显式落盘，并补一个带「栖音」的显示名：
        // 这样即使插件没写 platform（displayName 退化成「自定义音源」），
        // 宿主也能按「栖音自营」识别，不会再被当成第三方乱识别。
        isQiYinBrand = isOwnBrand;

        // 多平台聚合脚本（米饭音源这类）：一个脚本声明 sources 数组，
        // 按平台展开成多行音源，每行各自带官方图标。
        final rawSources = meta['sources'];
        if (rawSources is List && rawSources.isNotEmpty) {
          _sources.clear();
          for (final e in rawSources) {
            if (e is! Map) continue;
            final m = e.cast<String, dynamic>();
            final key = '${m['id'] ?? ''}'.trim().toLowerCase();
            if (key.isEmpty) continue;
            final own = (m['qualities'] as List?)
                    ?.map((x) => '$x')
                    .where((x) => x.isNotEmpty)
                    .toList() ??
                const <String>[];
            final nm = '${m['name'] ?? ''}'.trim();
            // 脚本可以给每个平台带 qualityLabels（各平台自己的音质页叫法），
            // 有就直接用，没有才按平台 key 套内置那套。
            final rawLabels = m['qualityLabels'];
            final labels = <String, String>{};
            if (rawLabels is Map) {
              rawLabels.forEach((k, v) {
                final kk = '$k'.trim();
                final vv = '$v'.trim();
                if (kk.isNotEmpty && vv.isNotEmpty) labels[kk] = vv;
              });
            }
            _sources.add(
              PluginSource(
                id: '$sourceKey:$key',
                name: nm.isEmpty ? fallbackName : nm,
                qualities: own.isEmpty ? qualities : own,
                qualityLabels:
                    labels.isEmpty ? _platformQualityLabels(key) : labels,
              ),
            );
          }
          _multiSource = _sources.isNotEmpty;
        }
        if (isOwnBrand && _name.isEmpty) _name = '栖音汽水';
        if (isOwnBrand && (sourceKey == 'sd' || looksQishui)) {
          // 汽水六档（高 → 低）：全景声 / 录音室 / 无损 / 高品 / 较高 / 标准
          qualities = const [
            'atmos',
            'hires',
            'flac',
            '320k',
            '192k',
            '128k',
          ];
          labels = const {
            'atmos': '全景声',
            'hires': '录音室',
            'flac': '无损',
            '320k': '高品',
            '192k': '较高',
            '128k': '标准',
          };
        } else if (isOwnBrand && sourceKey == 'wy') {
          // 网易云音质栏（高 → 低）：超清母带 / 高解析度无损 / 无损(SQ) / 极高(HQ) / 标准
          const order = ['master', 'hires', 'flac', '320k', '128k'];
          final filtered = <String>[];
          for (final q in order) {
            if (q == 'wav' || qualities.contains(q)) filtered.add(q);
          }
          if (filtered.isNotEmpty) qualities = filtered;
          labels = const {
            'master': '超清母带 (Master)',
            'hires': '高解析度无损 (Hi-Res)',
            'flac': '无损 (SQ)',
            '320k': '极高 (HQ)',
            '128k': '标准',
          };
        } else if (isOwnBrand && sourceKey == 'kg') {
          // 酷狗音质栏（高 → 低）：母带 / Hi-Res / 无损 / 高品 / 标准
          // 插件 supportedQualities 里没声明母带，但它的 QUALITY_MAP
          // 有 "master"、relateGoods 里 level>=8 / bitrate>=999 就是母带，
          // 接口实际能取，这里补上并排到最高档。
          if (!qualities.contains('master')) {
            qualities = ['master', ...qualities];
          }
          const order = ['master', 'hires', 'flac', '320k', '128k'];
          final filtered = <String>[];
          for (final q in order) {
            if (qualities.contains(q)) filtered.add(q);
          }
          if (filtered.isNotEmpty) qualities = filtered;
          labels = const {
            'master': '母带',
            'hires': 'Hi-Res',
            'flac': '无损',
            '320k': '高品',
            '128k': '标准',
          };
        } else if (brand.contains('汽水')) {
          // 外部汽水插件（BakaMusic 3.3.5 等，qishui.js）：五档，
          // 与汽水音质页同一套叫法 —— 超清全景声 / 录音室音质 / 无损 /
          // 超高 / 标准（插件内部映射 hi_res/lossless/highest/medium）。
          // 插件另有 192k（higher），汽水音质页不展示，这里也不放。
          const order = ['atmos', 'hires', 'flac', '320k', '128k'];
          final filtered = <String>[];
          for (final q in order) {
            if (qualities.contains(q)) filtered.add(q);
          }
          if (filtered.isNotEmpty) qualities = filtered;
          labels = const {
            'atmos': '超清全景声',
            'hires': '录音室音质',
            'flac': '无损',
            '320k': '超高',
            '128k': '标准',
          };
        } else {
          // 其他平台：按音质高低自动排序（master → hires → flac → 320k → 192k → 128k）
          const rank = <String, int>{
            'atmos_plus': 110, 'atmos': 100, 'master': 95, 'wav': 90,
            'hires': 85, 'flac': 75, '320k': 65, '192k': 55, '128k': 45,
            '64k': 35,
          };
          const names = <String, String>{
            'atmos_plus': '全景声 2.0', 'atmos': '全景声', 'master': '母带',
            'wav': '无损 (WAV)', 'hires': 'Hi-Res', 'flac': '无损',
            '320k': '高品', '192k': '较高', '128k': '标准', '64k': '流畅',
          };
          final sorted = qualities.toList()
            ..sort((a, b) => (rank[b] ?? 0) - (rank[a] ?? 0));
          qualities = sorted;
          labels = {
            for (final q in sorted)
              if (names[q] != null) q: names[q]!,
          };
        }
        if (!_multiSource) {
          _sources.add(
            PluginSource(
              id: sourceKey,
              name: sourceKey == 'bilibili'
                  ? '哔哩哔哩'
                  : (_name.isEmpty ? fallbackName : _name),
              qualities: qualities,
              qualityLabels: labels,
            ),
          );
        }
      } else {
        _sources.add(PluginSource(id: sourceKey, name: fallbackName));
      }

      _sandbox = sandbox;
      _status = PluginStatus.ready;
      _statusMessage = '已就绪';
      // 就绪广播：宿主刷新 UI + 等待者放行，播放页/音质面板立即拿到
      // 插件自己声明的档位，不再需要退出重开。
      _readyCompleter?.complete();
      for (final h in _readyHooks) {
        try {
          h();
        } catch (_) {}
      }
      // 加载成功：留一份本地缓存，下次拉取失败时兜底
      unawaited(_writeCachedCode(code));
    } catch (e) {
      _status = PluginStatus.error;
      _statusMessage = '$e';
      _readyCompleter?.complete();
      if (!identical(pending, _sandbox)) {
        try {
          await pending?.dispose();
        } catch (_) {}
      }
      await _sandbox?.dispose();
      _sandbox = null;
    }
  }

  /// 内置插件代码的本地缓存路径（远程插件才需要）。
  Future<File?> _cacheFile() async {
    final remote = pluginUrl;
    if (remote == null || remote.isEmpty) return null;
    try {
      final dir = await getApplicationSupportDirectory();
      final cacheDir = Directory('${dir.path}/builtin_plugins');
      await cacheDir.create(recursive: true);
      return File('${cacheDir.path}/mf-$sourceKey.js');
    } catch (_) {
      return null;
    }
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

  @override
  Future<List<MusicTrack>> search(
    String sourceId,
    String keyword, {
    int page = 1,
  }) async {
    final sandbox = await _ensureSandbox();
    // 多源插件：sourceId 形如 `custom1:kg`，末端就是平台 key
    final only =
        sourceId.contains(':') ? sourceId.split(':').last.toLowerCase() : '';
    final trackSource = sourceId.isEmpty ? sourceKey : sourceId;
    try {
      List<Map<String, dynamic>> list;
      final cacheKey = '$sourceKey|$keyword|$page';
      final cached = _searchCache[cacheKey];
      if (cached != null &&
          DateTime.now().difference(cached.$1) < _searchCacheTtl) {
        list = cached.$2;
      } else {
        final running = _searchInflight[cacheKey];
        if (running != null) {
          list = await running;
        } else {
          final fut = sandbox
              .callPlugin(
                'search',
                [keyword, page, 'music'],
                // 单次插件 HTTP 请求在 JsSandbox 里已有 8 秒硬超时；搜索再留
                // 2 秒余量即可。以前给 30 秒，接口挂起时整条搜索链会一直转圈，
                // 还会把同时发起的歌单取流一起堵死。
                timeout: const Duration(seconds: 10),
              )
              .then(_extractList);
          _searchInflight[cacheKey] = fut;
          try {
            list = await fut;
            if (_searchCache.length > 12) _searchCache.clear();
            _searchCache[cacheKey] = (DateTime.now(), list);
          } finally {
            _searchInflight.remove(cacheKey);
          }
        }
      }
      var picked = list;
      if (_multiSource && only.isNotEmpty) {
        // 只留这个平台的结果（脚本用 `_rice` 给每条打了来源标记）
        picked = list
            .where((e) => '${e['_rice'] ?? ''}'.trim().toLowerCase() == only)
            .toList();
      }
      return picked
          .map((item) => MusicTrack.fromMusicFree(item, trackSource))
          .where((track) => track.id.isNotEmpty && track.title.isNotEmpty)
          .toList();
    } on JsSandboxException catch (e) {
      throw PluginException('搜索失败：${e.message}');
    }
  }

  List<Map<String, dynamic>> _extractList(dynamic result) {
    dynamic data = result;
    if (result is Map && result['data'] != null) data = result['data'];
    if (data is! List) return const [];
    return data
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
  }

  /// 取流时交给插件的 musicItem。
  ///
  /// **这是「搜索能播、歌单播不了」的根因**：插件的 `getMediaSource` 只从
  /// 它自己返回的 musicItem 里读 `id` 去请求播放地址。搜索结果的
  /// `track.extra` 是插件原始对象，id 齐全，所以能播；而歌单 / 推荐 /
  /// 漫游里的曲目存进本地库再复原时，extra 是 `{}`（`_importQishuiSheet`、
  /// 车机同源搜索、换源构造的曲目都没有 extra），插件收到的 musicItem
  /// 里没有 id → 直接 `return null` → 宿主报「插件未能解析播放地址」。
  /// 这里用 track 自身字段补一份最小可用的 musicItem，id 从 track.id 取
  /// （剥掉 `custom0:` / `sd:` 这类前缀），歌单曲目就能和搜索一样取流。
  Map<String, dynamic> _itemOf(MusicTrack track) {
    final item = <String, dynamic>{...track.extra};
    var rawId = '${item['id'] ?? ''}'.trim();
    if (rawId.isEmpty) {
      var id = track.id.trim();
      if (id.contains(':')) id = id.split(':').last;
      // 歌单 / 榜单里的曲目 id 带平台前缀（tx-002xxx / wy-123），脚本要的是
      // 裸 mid；不剥掉就是「歌单能看不能放」，和搜索曲的 id 形态对不上。
      id = id.replaceFirst(
        RegExp(r'^(?:tx|qq|wy|kg|kw|mg|sd|qs|qishui)[-_:]',
            caseSensitive: false),
        '',
      );
      rawId = id;
      if (rawId.isNotEmpty) item['id'] = rawId;
    }
    // 部分插件按 songmid / hash 取流（QQ / 网易云），一并补齐
    for (final key in const ['songmid', 'hash', 'mid']) {
      if ('${item[key] ?? ''}'.trim().isEmpty && rawId.isNotEmpty) {
        item[key] = rawId;
      }
    }
    if ('${item['platform'] ?? ''}'.trim().isEmpty) {
      item['platform'] = _name.isNotEmpty ? _name : fallbackName;
    }
    // 聚合脚本（米饭音源这类一个脚本多个平台）靠 `_rice` 判断这首歌属于哪个
    // 平台。歌单 / 汽水漫游 / 车机搜索构造的曲目没有 extra，宿主以前只给了
    // 插件名（「米饭音源」），脚本就只能退回第一个平台 → 汽水的歌被记成
    // 在打 QQ音乐取流。这里按 track.source 把平台 key 明确补上。
    final platformKey = _srcKey(track.source);
    if (platformKey.isNotEmpty && '${item['_rice'] ?? ''}'.trim().isEmpty) {
      item['_rice'] = platformKey;
    }
    if ('${item['title'] ?? ''}'.trim().isEmpty) item['title'] = track.title;
    if ('${item['artist'] ?? ''}'.trim().isEmpty) item['artist'] = track.artist;
    if ('${item['album'] ?? ''}'.trim().isEmpty) item['album'] = track.album;
    if ('${item['artwork'] ?? ''}'.trim().isEmpty && (track.cover ?? '').isNotEmpty) {
      item['artwork'] = track.cover;
    }
    if (item['duration'] == null && track.duration != null) {
      item['duration'] = track.duration!.inSeconds;
    }
    return item;
  }

  @override
  Future<String?> resolveUrl(MusicTrack track, String quality) async {
    // 熔断中：立即失败，一秒都不占沙箱（只影响这个平台）。
    final srcKey = _srcKey(track.source);
    final cd = _cooldownUntil[srcKey];
    if (cd != null && DateTime.now().isBefore(cd)) {
      throw PluginException('「$displayName」$srcKey 连续取流失败，已暂时跳过');
    }
    final sandbox = await _ensureSandbox();
    // 多源插件按曲目所属平台取档位，避免拿「汽水」的档位去打 QQ
    final ownSource = _sourceOf(track.source);
    final supported = ownSource != null && ownSource.qualities.isNotEmpty
        ? ownSource.qualities
        : (sources.isEmpty ? const <String>[] : sources.first.qualities);
    // 档位尝试顺序：用户选的档 → 插件支持的其余档。
    // 关键：最多只试 3 档，且单档 9 秒（原来 30 秒 × 全档位串行 = 卡死）。
    // 插件对不支持的档位往往不报错、只是慢吞吞地失败，所以这里先剔掉
    // 明显不支持的档位，少打一次 JS 调用就少等一轮。
    final candidates = <String>[
      quality,
      ...supported.where((q) => q != quality),
    ];
    final tried = <String>{};
    final item = _itemOf(track);
    if ('${item['id'] ?? ''}'.isEmpty) {
      throw PluginException('缺少歌曲 ID，无法取流');
    }

    // 总预算 4s：外层（PluginManager）3s 就会放弃这次取流，如果这里还
    // 慢吞吞地 3 档 × 6s = 18s 跑下去，QuickJS 执行队列会被这一个插件
    // 独占十几秒 —— 期间酷狗 / 网易云 / QQ 的取流全在排队，表现就是
    // 「QQ 一首播失败，别的音源跟着一直转圈」。预算到点立刻收手。
    final deadline = DateTime.now().add(const Duration(seconds: 4));
    // 本轮失败是否「沙箱本身坏了」（超时 / JS 异常）。只有这种才需要重建
    // 运行时；单纯的「这首歌没版权 / 下架」，沙箱是健康的，重建只会让
    // 下一首歌多等一次冷启动，等于用一首坏歌连累所有人。
    var sandboxBroken = false;
    for (final candidate in candidates) {
      if (tried.length >= 3) break;
      if (DateTime.now().isAfter(deadline)) break;
      if (!tried.add(candidate)) continue;
      try {
        final result = await sandbox.callPlugin(
          'getMediaSource',
          [item, candidate],
          timeout: const Duration(milliseconds: 2200),
        );
        final url = _extractUrl(result);
        if (url != null && url.isNotEmpty) {
          lastHeaders = _extractHeaders(result);
          _failStreak.remove(srcKey);
          _lastFailUid.remove(srcKey);
          _cooldownUntil.remove(srcKey);
          return url;
        }
      } on JsSandboxException {
        sandboxBroken = true; // 超时 / JS 抛错：运行时可能卡住了
        // 换下一个音质继续尝试
      }
    }
    // 这一轮全部失败：只有沙箱真的卡住时才标记待重建（脚本有缓存，
    // 重建只要百来毫秒）。插件里若有卡死的 Promise / 递归微任务，
    // 重建是唯一能真正甩掉它的办法，否则下一次取流还会排在它后面。
    if (sandboxBroken) _needReset = true;
    // 熔断只按「不同的歌 + 同一平台」计数：同一首的重试 / 兜底不算新失败，
    // 别的平台也不跟着连坐。
    if (_lastFailUid[srcKey] != track.uid) {
      _lastFailUid[srcKey] = track.uid;
      final f = (_failStreak[srcKey] ?? 0) + 1;
      _failStreak[srcKey] = f;
      if (f >= _failLimit) {
        _cooldownUntil[srcKey] = DateTime.now().add(_cooldown);
        debugPrint('「$displayName」$srcKey 连续 $f 首取流失败，熔断 8 秒');
      }
    }
    throw PluginException('插件未能解析播放地址');
  }

  /// 汽水「音乐视频」条目专用：直接调插件的视频接口 `getMvSource`。
  ///
  /// 为什么不能走 [resolveUrl]：
  ///   `getMediaSource` 在视频条目上只是「顺带」试一次视频分支，拿不到就
  ///   掉进音频接口（`fetchTrackPlaybackData(视频id)` 必然空），再回落到
  ///   「每个音质重试 9 秒」的循环里 —— 我们的 12 秒超时正好把它掐断。
  ///   `getMvSource` 是插件为视频单独开的出口：带 mp4 直链、必备请求头、
  ///   宽高 / 时长，命中率高得多。
  Future<String?> resolveVideoUrl(MusicTrack track) async {
    final sandbox = await _ensureSandbox();
    for (final q in const ['1080p', '720p', '480p']) {
      try {
        final result = await sandbox.callPlugin(
          'getMvSource',
          [_itemOf(track), q],
          timeout: const Duration(seconds: 7),
        );
        final url = _extractUrl(result);
        if (url != null && url.isNotEmpty) {
          lastHeaders = _extractHeaders(result) ?? lastHeaders;
          return url;
        }
      } on JsSandboxException {
        // 插件没实现 getMvSource：直接放弃，交给原生链路
        break;
      } catch (_) {
        break;
      }
    }
    return null;
  }

  /// 从 getMediaSource 的返回值里取请求头（只要 UA / Referer / Origin）。
  Map<String, String>? _extractHeaders(dynamic result) {
    if (result is! Map) return null;
    final raw = result['headers'];
    if (raw is! Map) return null;
    final out = <String, String>{};
    for (final entry in raw.entries) {
      final key = '${entry.key}'.trim().toLowerCase();
      final value = '${entry.value ?? ''}'.trim();
      if (value.isEmpty) continue;
      // Range / Accept-Encoding 交给播放器自己决定，塞进去反而容易出问题
      if (key == 'range' || key == 'accept-encoding') continue;
      out['${entry.key}'] = value;
    }
    return out.isEmpty ? null : out;
  }

  String? _extractUrl(dynamic result) {
    if (result is String) return result;
    if (result is Map) {
      for (final key in ['url', 'data', 'src']) {
        final value = result[key];
        if (value is String && value.isNotEmpty) return value;
      }
    }
    return null;
  }

  /// 直接调用插件的任意导出方法（如 importMusicSheet / getMusicSheetInfo）。
  Future<dynamic> invoke(
    String method,
    List<dynamic> args, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    return (await _ensureSandbox()).callPlugin(method, args, timeout: timeout);
  }

  @override
  Future<String?> lyric(MusicTrack track) async {
    final sandbox = _sandbox;
    if (sandbox == null) return null;
    try {
      final result = await sandbox.callPlugin('getLyric', [_itemOf(track)]);
      if (result is String) return result;
      if (result is Map) {
        final raw = result['rawLrc'] ?? result['lyric'] ?? result['lrc'];
        if (raw is String) return raw;
      }
    } on JsSandboxException {
      return null;
    }
    return null;
  }

  JsSandbox _requireSandbox() {
    final sandbox = _sandbox;
    if (sandbox == null || _status != PluginStatus.ready) {
      throw PluginException('插件未就绪：$_statusMessage');
    }
    return sandbox;
  }

  /// 取沙箱；没就绪就先初始化（合并并发请求）。
  ///
  /// 以前这里是 [_requireSandbox] 直接抛「插件未就绪」，用户切到另一个
  /// 音源后第一次搜索必然失败，只能退出重进等它加载——这就是「老是退出
  /// 软件才识别上插件」。现在改成：没就绪就现场加载，等它好了再搜。
  Future<JsSandbox> _ensureSandbox() async {
    // 上一次取流全部失败：先把旧 runtime 扔掉（不 await dispose ——
    // 它可能正卡在一个永不返回的求值后面，等它就等于再卡一次）。
    if (_needReset) {
      _needReset = false;
      final dead = _sandbox;
      _sandbox = null;
      if (_status == PluginStatus.ready) _status = PluginStatus.loading;
      if (dead != null) {
        unawaited(dead.dispose().catchError((Object _) {}));
      }
    }
    final ready = _sandbox;
    if (ready != null && _status == PluginStatus.ready) return ready;
    try {
      await initialize();
    } catch (_) {}
    final after = _sandbox;
    if (after != null && _status == PluginStatus.ready) return after;
    throw PluginException('插件未就绪：$_statusMessage');
  }

  @override
  Future<void> dispose() async {
    await _sandbox?.dispose();
    _sandbox = null;
    _status = PluginStatus.idle;
    _statusMessage = '已卸载';
  }
}
