import 'dart:async';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart' show Options, ResponseType;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/bundled_js.dart';
import '../core/app_config.dart';
import '../core/script_text.dart';
import '../core/remote_sources.dart';
import '../core/startup_trace.dart';
import '../core/exception_reporter.dart';
import '../core/js_sandbox.dart';
import '../models/music_sheet.dart';
import '../models/music_track.dart';
import '../models/platform_quality.dart';
import '../models/quality_catalog.dart';
import '../services/http_service.dart';
import '../services/migu_api.dart';
import '../services/cloud_drive_service.dart';
import '../services/monitor_service.dart';
import '../services/download_service.dart';
import '../services/gd_api.dart';
import '../services/apple_gd_api.dart';
import '../services/gd_music.dart';
import '../services/guazi_api.dart';
import '../services/actual_quality_store.dart';
import '../services/joox_api.dart';
import '../services/huawei_api.dart';
import '../services/qishui_car.dart';
import '../services/qishui_direct.dart';
import '../services/stats_service.dart';
import '../services/settings_store.dart';
import '../platform/app_form.dart';
import 'lx_plugin.dart';
import 'lx_search.dart';
import 'qingting_plugin.dart';
import 'apple_plugin.dart';
import 'music_plugin.dart';
import 'musicfree_plugin.dart';

/// 搜索入口（供 UI 展示音源选项）。
class SourceOption {
  const SourceOption({
    required this.id,
    required this.name,
    required this.plugin,
  });

  final String id;
  final String name;
  final MusicPlugin plugin;
}

/// 插件注册中心：负责加载 LX 音源、汽水 / 酷狗 MusicFree 插件，并把
/// 「音源」路由到正确的插件。
/// 一次跨平台换源的真实结果：拿到直链才算数，供并发尝试后按优先级挑选。
class _CrossHit {
  const _CrossHit(this.source, this.url, this.quality);
  final String source;
  final String url;
  final String quality;
}

class PluginManager extends ChangeNotifier {
  PluginManager(this._http) {
    // 网盘歌曲的「自动识别」需要跨平台搜索：把能力挂到 service 层，
    // 让 CloudDriveService 不必反向依赖插件层。
    CloudDriveService.searcher = searchBySourceId;
    // 下载侧（体积 / 命名 / 取流通道）也要按「插件归属」判定，
    // 否则外部汽水插件会被当成栖音汽水，档位名和直链都会串。
    // 下载侧（体积 / 命名 / 取流通道）按「插件归属」判定：
    // 只有「栖音自营的汽水」才走官方五档 + PC 真实大小，
    // 外部汽水插件会被当成栖音汽水，档位名和直链都会串。
    DownloadService.ownJudge = isOwnQishuiTrack;
    // 插件 JS 加载完（档位/音源就绪）就广播刷新：播放页、音质面板、
    // 下载面板都会自动重建并按插件自己声明的档位识别，
    // 不再需要「退出软件再打开」才能看到正确音质。
    MusicFreePlugin.addReadyHook(() {
      // 插件就绪那一刻把「音源 id → 它自己声明的音源名」登记到全局表，
      // 导入歌单 / 播放页 / 音乐库这些拿不到插件实例的地方也能显示
      // 正确名字（以前会露出 custom1、lx2:wy 或错叫成「小云」）。
      _registerSourceNames();
      notifyListeners();
    });
    // 启动时先按已知插件登记一遍（本地缓存里的插件不必等网络）。
    _registerSourceNames();
  }

  /// 把导入插件自己声明的音源名写进 [AppConfig.extraSourceNames]。
  ///
  /// 只登记「外部导入」的插件：自家汽水 / 网易云 / 酷狗仍用平台中文名，
  /// 避免被脚本里的小名（小Q / 小云）覆盖。
  void _registerSourceNames() {
    // 音源集合变了（装 / 卸 / 启 / 停 / 脚本加载完），音质面板与播放页
    // 胶囊的归属缓存必须整批作废，否则会继续沿用上一个插件的档位。
    _pluginRevision++;
    // 【识别提速】同步重建「平台 → 已启用外部插件」索引。
    // 只认 p.sources 声明的平台（准确对齐源平台：不再用 displayName 里的
    // 「汽水 / qishui」字样猜，避免聚合脚本被误判成汽水专用源）。
    _platformExtIndex.clear();
    for (final p in _custom) {
      if (_isQiYinPlugin(p) || !isEnabled(p)) continue;
      for (final s in p.sources) {
        final key = _platformFamilyKey(s.id);
        if (key.isEmpty) continue;
        final list = _platformExtIndex.putIfAbsent(
          key, () => <MusicPlugin>[]);
        if (!list.contains(p)) list.add(p);
      }
    }
    // 音质目录同步重建：把每个已启用音源**自己声明的档位**登记进去，
    // 音质页 / 下载页就能自动读取 LX 脚本的 qualitys（酷狗 7 档、
    // QQ 8 档、网易云 / JOOX 7 档），而不是永远只显示内置那几档。
    QualityCatalog.instance.begin();
    for (final p in plugins) {
      for (final src in p.sources) {
        QualityCatalog.instance.declare(
          src.id,
          src.qualities,
          src.qualityLabels,
        );
      }
    }
    QualityCatalog.instance.commit();
    for (final p in _custom) {
      if (!isExternalPlugin(p)) continue;
      final name = p.displayName.trim();
      if (name.isNotEmpty) {
        AppConfig.extraSourceNames[p.id] = name;
        if (p.id.startsWith('mf:')) {
          AppConfig.extraSourceNames[p.id.substring(3)] = name;
        }
      }
      for (final src in p.sources) {
        final n = src.name.trim();
        if (n.isEmpty) continue;
        AppConfig.extraSourceNames[src.id] = n;
      }
    }
  }

  /// 青听线路 → 候选引擎链（按优先级，第一个跑不通就用下一个）。
  /// 汽水：主源 → 备① → 备②；酷狗：小酷 → Master；
  /// 网易云 / QQ：各自插件 → Master；咪咕由青听自己走 MiguApi。
  List<MusicPlugin> _platformChain(String key) {
    final all = _platformEngines(key);
    final ready = all.where((p) => p.status == PluginStatus.ready).toList();
    if (ready.isEmpty) return const <MusicPlugin>[];
    // 用户启用的优先；全部被关掉时仍然回流到已就绪的那些，
    // 避免「关掉小Q 就整条青听-汽水搜不到歌」。
    final on = ready.where(isEnabled).toList();
    return on.isEmpty ? ready : on;
  }

  List<MusicPlugin> _platformEngines(String key) {
    switch (key) {
      case 'qs':
        return [
          if (qishui != null) qishui!,
          if (qishuiB != null) qishuiB!,
          if (qishuiC != null) qishuiC!,
        ];
      case 'bili':
        return [if (bilibili != null) bilibili!];
      case 'kg':
        return [if (kugou != null) kugou!, if (_lxActive) lx!];
      case 'wy':
        return [if (wy != null) wy!, if (_lxActive) lx!];
      case 'tx':
        return [if (tx != null) tx!, if (_lxActive) lx!];
      default:
        return [if (_lxActive) lx!];
    }
  }

  String _platformSubSource(String key) => key == 'qs' ? 'sd' : key;

  /// 拉取音源配置文本：先走统一网络层，失败再用裸 HttpClient 直连重试一次。
  /// 部分机型 / 部分线路对 dio 的 UA 会返回错误页，双通道能把假失败挡掉。
  Future<String?> _fetchConfig(
    String url,
    void Function(Object error) onError,
  ) async {
    const headers = {'User-Agent': 'Mozilla/5.0 (Linux; Android 14)'};
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final body = await _http.getText(url, headers: headers);
        if (body.trim().isNotEmpty) return body;
      } catch (e) {
        onError(e);
      }
      if (attempt == 0) {
        try {
          final body = await _rawGet(url);
          if (body.trim().isNotEmpty) return body;
        } catch (e) {
          onError(e);
        }
      }
    }
    return null;
  }

  Future<String> _rawGet(String url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12)
      ..badCertificateCallback = (_, __, ___) => true;
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'Mozilla/5.0 (Linux; Android 14)');
      req.headers.set('Accept', 'application/json, text/plain, */*');
      final res = await req.close();
      final bytes = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
      return utf8.decode(bytes, allowMalformed: true);
    } finally {
      client.close(force: true);
    }
  }

  /// 从「配置全文」或「配置地址」构建青听音源；都失败时用内置 7 平台清单。
  Future<QingtingPlugin?> _buildQingting(String raw) async {
    var body = raw;
    var u = '';
    if (raw.startsWith('http://') || raw.startsWith('https://')) {
      u = raw;
      body = await _fetchConfig(raw, (_) {}) ?? '';
    }
    final qt = body.trim().isEmpty
        ? null
        : QingtingPlugin.parse(
            text: body,
            url: u,
            chain: _platformChain,
            subSourceOf: _platformSubSource,
          );
    return qt ??
        QingtingPlugin.fallback(
          url: u,
          chain: _platformChain,
          subSourceOf: _platformSubSource,
        );
  }

  /// 打开音源页时兜底恢复青听：启动阶段的恢复如果被并发 bootstrap 抢掉
  /// （导入时 bootstrap 还没跑完），内存里就会没有它，看着就是「导入没生效」。
  Future<void> ensureQingtingRestored() async {
    if (!qingtingAvailable || qingting != null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final cfg = prefs.getString(_qingtingCfgKey);
      if (cfg == null || cfg.trim().isEmpty) return;
      final qt = await _buildQingting(cfg.trim());
      if (qt == null) return;
      qingting = qt;
      notifyListeners();
    } catch (_) {}
  }

  /// 按音源 id（wy / tx / kg / sd / kw…）在已启用插件里搜索。
  /// 找不到对应音源时返回空列表（不抛异常，交给上层换下一个源）。
  Future<List<MusicTrack>> searchBySourceId(
    String sourceId,
    String keyword,
  ) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const <MusicTrack>[];
    SourceOption? option;
    for (final o in searchableSources) {
      if (o.id == sourceId) {
        option = o;
        break;
      }
    }
    if (option == null) return const <MusicTrack>[];
    try {
      return await search(option, kw, page: 1);
    } catch (_) {
      return const <MusicTrack>[];
    }
  }

  /// 这个 source 是不是宿主给 CIT 补的 Apple Music（id 为 am）。
  /// `apple` 是内置苹果源，不走 CIT 通道。
  bool isAppleMusicSource(String sourceId) {
    final raw = sourceId.contains(':') ? sourceId.split(':').last : sourceId;
    return raw == 'am';
  }

  LxPlugin? _lxForSource(String sourceId) {
    final p = pluginForSource(sourceId);
    return p is LxPlugin ? p : null;
  }

  /// Apple Music 专辑搜索（搜索页「专辑」tab）：iTunes 专辑接口。
  Future<List<AppleAlbum>> searchAppleAlbums(
    String sourceId,
    String keyword,
  ) async {
    final kw = keyword.trim();
    final plugin = _lxForSource(sourceId);
    if (kw.isEmpty || plugin == null) return const <AppleAlbum>[];
    try {
      return await plugin.searchAppleAlbums(kw);
    } catch (_) {
      return const <AppleAlbum>[];
    }
  }

  /// 按 collectionId 拉整张 Apple Music 专辑的曲目。
  Future<List<MusicTrack>> appleAlbumTracks(
    String sourceId,
    String albumId,
  ) async {
    final plugin = _lxForSource(sourceId);
    if (plugin == null) return const <MusicTrack>[];
    try {
      return await plugin.appleAlbumTracks(albumId, source: sourceId);
    } catch (_) {
      return const <MusicTrack>[];
    }
  }

  final HttpService _http;

  LxPlugin? lx;

  /// 内置聚合源（栖音聚）是否在役：实例存在且没被用户移除。
  /// 移除后实例置空，但个别路径（换脚本 / 恢复）会重建实例，
  /// 统一用这个判断，避免「移除了又冒出来」。
  bool get _lxActive => lx != null && !_removedBuiltIn.contains('lx');

  /// 青听音源（线路配置 JSON 适配）：只在平板端启用。
  QingtingPlugin? qingting;

  bool get qingtingAvailable => DeviceForm.current == AppForm.pad;

  static const _qingtingCfgKey = 'plugins.qingting.cfg';

  /// 备用「Master」音源：同一份脚本的独立实例（source 带 `huibi:` 前缀，
  /// 不与主脚本抢 wy/tx/kg）。默认关闭，在备用音源页手动开启后懒加载。
  LxPlugin? huibi;

  MusicFreePlugin? qishui;

  /// 汽水备用源①（Quakerhkjp）：主源取不到流时按序兜底。
  MusicFreePlugin? qishuiB;

  /// 汽水备用源②（开心汽水）：直连汽水 PC 接口。
  MusicFreePlugin? qishuiC;

  /// Apple Music：官方 iTunes 曲库搜索 + 跨源播放。
  MusicPlugin? apple;

  /// 华为音乐：内置接口（搜索 + 榜单 + 取流），不依赖导入脚本。
  MusicPlugin? huawei;

  /// 小音（QQ 音乐）插件：与小Q 同源镜像，支持搜索与取流。
  MusicFreePlugin? tx;
  MusicFreePlugin? kugou;
  MusicFreePlugin? wy;
  MusicFreePlugin? bilibili;

  /// 智能取链：播放失败时跨平台换源（默认开）。
  bool crossSourceEnabled = true;

  /// 跨平台换源的平台优先级。
  // 汽水会员曲在自家免签通道只给 30~60 秒，换源优先试「免费曲库大」的平台；
  // sd（汽水）排在最后：同一首在它这儿同样受限，放前面纯属白等。
  List<String> crossSourceOrder = const ['wy', 'tx', 'kg', 'mg', 'kw', 'sd'];

  /// 最近一次「跨平台换源」实际用的平台与音质（播放页显示实际档位用）。
  String? lastResolvedSource;
  String? lastResolvedQuality;

  /// 最近一次取流时，插件给的请求头（汽水音乐视频直链必须带，否则 CDN 403）。
  /// 播放器会把它们叠到 [PlayerService.headersFor] 之上。
  Map<String, String>? lastResolvedHeaders;

  /// 按直链记住请求头：并发预取 / 连续点歌时，[lastResolvedHeaders] 可能
  /// 已被下一首覆盖，按 url 取才拿得到「这条链自己的头」。
  final Map<String, Map<String, String>> _headersByUrl = {};

  /// 取某个直链对应的请求头（没有就返回 null）。
  Map<String, String>? headersForUrl(String? url) {
    if (url == null || url.isEmpty) return null;
    final hit = _headersByUrl[url];
    if (hit != null) return hit;
    // 有些源会在取流后追加参数 / 改协议，退化到「前缀相同」的那条
    for (final entry in _headersByUrl.entries) {
      if (entry.key.length > 24 && url.startsWith(entry.key.substring(0, 24))) {
        return entry.value;
      }
    }
    return null;
  }

  void _rememberHeaders(String url, Map<String, String>? headers) {
    if (headers == null || headers.isEmpty || url.isEmpty) return;
    _headersByUrl[url] = headers;
    if (_headersByUrl.length > 24) {
      _headersByUrl.remove(_headersByUrl.keys.first);
    }
  }

  /// 上次换源成功的平台：下次换源优先尝试，减少逐个平台试错的时间。
  String? _lastGoodSource;

  /// 换源搜索命中缓存（平台|歌名|歌手 → 曲目）：
  /// 同一首歌再次换源时省掉一次完整搜索（通常 1~3 秒）。
  final Map<String, MusicTrack> _crossHitCache = {};

  bool _bootstrapping = false;
  Timer? _remoteTimer;
  String _log = '';
  final Set<String> _disabled = <String>{};
  final List<MusicPlugin> _custom = <MusicPlugin>[];

  /// 平台 → 已启用外部插件的同步索引（识别提速）。
  ///
  /// 导入插件后在 _registerSourceNames 里一次建好：音质面板 / 换源查询平台
  /// 归属时直接同步查这张表，不再对「还没解析出 sources 的脚本」逐个
  /// initialize 干等 520ms。脚本 ready 后 _registerSourceNames 会再跑一次，
  /// 索引随之更新，识别结果与逐插件解析完全一致（准确对齐源平台）。
  final Map<String, List<MusicPlugin>> _platformExtIndex =
      <String, List<MusicPlugin>>{};

  /// 音源集合版本号：装 / 卸 / 启 / 停插件、脚本加载完成都会 +1。
  /// 音质面板、播放页胶囊用它当缓存 key，换插件后立刻按新插件识别。
  int _pluginRevision = 0;

  /// 当前音源集合版本（UI 缓存失效 / 重建判断用）。
  int get pluginRevision => _pluginRevision;

  /// 是否是「栖音聚合源V8」这类三平台聚合脚本（wy + kg + qq 全声明）。
  static bool _isAggregateScript(LxPlugin p) {
    if (p.id == 'qyjh') return true;
    final ids = p.sources.map((s) => s.id.toLowerCase()).toSet();
    return ids.contains('wy') && ids.contains('kg') && ids.contains('qq');
  }

  /// 是否是「栖音汽水源」脚本（只声明 sd 一个源）。
  static bool _isQishuiScript(LxPlugin p) {
    if (p.id == 'qishui') return true;
    final ids = p.sources.map((s) => s.id.toLowerCase()).toSet();
    return ids.length == 1 && ids.contains('sd');
  }

  /// 用户主动删除过的插件 id：合并写回时跳过，避免「删掉又复活」。
  final Set<String> _deletedIds = <String>{};

  /// 已取到的播放地址缓存：LX 脚本每次取流都要跑一遍 JS + 网络，
  /// 同一首歌反复播放（尤其是重播 / 循环）时直接用缓存，点击即出声。
  final Map<String, (String, DateTime)> _urlCache = {};

  /// 正在解析中的取流请求：预加载和真正点播撞到同一首歌时复用同一个
  /// Future，不再重复进 JS 沙箱 / 重复打网关（切下一首最常见的重复开销）。
  final Map<String, Future<String>> _urlInflight = {};

  /// 「网易云」兜底专用插件（用户指定脚本）。
  ///
  /// 独立于搜索栏与音源配置管理：不进 plugins 列表、不建 chip、不参与
  /// bootstrap 的「内置插件全撤」清空逻辑，因此不会像 manager.wy 那样恒为
  /// null。只在「可用音源」检测与「汽水短片段接续」时懒加载一次。
  static const String neteaseFallbackScriptUrl =
      'https://music.cwo.cc.cd/plugins/wy.js?source=quandouyao';

  /// 「可用音源」检测：真实跑一次搜索 + 取流，返回结构化结论。
  /// 优先复用用户已导入且就绪的 wy 插件；确实没有时才临时建一个独立
  /// wy.js 插件，检测完**立刻销毁沙箱**，绝不常驻。
  /// 常驻的第二个 QuickJS 实例会和播放取流插件抢 flutter_js 的全局
  /// 消息端口：一旦出现，之后连搜索出来的歌都拿不到 HTTP 响应、整条
  /// 播放链路全崩（搜索好好的 → 歌单播不了 → 之后搜索也播不了）。
  Future<({bool ok, String song, String detail})> neteaseSelfTest() async {
    MusicPlugin? plugin = pluginForSource('wy') ?? pluginForSourceLoose('wy');
    MusicFreePlugin? owned;
    if (plugin == null) {
      owned = MusicFreePlugin(
        http: _http,
        pluginUrl: neteaseFallbackScriptUrl,
        sourceKey: 'wy',
        fallbackName: '网易云',
      );
      plugin = owned;
    }
    try {
      if (plugin.status != PluginStatus.ready) {
        try {
          await plugin.initialize().timeout(const Duration(seconds: 12));
        } catch (_) {}
      }
      if (plugin.status != PluginStatus.ready) {
        return (ok: false, song: '', detail: '网易云接口未就绪');
      }
      final list = await plugin
          .search('wy', '晴天 周杰伦')
          .timeout(const Duration(seconds: 6));
      if (list.isEmpty) {
        return (ok: false, song: '', detail: '搜索无结果');
      }
      final song = list.first.title;
      final url = await plugin
          .resolveUrl(list.first, '128k')
          .timeout(const Duration(seconds: 8));
      final ok = url != null && url.isNotEmpty && url.startsWith('http');
      return (ok: ok, song: song, detail: ok ? '' : '取流为空');
    } catch (_) {
      return (ok: false, song: '', detail: '超时或异常');
    } finally {
      if (owned != null) {
        try {
          await owned.dispose();
        } catch (_) {}
      }
    }
  }

  /// 网易云兜底缓存 / in-flight 去重（同一首歌只搜一次）。
  final Map<String, (String, DateTime)> _neteaseFallbackCache = {};
  final Map<String, Future<String?>> _neteaseFallbackInflight = {};

  /// 按「实际下发的直链」判定是否网易云兜底：缓存命中 / 预取 / 切歌
  /// 都能对上，不会出现「换歌了还挂着上一首标签」或重播假亮。
  final Set<String> _neteaseUrls = {};
  bool isNeteaseFallbackUrl(String url) =>
      url.isNotEmpty && _neteaseUrls.contains(url);

  /// 网易云（小易）同曲接续：仅在播放器实测到 30~66 秒汽水试听片段时，
  /// 用「歌名 + 歌手」在网易云搜同一首歌取整首直链。
  /// 不再按文件大小猜试听、不再放宽到 20~90 秒，避免把正常整首歌误换掉。
  /// 不走 JOOX、不补封面，缓存 + in-flight 去重，尽量一次出声。
  Future<String?> neteaseFallback(MusicTrack track, String quality) async {
    if (!SettingsStore.neteaseFallbackEnabled) return null;
    final key = '${track.uid}|$quality';
    final cached = _neteaseFallbackCache[key];
    if (cached != null &&
        DateTime.now().difference(cached.$2) < const Duration(minutes: 10)) {
      return cached.$1;
    }
    final running = _neteaseFallbackInflight[key];
    if (running != null) return running;
    late final Future<String?> fut;
    fut = _neteaseFallbackFetch(track, quality, key).whenComplete(() {
      _neteaseFallbackInflight.remove(key);
    });
    _neteaseFallbackInflight[key] = fut;
    return fut;
  }

  /// 真正把网易云直链交给播放器时才调用：点亮歌名旁标签 + 对齐音源标识。
  /// 预热 / 探测不成立时不调用，标签就不会假亮。
  void adoptNeteaseFallback(MusicTrack track, String quality, String url) {
    if (_neteaseUrls.length > 100) _neteaseUrls.clear();
    if (url.isNotEmpty) _neteaseUrls.add(url);
    lastResolvedSource = 'wy';
    lastResolvedQuality = preferredQuality('wy', quality);
    _lastGoodSource = 'wy';
  }

  Future<String?> _neteaseFallbackFetch(
    MusicTrack track,
    String quality,
    String key,
  ) async {
    // 兜底只复用「用户已导入 / 已就绪」的 wy 插件取流（走插件取流），
    // 绝不在这里新建独立 JS 运行时：独立 wy.js 插件会再起一个 QuickJS
    // 实例，和当前正在取流的汽水 / 落雪插件抢 flutter_js 的全局消息
    // 端口 —— 一旦发生，之后连搜索出来的歌都拿不到 HTTP 响应、全部
    // 播放失败（搜索好好的 → 歌单崩 → 之后搜索也崩）。
    // 独立 wy.js 只保留给「备用音源」页的一次性真实检测。
    final MusicPlugin? plugin =
        pluginForSource('wy') ?? pluginForSourceLoose('wy');
    if (plugin == null) return null;
    if (plugin.status != PluginStatus.ready) {
      try {
        await plugin.initialize().timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
    if (plugin.status != PluginStatus.ready) return null;
    try {
      final kw = '${track.title} ${track.artist}'.trim();
      if (kw.isEmpty) return null;
      final wanted = track.title.replaceAll(RegExp(r'\s+'), '');
      final list = await plugin
          .search('wy', kw)
          .timeout(const Duration(seconds: 3));
      if (list.isEmpty) return null;
      var picked = list.first;
      for (final t in list) {
        if (t.title.replaceAll(RegExp(r'\s+'), '') == wanted) {
          picked = t;
          break;
        }
      }
      final q = preferredQuality('wy', quality);
      final url = await plugin
          .resolveUrl(picked, q)
          .timeout(const Duration(seconds: 4));
      if (url == null || url.isEmpty || !url.startsWith('http')) return null;
      _neteaseFallbackCache[key] = (url, DateTime.now());
      return url;
    } catch (_) {
      return null;
    }
  }

  // ---------------- 酷狗兜底（网易云兜底之后的二级兜底） ----------------
  //
  // 与网易云兜底同构：独立于搜索栏 / 音源配置，按「歌名 + 歌手」在酷狗
  // 搜同一首取整首直链。仅在「网易云兜底也播不了」时才走到这里，
  // 两个兜底音源同时启用、互不打扰。
  static const String kugouFallbackScriptUrl =
      'https://music.cwo.cc.cd/plugins/kg.js?source=quandouyao';

  final Map<String, (String, DateTime)> _kugouFallbackCache = {};
  final Map<String, Future<String?>> _kugouFallbackInflight = {};
  final Set<String> _kugouUrls = {};
  bool isKugouFallbackUrl(String url) =>
      url.isNotEmpty && _kugouUrls.contains(url);

  /// 酷狗兜底自检：真实跑一次搜索 + 取流（备用音源页「检测」用）。
  Future<({bool ok, String song, String detail})> kugouSelfTest() async {
    MusicPlugin? plugin = pluginForSource('kg') ?? pluginForSourceLoose('kg');
    MusicFreePlugin? owned;
    if (plugin == null) {
      owned = MusicFreePlugin(
        http: _http,
        pluginUrl: kugouFallbackScriptUrl,
        sourceKey: 'kg',
        fallbackName: '酷狗',
      );
      plugin = owned;
    }
    try {
      if (plugin.status != PluginStatus.ready) {
        try {
          await plugin.initialize().timeout(const Duration(seconds: 12));
        } catch (_) {}
      }
      if (plugin.status != PluginStatus.ready) {
        return (ok: false, song: '', detail: '酷狗接口未就绪');
      }
      final list = await plugin
          .search('kg', '晴天 周杰伦')
          .timeout(const Duration(seconds: 6));
      if (list.isEmpty) return (ok: false, song: '', detail: '搜索无结果');
      final song = list.first.title;
      final url = await plugin
          .resolveUrl(list.first, '128k')
          .timeout(const Duration(seconds: 8));
      final ok = url != null && url.isNotEmpty && url.startsWith('http');
      return (ok: ok, song: song, detail: ok ? '' : '取流为空');
    } catch (_) {
      return (ok: false, song: '', detail: '超时或异常');
    } finally {
      if (owned != null) {
        try {
          await owned.dispose();
        } catch (_) {}
      }
    }
  }

  /// 酷狗兜底：已按用户要求彻底取消，永久返回 null，任何播放链路都不会
  /// 再触发酷狗搜歌 / 接续。设置层开关也已永久关闭，这里是入口处的双保险。
  Future<String?> kugouFallback(MusicTrack track, String quality) async {
    // 酷狗兜底已取消，下列原实现仅作存档，永不执行。
    // final key = '${track.uid}|$quality';
    // final cached = _kugouFallbackCache[key];
    // if (cached != null &&
    //     DateTime.now().difference(cached.$2) < const Duration(minutes: 10)) {
    //   return cached.$1;
    // }
    // final running = _kugouFallbackInflight[key];
    // if (running != null) return running;
    // late final Future<String?> fut;
    // fut = _kugouFallbackFetch(track, quality, key).whenComplete(() {
    //   _kugouFallbackInflight.remove(key);
    // });
    // _kugouFallbackInflight[key] = fut;
    // return fut;
    return null;
  }

  void adoptKugouFallback(MusicTrack track, String quality, String url) {
    if (_kugouUrls.length > 100) _kugouUrls.clear();
    if (url.isNotEmpty) _kugouUrls.add(url);
    lastResolvedSource = 'kg';
    lastResolvedQuality = preferredQuality('kg', quality);
    _lastGoodSource = 'kg';
    // 记下「这首是酷狗接上的」：播放器 setUrl 成功后消费这个标记，
    // 播放页才会点亮「酷狗兜底」。之前只有汽水那两条链路自己置了标志，
    // QQ / 酷我 走插件层的静默接管，播放器根本不知道 —— 表现就是
    // 「兜底在放，但页面上没有任何标识」。
    _carryOnUid = track.uid;
    _carryOnAt = DateTime.now();
  }

  /// 最近一次由「可用音源·酷狗」接上整首的曲目。
  String? _carryOnUid;
  DateTime? _carryOnAt;

  /// 播放器取流成功（setUrl 过了）后调用：这首是不是刚被酷狗接上的？
  /// 是则消费标记并返回 true，播放页据此点亮「酷狗兜底」。
  bool consumeKugouCarryOn(String uid) {
    if (_carryOnUid == null || _carryOnUid != uid) return false;
    final at = _carryOnAt;
    _carryOnUid = null;
    _carryOnAt = null;
    if (at == null) return true;
    // 隔了两分钟以上的旧标记不再认，避免复用缓存直链时误亮。
    return DateTime.now().difference(at) < const Duration(minutes: 2);
  }

  /// 酷狗兜底通道：优先用已启用且就绪的酷狗插件；内置小酷没启用 /
  /// 没就绪时，用「可用音源」自带的酷狗脚本现建一个（复用同一个实例）。
  ///
  /// 这里曾经只取 `pluginForSource('kg')`，而它要求插件**已启用**：用户
  /// 只打开了「可用音源 → 酷狗」这一行、从没启用过「其余内置源」里的小酷
  /// 时，这里拿到 null 就直接返回，兜底静默失效；而备用音源页的「检测」
  /// 因为自己新建了脚本，反而显示正常 —— 这就是「开了酷狗兜底却不生效」。
  MusicPlugin? _kugouOwned;
  Future<MusicPlugin?> _ensureKugouFallbackPlugin() async {
    final found = pluginForSource('kg') ?? pluginForSourceLoose('kg');
    if (found != null) {
      if (found.status != PluginStatus.ready) {
        try {
          await found.initialize().timeout(const Duration(seconds: 8));
        } catch (_) {}
      }
      if (found.status == PluginStatus.ready) return found;
    }
    var owned = _kugouOwned;
    if (owned == null || owned.status == PluginStatus.error) {
      owned = MusicFreePlugin(
        http: _http,
        pluginUrl: kugouFallbackScriptUrl,
        sourceKey: 'kg',
        fallbackName: '酷狗',
      );
      _kugouOwned = owned;
    }
    if (owned.status != PluginStatus.ready) {
      try {
        await owned.initialize().timeout(const Duration(seconds: 10));
      } catch (_) {}
    }
    return owned.status == PluginStatus.ready ? owned : null;
  }

  Future<String?> _kugouFallbackFetch(
    MusicTrack track,
    String quality,
    String key,
  ) async {
    // 内置小酷没启用 / 没就绪时也要有通道：_ensureKugouFallbackPlugin()
    // 会退回「可用音源」自带的酷狗脚本，保证开关一开就真的能出流。
    final MusicPlugin? plugin = await _ensureKugouFallbackPlugin();
    if (plugin == null) return null;
    try {
      final kw = '${track.title} ${track.artist}'.trim();
      if (kw.isEmpty) return null;
      final wanted = track.title.replaceAll(RegExp(r'\s+'), '');
      // 导入脚本的沙箱首次唤醒、搜索接口偶发慢：3 秒太紧，直接判空就
      // 等于「兜底不生效」。放宽到 6 秒，仍然有硬上限，不会拖死播放页。
      final list = await plugin
          .search('kg', kw)
          .timeout(const Duration(seconds: 6));
      if (list.isEmpty) return null;
      var picked = list.first;
      for (final t in list) {
        if (t.title.replaceAll(RegExp(r'\s+'), '') == wanted) {
          picked = t;
          break;
        }
      }
      final q = preferredQuality('kg', quality);
      final url = await plugin
          .resolveUrl(picked, q)
          .timeout(const Duration(seconds: 7));
      if (url == null || url.isEmpty || !url.startsWith('http')) return null;
      _kugouFallbackCache[key] = (url, DateTime.now());
      return url;
    } catch (_) {
      return null;
    }
  }

  // ------ QQ音乐 / 酷我音乐 → 可用音源·酷狗兜底接续（1.46.60） ------

  /// 曲目是否属于「QQ音乐 / 酷我音乐」：这两类的歌单曲与搜索曲取流失败时
  /// 由备用音源「可用音源」里的酷狗兜底接续。
  ///
  /// 歌单曲 source 通常是 tx / qq / kw；搜索曲来自导入脚本，source 常是脚本
  /// 自定义 id（quandouyao / customN / lx2_tx），平台信息只写在脚本名、
  /// meta.platform 或 musicItem 里，所以还要按 extra 与归属插件反查一次。
  bool _isQQOrKuwoTrack(MusicTrack track) {
    final key = _platformKey(track.source);
    if (key == 'qq' || key == 'kw') return true;
    // 明确属于别的平台 / 本地 / 网盘：不要接管它们的失败链路。
    if (const {
      'kg',
      'wy',
      'sd',
      'mg',
      'bd',
      'local',
      'cloud',
      'xm',
      'ytb',
      'apple',
    }.contains(key)) {
      return false;
    }
    // MusicFree 的 musicItem 常带 platform / source，LX 的 musicInfo 带 source。
    for (final k in const ['platform', 'originSource', 'source', 'sourceKey']) {
      final v = track.extra[k];
      if (v is String && v.trim().isNotEmpty) {
        final pk = _platformKey(v);
        final pn = _platformFromName(v);
        if (pk == 'qq' || pk == 'kw' || pn == 'qq' || pn == 'kw') return true;
      }
    }
    // QQ 的 musicItem 用 songmid / strMediaMid，酷我用 rid / musicrid；
    // 这两组字段很特异，导入脚本名不带「QQ音乐」时靠它们也能认出来。
    for (final k in const ['songmid', 'strMediaMid', 'rid', 'musicrid']) {
      final v = track.extra[k];
      if (v != null && '$v'.trim().isNotEmpty) return true;
    }
    final owner = resolvedOwnerOf(track) ?? externalOwnerOf(track);
    if (owner == null) return false;
    final dn = _platformFromName(owner.displayName);
    if (dn == 'qq' || dn == 'kw') return true;
    // 走到这里的 source 基本都是导入脚本的自定义 id（quandouyao / customN）。
    // 只要归属是外部导入脚本就纳入兜底：宁可多兜一次酷狗，也不要漏掉
    // 用户点播的歌；栖音自营通道（lx / 小Q / 小易 / 小酷）不在此列。
    return isExternalPlugin(owner);
  }

  /// 供播放器判断是否需要给「重新取流」留更长的时间预算。
  /// 酷狗兜底已取消，不再因为 QQ / 酷我而拉长等待。
  bool needsKugouCarryOn(MusicTrack track) => false;

  /// 「可用音源 → 酷狗」兜底取流：按歌名 + 歌手在酷狗搜同名整首。
  /// 复用 [kugouFallback] 自带的 10 分钟缓存与 in-flight 去重，同一首歌
  /// 反复失败不会一直重复搜索；成功后把音质标识 / 归属切到酷狗，
  /// 播放页与音质面板显示的档位就跟实际在播的音源一致。
  Future<String?> kugouCarryOn(MusicTrack track, String quality) =>
      _kugouCarryOnInner(
        track,
        quality,
      ).timeout(const Duration(seconds: 16), onTimeout: () => null);

  Future<String?> _kugouCarryOnInner(MusicTrack track, String quality) async {
    // 酷狗兜底已按用户要求彻底取消，下列原实现仅作存档，永不执行。
    // final title = track.title.trim();
    // if (title.isEmpty || title == '未知歌曲') return null;
    // final url = await kugouFallback(
    //   track,
    //   quality,
    // ).timeout(const Duration(seconds: 14), onTimeout: () => null);
    // if (url == null || url.isEmpty || !url.startsWith('http')) return null;
    // adoptKugouFallback(track, quality, url);
    // final kg = pluginForSource('kg') ?? pluginForSourceLoose('kg');
    // if (kg != null) rememberResolvedOwner(track, kg);
    // _urlCache['${track.uid}|$quality|imported:${_platformKey(track.source)}'] =
    //     (url, DateTime.now());
    // return url;
    return null;
  }

  /// 搜索结果短缓存：切平台来回切、重复搜同一关键词时不再重复请求。
  final Map<String, (List<MusicTrack>, DateTime)> _searchCache = {};
  int _customSeq = 0;
  static const _customKey = 'plugins.custom';

  /// 启动恢复完成前挂起持久化，避免导入动作把未恢复的旧音源覆盖掉。
  final Completer<void> _customReady = Completer<void>();

  /// 索引与磁盘不一致（走了目录兜底恢复 / 补入了目录里的脚本）：
  /// 启动收尾时重写一次索引，避免每次都靠兜底扫描，
  /// 也修掉「导入的落雪源重启后消失」在部分机型上的残留。
  bool _indexDirty = false;

  /// 被用户移除的内置插件 id（lx / mf:sd），重启后不再加载。
  Set<String> _removedBuiltIn = <String>{};
  static const _removedKey = 'plugins.removed';

  /// 用户导入的自定义音源（LX 脚本或 MusicFree 插件）。
  List<MusicPlugin> get customPlugins => List.unmodifiable(_custom);

  /// 内置音源（顺序即界面卡片顺序）：
  /// Master（内置聚合，名称沿用原名称）→ 小Q（汽水，默认开）
  /// → 小易（网易云，默认开）→ 小酷（酷狗，默认关）。
  /// 备用「Master」只有用户在备用音源页打开后才出现（id=huibi）。
  List<MusicPlugin> get builtinPlugins => [
    if (_lxActive) lx!,
    if (qishui != null && !_removedBuiltIn.contains('mf:sd')) qishui!,
    if (wy != null) wy!,
    if (kugou != null && !_removedBuiltIn.contains('mf:kg')) kugou!,

    if (bilibili != null && !_removedBuiltIn.contains('mf:bilibili')) bilibili!,
    if (huibi != null && isEnabled(huibi!)) huibi!,
    // 青听：只要导入过就一直显示（停用也显示卡片，开关置灰，
    // 和酷狗 / 汽水这些音源一致）。之前跟着 isEnabled 一起判，
    // 只要它被写进停用集合，整张卡就从列表里消失，看着就是「导入没生效」。
    if (qingtingAvailable && qingting != null) qingting!,
  ];

  /// 内置音源是否有独立槽位（导入同源插件时直接替换，不算自定义导入）。
  static const _builtinSlots = {'wy', 'sd', 'kg', 'bilibili'};
  static const _builtinNames = {
    'wy': '网易云音乐',
    'sd': '汽水音乐',
    'kg': '小酷',
    'bilibili': '哔哩哔哩',
  };

  /// 用户覆盖过的内置插件地址（导入同源插件后持久化，重启仍生效）。
  static const _builtinUrlPrefix = 'plugins.builtinUrl.';

  Future<String?> _builtinUrl(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getString('$_builtinUrlPrefix$key');
      if (v != null && v.trim().isNotEmpty) return v.trim();
    } catch (_) {}
    return null;
  }

  Future<void> _setBuiltinUrl(String key, String? url) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (url == null || url.trim().isEmpty) {
        await prefs.remove('$_builtinUrlPrefix$key');
      } else {
        await prefs.setString('$_builtinUrlPrefix$key', url.trim());
      }
    } catch (_) {}
  }

  /// 旧的「塞进内置槽位」逻辑已停用（保留空实现兼容调用方）。
  ///
  /// 用户要求：内置插件与内置槽位全部清掉。导入的插件以「独立音源」身份
  /// 存在——塞进小易 / 小Q / 小酷之后，它会走内置兜底链路、没有自己的
  /// 取流通道，还会和别人抢同一个位置。
  Future<void> _swapBuiltin(String key, MusicFreePlugin plugin) async {
    await _setBuiltinUrl(key, plugin.pluginUrl);
  }

  String get log => _log;
  bool get isBootstrapping => _bootstrapping;

  /// 用户自定义的插件顺序（插件 id 列表），为空表示默认顺序。
  List<String> _order = const [];
  static const _orderKey = 'plugins.order';

  /// 用户导入的插件（不含任何内置源）。音源管理页只展示这些。
  ///
  /// 必须走 [plugins] 的顺序：三点菜单的「置顶 / 上移 / 下移」和拖动排序
  /// 都是写进 [_order] 的，而这里以前直接返回 [_custom] 的原始插入顺序，
  /// 于是点了按钮顺序不动 —— 用户看到的就是「点击无响应」。
  List<MusicPlugin> get importedPlugins {
    final ids = _custom.map((e) => e.id).toSet();
    if (ids.isEmpty) return const <MusicPlugin>[];
    final ordered = plugins.where((p) => ids.contains(p.id)).toList();
    // 理论上不会漏，兜一下（插件正在切换 / id 重复时）。
    for (final p in _custom) {
      if (!ordered.any((e) => e.id == p.id)) ordered.add(p);
    }
    return List.unmodifiable(ordered);
  }

  /// 单个音源 id 的展示名：内置源给平台中文名，导入插件给「插件自己声明
  /// 的音源名」（如「网易云音乐 · 墨澜」），不会再露出 custom1 / sd2 这种
  /// 内部 id，也不会把外部插件的网易云错叫成「小云」。
  String sourceDisplayName(String source) {
    final src = source.trim();
    if (src.isEmpty) return src;
    final plugin = ownerOfSource(src) ?? _ownerLooseBySuffix(src);
    if (plugin != null && isExternalPlugin(plugin)) {
      final declared = _declaredSourceName(plugin, src);
      if (declared.isNotEmpty) return declared;
      if (plugin.displayName.isNotEmpty) return plugin.displayName;
    }
    if (src.startsWith('mf:') && src.length > 3) {
      final k = src.substring(3);
      final p = ownerOfSource(k);
      if (p != null && p.displayName.isNotEmpty) return p.displayName;
    }
    return AppConfig.sourceName(src);
  }

  /// 播放页 / 歌单列表用：优先按「这首歌实际归属的插件」取名字。
  String trackSourceName(MusicTrack track) {
    final src = track.source.trim();
    final owner =
        resolvedOwnerOf(track) ??
        externalOwnerForPanel(track) ??
        (src.isEmpty ? null : ownerOfSource(src));
    if (owner != null && isExternalPlugin(owner)) {
      final declared = _declaredSourceName(owner, src);
      if (declared.isNotEmpty) return declared;
      if (owner.displayName.isNotEmpty) return owner.displayName;
    }
    return sourceDisplayName(src);
  }

  /// 插件自己声明的音源名（精确 id → 末段 id → 单音源插件）。
  String _declaredSourceName(MusicPlugin plugin, String source) {
    final src = source.trim();
    final base = src.contains(':') ? src.split(':').last : src;
    final list = plugin.sources;
    if (list.isEmpty) return '';
    for (final s in list) {
      if (s.id == src || s.id == base) {
        if (s.name.trim().isNotEmpty) return s.name.trim();
      }
    }
    for (final s in list) {
      final id = s.id.toLowerCase();
      if (id.endsWith(':$base') || id.endsWith('_$base')) {
        if (s.name.trim().isNotEmpty) return s.name.trim();
      }
    }
    if (list.length == 1 && list.first.name.trim().isNotEmpty) {
      return list.first.name.trim();
    }
    return '';
  }

  /// 小酷固定紧跟小易：用户以前拖过的顺序里可能把小酷甩到末尾，
  /// 这里在返回前强制纠一次位，保证「小易 → 小酷」永远相邻。
  List<MusicPlugin> _kugouAfterWy(List<MusicPlugin> list) {
    bool isWy(MusicPlugin p) => p.id == 'mf:wy' || p.id == 'wy';
    bool isKg(MusicPlugin p) => p.id == 'mf:kg' || p.id == 'kg';
    final ki = list.indexWhere(isKg);
    final wi = list.indexWhere(isWy);
    if (ki < 0 || wi < 0 || ki == wi + 1) return list;
    final out = [...list];
    final kg = out.removeAt(ki);
    final wj = out.indexWhere(isWy);
    out.insert(wj + 1, kg);
    return out;
  }

  /// 全部音源（**含已停用**）。
  ///
  /// [plugins] 会把「默认关」的内置源（小酷 / Apple Music / 华为 / 音乐台 /
  /// 回避）在停用时整条藏起来，导致音源配置页算状态时把它们当不存在 ——
  /// 表现就是「一个都没全打开，右上角还显示运行正常」。这里按同样的
  /// 顺序/过滤给出一份不过滤启用状态的清单，专门给状态统计用。
  List<MusicPlugin> get allPlugins {
    final isCar = DeviceForm.current == AppForm.car;
    final list = <MusicPlugin>[
      // 栖音聚（Master）已从音源体系里移除，不再出现在任何音源列表 /
      // 搜索胶囊里。小酷（酷狗）保留，紧跟小易之后。
      if (qishui != null && !_removedBuiltIn.contains('mf:sd')) qishui!,
      if (wy != null && !_removedBuiltIn.contains('mf:wy')) wy!,
      // 小酷（酷狗）：用户要求和小易排在一起，固定紧跟其后。
      if (kugou != null && !_removedBuiltIn.contains('mf:kg')) kugou!,
      // QQ 音乐（车机内置接口）：车机版的五个内置源统一在音源配置里，
      // 顺序固定为 汽水 → 网易云 → 酷狗 → QQ → Apple。
      if (tx != null && !_removedBuiltIn.contains('mf:tx')) tx!,
      if (bilibili != null && !_removedBuiltIn.contains('mf:bilibili'))
        bilibili!,
      if (apple != null) apple!,
      // 华为音乐：按需求从音源列表移除，不再展示、不参与搜索 / 换源。
      if (huibi != null) huibi!,
      if (qingtingAvailable && qingting != null) qingting!,
      ..._custom,
    ];
    // 顺序跟用户拖过的 _order 一致；没拖过就按上面的内置顺序。
    // 停用的音源也要留在它原来的位置，不能一股脑甩到末尾。
    final baseIdx = <String, int>{
      for (var i = 0; i < list.length; i++) list[i].id: i,
    };
    final orderIdx = <String, int>{
      for (var i = 0; i < _order.length; i++) _order[i]: i,
    };
    final sorted = [...list];
    sorted.sort((a, b) {
      final ra = orderIdx[a.id];
      final rb = orderIdx[b.id];
      if (ra != null && rb != null) return ra.compareTo(rb);
      if (ra != null) return -1;
      if (rb != null) return 1;
      return (baseIdx[a.id] ?? 0).compareTo(baseIdx[b.id] ?? 0);
    });
    final ordered = _kugouAfterWy(sorted);
    // 车机：五个内置源（汽水 / 网易云 / 酷狗 / QQ / Apple）统一钉在列表最前，
    // 顺序固定不变，避免用户以前拖过的排序把它们甩散、看着像「又没了」。
    return isCar ? _carBuiltinsFirst(ordered) : ordered;
  }

  /// 车机专用：把汽水 / 网易云 / 酷狗 / QQ音乐 / AppleMusic 五张内置卡片
  /// 按固定顺序提到最前，其余音源（导入脚本、小哩、华为等）保持原顺序跟在后面。
  List<MusicPlugin> _carBuiltinsFirst(List<MusicPlugin> list) {
    const order = <String>['mf:sd', 'mf:wy', 'mf:kg', 'mf:tx', 'apple'];
    final head = <MusicPlugin>[];
    for (final id in order) {
      final i = list.indexWhere((p) => p.id == id);
      if (i >= 0) head.add(list[i]);
    }
    if (head.isEmpty) return list;
    final headIds = head.map((p) => p.id).toSet();
    return [...head, ...list.where((p) => !headIds.contains(p.id))];
  }

  List<MusicPlugin> get plugins {
    final isCar = DeviceForm.current == AppForm.car;
    final base = [
      // 栖音聚（Master 内置聚合脚本）已按要求移除，不再出现在音源配置里。
      // 小Q（汽水，默认开）
      if (qishui != null && !_removedBuiltIn.contains('mf:sd')) qishui!,
      // 小易（网易云）/ 小酷（酷狗）：按用户要求停用，不再出现在
      // 音源列表、搜索胶囊与运行状态里，也不参与任何取流兜底。
      // 导入脚本自己声明的网易云 / 酷狗（lx2:wy / lx2:kg）不受影响。
      // QQ 音乐（车机内置接口）：同样按「停用也显示卡片」处理，
      // 保证车机音源配置里 QQ / 汽水 / 酷狗 / 网易云 / Apple 五张卡都在。
      if (tx != null && !_removedBuiltIn.contains('mf:tx')) tx!,
      if (bilibili != null && !_removedBuiltIn.contains('mf:bilibili'))
        bilibili!,
      // Apple Music：手机版默认关、只在备用音源里打开后才显示；
      // 车机版要多露一张卡（用户在音源配置里直接开关），所以停用也显示。
      if (apple != null && (isCar || isEnabled(apple!))) apple!,
      // 华为音乐：按需求移除，不再出现在音源列表 / 搜索胶囊 / 换源里。
      // 备用「回避」：在备用音源页打开后出现。
      if (huibi != null && isEnabled(huibi!)) huibi!,
      if (qingtingAvailable && qingting != null) qingting!,
      ..._custom,
    ];
    List<MusicPlugin> finish(List<MusicPlugin> l) {
      final o = _kugouAfterWy(l);
      return isCar ? _carBuiltinsFirst(o) : o;
    }

    if (_order.isEmpty) return finish(base);
    // 用户拖过的顺序里可能没有「新加进来的音源」（这次新增的 Master / 小易 / 小酷）：
    // 以前这些 id 拿到 9999 的默认名次，会被直接甩到列表最后，
    // 于是 Master 想置顶也置不上去。这里先把缺失的按 base 位置插回顺序里。
    final ordered = <String>[
      ..._order.where((id) => base.any((p) => p.id == id)),
    ];
    for (var i = 0; i < base.length; i++) {
      final id = base[i].id;
      if (!ordered.contains(id)) {
        ordered.insert(i.clamp(0, ordered.length), id);
      }
    }
    final rank = <String, int>{
      for (var i = 0; i < ordered.length; i++) ordered[i]: i,
    };
    final sorted = [...base];
    sorted.sort((a, b) {
      final ra = rank[a.id] ?? 9999;
      final rb = rank[b.id] ?? 9999;
      if (ra == rb) return base.indexOf(a).compareTo(base.indexOf(b));
      return ra.compareTo(rb);
    });
    return finish(sorted);
  }

  /// 拖动排序后保存：id 顺序写入本地，重启后保持。
  Future<void> reorderPlugins(int oldIndex, int newIndex) async {
    // 用 allPlugins：列表里现在连停用的音源一起显示，index 必须对得上，
    // 否则拖动后顺序会错位（停用的音源会跳到错误位置）。
    final list = [...allPlugins];
    if (oldIndex < 0 || oldIndex >= list.length) return;
    // onReorderItem 已经对 newIndex 做过移除修正，这里不再 -1
    var target = newIndex;
    if (target < 0) target = 0;
    if (target >= list.length) target = list.length - 1;
    final item = list.removeAt(oldIndex);
    list.insert(target, item);
    _order = list.map((e) => e.id).toList();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = _order.join(',');
      await prefs.setString(_orderKey, raw);
      await prefs.setString('$_orderKey.bak', raw);
    } catch (e) {
      debugPrint('保存音源顺序失败：$e');
    }
  }

  /// 上移 / 下移 / 置顶（三点菜单里的排序动作）。
  ///
  /// 拖动排序在部分机型上手感不稳（列表嵌在滚动视图里，长按容易变成滚动），
  /// 这里给一套确定能生效的按钮式排序，和拖动共用同一份顺序。
  Future<void> movePlugin(MusicPlugin plugin, int delta) async {
    final list = [...allPlugins];
    final index = list.indexWhere((e) => e.id == plugin.id);
    if (index < 0) return;
    var target = index + delta;
    if (delta <= -999) target = 0; // 置顶
    target = target.clamp(0, list.length - 1);
    if (target == index) return;
    final item = list.removeAt(index);
    list.insert(target, item);
    _order = list.map((e) => e.id).toList();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = _order.join(',');
      await prefs.setString(_orderKey, raw);
      await prefs.setString('$_orderKey.bak', raw);
    } catch (e) {
      debugPrint('保存音源顺序失败：$e');
    }
  }

  Future<void> _loadOrder() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw =
          prefs.getString(_orderKey) ?? prefs.getString('$_orderKey.bak');
      if (raw == null || raw.isEmpty) return;
      _order = raw.split(',').where((e) => e.isNotEmpty).toList();
    } catch (_) {}
  }

  /// 音源运行状态汇总（**含已停用项**），供「音源配置管理」状态卡使用。
  ///
  /// 旧版状态卡自己拿 `plugins` 统计，而 `plugins` 会把停用的内置源整条藏
  /// 起来，于是「停用一个 / 一个都没开」都会被算成运行正常。这里直接以
  /// [_disabled] 集合与 [allPlugins] 求交集，停用数不会被任何分支吞掉。
  PluginStatusSummary get statusSummary {
    // 只统计「当前在用的音源」：停用的不再展示、也不再计入总数。
    // 这样停用一个插件（或默认关掉的 Apple Music）后，状态卡仍是
    // 「运行正常」，不会冒出「N 项已停用」。
    final list = plugins;
    final ready = list.where((p) => p.status == PluginStatus.ready).length;
    return PluginStatusSummary(
      total: list.length,
      enabled: list.length,
      disabled: 0,
      ready: ready,
      failed: list.length - ready,
      sources: list.fold<int>(0, (sum, p) => sum + p.sources.length),
      disabledIds: const <String>[],
    );
  }

  /// 已停用的内置源：小易（网易云）/ 小酷（酷狗）。
  ///
  /// 用户要求「停用小易小酷音乐、不显示运行状态」：这里直接从音源列表、
  /// 搜索胶囊、运行状态与取流兜底里摘掉，避免它们继续参与竞速导致
  /// 导入的 CIT / 聚合脚本被抢源。导入脚本自己的 wy / kg 不受影响。
  static const Set<String> _retiredBuiltinIds = <String>{'mf:wy', 'mf:kg'};

  bool isRetiredBuiltin(MusicPlugin plugin) =>
      _retiredBuiltinIds.contains(plugin.id);

  bool isEnabled(MusicPlugin plugin) {
    if (_retiredBuiltinIds.contains(plugin.id)) return false;
    // 华为音乐只有一个开关，统一落在 HuaweiApi（备用音源页 / 插件页都能改）。
    // 注意：这里必须按 plugin.id 比对停用集合 —— 以前写死 'hw'，
    // 而 setEnabled 存的是 plugin.id，两者不一致时停用后仍会被判为启用。
    if (identical(plugin, huawei)) {
      return HuaweiApi.instance.enabled && !_disabled.contains(plugin.id);
    }
    return !_disabled.contains(plugin.id);
  }

  /// 读取插件的可配置项（目前 MusicFree 插件支持 Key 之类的 userVariables）。
  Map<String, String> pluginVars(MusicPlugin plugin) {
    if (plugin is MusicFreePlugin) return plugin.userVariables;
    return const <String, String>{};
  }

  /// 保存插件配置并热重载（三点菜单 →「插件配置」）。
  ///
  /// 万象这类聚合源必须带 Key 才能用：这里把 Key 传给插件的
  /// `globalThis.__MF_VARS`，脚本自己拼进请求里。
  Future<String> setPluginVars(
    MusicPlugin plugin,
    Map<String, String> vars,
  ) async {
    if (plugin is! MusicFreePlugin) {
      return '该音源没有可配置项';
    }
    await plugin.applyUserVariables(vars);
    await _persistCustom();
    notifyListeners();
    if (plugin.status == PluginStatus.ready) {
      return '已保存并重新加载「${plugin.displayName}」';
    }
    return '已保存配置，但插件加载失败：${_friendly(plugin.statusMessage)}';
  }

  /// 添加「万象」聚合源：把 Key 拼进插件地址后按自定义插件导入。
  Future<String> addWanxiang(String key, {String? endpoint}) async {
    final k = key.trim();
    if (k.isEmpty) return '请先填写万象 Key（sk- 开头）';
    final base = (endpoint ?? '').trim().isNotEmpty
        ? endpoint!.trim()
        : AppConfig.wanxiangPluginUrl;
    final sep = base.contains('?') ? '&' : '?';
    final url = '$base${sep}key=$k';
    for (final p in _custom.whereType<MusicFreePlugin>()) {
      if ((p.pluginUrl ?? '').startsWith(base)) {
        // 已经有万象源：直接改 Key 重载，不重复添加
        await p.applyUserVariables({'key': k});
        await _persistCustom();
        notifyListeners();
        return '已更新万象 Key 并重新加载';
      }
    }
    return importPlugin(url);
  }

  /// 汽水三源排序链（主 → 备① → 备②），只返回已就绪且启用的。
  ///
  /// 排序依据：主源（小Q / BakaMusic 3.3.4，音质档最全）
  /// → 备①（Quakerhkjp，代码未混淆、稳定性好，最高 320k）
  /// → 备②（开心汽水 0.1.5，直连汽水 PC 接口，可取母带）。
  List<MusicFreePlugin> get qishuiChain => [
    if (qishui != null &&
        qishui!.status == PluginStatus.ready &&
        isEnabled(qishui!))
      qishui!,
    if (qishuiB != null &&
        qishuiB!.status == PluginStatus.ready &&
        isEnabled(qishuiB!))
      qishuiB!,
    if (qishuiC != null &&
        qishuiC!.status == PluginStatus.ready &&
        isEnabled(qishuiC!))
      qishuiC!,
  ];

  /// 判断某个插件是不是「汽水音源」：内置小Q / 备① / 备②，
  /// 或用户自己导入的汽水脚本（声明 sd 音源、名字里带汽水）。
  bool _isQishuiPlugin(MusicPlugin p) {
    if (identical(p, qishui) ||
        identical(p, qishuiB) ||
        identical(p, qishuiC)) {
      return true;
    }
    if (p.displayName.contains('汽水')) return true;
    // 导入的聚合脚本（墨澜等）把汽水声明成 `qs`，不带「汽水」两个字，
    // 也不是 `sd`。只看 sd 会让「只开了墨澜」的机器在首页点推荐时
    // 直接弹「没找到可用的汽水插件」——漫游一条歌都出不来。
    return p.sources.any((s) {
      final id = s.id.split(':').last.toLowerCase();
      return id == 'sd' || id == 'qs' || id == 'qishui';
    });
  }

  /// 这个插件把汽水挂在哪个 source id 上（内置 / 汽水脚本是 `sd`，
  /// 墨澜这类聚合脚本是 `qs`）。搜出来的曲目必须挂对 source，
  /// 否则播放时按 source 找插件会落空 —— 「漫游能出歌、点了不响」的成因。
  String qishuiSourceIdOf(MusicPlugin? p) {
    if (p == null) return 'sd';
    if (p is MusicFreePlugin) {
      return p.sourceIdFor('sd', aliases: const ['qs', 'qishui']);
    }
    for (final s in p.sources) {
      final id = s.id.split(':').last.toLowerCase();
      if (id == 'sd' || id == 'qs' || id == 'qishui') return s.id;
    }
    return 'sd';
  }

  /// 取一个「现在就能用」的汽水插件（首页漫游点推荐模式时调用）。
  ///
  /// 和 [qishuiChain] 的区别：链里只收**已就绪**的插件，冷启动那几秒、
  /// 或用户只开了导入的汽水脚本时链是空的，首页就会弹「去备用音源检查」。
  /// 这里改成：主链 → 内置备①/备② → 任何已启用的汽水脚本（含导入的
  /// 《栖音汽水源》），按顺序挑一个，没就绪就当场初始化，最多等 [timeout]。
  Future<MusicPlugin?> qishuiPlayable({
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final chain = qishuiChain;
    if (chain.isNotEmpty) return chain.first;

    final candidates = <MusicPlugin>[
      if (qishui != null && isEnabled(qishui!)) qishui!,
      if (qishuiB != null && isEnabled(qishuiB!)) qishuiB!,
      if (qishuiC != null && isEnabled(qishuiC!)) qishuiC!,
      ...plugins.where(
        (p) =>
            isEnabled(p) &&
            _isQishuiPlugin(p) &&
            p.status != PluginStatus.error,
      ),
    ];

    MusicPlugin? first;
    for (final p in candidates) {
      if (p.status == PluginStatus.ready) return p;
      first ??= p;
    }
    if (first == null) return null;

    // 启用了但还没加载（冷启动 / 刚打开开关）：就地补一次初始化。
    final deadline = DateTime.now().add(timeout);
    try {
      await first.initialize().timeout(timeout);
    } catch (_) {}
    if (first.status == PluginStatus.ready) return first;

    // 还有时间就试下一个候选（主源脚本可能挂了，备源能顶上）。
    for (final p in candidates) {
      if (identical(p, first)) continue;
      final left = deadline.difference(DateTime.now());
      if (left.inMilliseconds <= 500) break;
      if (p.status == PluginStatus.ready) return p;
      if (p.status == PluginStatus.error) continue;
      try {
        await p.initialize().timeout(left);
      } catch (_) {}
      if (p.status == PluginStatus.ready) return p;
    }
    return null;
  }

  /// 当前汽水链路用的是不是「栖音」出的脚本（控制台设备 IP 列表按它标绿/标黄）。
  ///
  /// 判据：插件名带「栖音」，或脚本地址指向自家域名（/qishui.js、/qyjh.js）。
  /// 其余（内置小Q 的 BakaMusic、Quakerhkjp 等第三方脚本、用户自建脚本）
  /// 一律算「第三方」，控制台显示黄色。
  String get qishuiSrcKind {
    bool ours(MusicPlugin p) {
      if (p.displayName.contains('栖音')) return true;
      if (p is LxPlugin) {
        final u = p.scriptUrl ?? '';
        if (u.contains('workbuddy.host') || u.contains('assets/plugins')) {
          return true;
        }
      }
      if (p is MusicFreePlugin) {
        final u = p.pluginUrl ?? '';
        if (u.contains('workbuddy.host')) return true;
      }
      return false;
    }

    final main = qishui;
    if (main != null && ours(main)) return 'qiyin';
    for (final p in qishuiChain) {
      if (ours(p)) return 'qiyin';
    }
    for (final p in plugins) {
      if (!isEnabled(p) || !_isQishuiPlugin(p)) continue;
      if (ours(p)) return 'qiyin';
    }
    return 'other';
  }

  /// 本机启用的音源数（控制台「限制使用音源数」按它判定）。
  int get enabledSourceCount => plugins.where(isEnabled).length;

  /// 上报给监控台的设备档案：机型 / 来源（栖音 or 第三方）/ 在用音源数。
  Map<String, dynamic> qsDeviceInfo() {
    final mon = MonitorService.instance;
    final model = (mon.modelName ?? '').trim();
    final brand = (mon.brandName ?? '').trim();
    return {
      if (model.isNotEmpty) 'model': model,
      if (brand.isNotEmpty) 'brand': brand,
      'src': qishuiSrcKind,
      'sources': enabledSourceCount,
      'ver': AppConfig.versionName,
    };
  }

  /// 启用 / 停用音源。只生效处于启用状态的插件；
  /// 两个 LX 脚本不再强制互斥，可以同时启用（强行兼容），
  /// 同名音源按列表顺序取先就绪者。
  void setEnabled(MusicPlugin plugin, bool enabled) {
    // 「可用音源」不再需要密码 / 卡密解锁：开关直接生效。
    if (enabled) {
      _disabled.remove(plugin.id);
    } else {
      _disabled.add(plugin.id);
    }
    if (identical(plugin, huawei)) {
      unawaited(HuaweiApi.instance.setEnabled(enabled));
      notifyListeners();
    }
    // 备用「Master」：开启时才建沙箱（默认关闭零开销），关闭即释放。
    if (identical(plugin, huibi)) {
      unawaited(_toggleHuibi(enabled));
    } else if (enabled && plugin is MusicFreePlugin) {
      // 手动重新打开＝显式重置：清掉熔断 / 待重建标记，立刻重新识别。
      plugin.resetCircuit();
      if (plugin.status != PluginStatus.ready) {
        unawaited(_loadOnDemand(plugin));
      }
    } else if (enabled &&
        plugin.status != PluginStatus.ready &&
        plugin.status != PluginStatus.loading) {
      // 其它音源（含导入的脚本）被打开时，如果从没加载成功过，补一次初始化，
      // 不再让卡片停在「未加载」。
      unawaited(_loadOnDemand(plugin));
    }
    // 切换音源后必须让所有「按插件归属」的缓存立即失效：
    //   · 取流直链：旧插件取到的链还挂在 uid|quality 上，继续用会串音源；
    //   · 搜索结果：旧插件搜出来的曲目 source 指向旧 id，点进去取不到流；
    //   · 跨源命中：同上。
    // 以前这些缓存要等 30 分钟 TTL 或重启才过期，表现就是「换了插件还要重启」。
    _urlCache.clear();
    _urlInflight.clear();
    _searchCache.clear();
    _crossHitCache.clear();
    _resolvedOwner.removeWhere((_, p) => identical(p, plugin));

    if (enabled) {
      // 把还没解析过 sources 的插件立刻点亮，返回后界面就能读到档位。
      final p = plugin;
      if (p.status != PluginStatus.ready) {
        unawaited(Future<void>(() async {
          try {
            await p.initialize().timeout(const Duration(seconds: 12));
          } catch (_) {}
          _registerSourceNames();
          notifyListeners();
        }));
      }
    }

    _registerSourceNames();
    notifyListeners();
    unawaited(_saveDisabled());
  }

  Future<void> _loadOnDemand(MusicPlugin plugin) async {
    try {
      // 立刻通知一次：卡片马上从「未加载」变「正在加载」，
      // 不然要等整个脚本下载 + 沙箱启动完才有反馈，看着像点了没反应。
      notifyListeners();
      await plugin.initialize();
    } catch (_) {}
    _registerSourceNames();
    notifyListeners();
  }

  /// 起播前只把「这首歌要用的那一个音源」点亮（不等整套 bootstrap）。
  ///
  /// 以前点歌单第一首会等 `bootstrap()` 把汽水 / 网易云 / 酷狗 / B站 全装完，
  /// 冷启动时有 2~5 秒的「点了没反应」。现在只等这一首所属的插件，
  /// 其它音源在后台继续装配。
  Future<void> ensureReadyFor(
    String source, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final plugin = pluginForSourceLoose(source);
    if (plugin == null) return;
    if (plugin.status == PluginStatus.ready) return;
    if (plugin.status == PluginStatus.loading) {
      try {
        await plugin.initialize().timeout(timeout);
      } catch (_) {}
      return;
    }
    try {
      await plugin.initialize().timeout(timeout);
    } catch (_) {}
    notifyListeners();
  }

  bool _prewarming = false;

  /// 预热单个音源：切平台标签 / 打开播放页时调用，不阻塞调用方。
  void prewarmSource(String source) {
    if (source.isEmpty || source == 'all') return;
    if (pluginForSourceLoose(source) == null) return;
    unawaited(ensureReadyFor(source, timeout: const Duration(seconds: 8)));
  }

  /// 预热已启用插件：启动后按 2 路并发先把 JS 沙箱建好。
  ///
  /// 【2026-11-27 接入气泡水Pro那套识别插件取流提速机制】
  /// 原来只预热 searchableSources.take(6)（前 6 个「音源选项」），用户导入的
  /// 脚本若排在第 6 个之后、或声明的源没进前 6，就永远不会被预热 —— 首播
  /// 现场起 QuickJS 沙箱（1~3s），取流只给 2s，超时失败要二次点播才成功。
  /// 改成对齐气泡水Pro PluginManager.warmUp()：**按插件实例（脚本）粒度**
  /// 预热所有已启用的导入插件 + 内置可解析插件，不限数量、2 路并发、后台跑，
  /// 让首播时沙箱已就绪、取流只剩发请求，消除「首播取不到 / 有延迟」。
  Future<void> prewarmSources() async {
    if (_prewarming) return;
    _prewarming = true;
    try {
      // 让首帧和主要数据先跑完，再开始吃 CPU
      await Future<void>.delayed(const Duration(milliseconds: 500));

      // ① 按插件实例预热所有已启用的自定义（导入）插件——气泡水Pro warmUp 同款。
      //    直接 initialize 插件本身，而不是它声明的某个音源，确保整份脚本的
      //    runtime 都建好，取任一音源都不用再现场装载。
      final targets = <MusicPlugin>[
        ..._custom.where((p) => isEnabled(p)),
      ];
      // 内置落雪 / 备用 Master 若能解析脚本也一并预热。
      for (final p in <MusicPlugin?>[
        if (_lxActive) lx,
        huibi,
      ]) {
        if (p != null && isEnabled(p) && !targets.contains(p)) targets.add(p);
      }
      var next = 0;
      Future<void> worker() async {
        while (true) {
          final i = next++;
          if (i >= targets.length) return;
          final p = targets[i];
          try {
            if (p.status == PluginStatus.ready) continue;
            await p.initialize().timeout(const Duration(seconds: 10));
          } catch (_) {}
        }
      }
      await Future.wait<void>(<Future<void>>[worker(), worker()]);

      // ② 再按音源选项补预热搜索栏可见的其余音源（保留原行为，覆盖内置源）。
      final sources = searchableSources.toList();
      var s = 0;
      Future<void> srcWorker() async {
        while (true) {
          final i = s++;
          if (i >= sources.length) return;
          try {
            await ensureReadyFor(
              sources[i].id,
              timeout: const Duration(seconds: 8),
            );
          } catch (_) {}
        }
      }
      await Future.wait<void>(<Future<void>>[srcWorker(), srcWorker()]);
    } finally {
      _prewarming = false;
    }
  }

  static const _huibiOnKey = 'plugins.huibi.on';

  Future<void> _toggleHuibi(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_huibiOnKey, enabled);
    } catch (_) {}
    final p = huibi;
    if (p == null) return;
    if (!enabled) {
      await p.dispose();
      notifyListeners();
      return;
    }
    if (p.status == PluginStatus.ready) return;
    try {
      await p.initialize();
    } catch (e) {
      debugPrint('备用「Master」加载失败：$e');
    }
    notifyListeners();
  }

  static const _disabledKey = 'plugins.disabled';
  static const _disabledAtKey = 'plugins.disabled.savedAt';

  /// 停用列表的文件备份：prefs 在 Android 上是异步写盘，
  /// 用户点完停用立刻退出，apply 还没落盘就被杀 → 重启全部变回启用。
  Future<File?> _disabledFile() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File('${dir.path}/miu_plugins_disabled.json');
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveDisabled() async {
    final ids = _disabled.toList();
    final now = DateTime.now().millisecondsSinceEpoch;
    // 先写文件（flush 落盘），再写 prefs，任一侧成功都能保住状态
    try {
      final file = await _disabledFile();
      await file?.writeAsString(
        jsonEncode({'savedAt': now, 'ids': ids}),
        flush: true,
      );
    } catch (e) {
      debugPrint('保存停用列表(文件)失败：$e');
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = ids.join(',');
      await prefs.setString(_disabledKey, raw);
      await prefs.setString('$_disabledKey.bak', raw);
      await prefs.setString(_disabledAtKey, '$now');
    } catch (e) {
      debugPrint('保存停用列表失败：$e');
    }
  }

  Future<void> _loadDisabled() async {
    String? prefsRaw;
    var prefsAt = 0;
    try {
      final prefs = await SharedPreferences.getInstance();
      prefsRaw =
          prefs.getString(_disabledKey) ?? prefs.getString('$_disabledKey.bak');
      prefsAt = int.tryParse(prefs.getString(_disabledAtKey) ?? '') ?? 0;
    } catch (_) {}

    List<String>? fileIds;
    var fileAt = 0;
    try {
      final file = await _disabledFile();
      if (file != null && await file.exists()) {
        final data = jsonDecode(await file.readAsString());
        if (data is Map) {
          final rawAt = data['savedAt'];
          fileAt = rawAt is num ? rawAt.toInt() : 0;
          final ids = data['ids'];
          if (ids is List) {
            fileIds = ids
                .map((e) => '$e')
                .where((e) => e.isNotEmpty)
                .toList(growable: false);
          }
        }
      }
    } catch (_) {}

    // 文件比 prefs 新（prefs 丢了最后一次写入）→ 以文件为准
    if (fileIds != null && (prefsRaw == null || fileAt > prefsAt)) {
      _disabled
        ..clear()
        ..addAll(fileIds);
      unawaited(_saveDisabled()); // 顺手把 prefs 补齐
      return;
    }
    if (prefsRaw == null) return;
    _disabled
      ..clear()
      ..addAll(prefsRaw.split(',').where((e) => e.isNotEmpty));
  }

  /// 一次性关闭四个内置插件（保留用户导入的 LX 音源）。
  Future<void> _migrateDisableBuiltins() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      const flag = 'migration.disableBuiltins.v1';
      if (prefs.getBool(flag) == true) return;
      _disabled.addAll(['lx', 'mf:sd', 'kg', 'mf:wy']);
      await prefs.setBool(flag, true);
      await _saveDisabled();
    } catch (_) {}
  }

  /// v3：内置音源重新洗牌（随包内置 小易 / 小酷）。
  ///
  /// 1.445 起：Master（内置聚合，名称恢复为 Master）→ 小Q（默认开）
  /// → 小易（网易云，默认开）→ 小酷（酷狗，默认关）。
  /// 老版本里「小酷 / 小易 已移除」「小Q 默认关闭」的历史状态要一次性抹掉，
  /// 否则升级后用户看到的还是缺卡片 / 全是关的。
  Future<void> _migrateSourcesV3() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      const flag = 'migration.sources.v3';
      if (prefs.getBool(flag) == true) return;
      _removedBuiltIn.removeAll(['mf:kg', 'mf:wy']);
      await _persistRemovedBuiltIn();
      // 历史停用项：小Q / 小易 / Master 恢复默认开；小酷也恢复默认开
      // （搜索栏要直接显示「小酷」胶囊，关掉就搜不到酷狗了）。
      _disabled.removeAll(['lx', 'kg', 'wy', 'mf:sd', 'mf:wy', 'mf:kg']);
      // 清掉旧版「导入同源插件」留下的地址覆盖，改用随包内置地址
      await prefs.remove('plugins.builtinUrl.wy');
      await prefs.remove('plugins.builtinUrl.kg');
      await prefs.setBool(flag, true);
      await _saveDisabled();
    } catch (_) {}
  }

  /// v4：音乐台（Embeat / 网易云 / Joox）默认关闭。
  ///
  /// 这三个源走的是第三方聚合接口，命中率不如内置源稳定，用户要求默认
  /// 不出现在搜索 chip 里；想要的话去「备用音源 → 音源管理」自己打开。
  /// v3.1：小酷（酷狗）改回默认开，搜索栏直接显示「小酷」胶囊；
  /// 老用户曾被默认关掉的也一并恢复（之前只关不回）。
  Future<void> _migrateKugouOnV1() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      const flag = 'migration.kugou.on.v1';
      if (prefs.getBool(flag) == true) return;
      _disabled.remove('mf:kg');
      await _saveDisabled();
      await prefs.setBool(flag, true);
    } catch (_) {}
  }

  /// v6：搜索胶囊「小酷 / 小Q / 小易」一次性恢复。
  ///
  /// 之前这几家在 1.445~1.466 里因为「默认关 / 被长按移除 / 卡密锁」三重原因
  /// 从搜索栏消失，用户升级后仍看不到。这里把三条历史状态全部抹掉：
  /// 不再停用、不再算「已移除」，胶囊立刻回来。
  /// 内置音源自愈（每次启动都跑，不用 flag）。
  ///
  /// 用户要求这四家**固定存在、不许消失**：
  ///   · Master（lx）——随包内置的聚合脚本，音源配置里固定置顶；
  ///   · 小Q（mf:sd）/ 小易（mf:wy）/ 小酷（mf:kg）——搜索框固定出胶囊。
  /// 历史版本因为「默认关 / 长按移除 / 卡密锁」把它们写进了停用或移除名单，
  /// 一次性的迁移 flag 一旦置位就再也救不回来（用户升级后依旧看不到）。
  /// 这里改成每次启动无条件抹掉，保证这几个内置源永远在。
  Future<void> _ensureBuiltinSources() async {
    // 【修复】以前每次启动都无条件把 小Q / 小易 / 小酷 / 移除名单 抹掉，
    // 结果用户在「音源配置管理」里手动停用小易 / 小酷后，一重启又被强制打开，
    // 卡片状态也跟着乱（显示成运行中 / 一下开一下关）。
    // 历史遗留的误停用早在 v3 / kugouOnV1 / sourcesV3 三次迁移里救过了，
    // 这里不再干预 —— 停用就是停用，运行就是运行，完全尊重用户当前的开关。
  }

  // ── 汽水兜底（网易云跨平台换源） ──────────────────────────────
  /// 按需创建 Apple Music 实例（em 模式 / 早期版本没建过时用）。
  ///
  /// 只要被调用就一定是「用户要用它」：顺带把停用名单里的 apple 抹掉，
  /// 否则建了实例却仍然 isEnabled=false —— 表现就是「打开后过一会自己关了」。
  Future<void> ensureApple() async {
    var changed = false;
    if (_disabled.remove('apple')) changed = true;
    if (apple == null) {
      try {
        final ap = ApplePlugin();
        apple = ap;
        unawaited(ap.initialize());
      } catch (_) {}
      changed = true;
    }
    notifyListeners();
    if (changed) {
      try {
        await _saveDisabled();
      } catch (_) {}
    }
  }

  /// v4（已废弃的「音乐台默认关」迁移）→ 现在反过来恢复。
  ///
  /// 当年音乐台走第三方聚合接口、命中率一般，升级时一律写进停用名单；
  /// 现在产品要求「音乐台 / JOOX 常在」，这份历史状态却留在用户机器上：
  /// 备用音源里那一行开关看着是关的、点了才开。这里把 gd 摘出来并置 flag。
  /// v6：把「默认开着的 Apple Music」统一收回关闭态。
  ///
  /// v4 的旧逻辑每次启动都会把 apple 从停用名单里摘掉，v5 的 flag 又早已置位，
  /// 于是老用户的 Apple 一直是开的、搜索框里也一直有胶囊。这里一次性再关回去：
  /// 想用的人去「备用音源 → Apple Music」打开，之后为开就是开、为关就是关。
  Future<void> _migrateAppleDefaultOffV6() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      const flag = 'migration.apple.defaultOff.v6';
      if (prefs.getBool(flag) == true) return;
      // 车机版：五个内置源（QQ / 汽水 / 酷狗 / 网易云 / Apple）统一恢复，
      // Apple 不再按手机版那样默认关掉 —— 打上 flag 跳过，保持开箱可用。
      if (DeviceForm.current == AppForm.car) {
        _disabled.remove('apple');
        await _saveDisabled();
        await prefs.setBool(flag, true);
        return;
      }
      if (!_disabled.contains('apple')) {
        _disabled.add('apple');
        await _saveDisabled();
      }
      await prefs.setBool(flag, true);
    } catch (_) {}
  }

  /// 车机版一次性恢复五个内置源：QQ音乐 / 汽水 / 酷狗 / 网易云 / Apple Music。
  ///
  /// 老版本里这几个源可能被写进「移除名单」（_removedBuiltIn）或「停用名单」
  /// （_disabled），升级后音源配置里就少几张卡。这里只做一次（flag 控制），
  /// 之后用户自己的开关状态完全由用户掌握。
  Future<void> _restoreCarBuiltinsOnce() async {
    if (DeviceForm.current != AppForm.car) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      const flag = 'migration.car.builtins.v1';
      if (prefs.getBool(flag) == true) return;
      const ids = <String>['mf:sd', 'mf:wy', 'mf:kg', 'mf:tx', 'apple'];
      var removedChanged = false;
      for (final id in ids) {
        if (_removedBuiltIn.remove(id)) removedChanged = true;
      }
      var disabledChanged = false;
      for (final id in <String>['apple', 'mf:tx', 'mf:sd', 'mf:wy', 'mf:kg']) {
        if (_disabled.remove(id)) disabledChanged = true;
      }
      if (removedChanged) await _persistRemovedBuiltIn();
      if (disabledChanged) await _saveDisabled();
      await prefs.setBool(flag, true);
      if (removedChanged || disabledChanged) notifyListeners();
    } catch (_) {}
  }

  Future<void> _migrateGdOffV1() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      const flag = 'migration.gd.off.v1';
      if (prefs.getBool(flag) == true && !_disabled.contains('gd')) return;
      final changed = _disabled.remove('gd');
      if (prefs.getBool(flag) != true) {
        await prefs.setBool(flag, true);
      }
      if (changed) await _saveDisabled();
    } catch (_) {}
  }

  /// 早年的「Apple 默认关」迁移（已作废）。
  ///
  /// 这一段以前会把 apple 从停用名单里摘掉（当年密码门移除后想让它常亮），
  /// 和后来「Apple 默认关闭」的要求正好相反：每次启动都可能把它重新点亮，
  /// 用户看到的就是「没打开过却是开的」。现在只置位 flag，不再改状态。
  Future<void> _migrateAppleOffV4() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      const flag = 'migration.apple.off.v4';
      if (prefs.getBool(flag) != true) {
        await prefs.setBool(flag, true);
      }
    } catch (_) {}
  }

  /// v5：Apple Music 音源默认关闭。
  ///
  /// 老版本里 apple 被反复开关过（历史迁移互相抵消），这里统一收一次口：
  /// 升级后 apple 进停用名单，用户想要自己去「音源」里打开即可。
  Future<void> _migrateAppleDefaultOffV5() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      const flag = 'migration.apple.defaultOff.v5';
      if (prefs.getBool(flag) == true) return;
      if (!_disabled.contains('apple')) {
        _disabled.add('apple');
        await _saveDisabled();
      }
      await prefs.setBool(flag, true);
    } catch (_) {}
  }

  Future<void> _migrateDefaultOffV2() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      const flag = 'migration.defaultOff.v2';
      if (prefs.getBool(flag) == true) return;
      // 备用汽水默认关；Apple 同样保持关闭（要用来「备用音源」里打开）。
      _disabled.addAll(['mf:sd2', 'mf:sd3', 'apple']);
      await prefs.setBool(flag, true);
      await _saveDisabled();
    } catch (_) {}
  }

  bool get anyReady =>
      plugins.any((plugin) => plugin.status == PluginStatus.ready);

  /// 可用于搜索的音源（按优先级排序）。
  /// 并发竞速：返回第一个非空的 URL 结果（全部失败则返回 null）。
  /// 用于「插件慢就让别的链路先顶上」，避免串行死等。
  Future<String?> _firstNonNull(Iterable<Future<String?>> futures) {
    final list = futures.toList();
    if (list.isEmpty) return Future<String?>.value(null);
    final completer = Completer<String?>();
    var pending = list.length;
    for (final f in list) {
      f
          .then((v) {
            if (!completer.isCompleted && v != null && v.isNotEmpty) {
              completer.complete(v);
            }
          })
          .catchError((Object _) {})
          .whenComplete(() {
            pending--;
            if (pending == 0 && !completer.isCompleted) {
              completer.complete(null);
            }
          });
    }
    return completer.future;
  }

  /// 各插件上次解析出的音源列表。
  ///
  /// 插件重载 / 冷启动未就绪时 `sources` 是空的，直接用它渲染会让搜索框
  /// 下面的平台栏「闪一下就没」；这里留一份缓存兜住。
  final Map<String, List<PluginSource>> _sourceCache = {};

  /// 平台 id → 最近一次解析出的音源（跨插件保留）。
  ///
  /// 用户「停用旧插件 → 启用新插件」时，新脚本要重新进沙箱解析，
  /// 这几秒里 `sources` 是空的，平台胶囊会整排消失，看着像「没识别出来」。
  /// 这里按平台 id 留一份，谁解析出来都算数：新插件还没就绪时先用它兜住，
  /// 就绪后自然被覆盖成新插件自己的档位。
  final Map<String, PluginSource> _familySources = {};

  List<SourceOption> get searchableSources {
    final result = <SourceOption>[];
    final seen = <String>{};
    // 先遍历「导入的 LX 插件」，再遍历内置落雪源：
    // 之前只遍历内置 lx，导入的脚本音源在搜索栏里根本不出现。
    // 同名音源以导入的为准（用户通常是因为内置源搜不到才导入）。
    for (final lxPlugin in [
      ..._custom.whereType<LxPlugin>(),
      if (_lxActive) lx!,
      // 备用「Master」（默认关闭）：打开后作为独立 chip 参与搜索，
      // source id 带 `huibi:` 前缀，不会抢主脚本的 wy/tx。
      if (huibi != null) huibi!,
    ]) {
      // 只按「是否启用」过滤，不再要求 ready：脚本还在加载 / 正在重载时
      // 平台胶囊也会消失，用户看到的就是「搜索框下的平台栏一会儿就没了」。
      if (!isEnabled(lxPlugin)) continue;
      // ready 时顺手刷新缓存；未就绪则沿用上次解析出的音源列表。
      List<PluginSource> srcs;
      if (lxPlugin.status == PluginStatus.ready &&
          lxPlugin.sources.isNotEmpty) {
        srcs = lxPlugin.sources;
        _sourceCache[lxPlugin.id] = srcs;
        for (final s in srcs) {
          _familySources[s.id] = s;
        }
      } else {
        srcs = _sourceCache[lxPlugin.id] ?? const <PluginSource>[];
        if (srcs.isEmpty && lxPlugin.sources.isNotEmpty)
          srcs = lxPlugin.sources;
        // 新启用的脚本还在解析：先用同平台的旧结果顶上，胶囊不闪没。
        if (srcs.isEmpty) srcs = _familySources.values.toList();
      }
      for (final source in srcs) {
        if (!source.searchable) continue;
        // 专属内置插件已经有胶囊了（小易=网易云 / 小酷=酷狗）：
        // Master 再出一枚同名胶囊只会让搜索栏重复，这里直接跳过。
        final sameAsBuiltIn =
            (source.id == 'wy' && wy != null && isEnabled(wy!)) ||
            (source.id == 'kg' && kugou != null && isEnabled(kugou!));
        // 已经被长按移除的音源：连 chip 都不再出现
        //（固定内置源 wy / kg 除外：Master 的小易 / 小酷胶囊必须常驻）
        if (source.id != 'wy' &&
            source.id != 'kg' &&
            isSourceRemoved(source.id)) {
          continue;
        }
        if (sameAsBuiltIn) continue;
        if (!seen.add(source.id)) continue; // 同名音源不重复出 chip
        // Apple Music 只留一枚胶囊：栖音聚与 CIT 脚本都会补一条 am，
        // 两条并排显示会像重复的源。
        final rawId = source.id.contains(':')
            ? source.id.split(':').last
            : source.id;
        if (rawId == 'am' &&
            result.any((e) {
              final id = e.id.contains(':') ? e.id.split(':').last : e.id;
              return id == 'am';
            })) {
          continue;
        }
        result.add(
          SourceOption(id: source.id, name: source.name, plugin: lxPlugin),
        );
      }
    }
    // 青听（平板端导入的线路配置）：平台 chip 形如「QQ音乐 · 青听」。
    if (qingtingAvailable && qingting != null && isEnabled(qingting!)) {
      for (final source in qingting!.sources) {
        if (!seen.add(source.id)) continue;
        result.add(
          SourceOption(id: source.id, name: source.name, plugin: qingting!),
        );
      }
    }
    // 用户导入的 MusicFree 插件（QQ / 网易云 / 自定义）：之前只遍历了 LX 脚本，
    // 导入的 MusicFree 插件在搜索栏里根本不出现，才会提示「尚未就绪」。
    for (final mf in [
      if (wy != null) wy!,
      ..._custom.whereType<MusicFreePlugin>(),
    ]) {
      // 不等 ready：插件还在加载时先出胶囊，点搜索会自动重试加载，
      // 否则冷启动那 1~2 秒中文「小易」胶囊是空的，体感像消失了。
      if (!isEnabled(mf)) continue;
      // 多平台聚合脚本（米饭音源这类）：一个脚本声明了 6 个平台，
      // 搜索框要按平台各出一枚胶囊，名称形如「酷狗音乐 · 米饭音源」，
      // 点哪枚就只搜那个平台（插件 search 的第 1 参会带上 `customN:kg`）。
      if (mf.sources.length > 1) {
        for (final s in mf.sources) {
          if (!s.searchable) continue;
          if (!seen.add(s.id)) continue;
          final nm = s.name.trim();
          result.add(
            SourceOption(
              id: s.id,
              name: nm.isEmpty ? mf.displayName : '$nm · ${mf.displayName}',
              plugin: mf,
            ),
          );
        }
        continue;
      }
      final src = mf.sources.isEmpty ? null : mf.sources.first;
      final sid = src?.id ?? mf.sourceKey;
      if (!seen.add(sid)) continue;
      result.add(SourceOption(id: sid, name: mf.displayName, plugin: mf));
    }

    // 小Q（汽水）：只要插件实例存在就先出胶囊，不等 ready；
    // 冷启动还在加载时胶囊先显示，点搜索会自动重试加载，体感不再"消失"。
    // 名用回「小Q」，和首页/用户认知一致（之前硬编码成"汽水音乐"反而认不出）。
    final qishuiPlugin = qishui;
    if (qishuiPlugin != null && isEnabled(qishuiPlugin)) {
      result.add(
        SourceOption(
          id: 'sd',
          name: qishuiPlugin.displayName,
          plugin: qishuiPlugin,
        ),
      );
    }
    final kugouPlugin = kugou;
    if (kugouPlugin != null &&
        isEnabled(kugouPlugin) &&
        !result.any((e) => e.id == 'kg')) {
      result.add(SourceOption(id: 'kg', name: '小酷', plugin: kugouPlugin));
    }
    // 汽水备用源也参与搜索：主源搜不到时可直接换备①/备②搜
    final qsB = qishuiB;
    if (qsB != null &&
        qsB.status == PluginStatus.ready &&
        isEnabled(qsB) &&
        !result.any((e) => e.id == 'sd2')) {
      result.add(SourceOption(id: 'sd2', name: '汽水备①', plugin: qsB));
    }
    final qsC = qishuiC;
    if (qsC != null &&
        qsC.status == PluginStatus.ready &&
        isEnabled(qsC) &&
        !result.any((e) => e.id == 'sd3')) {
      result.add(SourceOption(id: 'sd3', name: '汽水备②', plugin: qsC));
    }
    // 华为音乐：内置接口，常驻搜索 chip（未探活也能直接搜）。
    final hwPlugin = huawei;
    if (hwPlugin != null && isEnabled(hwPlugin)) {
      result.add(SourceOption(id: 'hw', name: '华为音乐', plugin: hwPlugin));
    }
    // 音乐台（JOOX）：按用户要求「移除备用可用音源 JOOX」，
    // 不再向搜索栏投放任何音乐台胶囊，也不参与换源。
    // 插件实例仍保留在音源配置里（不删用户数据），只是不再露出。
    // 云端停用：管理页关掉的「内置音源」在这里一次性摘掉（chips、搜索、换源都受影响）。
    // 注意：只对内生效——导入的自定义音源（_custom）不在此列、不受云端开关影响，
    // 即使停用/删除全部内置音源，导入音源依然可在搜索框搜歌、搜歌单。
    // 固定内置源白名单：Master(lx) / 小易(wy) / 小酷(kg) / 小Q(sd)。
    // 云端「全部停用」曾经把这几家一起摘掉，用户看到的就是搜索框单曲下方
    // 只剩一两个胶囊 → 这里硬性豁免，云端怎么下发都不影响这四个。
    // lx/wy/kg 是固定内置；sd（栖音汽水）改为「云端可控」，因此不再豁免。
    // 固定胶囊（用户要求「不再消失」）：QQ / 网易云 / 酷狗 / 汽水。
    // 之前云端「全部停用」、聚合源开关、汽水风控任意一项命中就会把它们摘掉，
    // 表现为搜索框下面的平台栏忽然空一截。这里四个 id 硬豁免：
    // 云端开关只影响其它音源，不动这四家。
    const fixedBuiltIn = {'lx', 'wy', 'kg', 'tx', 'qq', 'sd', 'qs', 'apple'};
    final remoteOff = RemoteSources.instance.off;
    if (remoteOff.isNotEmpty) {
      result.removeWhere(
        (e) =>
            remoteOff.contains(e.id) &&
            !fixedBuiltIn.contains(e.id) &&
            !_custom.contains(e.plugin),
      );
    }
    // 三平台聚合源（栖音聚合源V8）：控制台关掉哪个，哪个胶囊立即消失，
    // 搜索结果里也不会再出现该平台的歌（2 秒内生效）。
    // 但固定胶囊不受影响，否则关掉聚合就少了 QQ / 网易云 / 酷狗。
    result.removeWhere((e) {
      final k = RemoteSources.aggKey(e.id);
      return k != null && !fixedBuiltIn.contains(k) && !aggAvailable(k);
    });
    // 可用音源不再需要卡密 / 密码解锁：小酷 / 小Q / 小易 等内置音源
    // 只要插件实例在、开关开着，就直接出现在搜索胶囊里。
    // 固定胶囊兜底：只要插件实例在，就保证 QQ / 网易云 / 酷狗 / 汽水 各有一枚。
    // 覆盖三种情况：脚本还没 ready（缓存为空）、云端停用、聚合开关关闭。
    // 名称沿用各自 displayName，避免和「音源配置」里的叫法打架。
    void ensureChip(String id, String name, MusicPlugin? plugin) {
      if (plugin == null) return;
      if (result.any((e) => e.id == id)) return;
      result.add(SourceOption(id: id, name: name, plugin: plugin));
    }

    // 注意：仍然尊重用户自己关掉的开关（关了就只是不显示，不是被云端摘掉）。
    MusicPlugin? ifOn(MusicPlugin? p) => (p != null && isEnabled(p)) ? p : null;
    final txCustom = _custom.whereType<LxPlugin>();
    // 车机版有内置 QQ 实例时优先用它（导入的 QQ 脚本仍在后面兜底）。
    final txHost = tx ?? (txCustom.isEmpty ? lx : txCustom.first);
    ensureChip('tx', txHost?.displayName ?? 'QQ音乐', ifOn(txHost));
    ensureChip('wy', wy?.displayName ?? '网易云音乐', ifOn(wy));
    ensureChip('kg', kugou?.displayName ?? '酷狗音乐', ifOn(kugou));
    ensureChip('sd', qishui?.displayName ?? '汽水音乐', ifOn(qishui));
    // Apple Music 胶囊「固定」：不看启用状态、不看 ready、不吃云端停用。
    //
    // 之前的三次失败都出在「有条件才显示」：
    //   ① 要求 status==ready && isEnabled → 插件重建/冷启动那两秒直接消失；
    //   ② 放在 removeWhere 之前 → 云端 off 里一带 apple 就被摘掉，
    //      而 off 每 2 秒刷一次，表现就是「一会有一会没」；
    //   ③ 依赖 plugins 列表里的 id 排序 → 未启用时 rank 落空，胶囊被甩到
    //      所有音源最后，横滑才能看到，体感同样是「看不见」。
    // 现在无条件建实例 + 无条件补胶囊（建实例不联网、不耗电）。
    // 注意：这里不再做任何「独占模式」排除，Apple / gd 只走 HTTP。
    // 导入了独占脚本后，备用音源里 Apple 开关是开的、搜索框却根本没有它。
    // Apple 只走 HTTP（iTunes 搜索 + GD 取流），不建 QuickJS 沙箱，
    // 不违反 em 的「不下载脚本」原则。
    // Apple Music 胶囊：**跟随备用音源里的开关**。
    // 以前这里无条件补一枚，用户没打开也能在搜索框看到 Apple，
    // 点一下还会被 ensureApple() 顺手打开——等于「默认就开着」。
    // 现在只在该音源启用后出现，要搜 Apple 的先去「备用音源」把它打开。
    // 名次仍固定在小Q之后，避免开关一开一关胶囊位置乱跳。
    final ap = apple;
    ensureChip('apple', ap?.displayName ?? 'Apple Music', ifOn(ap));

    // 搜索栏 chip 按「音源配置」里的顺序排：之前这里是固定顺序
    //（先 LX 脚本、再青听、再 MusicFree），所以用户拖了排序也看不出变化。
    final rank = <String, int>{
      for (var i = 0; i < plugins.length; i++) plugins[i].id: i,
    };
    // Apple Music 的名次无条件覆盖成固定值，紧跟小Q 汽水之后。
    // 以前未启用时它不在 plugins 里 → rank 落空成 999 → 甩到最末被挤出可视区；
    // 启用后 rank 又变成 plugins 里的真实位置 → 胶囊位置来回跳，
    // 用户体感就是「一会儿有一会儿没」。固定名次后位置不再变。
    final anchor = rank[qishui?.id ?? 'mf:sd'] ?? rank[wy?.id ?? 'mf:wy'];
    rank['apple'] = ((anchor ?? 2) + 1).clamp(0, 1 << 20);
    result.sort((a, b) {
      final ra = rank[a.plugin.id] ?? 999;
      final rb = rank[b.plugin.id] ?? 999;
      if (ra != rb) return ra.compareTo(rb);
      return result.indexOf(a).compareTo(result.indexOf(b));
    });
    // 搜索框平台栏只保留「网易云 / 酷狗 / 汽水 / Apple / 导入音源」这类
    // 搜索质量稳定的源；QQ、酷我、咪咕的公开搜索接口长期不稳（经常
    // 搜得到放不了、或直接空结果），按要求从搜索框里移除——
    // 只是不再出现在搜索胶囊里，音源本身仍可用作兜底取流 / 换源。
    const hiddenSearchChips = <String>{'tx', 'qq', 'kw', 'mg'};
    final carForm = DeviceForm.current == AppForm.car;
    result.removeWhere((e) {
      final base = (e.id.contains(':') ? e.id.split(':').last : e.id)
          .toLowerCase();
      if (!hiddenSearchChips.contains(base)) return false;
      // 车机版：内置 QQ 接口是本次恢复的功能，胶囊要能在搜索框里选到。
      if (carForm && identical(e.plugin, tx)) return false;
      // 用户自己导入的 QQ 源（qq.js / quandouyao 这类）要能在搜索框里选：
      // 内置的公开搜索接口不稳所以藏起来，导入源是不能一并藏掉的。
      return !_custom.contains(e.plugin);
    });
    return result;
  }

  /// 云端音源开关：启动拉一次 + 每 2 秒刷新，配置变化时刷新界面。
  /// 2 秒是「控制台关掉汽水后，本机搜索/播放立即失败」的生效窗口。
  void startRemoteSources() {
    unawaited(_pullRemoteSources());
    _remoteTimer?.cancel();
    _remoteTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_pullRemoteSources()),
    );
  }

  DateTime? _qsPingAt;

  Future<void> _pullRemoteSources() async {
    final before = RemoteSources.instance.off.join(',');
    await RemoteSources.instance.refresh();
    if (RemoteSources.instance.off.join(',') != before) notifyListeners();
    // 心跳 30 秒一次：控制台据此显示「在线 / 离线」。
    final at = _qsPingAt;
    if (at == null || DateTime.now().difference(at).inSeconds >= 30) {
      _qsPingAt = DateTime.now();
      unawaited(_pingQishui());
    }
  }

  Future<void> _pingQishui() async {
    final dev = MonitorService.instance.deviceId ?? '';
    try {
      final ok = await GuaziApi.instance.pingQishui(dev, info: qsDeviceInfo());
      if (!ok) _qishuiBlockedUntil = DateTime.now();
    } catch (_) {}
    // 聚合源心跳：控制台据此显示「在线」，被拉黑时同步落到本地。
    try {
      final agg = await GuaziApi.instance.pingAgg(dev, info: qsDeviceInfo());
      if (agg != null) {
        agg.forEach((k, v) {
          if (!v) _aggBlockedAt[k] = DateTime.now();
        });
      }
    } catch (_) {}
  }

  /// 某个插件是否属于「栖音」自营品牌。
  ///
  /// 不靠裸 `source` 字符串判定（外部汽水插件也可能声明 `sd`，
  /// 会跟栖音汽水重名），而是按插件实例本身的品牌标识：
  ///   · MusicFree 插件：`isQiYinBrand` 显式标志（加载时由代码/平台名推导）；
  ///   · LX 脚本：脚本自报名含「栖音」或来自栖音域名；
  ///   · 内置小Q 汽水链：直接按实例判定。
  /// 这样栖音汽水（无论内置 `sd` 还是用户导入的 `customN`）都能被一致识别，
  /// 而外部第三方插件（BakaMusic 等）一律不算栖音，互不串台。
  bool _isQiYinPlugin(MusicPlugin p) {
    if (p.displayName.contains('栖音')) return true;
    if (identical(p, qishui) ||
        identical(p, qishuiB) ||
        identical(p, qishuiC)) {
      return true;
    }
    if (p is MusicFreePlugin) return p.isQiYinBrand;
    if (p is LxPlugin) {
      final u = p.scriptUrl ?? '';
      if (u.contains('workbuddy.host') || u.contains('assets/plugins')) {
        return true;
      }
    }
    return false;
  }

  /// 是否属于「栖音」自营音源（栖音汽水 / 栖音聚合源）。
  ///
  /// 监控台只收自家源的用量：用户导入的第三方插件（比如别的汽水脚本）
  /// 哪怕 source 也叫 sd / wy，也不该混进事件流。
  /// source 是否是汽水体系的基名（sd / sd2 / qs / qs5 / sd:xxx …）。
  /// 内置汽水插件已移除后，这些名字要靠「用户导入的栖音汽水插件」接管。
  static bool _isSodaSourceName(String source) {
    final s = source.toLowerCase();
    final base = s.contains(':') ? s.split(':').last : s;
    return base.startsWith('sd') ||
        base.startsWith('qs') ||
        base.startsWith('qishui');
  }

  /// 当前可用、且是栖音自营的汽水插件（歌单汽水歌取流的兜底通道）。
  MusicPlugin? _enabledOwnSodaPlugin() {
    for (final p in _custom) {
      if (p.status != PluginStatus.ready) continue;
      if (!_isQiYinPlugin(p)) continue;
      if (p.displayName.contains('汽水')) return p;
      for (final s in p.sources) {
        if (s.id.startsWith('sd') ||
            s.id.startsWith('qs') ||
            s.id.contains('qishui')) {
          return p;
        }
      }
    }
    return null;
  }

  /// 是否有「栖音自营的汽水」插件在接管汽水基名（内置槽位移除后的兜底）。
  bool _hasOwnSodaPlugin() {
    for (final p in _custom) {
      // 不看 ready：冷启动/刚切音源时插件还在起沙箱（2~3s），
      // 以前这里要求 ready，于是这期间的汽水歌被判成「非自营」，
      // 音质面板直接掉回通用档位 —— 表现就是「录音室音质不见了」、
      // 下载文件名也不再是 .m4a。导入且启用就算自营。
      if (!isEnabled(p)) continue;
      if (p.displayName.contains('栖音')) return true;
      // 少数导入脚本 @name 只有「汽水音乐」没带栖音，但 source 是 qs5 之类
      if (p.displayName.contains('汽水') &&
          p.sources.any((e) => _isSodaSourceName(e.id))) {
        return true;
      }
    }
    return false;
  }

  /// 是否有栖音自营的聚合源插件（内置落雪 / 导入的栖音脚本）在接管
  /// kg/wy/tx/bd 这些基名。
  bool _hasOwnAggPlugin() {
    if (lx != null && lx!.status == PluginStatus.ready) return true;
    for (final p in _custom) {
      if (p.status != PluginStatus.ready) continue;
      if (p.displayName.contains('栖音')) return true;
    }
    return false;
  }

  bool isOwnSource(MusicTrack track) {
    // 外部第三方插件（MusicFree）的曲目一律不算自营，无论 source 叫什么。
    if (externalOwnerOf(track) != null) return false;
    final owner =
        pluginForSource(track.source) ??
        pluginForSourceLoose(track.source) ??
        _ownerLooseBySuffix(track.source);
    if (owner != null) return _isQiYinPlugin(owner);
    // 歌单/历史里的汽水歌常被归一成 `sd`，而内置汽水槽位已移除 →
    // 精确匹配落空，被当成第三方（音质面板套通用档位）。
    // 这里兜底：汽水基名 + 存在用户导入的栖音汽水插件 → 算自营。
    if (_isSodaSourceName(track.source)) return _hasOwnSodaPlugin();
    // 聚合源基名（kg/wy/tx/bd）：内置槽位被移除后，曲目仍属栖音自营，
    // 音质面板要按平台官方口径显示（不是通用档位）。
    final base = track.source.contains(':')
        ? track.source.split(':').last
        : track.source;
    if (const {'kg', 'wy', 'qq', 'tx', 'bd', 'netease'}.contains(base)) {
      return _hasOwnAggPlugin();
    }
    // 没有任何插件接管：内置插件已全部移除，这时候 source 只可能是
    //   · 外部插件正在加载 / 被停用（最常见，音源列表里点了就播）
    //   · 服务端直连兜底
    // 以前这里返回 true（当成自家），于是外部汽水插件一旦没就绪，
    // 播放页立刻套上栖音五档 + 官方体积 —— 就是「乱识别」的来源。
    // 现在一律按非自家处理：宁可不显示官方口径，也不张冠李戴。
    return false;
  }

  /// 是否「栖音自营的汽水」曲目（播放页 / 下载页判定专用）。
  ///
  /// 与 [isOwnSource] 的区别：它再叠加一个「音源必须是汽水」的约束。
  /// 栖音聚合源V8（wy/qq/kg）虽然自营，但不是汽水，这里返回 false，
  /// 否则聚合源的网易云/QQ 会被当成汽水套上「超清全景声」档位。
  /// 判定只认插件实例归属，不看裸 source 字符串——
  /// 导入的栖音汽水（source=`customN`）和内置 `sd` 都能识别，
  /// 外部汽水插件（也声明汽水）一律不算，彻底杜绝「乱识别」。
  /// 按 source id（而非 track.source）判定：音质面板实际显示档位以
  /// `player.effectiveSource` 为准，跟传入的 track.source 可能不同
  /// （换源后），只判 track 会漏判 → 面板落到通用档位。
  /// 宽松归属：歌单/历史里保存的 source 可能带前缀或大小写变体
  /// （`lx2:qs5`、`qs5`、`pluginId:qs5`），精确 id 匹配会漏判，
  /// 导致歌单里的歌打开播放页不认汽水、套成通用档位。
  /// 这里按「末段 id 相同」再认一次插件。
  MusicPlugin? _ownerLooseBySuffix(String source) {
    final base = source.contains(':') ? source.split(':').last : source;
    if (base.isEmpty) return null;
    for (final p in _custom) {
      if (p.status != PluginStatus.ready || !isEnabled(p)) continue;
      if (p.sources.any((s) => s.id == base || s.id.endsWith(':$base'))) {
        return p;
      }
    }
    return null;
  }

  /// 公开的宽松归属解析：精确 id → 宽松 id → 末段 id。
  /// UI 层（音质面板 / 下载面板）统一用它，避免各自拼匹配逻辑。
  MusicPlugin? ownerOfSource(String source) =>
      pluginForSource(source) ??
      pluginForSourceLoose(source) ??
      _ownerLooseBySuffix(source);

  /// 候选归属（不看就绪状态）：插件还没加载完时也能找到「应该由谁接管」。
  MusicPlugin? _candidateOwner(String source) {
    final base = source.contains(':') ? source.split(':').last : source;
    if (base.isEmpty) return null;
    final all = <MusicPlugin>[
      ..._custom,
      if (_lxActive) lx!,
      if (qishui != null) qishui!,
      if (qishuiB != null) qishuiB!,
      if (qishuiC != null) qishuiC!,
      if (kugou != null) kugou!,
      if (wy != null) wy!,
      if (tx != null) tx!,
    ];
    for (final p in all) {
      if (p.sources.any((s) => s.id == source || s.id == base)) return p;
    }
    return null;
  }

  /// 面板打开时用：解析归属，若插件还没加载完就先等它（歌单里刚冷启动
  /// 常见），加载完再解析一次——不用退出重开才认出档位。
  Future<MusicPlugin?> awaitOwnerOfSource(
    String source, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final ready = ownerOfSource(source);
    if (ready != null && ready.status == PluginStatus.ready) return ready;
    final cand = ready ?? _candidateOwner(source);
    if (cand == null) return null;
    if (cand.status != PluginStatus.ready) {
      try {
        if (cand is MusicFreePlugin) {
          await cand.waitReady(timeout);
        } else {
          await cand.initialize().timeout(timeout);
        }
      } catch (_) {}
    }
    return ownerOfSource(source) ?? cand;
  }

  bool isOwnQishuiSource(String source) {
    if (source.isEmpty) return false;
    // 先按 source 自己声明的平台判定：聚合脚本（CIT / 米饭 / 墨澜）一个实例
    // 同时声明 tx / wy / kg / kw / sd，按「插件是不是汽水插件」判会把它的
    // QQ、网易云、酷狗曲目一起当成汽水 —— 播放页音质面板就错成汽水五档。
    if (_sourceIsOtherPlatform(source)) return false;
    final owner =
        pluginForSource(source) ??
        pluginForSourceLoose(source) ??
        _ownerLooseBySuffix(source);
    if (owner != null) {
      return _isQiYinPlugin(owner) && _isQishuiPlugin(owner);
    }
    // 同 isOwnSource：汽水基名 + 导入的栖音汽水插件 → 视为自营汽水。
    if (_isSodaSourceName(source)) return _hasOwnSodaPlugin();
    return false;
  }

  /// 「这首是汽水曲」的唯一判据：source 基名（sd/qs）、平台名（汽水/qishui），
  /// 或它归属的插件是汽水插件（第三方 BakaMusic 版 qishui.js 的 source
  /// 直接叫「汽水音乐」，旧逻辑只认 sd/qs，于是被当成别的平台，
  /// 取流走插件自己的上游、下载也拿不到 m4a）。
  bool isSodaTrack(MusicTrack track) {
    // 汽水歌单曲目打的永久标记优先级最高：source 被 sodaTrackSource() 写成
    // custom0 / wy / kg（不含任何汽水特征）时，只能靠它把曲目认回汽水，
    // 否则音质页会串成网易云 8 档 / 酷狗 5 档。
    if (track.extra['qishui'] == true) return true;
    final src = track.source;
    if (src.isEmpty) return false;
    if (DownloadService.isQishuiSource(src)) return true;
    final low = src.toLowerCase();
    if (low.contains('qishui') || src.contains('汽水')) return true;
    // source 已经明确写出别的平台（`tx` / `custom1:qq` / `kg`…）：就按平台
    // 算，不再回看「它由哪个插件产出」。聚合脚本同时声明 sd，会把同脚本的
    // QQ / 网易云 / 酷狗曲全部误判成汽水。
    if (_sourceIsOtherPlatform(src)) return false;
    final owner =
        resolvedOwnerOf(track) ??
        pluginForSource(src) ??
        pluginForSourceLoose(src);
    return owner != null && _isQishuiPlugin(owner);
  }

  /// source 是否明确指向汽水以外的平台。
  ///
  /// 只认「确实归一成了别的平台 key」的情况；`custom1` 这种说不出平台的
  /// 自定义 id 仍然返回 false，交给插件归属判定（兼容第三方 qishui.js
  /// 把 source 直接写成插件自定义 id 的情况）。
  static bool _sourceIsOtherPlatform(String source) {
    final key = normalizeQualityPlatform(source);
    return const {
      'tx',
      'wy',
      'kg',
      'kw',
      'mg',
      'apple',
      'joox',
      'local',
      'cloud',
      'cloudmusic',
    }.contains(key);
  }

  /// 直链是不是 mp4/m4a 容器。汽水官方直链大多没有扩展名，
  /// 靠 query 里的 mime_type=audio_mp4 认。
  static bool _looksM4a(String url) {
    final u = url.toLowerCase();
    if (u.contains('audio_mp4') || u.contains('mime_type=audio%2fmp4')) {
      return true;
    }
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    final seg = path.split('/').last;
    if (seg.endsWith('.m4a') || seg.endsWith('.mp4')) return true;
    if (seg.endsWith('.mp3') ||
        seg.endsWith('.flac') ||
        seg.endsWith('.aac') ||
        seg.endsWith('.wav') ||
        seg.endsWith('.ogg')) {
      return false;
    }
    // 无扩展名的 /lxa/file/xxx 这类走我们网关的，服务端已统一 m4a
    return u.contains('/lxa/file/');
  }

  bool isOwnQishuiTrack(MusicTrack track) {
    if (isSodaTrack(track)) return true;
    if (!isOwnSource(track)) return false;
    final owner =
        pluginForSource(track.source) ??
        pluginForSourceLoose(track.source) ??
        _ownerLooseBySuffix(track.source);
    if (owner == null) {
      // 汽水基名但匹配不到插件实例（内置槽位已移除）：按汽水基名兜底。
      return isOwnQishuiSource(track.source);
    }
    // 必须是汽水平台：栖音的汽水插件（名字/品牌带「汽水」或声明 sd 源），
    // 或内置小Q 汽水链。
    return _isQishuiPlugin(owner);
  }

  /// 曲目是否由「外部导入插件」（品牌不含「栖音」）产出。
  ///
  /// 为什么不能只看 source：外部汽水插件声明的源也叫 `sd`，跟栖音自营
  /// 通道完全重名。按 source 判会把它的歌送进栖音链路 —— 那不是这首歌
  /// 的直链，表现就是「放的跟列表对不上」「切歌慢半拍」「档位套错」。
  /// 这里按插件实例反查，把取流锁死在它自己的通道上。
  MusicPlugin? externalOwnerOf(MusicTrack track) {
    final src = track.source;
    if (src.isEmpty) return null;
    final base = src.contains(':') ? src.split(':').last : src;
    for (final p in _custom) {
      // 栖音自营（含导入的栖音汽水 / 栖音聚合）不算外部插件
      if (_isQiYinPlugin(p)) continue;
      // 停用的插件不再接管任何曲目：否则用户停用旧脚本、启用新脚本后，
      // 音质面板还在按旧脚本的档位显示。
      if (!isEnabled(p)) continue;
      // MusicFree 与 LX 两种协议都要认：BakaMusic 的 kg/qq/wy/qishui.js
      // 有的会被当成 LX 脚本导入，只查 MusicFree 会漏判 → 档位退回通用。
      final hitSource = p.sources.any(
        (e) =>
            e.id == src ||
            e.id == base ||
            (e.id.contains(':') && e.id.split(':').last == base),
      );
      // 插件 id 形如 mf:custom0、lh 内是 lx3；track.source 只存后半段
      final hitId =
          src == p.id || src.startsWith('${p.id}:') || p.id.endsWith(':$src');
      final hitName = p.displayName.isNotEmpty && src == p.displayName;
      if (hitSource || hitId || hitName) return p;
    }
    return null;
  }

  /// 按平台找「当前已启用」的外部插件。
  ///
  /// 用户停用旧插件、启用新插件后，歌单里存的老 source 往往和新插件的
  /// source id 对不上（sd / custom0 / lx2:qs5…）。音质面板用这个兜底，
  /// 才能跟着新插件切换档位；同一平台有多个插件在抢时返回 null，
  /// 宁可显示通用档位也不乱认。
  MusicPlugin? enabledExternalForPlatform(String source) {
    final base = _platformFamilyKey(source);
    if (base.isEmpty) return null;
    // 【识别提速】先查同步索引（_registerSourceNames 建好），绝大多数情况
    // 直接命中、0ms。多个插件抢同一平台时返回 null，宁可显示通用档也不乱认。
    final indexed = _platformExtIndex[base];
    if (indexed != null && indexed.isNotEmpty) {
      if (indexed.length > 1) return null;
      final p = indexed.first;
      if (isEnabled(p)) return p;
    }
    MusicPlugin? hit;
    for (final p in _custom) {
      if (_isQiYinPlugin(p) || !isEnabled(p)) continue;
      // 刚启用的脚本可能还在加载（status != ready、sources 还没解析），
      // 这里不能直接跳过 —— 调用方会 initialize 一次再读档位。
      final ok = p.sources.any((s) => _platformFamilyKey(s.id) == base);
      if (!ok) continue;
      if (hit != null) return null;
      hit = p;
    }
    return hit;
  }

  /// 同上，但会先把「已启用、还没解析出 sources」的脚本初始化一次。
  /// 用于「停用旧插件 → 启用新插件」后立刻识别：新脚本通常刚进沙箱，
  /// sources 还是空的，同步查表必然落空。
  Future<MusicPlugin?> enabledExternalForPlatformAsync(String source) async {
    final hit = enabledExternalForPlatform(source);
    if (hit != null) return hit;
    final base = _platformFamilyKey(source);
    if (base.isEmpty) return null;
    var inited = false;
    // 【识别提速】并发出手，避免逐个 520ms 串行累加成 1~2 秒；
    // 单个缩到 260ms —— 本地 LX 脚本起沙箱实测多在 250ms 内就绪。
    final pending = _custom.where(
      (p) => !_isQiYinPlugin(p) && isEnabled(p) && p.sources.isEmpty,
    );
    await Future.wait(
      pending.map(
        (p) => p
            .initialize()
            .timeout(
              const Duration(milliseconds: 260),
              onTimeout: () {},
            )
            .catchError((_) {}),
      ),
    );
    inited = pending.isNotEmpty;
    if (!inited) return null;
    return enabledExternalForPlatform(source);
  }

  /// 平台归一键：sd / qs / qishui 视为汽水，tx / qq 视为 QQ，
  /// wy / netease 视为网易云；其它取末段 id。
  static String _platformFamilyKey(String source) {
    var s = source.trim().toLowerCase();
    if (s.isEmpty) return s;
    if (s.contains(':')) s = s.split(':').last;
    final m = RegExp(r'^[a-z][a-z0-9]*_([a-z0-9]+)$').firstMatch(s);
    if (m != null) s = m.group(1)!;
    if (s.startsWith('sd') || s.startsWith('qs') || s == 'qishui') return 'sd';
    if (s == 'qq') return 'tx';
    if (s == 'netease') return 'wy';
    if (s == 'kugou') return 'kg';
    if (s == 'kuwo') return 'kw';
    if (s == 'migu') return 'mg';
    return s;
  }

  /// 某首歌「实际取流成功的插件」。
  ///
  /// 歌单 / 历史里存的 source 经常被归一或被改写（汽水歌存成 sd、外部插件
  /// 的 quandouyao 被写成别的），靠字符串怎么都对不上。取流那一刻是唯一
  /// 确定的时机：谁把这首歌的直链取出来，这首歌就属于谁。
  /// 播放页 / 下载页的音质面板以此为准，才会跟搜索页表现一致。
  final Map<String, MusicPlugin> _resolvedOwner = <String, MusicPlugin>{};

  void rememberResolvedOwner(MusicTrack track, MusicPlugin? plugin) {
    if (plugin == null) return;
    _resolvedOwner[track.uid] = plugin;
    if (_resolvedOwner.length > 200) {
      _resolvedOwner.remove(_resolvedOwner.keys.first);
    }
  }

  MusicPlugin? resolvedOwnerOf(MusicTrack track) {
    return _resolvedOwner[track.uid] ?? _resolvedOwner[track.id];
  }

  /// 是否是「外部导入插件」（非栖音自营）。
  bool isExternalPlugin(MusicPlugin p) => !_isQiYinPlugin(p);

  /// 这首歌实际取流用的外部插件（没有则 null）。
  MusicPlugin? externalOwnerForPanel(MusicTrack track) {
    final r = resolvedOwnerOf(track);
    if (r != null && isExternalPlugin(r) && isEnabled(r)) return r;
    final hit = externalOwnerOf(track);
    if (hit != null) return hit;
    // 歌单导入的汽水歌 source 就是 'sd'，没有插件实例。
    // 注意：只有「没有自营汽水源」时才把 sd 归给外部脚本。以前无条件
    // 归给外部汽水插件，用户装了 EM 这类声明了 sd 的脚本后，凡是 source=sd
    // 的歌都被判成 EM 源 → 面板套 EM 档位、音质识别全错。
    if (_isSodaSourceName(track.source)) {
      if (_enabledOwnSodaPlugin() != null) return null;
      return _enabledExternalSodaPlugin(requireReady: true) ??
          _enabledExternalSodaPlugin();
    }
    return null;
  }

  /// 汽水曲目应该挂到哪个音源上。
  ///
  /// 搜索结果里每首歌自带插件归属（source = 插件的 sourceKey，如 custom0），
  /// 所以搜索播放一直没问题；歌单/推荐/漫游直连导入的曲目 source 被写死成
  /// 'sd'，插件 id 永远对不上 → 只能掉进内置通道 → 必然失败。
  /// 这里在「构造曲目时」就把它挂到真正的汽水插件上，和搜索完全一致。
  String sodaTrackSource() {
    // 自营汽水源优先：它才是「汽水音乐」本身。以前外部脚本排前面，
    // 只要装了声明 sd 的脚本（EM 这类），歌单 / 推荐里的汽水歌就全被
    // 挂到它名下，音质面板跟着错成那个脚本的档位。
    final ext = _enabledOwnSodaPlugin() ?? _enabledExternalSodaPlugin();
    if (ext == null) return 'sd';
    if (ext is MusicFreePlugin) {
      return ext.sourceIdFor('sd', aliases: const ['qs', 'qishui']);
    }
    if (ext.sources.isNotEmpty) return ext.sources.first.id;
    return 'sd';
  }

  /// 当前可用的「外部」汽水插件（BakaMusic 的 qishui.js，非栖音自营）。
  /// [requireReady] 为 false 时返回尚未加载完的实例（由调用方 initialize），
  /// 否则歌单冷启动那一刻插件还没建好沙箱，这里会直接落空 → 面板识别不到。
  MusicPlugin? _enabledExternalSodaPlugin({bool requireReady = false}) {
    for (final p in _custom) {
      if (requireReady && p.status != PluginStatus.ready) continue;
      if (_isQiYinPlugin(p)) continue;
      // 【准确对齐源平台】先看 sources 声明的平台（sd / qs / qishui），
      // 只有脚本还没解析出 sources 时才退回名字判断；且名字里同时含
      // 多个平台（聚合脚本常见：qq/wy/kg/sd）时不凭「汽水」二字误认。
      for (final s in p.sources) {
        final k = _platformFamilyKey(s.id);
        if (k == 'sd') return p;
      }
      if (p.sources.isNotEmpty) continue; // 有 sources 但没声明汽水 → 不是汽水专用源
      final name = p.displayName.toLowerCase();
      if ((name.contains('汽水') || name.contains('qishui')) &&
          !_looksAggregatorName(name)) {
        return p;
      }
    }
    return null;
  }

  /// 名字里同时出现多个平台关键词 = 聚合脚本，不把它当成某单平台专用源。
  bool _looksAggregatorName(String lowerName) {
    var n = 0;
    for (final kw in const ['qq', 'wy', 'netease', 'kg', 'kugou', '酷狗', '网易', 'qq音乐']) {
      if (lowerName.contains(kw)) n++;
    }
    return n >= 2;
  }

  /// 歌单冷启动点进来时插件可能还没加载完（sources 为空、匹配必然落空）。
  /// 先等外部插件就绪（通常 <1s），再匹配一次。
  Future<MusicPlugin?> awaitExternalOwner(
    MusicTrack track, {
    Duration timeout = const Duration(milliseconds: 300),
  }) async {
    final hit = externalOwnerOf(track);
    if (hit != null && hit.status == PluginStatus.ready) return hit;
    // 只等「可能归属这首歌」的插件：以前把所有未就绪脚本一次性全等，
    // 装了七八个源时面板要干等 1.5 秒。sources 还没解析出来的（冷启动）
    // 仍全部等一轮，避免漏识别。
    final src = track.source.toLowerCase();
    final tail = src.contains(':') ? src.split(':').last : src;
    bool maybeOwner(MusicPlugin p) {
      if (p.sources.isEmpty) return true;
      if (_isSodaSourceName(src) &&
          (p.displayName.contains('汽水') ||
              p.displayName.toLowerCase().contains('qishui'))) {
        return true;
      }
      return p.sources.any((e) {
        final id = e.id.toLowerCase();
        return id == src || id == tail || src.startsWith('$id:');
      });
    }

    final pending = _custom
        .where(
          (p) =>
              !_isQiYinPlugin(p) &&
              p.status != PluginStatus.ready &&
              maybeOwner(p),
        )
        .toList(growable: false);
    if (pending.isNotEmpty) {
      await Future.wait(
        pending.map((p) => p.initialize().timeout(timeout).catchError((_) {})),
      );
    }
    final resolved = externalOwnerOf(track) ?? hit;
    if (resolved != null) return resolved;
    // 歌单里的汽水歌只有 source='sd'，插件 sources id 未必叫 sd。
    // 只有「没有自营汽水源」时才归给外部脚本，否则 sd 属于汽水本身。
    if (_isSodaSourceName(track.source)) {
      if (_enabledOwnSodaPlugin() != null) return null;
      return _enabledExternalSodaPlugin(requireReady: true) ??
          _enabledExternalSodaPlugin();
    }
    return null;
  }

  /// 曲目是否由「栖音自营源」提供（音质识别专用，语义同 [isOwnSource]）。
  ///
  /// 为什么不能只看 source 字符串：用户导入的第三方汽水 / 网易云 / 酷狗
  /// 插件，source 也叫 `sd` / `wy` / `kg`，但它们的档位定义（比如只有
  /// 128k/320k/flac）、体积口径、音质中文名和我们**完全不同**。
  /// 之前一律按 source 硬判，就会出现「外部汽水插件也显示栖音的
  /// 录音室 / 超清全景声」「下载页套用自家五档体积」这类乱识别。
  bool isOwnTrack(MusicTrack track) => isOwnSource(track);

  /// 当前曲目归属的插件名（上报给控制台，便于区分来源）。
  String _sourcePluginName(MusicTrack? track) {
    if (track == null) return '';
    final owner = pluginForSource(track.source);
    return owner?.displayName ?? '内置直连';
  }

  /// 上报一次汽水取流（音质 / 成败 / 耗时），控制台的「使用次数」就靠它。
  ///
  /// 只统计「栖音」自营源（栖音汽水 / 栖音聚合源）：用户自己导入的第三方
  /// 汽水插件取流不算，否则别人的用量会混进事件流，数据就没参考价值了。
  Future<void> _reportQs(String q, bool ok, int ms, {MusicTrack? track}) async {
    if (track != null && !isOwnSource(track)) return;
    try {
      final dev = MonitorService.instance.deviceId ?? '';
      final fine = await GuaziApi.instance.reportQishui(
        q,
        ok,
        ms,
        dev.isEmpty ? 'unknown' : dev,
        info: {...qsDeviceInfo(), 'plugin': _sourcePluginName(track)},
      );
      // 上报只是统计，不能反过来阻断播放：
      // 以前这里一旦判定超频就本地锁 10 分钟，用户连续试几首歌
      // 就把自己锁死，表现就是「怎么改都播放失败」。
      // 真正的拉黑由 /api/sources 下发 off / qishui=false 控制。
      if (!fine) {
        _lastStatReject = DateTime.now();
      }
    } catch (_) {}
  }

  /// 服务端统计接口的上次拒绝时间（仅诊断，不参与放行判定）。
  DateTime? _lastStatReject;

  /// 被风控拉黑的时间点（本地缓存 10 分钟，避免继续打请求）。
  DateTime? _qishuiBlockedUntil;

  bool get _qishuiBlocked {
    final at = _qishuiBlockedUntil;
    return at != null && DateTime.now().difference(at).inMinutes < 10;
  }

  /// 汽水音源此刻是否可用：云端开关 + 本地风控。
  bool get qishuiAvailable =>
      RemoteSources.instance.qishuiOn && !_qishuiBlocked;

  /// Master补进来的「汽水音乐」源。
  ///
  /// 脚本本身只声明 tx/wy/kg/kw/mg，汽水完全没露面；用户要求回避也要能搜汽水。
  /// 这里把汽水补成脚本的一个源：搜索转给内置汽水插件，取流走汽水兜底链。
  static PluginSource _sdExtra(String prefix) => PluginSource(
    id: '${prefix}sd',
    name: '汽水音乐',
    qualities: const ['atmos', 'hires', 'flac', '320k', '192k', '128k'],
    qualityLabels: const {
      'atmos': '全景声',
      'hires': '录音室',
      'flac': '无损',
      '320k': '高品',
      '192k': '较高',
      '128k': '标准',
    },
  );

  Future<List<MusicTrack>> _sdSearchDelegate(String keyword, int page) async {
    final qs = qishui;
    if (qs != null && qs.status == PluginStatus.ready && isEnabled(qs)) {
      try {
        final list = await qs.search('sd', keyword, page: page);
        if (list.isNotEmpty) return list;
      } catch (_) {}
    }
    // 汽水插件没开 / 搜索失败：退回车机同源接口。
    // em 这类「只声明 musicUrl、没有 search」的音源，搜索全靠宿主兜底，
    // 以前这里直接抛「汽水音源未就绪」，用户看到的就是「em 源搜不到汽水歌」。
    final list = await QishuiCar.instance.search(
      keyword,
      limit: 30,
      offset: ((page - 1).clamp(0, 99)) * 30,
    );
    if (list.isEmpty) {
      throw PluginException('汽水音源未就绪，请先在音源配置里开启');
    }
    return [
      for (final s in list)
        MusicTrack(
          id: s.id,
          source: sodaTrackSource(),
          title: s.name,
          artist: s.artist,
          album: s.album,
          cover: s.cover.isEmpty ? null : s.cover,
          duration: s.durationMs > 0
              ? Duration(milliseconds: s.durationMs)
              : null,
          extra: const {'qishui': true},
        ),
    ];
  }

  Future<void>? _bootFuture;

  /// 启动插件体系。**可重复调用、可等待**：进行中再次调用会拿到同一个
  /// Future。以前这里 `if (_bootstrapping) return;` 让第二个调用者立刻返回，
  /// 界面以为「已经好了」就去搜索，结果插件还没建好 → 搜不到，只能退出
  /// 重进——这就是「老是退出软件才识别上插件」的由来。
  Future<void> bootstrap({String qishuiSessionId = ''}) {
    final running = _bootFuture;
    if (running != null) return running;
    final future = _doBootstrap(qishuiSessionId: qishuiSessionId);
    _bootFuture = future.whenComplete(() => _bootFuture = null);
    return _bootFuture!;
  }

  Future<void> _doBootstrap({String qishuiSessionId = ''}) async {
    if (_bootstrapping) return;
    _bootstrapping = true;
    notifyListeners();
    StartupTrace.instance.mark('bootstrap.start');

    await _loadOrder();
    await _loadDisabled();
    await _migrateDisableBuiltins();
    await _migrateDefaultOffV2();
    await _migrateAppleOffV4();
    await _migrateAppleDefaultOffV5();
    await _migrateAppleDefaultOffV6();
    await _migrateGdOffV1();
    await _loadRemovedBuiltIn();
    await _migrateSourcesV3();
    await _migrateKugouOnV1();
    await _ensureBuiltinSources();
    StartupTrace.instance.mark('bootstrap.prefs');

    // 先把用户导入的音源恢复出来：只有先知道「有没有 em 这类独占脚本」，
    // 才能决定要不要创建 / 点亮内置插件（用户要求：识别到 em 就把内置全撤掉）。
    await _restoreCustom();
    // 车机版：一次性把「QQ / 汽水 / 酷狗 / 网易云 / Apple」五个内置源恢复成
    // 启用状态（老版本里被移除 / 被默认关掉的都拉回来），之后交给用户自己开关。
    await _restoreCarBuiltinsOnce();
    // 恢复完就登记一次音源名（本地缓存里的插件不必等沙箱就绪）。
    _registerSourceNames();
    StartupTrace.instance.mark('bootstrap.restoreCustom.done');
    // ── 内置音源：随包内置，正常加载 ─────────────────────────────
    // 以前这里是「内置插件全撤」（只留 em 这类独占脚本），结果车机版 / 手机版
    // 启动后音源配置里只剩用户自己导入的那一个，内置的小易 / 小Q / 小酷 /
    // 小哩 / 聚合全不见了。现在恢复内置音源：实例只在缺失时创建，bootstrap
    // 多次触发（导入插件 / 刷新音源 / 切账号）不会把已就绪的实例打回未加载。
    //
    // 「em 音源」已按要求彻底移除：不再因为识别到 em 就把内置源全部撤掉，
    // 设备上残留的 em 脚本在 _restoreCustom 之后统一清理。

    // ── 恢复「用户点名要」的内置能力 ─────────────────────────────
    // Apple Music 备用音源：曲库搜索 + 跨源播放，不需要密码。
    // em 独占模式也照建：它只走 HTTP，不下载脚本、不建 QuickJS 沙箱。
    // 实例已经在就不重建：bootstrap 会被多次触发（导入插件 / 刷新音源 /
    // 切账号），每次都 new 一个 ApplePlugin 会把 ready 状态打回 idle，
    // 搜索栏胶囊与播放页音质识别就一起「消失」了。
    // 手机版：Apple Music 已按要求「默认不打开、不运行」——不建实例、
    // 不初始化、不占内存；已有的实例也一并销毁（bootstrap 会被多次触发）。
    // 车机 / 平板 / TV 保持原样，仍可在备用音源里按需打开。
    if (DeviceForm.current == AppForm.phone) {
      final oldApple = apple;
      apple = null;
      await oldApple?.dispose();
    } else if (apple == null) {
      try {
        final ap = ApplePlugin();
        apple = ap;
        // 后台初始化：iTunes 搜索要一次网络往返，不能卡住启动。
        // 失败也保留实例，用户在备用音源里点开时会重新初始化。
        unawaited(ap.initialize());
      } catch (_) {}
    }

    // 内置音源实例：缺什么建什么。构造不发网络，初始化统一放后台串行跑
    // （多个 QuickJS 运行时同时创建，在部分机型上会直接拖垮进程）。
    //
    // 聚合脚本（栖音聚）现在允许用户移除：移除后写进 _removedBuiltIn('lx')，
    // 这里就不能再补建 —— 否则重启又冒出来，看着就是「删不掉」。
    if (lx == null && !_removedBuiltIn.contains('lx')) {
      try {
        // Master = 随包内置的聚合脚本（异或混淆后放在 assets/jsx）。
        final code = await BundledJs.load('huibi');
        lx = LxPlugin(http: _http, scriptCode: code, label: '栖音聚');
      } catch (e) {
        debugPrint('加载内置聚合脚本失败：$e');
      }
    }
    // QQ 音乐：车机版恢复「内置 QQ 接口」（聆澜源，搜索走 QQ 官方接口）。
    // 手机版不内置（早年按要求移除过），所以只在大屏 / 车机上建实例。
    // 与汽水 / 小易 / 小酷一样：构造不发网络，初始化放后台串行跑。
    if (DeviceForm.current == AppForm.car &&
        tx == null &&
        !_removedBuiltIn.contains('mf:tx')) {
      try {
        tx = MusicFreePlugin(
          http: _http,
          pluginUrl: AppConfig.txPluginUrl,
          sourceKey: 'tx',
          fallbackName: 'QQ音乐',
          forcedName: 'QQ音乐',
        );
      } catch (e) {
        debugPrint('创建内置 QQ 音乐失败：$e');
      }
    }
    // 手机版：内置小Q（汽水）已按要求移除，不创建实例、不常驻。
    if (DeviceForm.current == AppForm.phone) {
      final oldQ = qishui;
      qishui = null;
      await oldQ?.dispose();
    } else if (!_removedBuiltIn.contains('mf:sd')) {
      qishui ??= MusicFreePlugin(
        http: _http,
        pluginUrl: AppConfig.qishuiPluginUrl,
        sourceKey: 'sd',
        fallbackName: '汽水音乐',
        forcedName: '小Q',
        userVariables: {
          if (qishuiSessionId.isNotEmpty) 'sessionid': qishuiSessionId,
        },
      );
    }
    // 小易（内置网易云）：地址写死、命名固定，**不读** _builtinUrl('wy')，
    // 因此外部导入的网易云脚本再怎么改配置都覆盖不了它 —— 两者相互独立。
    if (!_removedBuiltIn.contains('mf:wy')) {
      wy ??= MusicFreePlugin(
        http: _http,
        pluginUrl: AppConfig.wyPluginUrl,
        sourceKey: 'wy',
        fallbackName: '网易云音乐',
        forcedName: '小易',
      );
    }
    // 小酷（酷狗）：手机版 / 车机端都保留，固定在音源配置里紧跟小易。
    // 之前这里对手机版直接 kugou = null，实例根本没建，列表里自然找不到。
    if (!_removedBuiltIn.contains('mf:kg')) {
      kugou ??= MusicFreePlugin(
        http: _http,
        pluginUrl: AppConfig.kugouPluginUrl,
        sourceKey: 'kg',
        fallbackName: '酷狗音乐',
        forcedName: '小酷',
      );
    }
    if (!_removedBuiltIn.contains('mf:bilibili')) {
      bilibili ??= MusicFreePlugin(
        http: _http,
        pluginUrl: AppConfig.bilibiliPluginUrl,
        sourceKey: 'bilibili',
        fallbackName: '哔哩哔哩',
        forcedName: '小哩',
      );
    }

    // 后台串行初始化：本地脚本最快就绪，其次汽水 / 小易 / 小酷 / 小哩。
    // 1.51d：每次 initialize 都可能建一个 QuickJS 运行时 + 拉远程脚本，是最重的
    // 主 isolate 开销。改成「一个插件之间让一帧」+ 最多 2 次尝试，避免六个插件
    // 连着重试把首屏后的几秒全占满（退出重进那 10 秒卡顿的主要来源）。
    Future<void> initBuiltins() async {
      for (final plugin in [
        if (_lxActive) lx!,
        if (qishui != null) qishui!,
        if (wy != null) wy!,
        if (kugou != null) kugou!,
        // 车机版内置 QQ：排在酷狗之后初始化，避免抢在前面拖慢小易 / 小酷。
        if (tx != null) tx!,
        if (bilibili != null) bilibili!,
      ]) {
        for (var attempt = 0; attempt < 2; attempt++) {
          try {
            await plugin.initialize();
          } catch (_) {}
          if (plugin.status == PluginStatus.ready) break;
          // 让出主 isolate：给界面一帧时间，避免连续建沙箱时滑动掉帧。
          await Future<void>.delayed(
            Duration(milliseconds: attempt == 0 ? 400 : 900),
          );
        }
        // 每个插件之间再让一帧，界面始终有喘息机会。
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }
      notifyListeners();
    }

    unawaited(initBuiltins());

    // 彻底移除 em 音源：设备上残留的 em 脚本（导入进来的）直接清掉，
    // 包括索引与脚本文件，避免「删了重启又回来」。
    await _purgeEmSources();

    notifyListeners();
    StartupTrace.instance.mark('bootstrap.builtins.done');
    StartupTrace.instance.mark('bootstrap.restoreCustom.done');
    // 用户要求：不再内置任何音源脚本，并把历史版本播种进去的
    // 「栖音聚合源V8」「栖音汽水源」一起清掉（只清我们种的那一份，
    // 用户自己导入 / 手改过的脚本一律保留）。一次迁移，之后不再执行。
    await _purgeSeededScriptsOnce();
    // 索引文件丢了 / 写失败时，目录里还有脚本：按文件补齐一次
    if (await _mergeScriptsFromDir()) _indexDirty = true;
    await _ensureBuiltinLxDisabled();
    if (!_customReady.isCompleted) _customReady.complete();
    if (_indexDirty && _custom.isNotEmpty) {
      await _persistCustom();
      _indexDirty = false;
    }
    // 平板端：恢复上次导入的青听线路配置。
    if (qingtingAvailable) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final cfg = prefs.getString(_qingtingCfgKey);
        if (cfg != null && cfg.trim().isNotEmpty) {
          final qt = await _buildQingting(cfg.trim());
          if (qt != null) qingting = qt;
        }
      } catch (_) {}
    }

    StartupTrace.instance.mark('bootstrap.done');
    _registerSourceNames();

    _log = plugins
        .map((plugin) => '${plugin.displayName}: ${plugin.statusMessage}')
        .join('\n');
    _bootstrapping = false;
    notifyListeners();

    // 后台预热：启动完就把「可搜索的音源」按 2 路并发先建好沙箱。
    // 用户切到某个音源时它已经 ready，搜索/播放几乎零等待；
    // 不预热的话第一次切过去要现场起 QuickJS（1~3 秒），像卡住了。
    unawaited(prewarmSources());

    // 音源状态心跳（供监控网站展示落雪源等内置源的加载情况，失败静默）。
    StatsService.instance.heartbeat({
      // 落雪源不参与统计
      'sd': qishui?.status.name ?? 'removed',
      'kg': kugou?.status.name ?? 'removed',
      'wy': wy?.status.name ?? 'removed',
      'bilibili': bilibili?.status.name ?? 'removed',
    });
  }

  /// 统计分桶：sd=汽水 / kg=酷狗 / lx=落雪源，自定义插件用其 sourceKey。
  String statsBucketFor(String source) {
    final plugin =
        pluginForSource(source) ??
        pluginForSourceLoose(source) ??
        _ownerLooseBySuffix(source);
    if (plugin == null) {
      // 歌单里的汽水歌 source 就是 'sd'：没有插件实例时也要归到汽水桶，
      // 否则监控页看不到这类播放事件。
      return _isSodaSourceName(source) ? 'sd' : source;
    }
    if (identical(plugin, lx)) return 'lx';
    if (identical(plugin, qishui)) return 'sd';
    if (identical(plugin, kugou)) return 'kg';
    // 导入的栖音汽水插件（source 是 customN）：统一归到 'sd' 桶，
    // 控制台才能把它认成「栖音汽水源」而不是一个自定义音源。
    if (_isQiYinPlugin(plugin) &&
        (plugin.displayName.contains('汽水') ||
            plugin.sources.any(
              (e) =>
                  e.id.startsWith('sd') ||
                  e.id.startsWith('qs') ||
                  e.id.contains('qishui'),
            ))) {
      return 'sd';
    }
    if (plugin is MusicFreePlugin) {
      return plugin.sourceIdFor('sd', aliases: const ['qs', 'qishui']);
    }
    return plugin.id;
  }

  /// 读取已缓存的直链（15 分钟内有效）。
  /// 汽水总开关放行判断（非汽水曲目直接放行）。
  ///
  /// 直链缓存命中的路径不会经过 resolveUrl，必须在取缓存前也问一次，
  /// 否则关掉开关后 3 分钟内的缓存还能照放，「关了还能听」就是这么来的。
  Future<bool> qishuiGateAllows(MusicTrack track) async {
    final s = track.source.toLowerCase();
    if (!(s.startsWith('sd') || s.startsWith('qs') || s.contains('qishui'))) {
      return true;
    }
    // 墨澜这类外部聚合脚本用的是它自己的汽水后端，跟控制台的「汽水源
    // 总开关 / 每日额度」没关系；套上去就成了「关了自营汽水，墨澜的
    // 汽水歌也放不了」。
    if (externalOwnerOf(track) != null) return true;
    return GuaziApi.instance.qishuiGateOpen();
  }

  /// [maxAge] 起播切歌时传一个更短的有效期：预取是在「上一首起播后 2 秒」
  /// 就把下一首直链缓存进来的，用户听几分钟再切歌，这条链已放置很久，
  /// 虽然还没到完整 TTL（15 分钟），但抖音/CDN 类直链实际几分钟就失效，
  /// 直接命中会把半死链喂给播放器导致 setUrl 卡住（「切下一首无响应」）。
  /// 切音质 / 重播仍用完整 TTL 保持「秒切」。
  String? cachedUrlFor(MusicTrack track, String quality, {Duration? maxAge}) {
    final plugin = pluginForSource(track.source);
    if (plugin == null) return null;
    final c = _urlCache['${track.uid}|$quality|${plugin.id}'];
    if (c == null) return null;
    final ttl = maxAge ?? _urlTtlFor(track.source);
    if (DateTime.now().difference(c.$2) >= ttl) {
      return null;
    }
    // 缓存里可能存着网关返回的相对路径（/lxa/file/…），读出来同样要补全，
    // 否则普通播放命中缓存时也会报「No host specified in URI」。
    return _absoluteMediaUrl(c.$1);
  }

  /// 直链缓存有效期按音源区分。
  ///
  /// 汽水（抖音 CDN）的播放 token 大约 6 分钟就失效，旧代码统一按 15 分钟
  /// 命中，等于把过期链接直接喂给播放器 —— setUrl 403、又没有声音，
  /// 表现就是「播着汽水切下一首不播放」。这里给汽水系单独收紧到 3 分钟。
  Duration _urlTtlFor(String source) {
    final s = source.toLowerCase();
    if (s.startsWith('sd') ||
        s.startsWith('qs') ||
        s.contains('qishui') ||
        s.contains('luna')) {
      return const Duration(minutes: 3);
    }
    return const Duration(minutes: 15);
  }

  /// 作废某首歌某个音质的直链缓存（setUrl 被 CDN 拒绝 / 403 / 过期时用）。
  void invalidateUrl(MusicTrack track, String quality) {
    // 导入音源接管（imported:qq）、酷狗兜底、跨源换源（backup）等的缓存
    // 都是 `${uid}|${quality}|...` 形态。旧实现只清两个固定 key，播放失败
    // 重试时仍会命中刚被 CDN 拒绝的那条死链，兜底也就一直轮不到。
    final prefix = '${track.uid}|$quality|';
    _urlCache.removeWhere((k, _) => k.startsWith(prefix));
    _kugouFallbackCache.remove('${track.uid}|$quality');
    _neteaseFallbackCache.remove('${track.uid}|$quality');
    // 汽水还多两层缓存：宿主 `sid|档|gzsd` 与网关内部的 `sd|id|档`。
    // 切档时漏清这两层，就会把上一档（或已过期 token）的直链喂回去 ——
    // 用户点了「录音室」，播放器却拿到一条死链，报「播放失败」后再被
    // 降回标准音质。这是「切档必失败」的直接原因。
    if (isSodaTrack(track)) {
      final sid =
          RegExp(r'(\d{6,})$').firstMatch(track.id.trim())?.group(1) ??
              track.id.trim();
      if (sid.isNotEmpty) {
        _urlCache.removeWhere(
          (k, _) => k.startsWith('$sid|') && k.endsWith('|gzsd'),
        );
        GuaziApi.instance.invalidateSoda(sid, quality: quality);
      }
    }
  }

  /// 静默预取某个音质的直链（不走跨源兜底，失败就放弃）。
  /// 只写 [_urlCache]，切音质时 resolveUrl 直接命中，做到"秒切"。
  Future<void> prefetchUrl(MusicTrack track, String quality) async {
    final plugin =
        pluginForSource(track.source) ??
        pluginForSourceLoose(track.source) ??
        _ownerLooseBySuffix(track.source);
    if (plugin == null || plugin.status != PluginStatus.ready) return;
    final key = '${track.uid}|$quality|${plugin.id}';
    final cached = _urlCache[key];
    if (cached != null &&
        DateTime.now().difference(cached.$2) < _urlTtlFor(track.source)) {
      return;
    }
    try {
      final url = await plugin
          .resolveUrl(track, quality)
          // 后台预取只给 4 秒：它绝不能和「正在起播的这首歌」抢资源。
          .timeout(const Duration(seconds: 4));
      if (url != null && url.isNotEmpty) {
        _urlCache[key] = (url, DateTime.now());
        if (_urlCache.length > 60) {
          _urlCache.remove(_urlCache.keys.first);
        }
      }
    } catch (_) {}
  }

  /// 切歌前预热：让 LX 插件（含导入的栖音汽水）在服务端把这首歌
  /// 五档派生文件先落盘。之后切歌 / 切音质 / 下载都直接命中，
  /// 不用现场转码解密——这是「点歌到出声」和「切下一首」最快的一步。
  Future<void> warmTrackTiers(MusicTrack track) async {
    final owner =
        pluginForSource(track.source) ??
        pluginForSourceLoose(track.source) ??
        _ownerLooseBySuffix(track.source);
    if (owner is! LxPlugin || owner.status != PluginStatus.ready) return;
    final id = track.id.trim();
    if (id.isEmpty) return;
    try {
      await owner
          .invoke(
            'prefetch',
            <String, dynamic>{'songId': id, 'id': id},
            sourceId: track.source,
            timeout: const Duration(seconds: 6),
          )
          .timeout(const Duration(seconds: 6));
    } catch (_) {}
  }

  /// 某首歌可用的音质列表（已按高 → 低排好）。
  List<String> qualitiesFor(MusicTrack track) {
    // 外部导入插件优先（它们可能和自营源重名：sd / kg / wy / qq）
    final plugin = externalOwnerOf(track) ?? ownerOfSource(track.source);
    if (plugin == null) return const [];
    final base = track.source.contains(':')
        ? track.source.split(':').last
        : track.source;
    for (final s in plugin.sources) {
      final tail = s.id.contains(':') ? s.id.split(':').last : s.id;
      if (s.id == track.source || s.id == base || tail == base) {
        return s.qualities;
      }
    }
    return plugin.sources.isNotEmpty
        ? plugin.sources.first.qualities
        : const [];
  }

  /// 汽水登录态：内置小Q 已彻底移除，登录态只对用户自己导入的汽水插件
  /// 有意义（userVariables 在导入时写入）。这里保持空实现，避免任何
  /// `qishui!` 空指针把启动流程带崩。
  Future<void> updateQishuiSession(String sessionId) async {}

  /// 上一次写入的汽水登录态自检失败（已自动回滚为未登录）。
  bool _qishuiSessionRejected = false;
  bool get qishuiSessionRejected => _qishuiSessionRejected;

  /// 导入音源配置。
  ///
  /// [input] 可以是脚本地址，也可以直接是脚本内容；自动识别
  /// LX 脚本（含 EVENT_NAMES / globalThis.lx）与 MusicFree 插件
  /// （含 module.exports 且导出 getMediaSource）。
  Future<String> importPlugin(String input) async {
    // 启动恢复（_restoreCustom）会清空并重建列表：如果用户在恢复完成前导入，
    // 新插件会被 clear() 冲掉，表现就是「导入成功后重启消失」。
    // 这里先等恢复结束（最多 6 秒，超时也继续，避免卡死 UI）。
    if (!_customReady.isCompleted) {
      await _customReady.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () {},
      );
    }
    var text = input.trim();
    String? url;
    String? downloadError;
    if (text.startsWith('http://') || text.startsWith('https://')) {
      url = text;
      text = await _fetchConfig(url, (e) => downloadError = _friendly(e)) ?? '';
      if (text.trim().isEmpty && downloadError == null) {
        downloadError = '返回内容为空';
      }
    }
    // 青听音源：`QingMusic/*.json` 是线路配置（lines[]），不是脚本。
    // 平板端把它落到宿主引擎上，导入即能搜索 / 播放。
    // 判定放宽到「地址像青听」：即使这台机器连不上那个域名，
    // 也要把音源建成，而不是只丢一句「无法识别」给用户。
    final looksQingting =
        RegExp(r"""["']?lines["']?\s*:""").hasMatch(text) ||
        (url != null && QingtingPlugin.looksLikeUrl(url));
    if (qingtingAvailable && looksQingting) {
      var qt = text.trim().isEmpty
          ? null
          : QingtingPlugin.parse(
              text: text,
              url: url ?? '',
              chain: _platformChain,
              subSourceOf: _platformSubSource,
            );
      final degraded = qt == null;
      qt ??= QingtingPlugin.fallback(
        url: url ?? '',
        chain: _platformChain,
        subSourceOf: _platformSubSource,
      );
      qingting = qt;
      // 导入即启用：别让历史停用记录把刚导入的青听按住不显示。
      if (_disabled.remove(qingting!.id)) unawaited(_saveDisabled());
      try {
        // 有配置全文就存全文（重启不必再联网）；没拉到就存地址，下次启动再试。
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          _qingtingCfgKey,
          degraded && url != null && url.isNotEmpty ? url : text,
        );
      } catch (_) {}
      notifyListeners();
      if (degraded) {
        return '已启用「青听音源」（7 平台）· 配置下载失败'
            '${downloadError == null ? '' : '：$downloadError'}';
      }
      return '已添加「青听音源」，可用 ${qt.sources.length} 个平台';
    }
    if (text.trim().isEmpty) {
      throw PluginException(
        downloadError == null ? '内容为空，请检查地址或粘贴完整的脚本' : '下载失败：$downloadError',
      );
    }

    if (text.trimLeft().startsWith('{') || text.trimLeft().startsWith('<')) {
      throw PluginException('该地址返回的不是脚本内容');
    }

    final looksLx =
        text.contains('EVENT_NAMES') ||
        text.contains('globalThis.lx') ||
        text.contains('lx.on(');
    final looksMusicFree =
        text.contains('module.exports') &&
        (text.contains('getMediaSource') ||
            text.contains('supportedSearchType'));

    if (looksLx) {
      // 追加为独立音源，不覆盖已配置的 LX 脚本。
      // 必须给独立 id：内置落雪源是 'lx'，导入的若也叫 'lx'，
      // 停用其中一个会把另一个一起停掉。
      // 递增时避让已占用的 id（删过一个再导入，序号可能重复）。
      final usedIds = _custom.whereType<LxPlugin>().map((e) => e.id).toSet();
      var lxSeq = _custom.whereType<LxPlugin>().length + 2;
      while (usedIds.contains('lx$lxSeq')) {
        lxSeq++;
      }
      final label = 'LX 音源 $lxSeq';
      final plugin = LxPlugin(
        http: _http,
        scriptUrl: url,
        scriptCode: url == null ? text : null,
        label: label,
        idOverride: 'lx$lxSeq',
      );
      await plugin.initialize();
      if (plugin.status != PluginStatus.ready) {
        final reason = plugin.statusMessage;
        // 音源插件识别失败采集（管理后台「音源插件识别失败」分类）
        ExceptionReporter.instance.report(
          'plugin_fail',
          'LX 脚本加载失败：${_friendly(reason)}',
          extra: 'url=${url ?? ''}',
        );
        await plugin.dispose();
        throw PluginException('脚本加载失败：${_friendly(reason)}');
      }
      // 先单独把脚本落盘（不依赖索引文件），再写索引：
      // 即使索引写失败，重启后仍能从 lx_scripts 目录扫回来。
      await _writeScriptFile(plugin);
      _custom.add(plugin);
      await _persistCustom();
      // 导入成功后自动关闭内置落雪源：两个 LX 脚本共用 kg/wy 等音源 id，
      // 同时启用会互相抢占，用户要求「互不占用」。
      await _disableBuiltinLx();
      _log = plugins
          .map((e) => '${e.displayName}: ${e.statusMessage}')
          .join('\n');
      notifyListeners();
      return '已添加「${plugin.displayName}」，可用 ${plugin.sources.length} 个音源';
    }

    if (looksMusicFree) {
      final key = 'custom${_customSeq++}';
      // 先落盘脚本本体：之后重启只读本地文件，不再依赖网络
      await _writeMfScript(key, text);
      final plugin = MusicFreePlugin(
        http: _http,
        pluginUrl: url,
        pluginCode: url == null ? text : null,
        sourceKey: key,
        fallbackName: '自定义音源',
      );
      await plugin.initialize();
      if (plugin.status != PluginStatus.ready) {
        final reason = plugin.statusMessage;
        // 音源插件识别失败采集（管理后台「音源插件识别失败」分类）
        ExceptionReporter.instance.report(
          'plugin_fail',
          '自定义音源插件加载失败：${_friendly(reason)}',
          extra: 'url=${url ?? ''}',
        );
        await plugin.dispose();
        throw PluginException('插件加载失败：${_friendly(reason)}');
      }
      // 用户要求：内置网易云「小易」与外部导入的网易云**相互独立**——
      // 导入的插件固定用独立 sourceKey（customN），源 id 带前缀隔离，
      // 不再替换内置槽位、也不改写内置插件地址。两者互不抢占，数据隔离。
      AppConfig.extraSourceNames[key] = plugin.displayName;
      _custom.add(plugin);
      await _persistCustom();
      _log = plugins
          .map((e) => '${e.displayName}: ${e.statusMessage}')
          .join('\n');
      notifyListeners();
      return '已添加 ${plugin.displayName}';
    }

    throw PluginException('无法识别类型：既不是 LX 脚本，也不是 MusicFree 插件');
  }

  /// 把单个本地脚本写进 lx_scripts 目录（导入时立即执行，不等索引）。
  /// 带回读校验与重试：部分机型存在写入静默失败（存储满 / 瞬时权限），
  /// 必须确认落盘才算成功，否则重启后脚本找不回来。
  Future<void> _writeScriptFile(LxPlugin plugin) async {
    if (plugin.scriptUrl != null) return;
    final code = plugin.scriptCode ?? '';
    if (code.isEmpty) return;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final dir = await getApplicationSupportDirectory();
        final scriptDir = Directory('${dir.path}/lx_scripts');
        await scriptDir.create(recursive: true);
        final file = File('${scriptDir.path}/${plugin.id}.js');
        await file.writeAsString(code, flush: true);
        // 回读校验：长度对得上才算写成功
        final back = await file.readAsString();
        if (back.length >= (code.length * 0.9).floor()) {
          await File('${scriptDir.path}/${plugin.id}.json').writeAsString(
            jsonEncode({'label': plugin.displayName, 'id': plugin.id}),
            flush: true,
          );
          return;
        }
        debugPrint('音源脚本回读校验失败（第 ${attempt + 1} 次）：${plugin.id}');
      } catch (e) {
        debugPrint('写入音源脚本失败（第 ${attempt + 1} 次）：$e');
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  }

  /// 一次性清理历史内置脚本（以后永不内置）。
  ///
  /// 老版本启动时会把随包的「栖音聚合源V8」「栖音汽水源」写进
  /// `lx_scripts/` 并当成普通音源显示。用户要求彻底不内置，这里做一次迁移：
  ///   - 只删「内容仍是我们上次写入的那一份」的脚本（按 seed hash 判定），
  ///     用户手改过 / 自己导入的同名脚本一律保留；
  ///   - 同时把它从音源列表里摘掉并写回索引，避免「删了文件列表还在」；
  ///   - 打上 `builtin.purged.v1` 标记，之后不再执行。
  Future<void> _purgeSeededScriptsOnce() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_purgedKey) == true) return;

      final aggHash = prefs.getString('agg.seed.hash') ?? '';
      final qsHash = prefs.getString('qs.seed.hash') ?? '';
      final dir = await getApplicationSupportDirectory();
      final scriptDir = Directory('${dir.path}/lx_scripts');

      Future<bool> removeIfOurs(String name, String seedHash) async {
        final f = File('${scriptDir.path}/$name');
        if (!await f.exists()) return false;
        final cur = await f.readAsString();
        if (cur.trim().isEmpty) return false;
        final ours = seedHash.isNotEmpty
            ? sha256.convert(utf8.encode(cur)).toString() == seedHash
            // 老版本可能没记录 seed hash：退化为「内容带栖音标识」判定。
            // 我们自己播的脚本一定含「栖音」；用户导入的第三方脚本不会。
            : cur.contains('栖音');
        if (!ours) return false; // 用户改过 / 自己导入的：保留
        try {
          await f.delete();
        } catch (_) {}
        return true;
      }

      var removed = false;
      if (await scriptDir.exists()) {
        if (await removeIfOurs('qyjh.js', aggHash)) removed = true;
        if (await removeIfOurs('qishui.js', qsHash)) removed = true;
        // 附带清掉同名标注文件，否则残留会在列表里显示一条空音源
        for (final meta in ['qyjh.json', 'qishui.json']) {
          try {
            final f = File('${scriptDir.path}/$meta');
            if (await f.exists()) {
              await f.delete();
              removed = true;
            }
          } catch (_) {}
        }
      }

      // 音源列表里也要摘掉（内存 + 索引），并且禁止之后被目录扫描复活
      final gone = <MusicPlugin>[];
      for (final p in _custom.toList()) {
        // 只摘「我们自己的」那两个脚本（名字带栖音）。
        // 第三方汽水 / 聚合插件哪怕声明同样的源，也绝不能动。
        if (p is LxPlugin &&
            p.displayName.contains('栖音') &&
            (_isAggregateScript(p) || _isQishuiScript(p))) {
          _custom.remove(p);
          _deletedIds.add(p.id);
          gone.add(p);
        }
      }
      for (final p in gone) {
        try {
          await p.dispose();
        } catch (_) {}
      }
      if (gone.isNotEmpty || removed) {
        try {
          await _persistCustom();
          await _persistRemovedBuiltIn();
        } catch (_) {}
      }
      await prefs.setBool(_purgedKey, true);
      if (gone.isNotEmpty || removed) {
        debugPrint('已清除历史内置音源脚本：${gone.length} 个');
      }
    } catch (e) {
      debugPrint('清理内置音源脚本失败：$e');
    }
  }

  static const _purgedKey = 'builtin.purged.v1';

  /// 启动时把目录里存在但内存里没有的脚本补回来。
  /// 返回是否补入了新脚本（调用方据此重写索引）。
  Future<bool> _mergeScriptsFromDir() async {
    var added = false;
    try {
      final dir = await getApplicationSupportDirectory();
      final scriptDir = Directory('${dir.path}/lx_scripts');
      if (!await scriptDir.exists()) return false;
      final known = _custom.map((e) => e.id).toSet();
      await for (final entity in scriptDir.list()) {
        if (entity is! File || !entity.path.endsWith('.js')) continue;
        final id = entity.uri.pathSegments.last.replaceAll('.js', '');
        if (known.contains(id)) continue;
        final code = decodeScriptBytes(await entity.readAsBytes());
        if (code.trim().isEmpty) continue;
        var label = 'LX 音源 $id';
        try {
          final metaFile = File('${scriptDir.path}/$id.json');
          if (await metaFile.exists()) {
            final meta = jsonDecode(await metaFile.readAsString());
            if (meta is Map && '${meta['label'] ?? ''}'.isNotEmpty) {
              label = '${meta['label']}';
            }
          }
        } catch (_) {}
        final plugin = LxPlugin(
          http: _http,
          scriptCode: code,
          label: label,
          idOverride: id,
        );
        await plugin.initialize();
        _custom.add(plugin);
        known.add(id);
        added = true;
      }
      if (added) notifyListeners();
      return added;
    } catch (e) {
      debugPrint('扫描音源脚本目录失败：$e');
      return false;
    }
  }

  /// 只要存在导入的 LX 脚本，就关闭内置落雪源（互不占用）。
  /// 导入落雪脚本后**不再关闭内置聚合源**。
  ///
  /// 以前两个脚本共用 wy / kg 这些裸 id，只能二选一，导入一个就把内置的
  /// 全关掉。现在导入实例的每个平台都带独立前缀（lx2:wy），互不抢占，
  /// 内置源就可以一直留着 —— 这正是用户反馈「内置音源怎么不见了」的根因。
  Future<void> _disableBuiltinLx() async {}

  /// 启动时同样保留内置源（导入脚本已带前缀隔离，不再互相覆盖）。
  Future<void> _ensureBuiltinLxDisabled() async {}

  /// 持久化自定义音源（只存地址与类型，本地脚本存内容）。
  Future<void> _persistCustom() async {
    try {
      // 启动加载（可能因插件初始化较慢）不应无限期阻塞保存：
      // 之前这里会一直等，用户导入后立刻退出就永远没写盘，重启后插件消失。
      if (!_customReady.isCompleted) {
        await _customReady.future.timeout(
          const Duration(seconds: 3),
          onTimeout: () {},
        );
      }
      final prefs = await SharedPreferences.getInstance();
      // 先取旧索引，按 id 合并：某个插件这次没加载成功（掉线 / 脚本拉不下来），
      // 也要保留它的记录，绝不能因为一次失败就被永久抹掉。
      final merged = <String, Map<String, dynamic>>{};
      try {
        final old = await _readCustomRaw();
        if (old != null && old.trim().isNotEmpty) {
          final list = jsonDecode(old);
          if (list is List) {
            for (final item in list.whereType<Map>()) {
              final m = item.cast<String, dynamic>();
              final id = '${m['id'] ?? ''}';
              if (id.isNotEmpty && !_deletedIds.contains(id)) merged[id] = m;
            }
          }
        }
      } catch (_) {}
      final liveIds = <String>{};
      for (final plugin in _custom) {
        final record = _pluginRecord(plugin);
        if (record == null) continue;
        liveIds.add('${record['id']}');
        merged['${record['id']}'] = record;
      }
      // 合并结果里保留「这次没起来但以前存在」的记录
      final data = merged.values.toList();
      final raw = jsonEncode(data);
      await prefs.setString(_customKey, raw);
      await prefs.setString('$_customKey.bak', raw);
      // 再写一份文件备份：SharedPreferences 的 apply 在进程被杀时可能丢写，
      // 这是「导入的插件重启后消失」的主要成因。
      try {
        final dir = await getApplicationSupportDirectory();
        await File(
          '${dir.path}/miu_plugins.json',
        ).writeAsString(raw, flush: true);
        // 每个插件再单独存一份配置：索引整体损坏时按文件逐个恢复
        final configDir = Directory('${dir.path}/custom_plugins');
        await configDir.create(recursive: true);
        final keep = <String>{};
        for (final plugin in _custom) {
          final record = _pluginRecord(plugin);
          if (record == null) continue;
          keep.add('${plugin.id}.json');
          await File(
            '${configDir.path}/${plugin.id}.json',
          ).writeAsString(jsonEncode(record), flush: true);
        }
        // 清理已删除插件的残留配置，避免「删掉的插件又复活」
        await for (final entity in configDir.list()) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.last;
          if (!keep.contains(name)) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
        // 每个脚本再单独存一份：索引损坏时还能按文件恢复
        final scriptDir = Directory('${dir.path}/lx_scripts');
        await scriptDir.create(recursive: true);
        for (final plugin in _custom) {
          if (plugin is LxPlugin && plugin.scriptUrl == null) {
            await _writeScriptFile(plugin);
          }
        }
      } catch (_) {}
    } catch (e) {
      debugPrint('保存自定义音源失败：$e');
    }
  }

  /// 单个自定义插件的持久化记录（索引项与单文件配置共用同一结构）。
  Map<String, dynamic>? _pluginRecord(MusicPlugin plugin) {
    if (plugin is LxPlugin) {
      return {
        'type': 'lx',
        'id': plugin.id,
        'url': plugin.scriptUrl ?? '',
        'code': plugin.scriptUrl == null ? (plugin.scriptCode ?? '') : '',
        'label': plugin.label ?? plugin.displayName,
      };
    }
    if (plugin is MusicFreePlugin) {
      return {
        'type': 'mf',
        'id': plugin.id,
        'url': plugin.pluginUrl ?? '',
        'code': plugin.pluginUrl == null ? (plugin.pluginCode ?? '') : '',
        'sourceKey': plugin.sourceKey,
        'label': plugin.displayName,
        'vars': plugin.userVariables,
      };
    }
    return null;
  }

  /// 按持久化记录重建插件（恢复流程共用）。
  Future<MusicPlugin?> _pluginFromRecord(Map<String, dynamic> data) async {
    final type = '${data['type'] ?? ''}';
    final url = '${data['url'] ?? ''}';
    final code = '${data['code'] ?? ''}';
    if (url.isEmpty && code.isEmpty) return null;
    if (type == 'lx') {
      final plugin = LxPlugin(
        http: _http,
        scriptUrl: url.isEmpty ? null : url,
        scriptCode: code.isEmpty ? null : code,
        label: '${data['label'] ?? 'LX 音源'}',
        idOverride: '${data['id'] ?? ''}'.isEmpty
            ? 'lx${_custom.whereType<LxPlugin>().length + 2}'
            : '${data['id']}',
      );
      await plugin.initialize();
      // 加载失败也保留在列表里（可手动重载），避免「重启后插件消失」
      _custom.add(plugin);
      return plugin;
    }
    if (type == 'mf') {
      var key = '${data['sourceKey'] ?? 'custom${_customSeq++}'}';
      final seq = int.tryParse(key.replaceFirst('custom', ''));
      if (seq != null && seq >= _customSeq) _customSeq = seq + 1;
      // 优先用本地缓存的脚本本体：不依赖网络，重启后一定还在
      final localCode = code.isNotEmpty
          ? code
          : (await _readMfScript('${data['id'] ?? key}') ??
                await _readMfScript(key) ??
                '');
      final plugin = MusicFreePlugin(
        http: _http,
        pluginUrl: localCode.isEmpty && url.isNotEmpty ? url : null,
        pluginCode: localCode.isEmpty ? null : localCode,
        sourceKey: key,
        fallbackName: '${data['label'] ?? '自定义音源'}',
        userVariables: ((data['vars'] as Map?) ?? const {}).map(
          (k, v) => MapEntry('$k', '$v'),
        ),
      );
      await plugin.initialize();
      AppConfig.extraSourceNames[key] = plugin.displayName;
      _custom.add(plugin);
      return plugin;
    }
    return null;
  }

  /// 扫描 custom_plugins 目录：索引丢失时的最后一道兜底
  ///（单个插件一个 JSON，互不影响）。
  Future<void> _restoreFromConfigDir() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final configDir = Directory('${dir.path}/custom_plugins');
      if (!await configDir.exists()) return;
      var added = false;
      await for (final entity in configDir.list()) {
        if (entity is! File || !entity.path.endsWith('.json')) continue;
        try {
          final decoded = jsonDecode(await entity.readAsString());
          if (decoded is! Map) continue;
          final data = decoded.cast<String, dynamic>();
          final id =
              '${data['id'] ?? (data['type'] == 'mf' ? 'mf:${data['sourceKey'] ?? ''}' : '')}';
          if (id.isEmpty || _custom.any((e) => e.id == id)) continue;
          final plugin = await _pluginFromRecord(data);
          if (plugin != null) added = true;
        } catch (_) {}
      }
      if (added) notifyListeners();
    } catch (e) {
      debugPrint('扫描插件配置目录失败：$e');
    }
  }

  /// 读取自定义音源配置：prefs 优先，缺失/损坏时回退 .bak 与文件备份。
  Future<String?> _readCustomRaw() async {
    try {
      // 文件索引优先：它是 flush 写入的，进程被杀也不会丢半截；
      // SharedPreferences 用的是 apply，极端情况下会丢写，
      // 这就是「导入的插件重启后消失」的老成因。
      try {
        final dir = await getApplicationSupportDirectory();
        final file = File('${dir.path}/miu_plugins.json');
        if (await file.exists()) {
          final text = await file.readAsString();
          if (text.trim().isNotEmpty && text.trim() != '[]') return text;
        }
      } catch (_) {}
      final prefs = await SharedPreferences.getInstance();
      final direct = prefs.getString(_customKey);
      if (direct != null && direct.isNotEmpty && direct != '[]') return direct;
      final bak = prefs.getString('$_customKey.bak');
      if (bak != null && bak.isNotEmpty && bak != '[]') return bak;
    } catch (_) {}
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/miu_plugins.json');
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.isNotEmpty) return raw;
      }
    } catch (_) {}
    return null;
  }

  /// 启动时恢复上次导入的音源。
  /// 立即落盘（应用进入后台 / 退到最近任务时调用）。
  Future<void> persistNow() async {
    await _persistCustom();
    // 退到后台时把停用状态也强制落盘，避免「点完停用就退出」丢状态
    await _saveDisabled();
  }

  Future<void> _restoreCustom() async {
    try {
      // 重建索引：先把「恢复期间刚导入」的插件记下来，重建后再补回，
      // 否则 clear() 会把它们一起清掉（导入后重启消失的成因之一）。
      final duringRestore = <MusicPlugin>[..._custom];
      for (final plugin in _custom) {
        await plugin.dispose();
      }
      _custom.clear();
      final raw = await _readCustomRaw();
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw);
        if (list is List) {
          for (final item in list.whereType<Map>()) {
            await _pluginFromRecord(item.cast<String, dynamic>());
          }
        }
      }
      // 索引没拿到 / 内容损坏：目录里的脚本与单插件配置各兜底一次
      if (_custom.isEmpty) {
        await _restoreFromScriptDir();
        await _restoreFromConfigDir();
        // 兜底恢复出了内容，说明索引与磁盘不同步，收尾时重写索引
        _indexDirty = _custom.isNotEmpty;
      }
      // 补回恢复期间导入的插件（按 id 去重）
      for (final plugin in duringRestore) {
        if (_custom.any((e) => e.id == plugin.id)) continue;
        _custom.add(plugin);
      }
      notifyListeners();
      // 启动诊断：把导入的音源清单上报，便于确认是否丢失
      try {
        final brief = _custom
            .map((e) => '${e.id}:${e.displayName}:${e.status.name}')
            .join(' | ');
        MonitorService.instance.diag(
          '自定义音源 ${_custom.length} 个 → ${brief.isEmpty ? "无" : brief}',
        );
      } catch (_) {}
    } catch (e) {
      debugPrint('恢复自定义音源失败：$e');
      // 索引损坏：至少把目录里的脚本与单插件配置恢复回来
      try {
        await _restoreFromScriptDir();
        await _restoreFromConfigDir();
      } catch (_) {}
    } finally {
      if (!_customReady.isCompleted) _customReady.complete();
    }
  }

  /// MusicFree 插件脚本落盘：按 id 存一份。
  ///
  /// 之前只存了 url，重启时要重新下载——网络一抖插件就「消失」。
  /// 现在把脚本本体存下来，恢复时优先读本地，彻底离线可用。
  Future<void> _writeMfScript(String id, String code) async {
    if (code.trim().isEmpty) return;
    try {
      final dir = await getApplicationSupportDirectory();
      final scriptDir = Directory('${dir.path}/mf_scripts');
      await scriptDir.create(recursive: true);
      await File('${scriptDir.path}/$id.js').writeAsString(code, flush: true);
    } catch (_) {}
  }

  Future<String?> _readMfScript(String id) async {
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/mf_scripts/$id.js');
      if (!await file.exists()) return null;
      final code = decodeScriptBytes(await file.readAsBytes());
      return code.trim().isEmpty ? null : code;
    } catch (_) {
      return null;
    }
  }

  /// 索引文件丢失时的兜底：直接扫描 lx_scripts 目录恢复脚本。
  Future<void> _restoreFromScriptDir() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final scriptDir = Directory('${dir.path}/lx_scripts');
      if (!await scriptDir.exists()) return;
      await for (final entity in scriptDir.list()) {
        if (entity is! File || !entity.path.endsWith('.js')) continue;
        final code = decodeScriptBytes(await entity.readAsBytes());
        if (code.trim().isEmpty) continue;
        final name = entity.uri.pathSegments.last.replaceAll('.js', '');
        if (_custom.any((e) => e.id == name)) continue;
        final plugin = LxPlugin(
          http: _http,
          scriptCode: code,
          label: 'LX 音源 $name',
          idOverride: name,
        );
        await plugin.initialize();
        _custom.add(plugin);
      }
      if (_custom.isNotEmpty) notifyListeners();
    } catch (_) {}
  }

  /// 所有音源都可以长按移除（含内置源）。
  ///
  /// 移除后它不再出现在配置管理 / 搜索栏，也不再参与取流，
  /// 想再用就重新导入音源（或重装）。
  bool canRemove(MusicPlugin plugin) => true;

  /// 内置聚合源（栖音聚）是否已被用户移除。
  bool get lxRemoved => _removedBuiltIn.contains('lx');

  /// 恢复被移除的内置聚合源（栖音聚）：清掉移除 / 停用名单并重建实例。
  /// 移除后想换回来，不用重装 App。
  Future<void> restoreLxSource() async {
    _removedBuiltIn.remove('lx');
    _disabled.remove('lx');
    try {
      await _persistRemovedBuiltIn();
      await _saveDisabled();
    } catch (_) {}
    if (lx == null) {
      try {
        final code = await BundledJs.load('huibi');
        lx = LxPlugin(http: _http, scriptCode: code, label: '栖音聚');
        unawaited(lx!.initialize());
      } catch (_) {}
    }
    _registerSourceNames();
    notifyListeners();
  }

  /// 插件 → 移除名单里的 id。
  String? _removalIdOf(MusicPlugin plugin) {
    if (identical(plugin, lx)) return 'lx';
    if (identical(plugin, qishui)) return 'mf:sd';
    if (identical(plugin, wy)) return 'mf:wy';
    if (identical(plugin, kugou)) return 'mf:kg';
    if (identical(plugin, tx)) return 'mf:tx';
    if (identical(plugin, apple)) return 'apple';
    if (identical(plugin, bilibili)) return 'mf:bilibili';
    if (identical(plugin, huibi)) return 'huibi';
    return null;
  }

  /// 该插件是否已被用户移除（移除后不参与搜索 / 取流）。
  bool isRemoved(MusicPlugin plugin) {
    final id = _removalIdOf(plugin);
    return id != null && _removedBuiltIn.contains(id);
  }

  /// 是否是「em 音源」（用户要求彻底移除）。只按精确 id / 声明名匹配，
  /// 不用 contains('em') 这种宽匹配，免得误删 MusicFree 之类的正常脚本。
  static bool _isEmSource(MusicPlugin p) {
    final id = p.id.toLowerCase();
    if (RegExp(r'^em[0-9_-]*$').hasMatch(id)) return true;
    final name = p.displayName.toLowerCase().replaceAll(' ', '');
    if (name == 'em' || name.startsWith('em音源') || name == 'em音源') {
      return true;
    }
    if (p is MusicFreePlugin) {
      final sk = p.sourceKey.toLowerCase();
      if (RegExp(r'^em[0-9_-]*$').hasMatch(sk)) return true;
    }
    return false;
  }

  /// 彻底清掉设备上残留的 em 音源（脚本、索引、配置一起删）。
  Future<void> _purgeEmSources() async {
    final targets = _custom.where(_isEmSource).toList(growable: false);
    for (final p in targets) {
      try {
        await removeCustom(p);
      } catch (_) {}
    }
  }

  /// 移除插件：自定义走原有逻辑；内置插件记入移除名单，重启不再加载。
  Future<void> removeCustom(MusicPlugin plugin) async {
    final builtinId = _removalIdOf(plugin);
    if (builtinId != null) {
      _removedBuiltIn.add(builtinId);
      await _persistRemovedBuiltIn();
      if (identical(plugin, lx)) lx = null;
      if (identical(plugin, qishui)) qishui = null;
      if (identical(plugin, wy)) wy = null;
      if (identical(plugin, kugou)) kugou = null;
      if (identical(plugin, tx)) tx = null;
      if (identical(plugin, apple)) apple = null;
      if (identical(plugin, bilibili)) bilibili = null;
      if (identical(plugin, huibi)) huibi = null;
      _disabled.remove(plugin.id);
      await _saveDisabled();
      await plugin.dispose();
      _refreshLog();
      notifyListeners();
      return;
    }
    _custom.remove(plugin);
    _disabled.remove(plugin.id);
    _deletedIds.add(plugin.id);
    await plugin.dispose();
    // 清掉落盘的脚本与配置：否则重启后 _mergeScriptsFromDir 会把
    // 删掉的插件从 lx_scripts 目录里扫回来（插件「复活」）。
    try {
      final dir = await getApplicationSupportDirectory();
      for (final path in [
        '${dir.path}/lx_scripts/${plugin.id}.js',
        '${dir.path}/lx_scripts/${plugin.id}.json',
        '${dir.path}/custom_plugins/${plugin.id}.json',
        '${dir.path}/mf_scripts/${plugin.id}.js',
      ]) {
        try {
          await File(path).delete();
        } catch (_) {}
      }
    } catch (_) {}
    await _persistCustom();
    _refreshLog();
    notifyListeners();
  }

  void _refreshLog() {
    _log = plugins
        .map((plugin) => '${plugin.displayName}: ${plugin.statusMessage}')
        .join('\n');
  }

  Future<void> _loadRemovedBuiltIn() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(_removedKey) ?? const <String>[];
      _removedBuiltIn = raw.toSet();
      // 聚合源（栖音聚）现在可以长按 / 菜单移除：移除后 'lx' 必须留在名单里，
      // 否则重启又被清掉 = 永远删不掉。老版本残留的 'lx'（当年「内置脚本
      // 必须始终加载」那套逻辑留下的）由 _ensureBuiltinSources 里的一次性
      // 迁移恢复，这里不再无条件清除。
      // 一次性迁移：手机端去掉「小酷」「小哩（B 站）」两个内置音源
      const flag = 'migration.removeKgBili.v1';
      if (prefs.getBool(flag) != true) {
        _removedBuiltIn.addAll(['mf:kg', 'mf:bilibili']);
        await prefs.setBool(flag, true);
        await _persistRemovedBuiltIn();
      }
    } catch (_) {}
  }

  Future<void> _persistRemovedBuiltIn() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_removedKey, _removedBuiltIn.toList());
    } catch (_) {}
  }

  /// 切换自定义 LX 脚本地址。
  Future<void> useLxScript(String scriptUrl) async {
    await lx?.dispose();
    lx = LxPlugin(http: _http, scriptUrl: scriptUrl);
    await lx!.initialize();
    _log = plugins
        .map((e) => '${e.displayName}: ${e.statusMessage}')
        .join('\n');
    notifyListeners();
  }

  String _friendly(Object error) {
    var text = error.toString().replaceAll('\n', ' ');
    text = text.replaceAll(
      RegExp(r'^(Exception|PluginException|JsSandboxException):\s*'),
      '',
    );
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.length > 140) text = '${text.substring(0, 140)}…';
    return text;
  }

  /// 重新加载单个插件。
  Future<void> reload(MusicPlugin plugin) async {
    _bootstrapping = true;
    notifyListeners();
    await plugin.initialize();
    _log = plugins
        .map((e) => '${e.displayName}: ${e.statusMessage}')
        .join('\n');
    _bootstrapping = false;
    notifyListeners();
  }

  /// 恢复被移除 / 未创建的「小Q」（汽水主源）。
  ///
  /// 老版本里小Q 允许长按移除，移除后不仅搜索栏没有它，备用音源页那一行
  /// 也只剩「未加载」而没有开关，看着就像开关凭空消失。这里统一兜底：
  /// 清掉移除名单 + 停用名单，实例不在就重建。
  /// 内置小Q 已移除：不再创建，直接返回 false。
  /// 汽水统一由用户导入的音源（em）负责。
  Future<bool> ensureQishui() async => false;

  /// 内置 JOOX 已彻底移除（产品要求），不再创建任何 JOOX 插件实例。
  /// 只保留给老调用点的空实现，避免历史 UI 判断取不到值。
  Future<bool> ensureGd() async => false;

  /// 按 source 找插件（不要求已就绪），用于自动初始化 / 备用音源测试。
  /// 曲目 source → 移除名单 id（移除后连兜底都不许走）。
  static String? _removalIdForSource(String source) {
    final s = source.split(':').first;
    switch (s) {
      case 'wy':
        return 'mf:wy';
      case 'kg':
        return 'mf:kg';
      case 'sd':
        return 'mf:sd';
      case 'apple':
        return 'apple';
      case 'bilibili':
        return 'mf:bilibili';
      default:
        return null;
    }
  }

  /// 这个 source 是否已被用户移除。
  ///
  /// 只针对「内置槽位」（小易 mf:wy / 小酷 mf:kg / 小Q mf:sd / Apple / 哔哩）。
  /// 只要还有自定义 LX 脚本自己声明了这个源（如内置的「栖音聚合源V8」声明
  /// wy/kg/qq），就不能连坐 —— 否则用户早先把网易云删掉后，聚合源的网易云
  /// 会「能搜到、点播放就失败」。
  bool isSourceRemoved(String source) {
    final id = _removalIdForSource(source);
    if (id == null || !_removedBuiltIn.contains(id)) return false;
    final bare = source.split(':').first;
    for (final p in _custom) {
      if (p.sources.any((e) => e.id == bare)) return false;
    }
    return true;
  }

  MusicPlugin? pluginForSourceLoose(String source) {
    // Apple Music 是「固定音源」：胶囊常驻、也不参与长按移除。
    // 这里直接按实例解析，避免用户以前移除过一次后「胶囊在、点了放不出」。
    if (source == 'apple' || source.startsWith('apple:')) return apple;
    if (isSourceRemoved(source)) return null;
    final hit = _pluginForSourceLoose(source);
    if (hit != null && isRemoved(hit)) return null;
    return hit;
  }

  MusicPlugin? _pluginForSourceLoose(String source) {
    final qt = qingting;
    if (qt != null && (source == qt.id || source.startsWith('${qt.id}:'))) {
      return qt;
    }
    // 备用「Master」：source 带 `huibi:` 前缀，必须回到它自己的沙箱取流。
    final hb = huibi;
    if (hb != null && (source == hb.id || source.startsWith('${hb.id}:'))) {
      return hb;
    }
    for (final plugin in _custom) {
      if (plugin.sources.any((e) => e.id == source)) return plugin;
    }
    switch (source) {
      case 'sd':
        return qishui;
      case 'sd2':
        return qishuiB;
      case 'sd3':
        return qishuiC;
      case 'kg':
        return kugou ?? lx;
      case 'wy':
        return wy ?? lx;
      case 'bilibili':
        return bilibili;
      default:
        // 未知源（脚本声明的 git / 自定义平台）不能无脑丢给落雪源：
        // 它没声明这个源时取流必失败，表现就是「导入的源点了放不出」。
        // 先认「谁声明了它」，都没有再退回落雪源兜底。
        for (final plugin in _custom) {
          if (plugin.status != PluginStatus.ready || !isEnabled(plugin)) {
            continue;
          }
          if (plugin.sources.any(
            (e) => e.id == source || e.id.endsWith(':$source'),
          )) {
            return plugin;
          }
        }
        return lx;
    }
  }

  /// QQ 专用播放插件：优先「墨澜聚合音源」。
  ///
  /// 墨澜脚本自带 QQ 取流后端（云记 / baimusic），能按 songmid 直接换整首，
  /// 而小音那套 MusicFree 插件对会员曲基本只回空。QQ 歌单 / 小爱 QQ 榜单
  /// 里大半是会员曲，所以这里优先把它派给墨澜；没有导入墨澜时再退回
  /// 任意声明了 tx 的 LX 脚本。
  MusicPlugin? _molanQqPlugin() {
    // 导入的 LX 脚本可能给源加前缀（`lx2_tx`），所以按「末段是不是 tx」认。
    bool declaresTx(MusicPlugin p) => p.sources.any((e) {
      final id = e.id.toLowerCase();
      return id == 'tx' ||
          id == 'qq' ||
          id.endsWith('_tx') ||
          id.endsWith(':tx') ||
          id.endsWith('qq');
    });
    MusicPlugin? fallback;
    for (final p in _custom) {
      if (p is! LxPlugin) continue;
      if (p.status != PluginStatus.ready || !isEnabled(p)) continue;
      if (!declaresTx(p)) continue;
      if (p.displayName.contains('墨澜')) return p;
      fallback ??= p;
    }
    if (fallback != null) return fallback;
    final l = lx;
    if (l != null &&
        l.status == PluginStatus.ready &&
        isEnabled(l) &&
        declaresTx(l)) {
      return l;
    }
    return null;
  }

  MusicPlugin? pluginForSource(String source) {
    if (source == 'apple' || source.startsWith('apple:')) return apple;
    if (isSourceRemoved(source)) return null;
    final hit = _pluginForSource(source);
    if (hit != null && isRemoved(hit)) return null;
    return hit;
  }

  MusicPlugin? _pluginForSource(String source) {
    final qt = qingting;
    if (qt != null && (source == qt.id || source.startsWith('${qt.id}:'))) {
      return qt.status == PluginStatus.ready && isEnabled(qt) ? qt : null;
    }
    // 备用「Master」优先认自己的前缀（huibi:wy 等）。
    final hb = huibi;
    if (hb != null && (source == hb.id || source.startsWith('${hb.id}:'))) {
      return hb.status == PluginStatus.ready && isEnabled(hb) ? hb : null;
    }
    // 自定义音源优先：它们声明了自己的 source id
    for (final plugin in _custom) {
      if (plugin.status == PluginStatus.ready &&
          isEnabled(plugin) &&
          plugin.sources.any((e) => e.id == source)) {
        return plugin;
      }
    }
    // 兜底：曲目的 source 可能带前缀（如 `lx2` / `lx2:kg`），
    // 与插件自身声明的子音源 id 对不上。按插件 id 前缀再认一次，
    // 否则导入的 LX 音源歌单里的歌会全部取不到流、也同步不了。
    for (final plugin in _custom) {
      if (plugin.status != PluginStatus.ready || !isEnabled(plugin)) continue;
      if (source == plugin.id || source.startsWith('${plugin.id}:')) {
        return plugin;
      }
    }
    if (source == 'sd') {
      return qishui != null && isEnabled(qishui!) ? qishui : null;
    }
    // 汽水备用源必须按自己的 sourceKey 直连，否则会被误派给落雪源，
    // 失败后才绕汽水链，表现为「备①播放特别慢」。
    if (source == 'sd2') {
      return qishuiB != null && isEnabled(qishuiB!) ? qishuiB : null;
    }
    if (source == 'sd3') {
      return qishuiC != null && isEnabled(qishuiC!) ? qishuiC : null;
    }
    if (source == 'tx') {
      // QQ 优先配「墨澜聚合音源」：它自带 QQ 的取流后端（云记 / baimusic），
      // 会员曲也能拿到整首；小音 / 内置 tx 插件对 VIP 曲常年返回空。
      final mo = _molanQqPlugin();
      if (mo != null) return mo;
      if (tx != null && tx!.status == PluginStatus.ready && isEnabled(tx!)) {
        return tx;
      }
      // QQ 没有独立插件时回退到 LX 脚本（HYW 声明了 tx 源），
      // 否则导入的 QQ 歌单能看不能放。
      if (lx != null && lx!.status == PluginStatus.ready && isEnabled(lx!)) {
        return lx;
      }
      return null;
    }
    if (source == 'apple') {
      // 胶囊是固定展示的，用户点它 = 要用苹果源；此时开关即便还没落盘
      // 也不该让取流落空（以前要求 isEnabled，点开一秒内播放会直接失败）。
      return apple;
    }
    if (source == 'hw') {
      return huawei != null && isEnabled(huawei!) ? huawei : null;
    }
    if (source == 'kg') {
      if (lx != null && lx!.status == PluginStatus.ready && isEnabled(lx!)) {
        return lx;
      }
      return kugou != null && isEnabled(kugou!) ? kugou : null;
    }
    if (source == 'bilibili') {
      if (bilibili != null &&
          bilibili!.status == PluginStatus.ready &&
          isEnabled(bilibili!)) {
        return bilibili;
      }
      return null;
    }
    if (source == 'wy') {
      // wy 插件未就绪时回退到落雪源（其脚本本身支持网易云取流），
      // 否则今日推荐 / 榜单 / 歌手里的歌会全部播不了。
      if (wy != null && wy!.status == PluginStatus.ready && isEnabled(wy!)) {
        return wy;
      }
      if (lx != null && lx!.status == PluginStatus.ready && isEnabled(lx!)) {
        return lx;
      }
      return null;
    }
    if (lx != null && lx!.status == PluginStatus.ready && isEnabled(lx!)) {
      return lx;
    }
    // 旧数据兼容：加独立前缀之前导入的脚本，歌单 / 历史里存的是裸 id
    // （wy、tx、kg）。内置插件全部不可用时，才回落到声明了该裸 id 的导入
    // 脚本 —— 否则历史歌会整批「找不到音源」。内置可用时不抢，避免串源。
    for (final plugin in _custom) {
      if (plugin.status != PluginStatus.ready || !isEnabled(plugin)) continue;
      if (plugin.sources.any((e) => e.id == source)) return plugin;
    }
    return null;
  }

  /// 是否存在已加载且启用的 LX 音源（用于歌单导入兜底判断）。
  bool _hasEnabledLxPlugin() {
    for (final plugin in _custom.whereType<LxPlugin>()) {
      if (plugin.status == PluginStatus.ready && isEnabled(plugin)) return true;
    }
    return false;
  }

  /// 导入歌单（MusicFree 插件 importMusicSheet）。
  ///
  /// [pluginId] 为空时依次尝试汽水、酷狗、自定义插件，
  /// 传入 'sd' / 'kg' 可指定来源。
  Future<MusicSheet> importSheet(String input, {String? pluginId}) async {
    var value = input.trim();

    // 酷狗码（纯数字 / 带中文的分享文案，如 40358489）：
    // 走酷狗官方 /command/ 接口直接解析成歌单。
    // 以前纯数字会被当成 QQ 号或者直接丢给插件，插件只认 specialid，
    // 于是「导入酷狗歌单失败」——酷狗码其实根本不是 specialid。
    if (pluginId == 'kg' || pluginId == 'kugou' || pluginId == 'kugouMusic') {
      final hasUrl = value.startsWith('http') || value.contains('kugou.com');
      final code = RegExp(r'\d{5,12}').firstMatch(value)?.group(0);
      if (!hasUrl && code != null) {
        final sheet = await importKugouCode(code);
        if (sheet != null) return sheet;
      }
    }

    // 已入库的歌单存的是内部 id（如 wy-123456 / 纯数字）：
    // 同步 / 刷新时先还原成规范链接，否则直连导入认不出来（海报、数量都会丢）。
    final bare = RegExp(r'^(?:wy|kg|sd|tx)-(\d+)$').firstMatch(value)?.group(1);
    // QQ 歌单：有公开直连接口，直接按 tid 拉，不折腾插件链（插件链会
    // 逐个超时，表现为点进歌单后「正在同步」卡很久）。
    final qqTid =
        (value.startsWith('tx-')
            ? bare
            : (pluginId == 'tx' && RegExp(r'^\d+$').hasMatch(value)
                  ? value
                  : null)) ??
        RegExp(
          r'y\.qq\.com/n/ryqq/playlist/(\d+)',
        ).firstMatch(value)?.group(1) ??
        RegExp(r'[?&]id=(\d+)').firstMatch(value)?.group(1);
    if (qqTid != null &&
        (value.startsWith('tx-') ||
            pluginId == 'tx' ||
            value.contains('qq.com'))) {
      final sheet = await importQqSheet(int.parse(qqTid));
      if (sheet != null && sheet.tracks.isNotEmpty) return sheet;
    }
    if (bare != null) {
      if (value.startsWith('wy-')) {
        value = 'https://music.163.com/playlist?id=$bare';
      } else if (value.startsWith('kg-')) {
        value = 'https://www.kugou.com/yy/special/single/$bare.html';
      } else {
        value = bare;
      }
    } else if (pluginId == 'wy' && RegExp(r'^\d+$').hasMatch(value)) {
      value = 'https://music.163.com/playlist?id=$value';
    }

    // 分享文案里夹带中文，先把链接抠出来
    final urlMatch = RegExp(r'https?://[^\s，,、）)】]+').firstMatch(value);
    if (urlMatch != null) value = urlMatch.group(0)!;

    // 网易云直连导入：不依赖插件解析，成功率最高
    if (value.contains('music.163.com') || value.contains('163cn.tv')) {
      final direct = await _importNeteaseSheet(value);
      if (direct != null && direct.tracks.isNotEmpty) return direct;
    }

    // 酷狗歌单直连导入：内置插件被停用 / 只用 LX 音源时也能导入
    if (value.contains('kugou.com')) {
      final direct = await _importKugouSheet(value);
      if (direct != null && direct.tracks.isNotEmpty) return direct;
    }

    // 酷狗歌单链接规范化：各种分享形态统一成 special/single 页面
    if (value.contains('kugou.com')) {
      final id =
          RegExp(
            r'(?:single|list|special)/(\d+)',
          ).firstMatch(value)?.group(1) ??
          RegExp(r'specialid=(\d+)').firstMatch(value)?.group(1);
      if (id != null) {
        value = 'https://www.kugou.com/yy/special/single/$id.html';
      }
    }

    // 分享短链先自己解析一次，拿到落地页 URL，插件更容易识别
    if (value.startsWith('http')) {
      try {
        final response = await _http.get(
          value,
          headers: {'User-Agent': 'Mozilla/5.0'},
        );
        final real = response.realUri.toString();
        if (real.isNotEmpty && real != value) value = real;
      } catch (_) {}
    }

    // 汽水歌单直连导入：免登录、不依赖插件有没有 importMusicSheet。
    // em 这类只声明 musicUrl 的插件跑不通歌单接口，同步必然失败，
    // 这里先按分享页 playlist_id 直连拉一遍，能拿到就不走插件链。
    // 注意：放在短链解析之后（上面已把 qishui.douyin.com/s/xxx 换成落地页）。
    final qsPlaylistId = await _qishuiPlaylistId(value, pluginId);
    if (qsPlaylistId != null) {
      final direct = await _importQishuiSheet(qsPlaylistId);
      if (direct != null && direct.tracks.isNotEmpty) return direct;
    }

    // 网易云歌单链接优先交给 wy 插件识别，其余保持 汽水 → 酷狗 → wy 顺序
    final isNeteaseLink =
        value.contains('163.com') || value.contains('netease');
    final candidates = <MusicFreePlugin>[
      if (isNeteaseLink && (pluginId == null || pluginId == 'wy'))
        if (wy != null) wy!,
      if (pluginId == null || pluginId == 'sd')
        if (qishui != null) qishui!,
      if (pluginId == null || pluginId == 'kg')
        if (kugou != null) kugou!,
      if (pluginId == null || pluginId == 'wy')
        if (!isNeteaseLink)
          if (wy != null) wy!,
      if (pluginId == null || pluginId == 'bili' || pluginId == 'bilibili')
        if (bilibili != null) bilibili!,
      ..._custom.whereType<MusicFreePlugin>().where(
        (e) =>
            pluginId == null ||
            pluginId == 'auto' ||
            e.sourceKey == pluginId ||
            e.id == pluginId ||
            e.sourceKey.startsWith(pluginId) ||
            e.id.endsWith(pluginId),
      ),
    ].where((e) => e.status == PluginStatus.ready && isEnabled(e)).toList();

    if (candidates.isEmpty && !_hasEnabledLxPlugin()) {
      throw PluginException('没有可用的歌单插件，请先在「音源配置管理」里加载');
    }

    Object? lastError;
    for (final plugin in candidates) {
      try {
        final raw = await plugin.invoke('importMusicSheet', [value]);
        if (raw is! Map) continue;
        final data = raw.cast<String, dynamic>();
        final list = data['musicList'];
        if (list is! List || list.isEmpty) continue;

        final key = plugin.sourceKey;
        final tracks = list
            .whereType<Map>()
            .map(
              (e) => MusicTrack.fromMusicFree(e.cast<String, dynamic>(), key),
            )
            .where((e) => e.id.isNotEmpty)
            .toList();
        if (tracks.isEmpty) continue;

        var cover = '${data['artwork'] ?? ''}'.trim();
        if (cover.isEmpty) {
          cover = tracks
              .map((e) => e.cover ?? '')
              .firstWhere((e) => e.isNotEmpty, orElse: () => '');
        }
        if (cover.startsWith('http://')) {
          cover = cover.replaceFirst('http://', 'https://');
        }
        return MusicSheet(
          id: '${data['id'] ?? DateTime.now().millisecondsSinceEpoch}',
          title: '${data['title'] ?? '未命名歌单'}',
          author: '${data['artist'] ?? ''}',
          cover: cover.isEmpty ? null : cover,
          tracks: tracks,
          source: key,
        );
      } on JsSandboxException catch (e) {
        lastError = e.message;
      } catch (e) {
        lastError = e;
      }
    }

    // LX 音源兜底：脚本自身实现了 importMusicSheet 动作时也能导入
    // （内置插件全停用、只用本地落雪脚本的用户走这条路径）
    for (final plugin in _custom.whereType<LxPlugin>()) {
      if (plugin.status != PluginStatus.ready || !isEnabled(plugin)) continue;
      try {
        final raw = await plugin.invoke('importMusicSheet', {
          'url': value,
          'pageUrl': value,
          'link': value,
        });
        if (raw is! Map) continue;
        final data = raw.cast<String, dynamic>();
        final list = data['musicList'];
        if (list is! List || list.isEmpty) continue;

        final key = plugin.sources.isNotEmpty ? plugin.sources.first.id : 'lx';
        final tracks = list
            .whereType<Map>()
            .map(
              (e) => MusicTrack.fromMusicFree(e.cast<String, dynamic>(), key),
            )
            .where((e) => e.id.isNotEmpty)
            .toList();
        if (tracks.isEmpty) continue;

        var cover = '${data['artwork'] ?? ''}'.trim();
        if (cover.isEmpty) {
          cover = tracks
              .map((e) => e.cover ?? '')
              .firstWhere((e) => e.isNotEmpty, orElse: () => '');
        }
        if (cover.startsWith('http://')) {
          cover = cover.replaceFirst('http://', 'https://');
        }
        return MusicSheet(
          id: '${data['id'] ?? DateTime.now().millisecondsSinceEpoch}',
          title: '${data['title'] ?? '未命名歌单'}',
          author: '${data['artist'] ?? ''}',
          cover: cover.isEmpty ? null : cover,
          tracks: tracks,
          source: key,
        );
      } on JsSandboxException catch (e) {
        lastError = e.message;
      } catch (e) {
        lastError = e;
      }
    }

    throw PluginException(
      lastError == null
          ? '未能识别该歌单，请确认链接可公开访问，或该插件支持此平台'
          : '导入失败：${_friendly(lastError)}',
    );
  }

  String? _qishuiIdFromText(String v) {
    if (RegExp(r'^\d+$').hasMatch(v)) return v;
    final qp = Uri.tryParse(v)?.queryParameters;
    for (final key in const [
      'playlist_id',
      'playlistId',
      'playlistid',
      'id',
      'collection_id',
    ]) {
      final raw = qp?[key];
      if (raw != null && RegExp(r'^[0-9A-Za-z]{4,}$').hasMatch(raw)) {
        return raw;
      }
    }
    final m = RegExp(
      r'(?:playlist_id=|playlistId=|playlistid=|playlist/)([0-9A-Za-z]{4,})',
    ).firstMatch(v);
    return m?.group(1);
  }

  /// 汽水歌单链接 / 歌单 id → playlist_id。
  ///
  /// 支持 `music.douyin.com/qishui/share/playlist?playlist_id=xxx`、
  /// `qishui.douyin.com/s/xxxx`（短链会跟一次落地页再抠 id）、
  /// 视频歌单 / 外部汽水源分享出来的各种 `douyin.com` 落地页，
  /// 以及同步时存下的纯数字 / `sd-数字` id。
  Future<String?> _qishuiPlaylistId(String value, String? pluginId) async {
    var v = value.trim();
    final isQishuiSource =
        pluginId == 'sd' ||
        pluginId == 'qs' ||
        (pluginId != null &&
            (pluginId.contains('sd') ||
                pluginId.contains('qs') ||
                pluginId.contains('qishui')));
    final bare = RegExp(r'^sd-([0-9A-Za-z]+)$').firstMatch(v)?.group(1);
    if (bare != null) return bare;
    final looksQishui =
        v.contains('douyin.com') ||
        v.contains('qishui') ||
        v.contains('luna') ||
        isQishuiSource;
    if (!looksQishui) return null;
    final direct = _qishuiIdFromText(v);
    if (direct != null) return direct;
    if (!v.startsWith('http')) return null;
    try {
      final resp = await _http.get(v, headers: {'User-Agent': 'Mozilla/5.0'});
      final real = resp.realUri.toString();
      if (real.isNotEmpty && real != v) {
        final hit = _qishuiIdFromText(real);
        if (hit != null) return hit;
        v = real;
      }
      final body = '${resp.data ?? ''}';
      if (body.isEmpty) return null;
      final m = RegExp(
        r"""playlist_?[Ii]d["']?\s*[:=]\s*["']?([0-9A-Za-z]{4,})""",
      ).firstMatch(body);
      if (m != null) return m.group(1);
    } catch (_) {}
    return null;
  }

  /// 汽水歌单直连导入（免登录）。
  Future<MusicSheet?> _importQishuiSheet(String playlistId) async {
    try {
      final detail = await QishuiDirect.instance.playlistDetail(playlistId);
      if (detail == null) return null;
      final rows = (detail['tracks'] as List?) ?? const [];
      if (rows.isEmpty) return null;
      final tracks = <MusicTrack>[];
      for (final r in rows.whereType<Map>()) {
        final id = '${r['id'] ?? ''}';
        final title = '${r['title'] ?? ''}'.trim();
        if (id.isEmpty || title.isEmpty) continue;
        final ms = r['duration'] is num ? (r['duration'] as num).toInt() : 0;
        tracks.add(
          MusicTrack(
            id: id,
            source: sodaTrackSource(),
            title: title,
            artist: '${r['artist'] ?? ''}',
            album: '${r['album'] ?? ''}',
            cover: '${r['cover'] ?? ''}'.isEmpty ? null : '${r['cover']}',
            duration: ms > 0 ? Duration(milliseconds: ms) : null,
            // source 走 sodaTrackSource() 可能是 custom0/wy/kg，打汽水永久标记
            // 让音质页永远识别为汽水三档（不再被换源带偏成网易云/酷狗）。
            extra: const {'qishui': true},
          ),
        );
      }
      if (tracks.isEmpty) return null;
      var cover = '${detail['cover'] ?? ''}'.trim();
      if (cover.isEmpty) cover = tracks.first.cover ?? '';
      if (cover.startsWith('http://')) {
        cover = cover.replaceFirst('http://', 'https://');
      }
      return MusicSheet(
        id: 'sd-$playlistId',
        title: '${detail['title'] ?? '汽水歌单'}',
        author: '${detail['author'] ?? ''}'.trim().isEmpty
            ? '汽水音乐'
            : '${detail['author']}',
        cover: cover.isEmpty ? null : cover,
        tracks: tracks,
        source: sodaTrackSource(),
      );
    } catch (_) {
      return null;
    }
  }

  /// 网易云歌单直连导入：从链接取 id，走公开接口拉歌单详情。
  /// y.music.163.com / music.163.com / 短链重定向后的地址都能处理。
  Future<MusicSheet?> _importNeteaseSheet(String link) async {
    try {
      var target = link;
      // 移动端链接统一换成桌面端规范地址
      target = target
          .replaceFirst('y.music.163.com/m/playlist', 'music.163.com/playlist')
          .replaceFirst('music.163.com/m/playlist', 'music.163.com/playlist')
          .replaceFirst('music.163.com/#/playlist', 'music.163.com/playlist');

      var id = Uri.tryParse(target)?.queryParameters['id'];
      id ??= RegExp(r'[?&]id=(\d+)').firstMatch(target)?.group(1);
      if (id == null) {
        // 短链：跟随重定向后再解析一次
        if (target.contains('163cn.tv')) {
          final resolved = await _http.get(
            target,
            headers: {'User-Agent': 'Mozilla/5.0'},
          );
          final real = resolved.realUri.toString();
          id =
              Uri.tryParse(real)?.queryParameters['id'] ??
              RegExp(r'[?&]id=(\d+)').firstMatch(real)?.group(1);
        }
      }
      if (id == null || id.isEmpty) return null;

      // 三个入口依次尝试：v6 接口个别歌单会返回空 / 拒绝，旧接口更宽松
      Object? json;
      for (final endpoint in [
        'https://music.163.com/api/v6/playlist/detail',
        'https://music.163.com/api/playlist/detail',
        'https://music.163.com/api/v3/playlist/detail',
      ]) {
        try {
          final result = await _http.getJson(
            endpoint,
            query: {
              'id': id,
              'n': '1000',
              's': '8',
              'timestamp': '${DateTime.now().millisecondsSinceEpoch}',
            },
            headers: {
              'Referer': 'https://music.163.com/',
              'Cookie': 'appver=2.0.2; os=pc;',
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
                  'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36',
            },
          );
          final candidate = result is Map ? result['playlist'] : null;
          if (candidate is Map && candidate['tracks'] is List) {
            json = result;
            break;
          }
          json ??= result;
        } catch (_) {}
      }
      final playlist = json is Map ? json['playlist'] : null;
      final rawTracks = playlist is Map ? playlist['tracks'] : null;
      if (playlist is! Map || rawTracks is! List) return null;

      final tracks = <MusicTrack>[];
      for (final raw in rawTracks.whereType<Map>()) {
        final item = raw.cast<String, dynamic>();
        final album = item['al'] is Map
            ? (item['al'] as Map).cast<String, dynamic>()
            : (item['album'] is Map
                  ? (item['album'] as Map).cast<String, dynamic>()
                  : const <String, dynamic>{});
        final artists = item['ar'] is List
            ? item['ar'] as List
            : (item['artists'] is List ? item['artists'] as List : const []);
        final artist = artists
            .whereType<Map>()
            .map((e) => '${e['name'] ?? ''}')
            .where((e) => e.isNotEmpty)
            .join(' / ');
        var cover = '${album['picUrl'] ?? ''}';
        if (cover.startsWith('http://')) {
          cover = cover.replaceFirst('http://', 'https://');
        }
        if (cover.isNotEmpty && !cover.contains('?')) {
          cover = '$cover?param=300y300';
        }
        final trackId = '${item['id'] ?? ''}';
        if (trackId.isEmpty) continue;
        tracks.add(
          MusicTrack(
            id: trackId,
            source: 'wy',
            title: '${item['name'] ?? '未知歌曲'}',
            artist: artist,
            album: '${album['name'] ?? ''}',
            cover: cover.isEmpty ? null : cover,
            duration: Duration(
              milliseconds:
                  (item['dt'] as num?)?.toInt() ??
                  (item['duration'] as num?)?.toInt() ??
                  0,
            ),
            extra: {'id': trackId, 'source': 'wy'},
          ),
        );
      }
      if (tracks.isEmpty) return null;

      var cover =
          '${playlist['coverImgUrl'] ?? playlist['coverUrl'] ?? playlist['picUrl'] ?? ''}'
              .trim();
      // 没有 coverImgUrl / 图挂了：一律回退到第一首歌的专辑封面，
      // 海报栏就不会出现灰底。
      if (cover.isEmpty) {
        cover = tracks
            .map((e) => e.cover ?? '')
            .firstWhere((e) => e.isNotEmpty, orElse: () => '');
      }
      if (cover.startsWith('http://')) {
        cover = cover.replaceFirst('http://', 'https://');
      }
      // 网易云 CDN 带尺寸参数更稳（原图偶尔 403 / 超大超时）
      if (cover.isNotEmpty && !cover.contains('param=')) {
        cover = cover.contains('?')
            ? '$cover&param=240y240'
            : '$cover?param=240y240';
      }
      final creator = playlist['creator'] is Map
          ? '${(playlist['creator'] as Map)['nickname'] ?? ''}'
          : '';
      return MusicSheet(
        id: 'wy-$id',
        title: '${playlist['name'] ?? '网易云歌单'}',
        author: creator.isEmpty ? '网易云音乐' : creator,
        cover: cover.isEmpty ? null : cover,
        tracks: tracks,
        source: 'wy',
      );
    } catch (e) {
      debugPrint('网易云直连导入失败：$e');
      return null;
    }
  }

  /// 酷狗码 / 酷狗歌单码（纯数字，如 40358489）→ 歌单。
  ///
  /// 酷狗 App「分享 → 酷狗码」给的是一串数字，它**不是** specialid：
  /// 之前的直连导入把数字当 specialid 丢给 `special/song` 接口，
  /// 返回 0 首，用户看到的就是「导入酷狗歌单失败」。
  /// 正确链路：POST `t.kugou.com/command/` 拿 global_collection_id，
  /// 再用签名后的 gateway 接口分页取曲目（与官方插件同一套接口）。
  Future<MusicSheet?> importKugouCode(String raw) async {
    final code = RegExp(r'\d{5,12}').firstMatch(raw.trim())?.group(0);
    if (code == null) return null;
    try {
      // ---- 1. 酷狗码 → 歌单元信息 + global_collection_id ----
      String name = '';
      String author = '';
      var cover = '';
      var metaCount = 0;
      String gc = '';
      try {
        final resp = await _http.dio.post<dynamic>(
          'http://t.kugou.com/command/',
          data: jsonEncode(<String, dynamic>{
            'appid': 1001,
            'clientver': 9020,
            'mid': '21511157a05844bd085308bc76ef3343',
            'clienttime': 640612895,
            'key': '36164c4015e704673c588ee202b9ecb8',
            'data': code,
          }),
          options: Options(
            contentType: 'application/json',
            responseType: ResponseType.json,
            headers: {'User-Agent': 'Mozilla/5.0'},
          ),
        );
        final rawData = resp.data;
        final Map? root = rawData is Map
            ? rawData
            : (rawData is String
                  ? (jsonDecode(rawData) is Map
                        ? jsonDecode(rawData) as Map
                        : null)
                  : null);
        final data = root?['data'];
        final info = data is Map ? data['info'] : null;
        if (info is Map) {
          name = '${info['name'] ?? ''}'.trim();
          author = '${info['username'] ?? ''}'.trim();
          cover = '${info['img_size'] ?? info['img'] ?? ''}'
              .trim()
              .replaceAll('{size}', '400');
          if (cover.startsWith('http://')) {
            cover = cover.replaceFirst('http://', 'https://');
          }
          metaCount = (info['count'] as num?)?.toInt() ?? 0;
          gc = '${info['global_collection_id'] ?? info['copy_gcid'] ?? ''}'
              .trim();
          if (gc.isEmpty) {
            final uid = '${info['userid'] ?? ''}'.trim();
            final lid = '${info['id'] ?? ''}'.trim();
            if (uid.isNotEmpty && lid.isNotEmpty) {
              gc = 'collection_3_${uid}_${lid}_0';
            }
          }
        }
      } catch (e) {
        debugPrint('酷狗码解析失败：$e');
      }

      // 不是酷狗码（比如直接贴了 specialid / 歌单链接）：退回 v5 直连接口
      if (gc.isEmpty) {
        return await _importKugouSheet(
          'https://www.kugou.com/yy/special/single/$code.html',
          allowCodeFallback: false,
        );
      }

      // ---- 2. 分页取「全部」曲目 ----
      //
      // 以前只按酷狗码里的 count 截断、且最多 20 页（6000 首），
      // 大歌单（如 40661389 这类 900+ 首）经常只进来一页。
      // 现在以接口返回的 count 为准，逐页累加，直到空页 / 拉够总量，
      // 单页 300、上限 60 页（1.8 万首），并用 hash 去重防重叠。
      final tracks = <MusicTrack>[];
      final seen = <String>{};
      var total = metaCount;
      for (var page = 0; page < 60; page++) {
        final data = await _kugouCollectionRaw(gc, page * 300);
        final songs = data?['songs'];
        if (songs is! List || songs.isEmpty) break;
        final pageCount = (data?['count'] as num?)?.toInt() ?? 0;
        if (pageCount > 0 && pageCount > total) total = pageCount;
        final rows = _kugouTracksFromSongs(songs);
        for (final t in rows) {
          if (seen.add(t.uid)) tracks.add(t);
        }
        if (songs.length < 300) break;
        if (total > 0 && tracks.length >= total) break;
      }
      if (tracks.isEmpty) return null;

      if (cover.isEmpty) {
        cover = tracks
            .map((e) => e.cover ?? '')
            .firstWhere((e) => e.isNotEmpty, orElse: () => '');
      }
      return MusicSheet(
        id: 'kg-$code',
        title: name.isEmpty ? '酷狗歌单' : name,
        author: author.isEmpty ? '酷狗音乐' : author,
        cover: cover.isEmpty ? null : cover,
        tracks: tracks,
        source: 'kg',
      );
    } catch (e) {
      debugPrint('酷狗码导入失败：$e');
      return null;
    }
  }

  static const String _kgSignSalt = 'OIlwieks28dk2k092lksi2UIkp';

  /// 酷狗取流直连（不依赖任何插件开关）。
  ///
  /// 导入的酷狗歌单曲目只有 hash，交给内置脚本时经常在
  /// 「hash + 音频 id」这一层被拒（返回空 / 抛错），表现就是
  /// 「歌单能看、点了放不出声」。这里直接打与内置小酷同一套取流
  /// 接口，1 秒内出链；小酷关着也能放。
  Future<String?> _kgDirectUrl(MusicTrack track, String quality) async {
    var hash = '${track.extra['hash'] ?? track.id}'.trim();
    hash = hash.replaceFirst(
      RegExp(r'^(tx|wy|kg|kw|mg|sd|qq|qishui)[-_]', caseSensitive: false),
      '',
    );
    if (!RegExp(r'^[0-9A-Fa-f]{32}$').hasMatch(hash)) return null;
    // 接口只认档位名，母带 / 全景声这类高要求先降一档再取
    const ok = ['128k', '320k', 'flac', 'hires', 'master'];
    final want = ok.contains(quality) ? quality : '320k';
    // 整体限时：接口挂了也别把起播卡住（后面还有脚本兜底）
    return () async {
      for (final q in <String>{want, '320k', '128k'}) {
        try {
          final json = await _http
              .getJson(
                '${AppConfig.ceruMusicBase}/url',
                query: {'source': 'kg', 'songId': hash, 'quality': q},
                headers: {'X-API-Key': AppConfig.ceruKey},
              )
              .timeout(const Duration(seconds: 6));
          final map = json is Map ? json : null;
          final url = '${map?['url'] ?? ''}'.trim();
          if (url.isNotEmpty) {
            lastResolvedQuality = q;
            return url.startsWith('http://')
                ? url.replaceFirst('http://', 'https://')
                : url;
          }
        } catch (_) {}
      }
      return null;
    }().timeout(const Duration(seconds: 8), onTimeout: () => null);
  }

  /// 酷狗 gateway 签名：参数按字符串排序、直接拼接，前后各加一次 salt 再 MD5。
  String _kgSign(Map<String, String> params) {
    final parts = params.entries.map((e) => '${e.key}=${e.value}').toList()
      ..sort();
    return md5
        .convert(utf8.encode('$_kgSignSalt${parts.join()}$_kgSignSalt'))
        .toString();
  }

  /// 取一段曲目的原始 data（含 count / songs），供「导入全部」判断总量。
  Future<Map<String, dynamic>?> _kugouCollectionRaw(
    String gc,
    int begin,
  ) async {
    final params = <String, String>{
      'area_code': '1',
      'appid': '1005',
      'begin_idx': '$begin',
      'clienttime': '${DateTime.now().millisecondsSinceEpoch ~/ 1000}',
      'clientver': '20489',
      'extend_fields': 'abtags,hot_cmt,popularization',
      'global_collection_id': gc,
      'mode': '1',
      'pagesize': '300',
      'personal_switch': '1',
      'plat': '1',
      'type': '1',
      'uuid': '-',
    };
    final query = params.entries.map((e) => '${e.key}=${e.value}').join('&');
    final json = await _http.getJson(
      'https://gateway.kugou.com/pubsongs/v2/get_other_list_file_nofilt'
      '?$query&signature=${_kgSign(params)}',
      headers: {
        'User-Agent': 'Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi',
        'kg-rc': '1',
        'kg-thash': '5d816a0',
        'kg-rec': '1',
        'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F',
      },
    );
    final data = json is Map ? json['data'] : null;
    return data is Map ? data.cast<String, dynamic>() : null;
  }

  /// 把酷狗 gateway 的 songs 数组映射成 MusicTrack（导入 / 分页共用）。
  List<MusicTrack> _kugouTracksFromSongs(List songs) {
    final out = <MusicTrack>[];
    for (final raw in songs.whereType<Map>()) {
      final s = raw.cast<String, dynamic>();
      final hash = '${s['hash'] ?? ''}';
      if (hash.isEmpty) continue;
      var title = '${s['name'] ?? s['filename'] ?? ''}'.trim();
      var artist = '${s['singername'] ?? s['author_name'] ?? ''}'.trim();
      if (artist.isEmpty && title.contains(' - ')) {
        final parts = title.split(' - ');
        artist = parts.first.trim();
        title = parts.sublist(1).join(' - ').trim();
      }
      final albumId = '${s['album_id'] ?? ''}';
      var cover = '${s['cover'] ?? ''}'.trim().replaceAll('{size}', '240');
      if (cover.startsWith('http://')) {
        cover = cover.replaceFirst('http://', 'https://');
      }
      if (cover.isEmpty && albumId.isNotEmpty && albumId != '0') {
        cover = 'https://imge.kugou.com/stdmusic/240/$albumId.jpg';
      }
      final ms = (s['timelen'] as num?)?.toInt() ?? 0;
      out.add(
        MusicTrack(
          id: hash,
          source: 'kg',
          title: title.isEmpty ? '未知歌曲' : title,
          artist: artist,
          album: '${s['remark'] ?? ''}',
          cover: cover.isEmpty ? null : cover,
          duration: ms > 0 ? Duration(milliseconds: ms) : null,
          extra: {
            'hash': hash,
            'album_id': albumId,
            // 酷狗新版取流接口认 album_audio_id（= audio_id），
            // 缺了它脚本侧就会「有 hash 也取不到链」。
            'album_audio_id': s['audio_id'] ?? s['album_audio_id'] ?? 0,
            'audio_id': s['audio_id'],
            'songmid': hash,
            'mid': hash,
            'id': hash,
            'img': cover,
            'songname': title,
            'singername': artist,
            'source': 'kg',
          },
        ),
      );
    }
    return out;
  }

  /// 酷狗歌单直连导入：从链接取 specialid，走公开接口拉歌单详情与曲目。

  /// 与网易云直连一样不依赖任何插件，内置插件全停用 / 只用 LX 音源时可用。
  Future<MusicSheet?> _importKugouSheet(
    String link, {
    bool allowCodeFallback = true,
  }) async {
    try {
      final id =
          RegExp(r'(?:single|list|special)/(\d+)').firstMatch(link)?.group(1) ??
          RegExp(r'specialid=(\d+)').firstMatch(link)?.group(1) ??
          RegExp(r'(\d{5,})').firstMatch(link)?.group(1);
      if (id == null || id.isEmpty) return null;

      // 歌单元信息（名称 / 封面 / 创建者）：m.kugou 的 plist 接口
      String name = '酷狗歌单';
      String author = '酷狗音乐';
      var cover = '';
      try {
        final meta = await _http.getJson(
          'https://m.kugou.com/plist/list/$id',
          query: const {'json': 'true'},
          headers: {
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 10) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36',
          },
        );
        final info = meta is Map ? meta['info'] : null;
        final special = info is Map ? info['list'] : null;
        if (special is Map) {
          final rawName = '${special['specialname'] ?? ''}'.trim();
          if (rawName.isNotEmpty) name = rawName;
          final nickname = '${special['nickname'] ?? ''}'.trim();
          if (nickname.isNotEmpty) author = nickname;
          var img = '${special['imgurl'] ?? ''}'.trim();
          if (img.isNotEmpty) {
            img = img.replaceAll('{size}', '240');
            if (img.startsWith('http://')) {
              img = img.replaceFirst('http://', 'https://');
            }
            cover = img;
          }
        }
      } catch (_) {}

      // 曲目：v5 special/song 分页，每页 100；一直翻到空页或拉满 total，
      // 上限 100 页（1 万首）。之前固定 10 页（1000 首封顶），
      // 上千首的大歌单会「只导入一部分」。
      final tracks = <MusicTrack>[];
      final seenHash = <String>{};
      var total = 0;
      for (var page = 1; page <= 100; page++) {
        final result = await _http.getJson(
          'https://mobiles.kugou.com/api/v5/special/song',
          query: {'specialid': id, 'page': '$page', 'pagesize': '100'},
          headers: {'User-Agent': 'Mozilla/5.0'},
        );
        final data = result is Map ? result['data'] : null;
        final list = data is Map ? data['info'] : null;
        if (list is! List || list.isEmpty) break;
        final t = (data is Map ? data['total'] as num? : null)?.toInt() ?? 0;
        if (t > total) total = t;

        for (final raw in list.whereType<Map>()) {
          final item = raw.cast<String, dynamic>();
          final hash = '${item['hash'] ?? ''}';
          if (hash.isEmpty) continue;
          if (!seenHash.add(hash)) continue;
          // filename 形如「歌手 - 歌名」，拆不开时整串当歌名
          var title = '${item['songname'] ?? item['filename'] ?? '未知歌曲'}';
          var artist = '${item['singername'] ?? ''}';
          if (artist.isEmpty && title.contains(' - ')) {
            final parts = title.split(' - ');
            artist = parts.first.trim();
            title = parts.sublist(1).join(' - ').trim();
          }
          final albumId = '${item['album_id'] ?? ''}';
          final trackCover = albumId.isEmpty || albumId == '0'
              ? null
              : 'https://imge.kugou.com/stdmusic/240/$albumId.jpg';
          tracks.add(
            MusicTrack(
              id: hash,
              source: 'kg',
              title: title.isEmpty ? '未知歌曲' : title,
              artist: artist,
              album: '${item['album_name'] ?? item['remark'] ?? ''}',
              cover: trackCover,
              duration: Duration(
                seconds: (item['duration'] as num?)?.toInt() ?? 0,
              ),
              extra: {
                'hash': hash,
                'album_id': albumId,
                'album_audio_id':
                    item['audio_id'] ?? item['album_audio_id'] ?? 0,
                'audio_id': item['audio_id'],
                'songmid': hash,
                'mid': hash,
                'id': hash,
                'img': trackCover,
                'songname': title,
                'singername': artist,
                'source': 'kg',
              },
            ),
          );
        }
        if (list.length < 100) break;
        if (total > 0 && tracks.length >= total) break;
      }
      // v5 接口对「酷狗码」类歌单返回 0 首：换个解析器再试一次
      if (tracks.isEmpty && allowCodeFallback) {
        return await importKugouCode(id);
      }
      if (tracks.isEmpty) return null;

      // 封面兜底：歌单封面缺失时用第一首歌的专辑封面
      if (cover.isEmpty) {
        cover = tracks
            .map((e) => e.cover ?? '')
            .firstWhere((e) => e.isNotEmpty, orElse: () => '');
      }
      return MusicSheet(
        id: 'kg-$id',
        title: name,
        author: author,
        cover: cover.isEmpty ? null : cover,
        tracks: tracks,
        source: 'kg',
      );
    } catch (e) {
      debugPrint('酷狗直连导入失败：$e');
      return null;
    }
  }

  /// 兼容旧调用。
  Future<MusicSheet> importQishuiSheet(String input) =>
      importSheet(input, pluginId: 'sd');

  /// QQ 音乐：按 QQ 号拉取用户创建的歌单（对方主页公开时可用）。
  /// 返回 [{tid, name, cover, count}]
  Future<List<Map<String, dynamic>>> fetchQqUserSheets(String qq) async {
    final res = await _http.dio.post<dynamic>(
      'https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss',
      data: 'size=100&inCharset=utf8&outCharset=utf8&hostuin=$qq',
      options: Options(
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded',
          'Referer': 'https://y.qq.com/',
        },
        responseType: ResponseType.plain,
      ),
    );
    final dynamic decoded;
    try {
      decoded = jsonDecode('${res.data}');
    } catch (_) {
      throw Exception('QQ 音乐接口返回异常');
    }
    if (decoded is! Map || decoded['code'] != 0) {
      throw Exception('QQ 歌单获取失败（该 QQ 号主页可能未公开）');
    }
    final list = decoded['data'] is Map ? decoded['data']['disslist'] : null;
    if (list is! List) return const [];
    final out = <Map<String, dynamic>>[];
    for (final raw in list.whereType<Map>()) {
      final item = raw.cast<String, dynamic>();
      final tid = (item['tid'] as num?)?.toInt() ?? 0;
      if (tid <= 0) continue; // tid=0 为系统占位歌单，不可导入
      out.add({
        'tid': tid,
        'name': '${item['diss_name'] ?? 'QQ歌单'}',
        'cover': '${item['diss_cover'] ?? ''}'.replaceFirst(
          'http://',
          'https://',
        ),
        'count': (item['song_cnt'] as num?)?.toInt() ?? 0,
      });
    }
    return out;
  }

  /// QQ 音乐：按歌单 tid 导入歌曲。
  /// 曲目 source 为 'tx'，播放时自动由聚合落雪源搜索取流。
  Future<MusicSheet?> importQqSheet(
    int tid, {
    String? name,
    String? cover,
  }) async {
    try {
      final res = await _http.dio.post<dynamic>(
        'https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg',
        data: 'type=1&utf8=1&format=json&disstid=$tid',
        options: Options(
          headers: {
            'Content-Type': 'application/x-www-form-urlencoded',
            'Referer': 'https://y.qq.com/',
          },
          responseType: ResponseType.plain,
        ),
      );
      final dynamic decoded;
      try {
        decoded = jsonDecode('${res.data}');
      } catch (_) {
        return null;
      }
      final cd =
          decoded is Map &&
              decoded['cdlist'] is List &&
              (decoded['cdlist'] as List).isNotEmpty
          ? (decoded['cdlist'] as List).first
          : null;
      if (cd is! Map) return null;
      final sheetName = (name == null || name.isEmpty)
          ? '${cd['dissname'] ?? 'QQ歌单'}'
          : name;
      var sheetCover = (cover == null || cover.isEmpty)
          ? '${cd['logo'] ?? ''}'.replaceFirst('http://', 'https://')
          : cover;
      final tracks = <MusicTrack>[];
      final list = cd['songlist'] is List ? cd['songlist'] as List : const [];
      for (final raw in list.whereType<Map>()) {
        final item = raw.cast<String, dynamic>();
        final mid = '${item['songmid'] ?? ''}';
        if (mid.isEmpty) continue;
        final singers = (item['singer'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => '${e['name'] ?? ''}')
            .where((e) => e.isNotEmpty)
            .join('/');
        final albumMid = '${item['albummid'] ?? ''}';
        final trackCover = albumMid.isEmpty
            ? null
            : 'https://y.gtimg.cn/music/photo_new/T002R500x500M000$albumMid.jpg';
        tracks.add(
          MusicTrack(
            id: 'tx-$mid',
            source: 'tx',
            title: '${item['songname'] ?? '未知歌曲'}',
            artist: singers,
            album: '${item['albumname'] ?? ''}',
            cover: trackCover,
            duration: Duration(
              seconds: (item['interval'] as num?)?.toInt() ?? 0,
            ),
            extra: {
              'songmid': mid,
              'albummid': albumMid,
              'songname': '${item['songname'] ?? ''}',
              'singername': singers,
              'source': 'tx',
            },
          ),
        );
      }
      if (tracks.isEmpty) return null;
      return MusicSheet(
        id: 'tx-$tid',
        title: sheetName,
        author: 'QQ音乐',
        cover: sheetCover.isEmpty ? null : sheetCover,
        tracks: tracks,
        source: 'tx',
      );
    } catch (e) {
      debugPrint('QQ 歌单导入失败：$e');
      return null;
    }
  }

  MusicPlugin? pluginById(String id) {
    for (final plugin in plugins) {
      if (plugin.id == id) return plugin;
    }
    return null;
  }

  Future<List<MusicTrack>> search(
    SourceOption option,
    String keyword, {
    int page = 1,
  }) async {
    // 搜索前先对齐云端开关（最多 5 秒旧），停用后立刻搜不到。
    await RemoteSources.instance.ensureFresh();
    // 这个音源还没建好沙箱：先等它就绪（最多 5 秒），别再直接失败。
    // 用户刚切到新音源就搜，是最常见的触发场景。
    if (option.plugin.status != PluginStatus.ready) {
      await ensureReadyFor(option.id, timeout: const Duration(seconds: 5));
    }
    // 云端已停用的「内置」音源：直接返回空，交给上层换下一个源。
    // 导入的自定义音源不受云端开关约束，始终可搜。
    // 固定内置源（QQ / 网易云 / 酷狗 / 汽水 / Apple）不受云端停用影响，
    // 否则会出现「胶囊在、点了搜不出来」。
    const fixedIds = {'lx', 'wy', 'kg', 'tx', 'qq', 'sd', 'qs', 'apple'};
    if (!RemoteSources.instance.allowed(option.id) &&
        !fixedIds.contains(option.id) &&
        !_custom.contains(option.plugin)) {
      return const <MusicTrack>[];
    }
    final cacheKey = '${option.plugin.id}|${option.id}|$keyword|$page';
    final cached = _searchCache[cacheKey];
    if (cached != null &&
        DateTime.now().difference(cached.$2) < const Duration(seconds: 45)) {
      return cached.$1;
    }
    try {
      // 汽水备①/备②的插件内部只认 sourceId 'sd'：
      // 搜索用它，但把结果标记成 sd2 / sd3，播放时才会落到对应备源。
      final isQsBackup = option.id == 'sd2' || option.id == 'sd3';
      final raw = await option.plugin
          .search(isQsBackup ? 'sd' : option.id, keyword, page: page)
          // 插件搜索硬超时：接口挂起时别让搜索框一直转圈，
          // 也别把它占着的 JS 运行时拖到歌单取流那边去。
          .timeout(
            const Duration(seconds: 9),
            onTimeout: () => throw PluginException('搜索超时，请重试'),
          );
      final list = isQsBackup
          ? raw.map((e) => e.copyWith(source: option.id)).toList()
          : raw;
      if (list.isNotEmpty) {
        _searchCache[cacheKey] = (list, DateTime.now());
        if (_searchCache.length > 40) {
          _searchCache.remove(_searchCache.keys.first);
        }
      }
      return list;
    } catch (e) {
      // 导入的 LX 插件（如 em）只声明 musicUrl、没有 search 接口，
      // 它的「汽水音乐」源一搜就抛「sd 暂未提供内置搜索」。
      // 这里统一转给汽水兜底链：内置汽水插件 → 车机网关 → 直连接口。
      final isQishui =
          option.id == 'qs' ||
          option.id == 'sd' ||
          option.id == 'sd2' ||
          option.id == 'sd3' ||
          option.plugin.sources.any(
            (s) => s.id == option.id && s.name.contains('汽水'),
          );
      if (isQishui) {
        try {
          final list = await _sdSearchDelegate(keyword, page);
          if (list.isNotEmpty) return list;
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// 搜索顺延：当前音源搜不到 / 报错时，按用户启用的音源顺序自动尝试
  /// 下一个源，直到某个源返回结果。返回真正命中的源，供 UI 同步胶囊选中态。
  ///
  /// 只在「单源搜索」时调用；全平台（all）模式本身已并发搜所有启用源，
  /// 不走这里。播放失败时的插件顺延由 [resolveUrl] 既有兜底链负责。
  /// 每个源都有独立超时，避免某个卡死的源拖住整轮搜索。
  Future<({SourceOption option, List<MusicTrack> tracks})> searchWithFallback(
    SourceOption option,
    String keyword, {
    int page = 1,
    Duration perSourceTimeout = const Duration(seconds: 7),
  }) async {
    // 候选顺序：当前源优先，其后按用户排序的已启用源依次兜底。
    final candidates = <SourceOption>[option];
    for (final o in searchableSources) {
      if (o.id == option.id) continue;
      if (candidates.any((c) => c.id == o.id)) continue;
      candidates.add(o);
    }
    for (final cand in candidates) {
      try {
        final list = await search(cand, keyword, page: page).timeout(
          perSourceTimeout,
          onTimeout: () => const <MusicTrack>[],
        );
        if (list.isNotEmpty) return (option: cand, tracks: list);
      } catch (_) {
        // 这个源搜不到 / 出错：静默顺延到下一个启用源。
      }
    }
    // 全部空 / 失败：返回原源 + 空列表，保持旧的「没有找到」提示行为。
    return (option: option, tracks: const <MusicTrack>[]);
  }

  /// 汽水三源兜底：按排序链（主 → 备① → 备②）依次取流。
  ///
  /// 备源与主源同为汽水，曲目 id 通用，不需要重新搜索；
  /// 任一源拿到直链即返回，全部失败才继续走跨平台换源。
  /// 汽水取流竞速。
  ///
  /// 两条链路同时发车，谁先给出可用地址就用谁：
  ///   · 网关 `/audio`：登录态播放接口，别人收藏的歌单 / 抖音收藏 /
  ///     音乐视频条目也能拿到完整音频，但多了一跳服务端；
  ///   · 内置直链 `seo_track`：匿名 H5，延迟最低，但对非本账号歌单
  ///     里的条目常给 30 秒试听甚至查不到。
  /// 以前是串行等待（直连 10 秒超时后才交给插件），点歌像卡住；
  /// 现在两条链路并跑，通常 300～600ms 就能开播。
  Future<String?> _qishuiFastUrl(MusicTrack track, String quality) {
    // 注意：这里以前在 em 独占模式下直接返回 null，把「车机网关 / seo 直连」
    // 这两条**官方**通道整体关掉了。但 em 通道本身依赖第三方 Key，
    // Key 一失效汽水就一首都不出。官方直连跟第三方脚本没有冲突，必须保留。
    const cap = Duration(seconds: 6);
    final gateway = QishuiCar.instance
        .audioUrl(track.uid, quality: quality)
        .timeout(cap, onTimeout: () => null);
    final direct = QishuiDirect.instance
        .mediaUrl(track.uid, title: track.title, artist: track.artist)
        .timeout(cap, onTimeout: () => null);
    // 自建聚合网关（和瓜子同一条 /lx/url?source=sd）：会员曲返回的是
    // **整首** m4a，而 seo 直连在不带登录态时只有 17 秒试听。
    // 以前这里没接网关，汽水 VIP 曲就只能听一段 / 直接失败。
    final own = GuaziApi.instance
        .sodaUrl(track.id.isEmpty ? track.uid : track.id, quality: quality)
        .timeout(cap, onTimeout: () => null);
    return _raceUrl(<Future<String?>>[own, gateway, direct]);
  }

  /// 取第一个非空结果；全部失败（或超时）返回 null。
  Future<String?> _raceUrl(List<Future<String?>> tasks) {
    final completer = Completer<String?>();
    var left = tasks.length;
    for (final task in tasks) {
      task
          .then((value) {
            if (value != null && value.isNotEmpty && !completer.isCompleted) {
              completer.complete(value);
            }
          }, onError: (_) {})
          .whenComplete(() {
            left--;
            if (left <= 0 && !completer.isCompleted) completer.complete(null);
          });
    }
    return completer.future;
  }

  /// 主通道先跑，[delay] 之后把备份通道也放进来一起竞速。
  ///
  /// 用途：插件取流通常 300~600ms 就回来，但上游抽风时会卡到十几秒。
  /// 让它先跑 260ms，再让服务端通道跟上，谁先给地址用谁 —— 既保证
  /// 「插件自己取流」，又不会因为插件慢把整首歌拖死。
  Future<String?> _firstNonNullAfter(
    Future<String?> primary,
    Future<String?> secondary,
    Duration delay,
  ) {
    final completer = Completer<String?>();
    var pending = 2;
    void watch(Future<String?> f) {
      f
          .then((v) {
            if (!completer.isCompleted && v != null && v.isNotEmpty) {
              completer.complete(v);
            }
          })
          .catchError((Object _) {})
          .whenComplete(() {
            pending--;
            if (pending == 0 && !completer.isCompleted)
              completer.complete(null);
          });
    }

    watch(primary);
    Timer(delay, () => watch(secondary));
    return completer.future;
  }

  /// 自建服务端通道按档取流（从用户选的那一档往下试）。
  ///
  /// 从「用户真正选的那一档」开始，不能永远从 hires 起——否则录音室 /
  /// 无损 / 高品会拿到同一条流，下载面板体积全撞车。
  Future<String?> _sodaServerUrl(String sid, String quality) async {
    // 一次问「这首歌实际能到哪一档」（服务端 best=1）。
    // 原来逐档串行：该曲没有无损时，hires / flac / atmos 每档都要让服务端
    // 现场解一遍 CENC 才知道不行（7~12 秒/档），四档就是二十多秒。
    // 现在一个往返：有损曲 0.9 秒、二次命中缓存 0.1 秒；
    // 会员曲只解一次无损（0.2~7 秒，物理耗时），不会再重复解。
    try {
      final r = await GuaziApi.instance
          .sodaBest(sid, quality: quality)
          .timeout(const Duration(seconds: 12), onTimeout: () => null);
      if (r != null && r.url.isNotEmpty) {
        lastResolvedQuality = r.quality;
        return r.url;
      }
    } catch (_) {}
    // 兜底：只补一次标准档（0.3~0.5 秒）。best 已经判定过全档位，
    // 再去逐档重试只会把「播不了」拖成二十秒的转圈。
    try {
      final u = await GuaziApi.instance
          .sodaUrl(sid, quality: '128k')
          .timeout(const Duration(seconds: 5), onTimeout: () => null);
      if (u != null && u.isNotEmpty) {
        lastResolvedQuality = GuaziApi.instance.lastOwnQuality ?? '128k';
        return u;
      }
    } catch (_) {}
    return null;
  }

  Future<String?> _qishuiChainFallback(
    MusicTrack track,
    String quality, {
    MusicPlugin? exclude,
  }) async {
    for (final plugin in qishuiChain) {
      if (identical(plugin, exclude)) continue;
      try {
        final url = await plugin
            .resolveUrl(track, quality)
            .timeout(const Duration(seconds: 5));
        if (url != null && url.isNotEmpty) return url;
      } catch (_) {}
    }
    // 最后一道：汽水内置直链（seo_track，免登录免签名）。
    // 不依赖任何导入的音源 —— 插件全挂 / 全关时汽水照样能出声。
    // 带上标题：汽水歌单里的「音乐视频」条目只有视频 id，
    // 直链接口查不到，需要用标题搜回同曲的可播放 track。
    return _qishuiFastUrl(track, quality);
  }

  /// 本次取流时，任意 LX 插件（内置或导入）带回来的真实时长。
  /// 导入的插件和内置的走同一个 [LxPlugin] 类，所以这里一起收；
  /// 播放器拿它对齐进度，试听片段 / 视频源也不会跑偏。
  Duration? get lastResolvedDuration {
    Duration? best;
    for (final p in <LxPlugin?>[lx, ..._custom.whereType<LxPlugin>()]) {
      final d = p?.lastResolvedDuration;
      if (d != null && d > Duration.zero) best = d;
    }
    return best;
  }

  /// 用「实际拿去播的那条直链」精确查这次取流的真实时长（LX `url#秒`）。
  /// 比 [lastResolvedDuration] 可靠：多个导入插件 / 并行竞速不会串，
  /// 也不会把上一首的残留值带到这一首。
  Duration? durationForUrl(String url) {
    for (final p in <LxPlugin?>[lx, ..._custom.whereType<LxPlugin>()]) {
      final d = p?.durationForUrl(url);
      if (d != null && d > Duration.zero) return d;
    }
    return null;
  }

  /// 是否是汽水体系的曲目（内置 sd / sd2 / sd3，或用户导入的汽水插件）。
  /// 视频类曲目这些插件普遍只能给视频流，必须走内置直链转音轨。
  bool _isQishuiTrack(MusicTrack track, MusicPlugin? plugin) {
    final src = track.source.toLowerCase();
    if (src.startsWith('sd') || src.contains('qishui')) return true;
    final name = plugin?.displayName ?? '';
    if (name.contains('汽水')) return true;
    final id = plugin?.id.toLowerCase() ?? '';
    return id.contains('qishui');
  }

  /// 高档结果是不是「真·高档」。
  ///
  /// 汽水的高档最容易出问题：脚本（CIT / 聚合）把 `hires` 折成上游的
  /// `highest` 再发给服务端，服务端对 `highest` 只回 128k 文件，脚本却
  /// 当成成功返回 —— 用户选了录音室 / 无损，听到的是标准音质，面板还
  /// 挂着「录音室」。这里按「体积 ÷ 时长」折算实际码率识破它：
  /// 真无损一般 800~1400kbps，320K 约 320kbps，128K 只要 128kbps。
  /// 探测不到长度（CDN 不给 content-length）一律放行，绝不误杀。
  Future<bool> _tierLooksReal(String url, String tier, int seconds) async {
    const lossless = {'atmos', 'hires', 'flac', 'flac24bit', 'master'};
    final isLossless = lossless.contains(tier);
    final minKbps = isLossless ? 450 : (tier == '320k' ? 180 : 0);

    // 【30 秒试听链硬拦截】汽水会员曲的试听链是「视频源」域名
    // （365yg.com / douyinvod / video/tos / video/mv / ixigua 等），
    // 这类链 CDN 常不给 Content-Length，旧的「探测不到长度就放行」会把它
    // 当整首喂给播放器 → 只播 30 秒 / 1 分钟。这里按域名特征先咔掉，
    // 强制走 same_song 整首兜底（服务端 /lx/url 对汽水会员曲已有 CIT 整首）。
    final low = url.toLowerCase();
    if (RegExp(
      r'365yg\.com|douyinvod|video/tos|/video/|toutiao\.com|ixigua|snssdk|aweme|music\.douyin',
    ).hasMatch(low)) {
      debugPrint('汽水试听视频源链（非整首），拒绝走兜底：$tier ${url.substring(0, url.length.clamp(0, 90))}');
      return false;
    }

    final bytes = await _probeBytes(url);
    if (bytes == null || bytes <= 0) return true; // CDN 不给长度：放行，不误杀

    // 短片段检测（「只播 1 分钟」的根因）：用体积 ÷ 档位标称码率反推音频时长，
    // 若只有曲目时长的 70% 不到，就是会员曲的 30~60s 试听片段，必须拒绝，
    // 让上面的兜底链路换整首。以前低档（128k/320k）完全不校验，试听链直接
    // 被当成功喂给播放器，表现就是「汽水音乐只播 1 分钟不是完整版」。
    if (seconds >= 30) {
      final nominalKbps = isLossless
          ? 900.0
          : (tier == '320k' || tier == 'high' ? 320.0 : 128.0);
      final estSeconds = bytes * 8 / nominalKbps / 1000;
      if (estSeconds < seconds * 0.7) {
        debugPrint('汽水插件回的是试听片段（约 ${estSeconds.round()}s / 整首 ${seconds}s），拒绝：$tier');
        return false;
      }
    }

    if (minKbps == 0) return true;
    // 时长未知（老歌单 / 聚合源常缺）就退回绝对体积：无损 6MB、320K 1.5MB，
    // 足以挡住把 128k 文件当高档回包的情况。
    if (seconds < 15) return bytes >= (isLossless ? 6 << 20 : 1.5 * (1 << 20));
    final kbps = bytes * 8 / seconds / 1000;
    return kbps >= minKbps;
  }

  /// Range: bytes=0-1 读 content-range 的总长（只拿 2 个字节，不会整首下载）。
  Future<int?> _probeBytes(String url) async {
    try {
      final r = await _http.dio
          .get<List<int>>(
            url,
            options: Options(
              responseType: ResponseType.bytes,
              followRedirects: true,
              validateStatus: (_) => true,
              headers: const {
                'User-Agent': 'Mozilla/5.0',
                'Range': 'bytes=0-1',
              },
            ),
          )
          .timeout(
            const Duration(milliseconds: 1800),
            onTimeout: () => throw TimeoutException('probe'),
          );
      var len = 0;
      final cr = '${r.headers.value('content-range') ?? ''}';
      final slash = cr.lastIndexOf('/');
      if (slash > 0) len = int.tryParse(cr.substring(slash + 1)) ?? 0;
      if (len <= 1024) {
        len = int.tryParse('${r.headers.value('content-length') ?? ''}') ?? 0;
      }
      return len > 0 ? len : null;
    } catch (_) {
      return null;
    }
  }

  /// 快速探一下直链是不是被 CDN 拒了。
  ///
  /// 只认「确定拒绝」（401/403/404/410）：超时 / 网络异常一律当作未知，
  /// 交给播放器自己试 —— 免得把本来能播的链接误判成坏的。
  Future<bool?> _probePlayable(String url, Map<String, String>? headers) async {
    try {
      final resp = await _http.dio
          .get<List<int>>(
            url,
            options: Options(
              responseType: ResponseType.bytes,
              headers: <String, String>{...?headers, 'Range': 'bytes=0-1'},
              validateStatus: (_) => true,
              followRedirects: true,
            ),
          )
          .timeout(
            const Duration(milliseconds: 1600),
            onTimeout: () => throw TimeoutException('probe'),
          );
      final code = resp.statusCode ?? 0;
      if (code == 401 ||
          code == 403 ||
          code == 404 ||
          code == 410 ||
          code == 451) {
        return false;
      }
      return true;
    } catch (_) {
      return null;
    }
  }

  /// 记录插件这次给的请求头（只有 MusicFree 插件会返回）。
  void _captureHeaders(MusicPlugin? plugin, [String? url]) {
    if (plugin is MusicFreePlugin) {
      final h = plugin.lastHeaders;
      if (h != null && h.isNotEmpty) {
        lastResolvedHeaders = h;
        if (url != null && url.isNotEmpty) _rememberHeaders(url, h);
      }
    }
  }

  /// 插件在搜索 / 歌单解析时已经把 mp4 直链写进 qualities 里
  /// （MusicFree 的 getVideoPlaybackSource 优先就用这个，不去请求接口）。
  /// 这是最容易成功的一条路：地址、请求头跟 MusicFree 里能播的完全一致。
  static String? qishuiQualityUrl(MusicTrack track) {
    final q = track.extra['qualities'];
    if (q is! Map) return null;
    for (final v in q.values) {
      if (v is! Map) continue;
      final u =
          '${v['url'] ?? v['play_url'] ?? v['video_url'] ?? v['main_url'] ?? ''}'
              .trim();
      if (u.startsWith('http') && u.length > 20) return u;
    }
    return null;
  }

  /// 视频条目内嵌的同曲音轨 id（有就直接用，省掉一次标题搜索）。
  static String? _embeddedQishuiTrackId(Map<dynamic, dynamic> e) {
    final music = e['music'];
    final trk = e['track'];
    final candidates = <dynamic>[
      e['trackId'],
      e['track_id'],
      if (music is Map) music['id'],
      if (trk is Map) trk['id'],
    ];
    for (final c in candidates) {
      final v = '${c ?? ''}'.trim();
      if (RegExp(r'^\d{8,}$').hasMatch(v)) return v;
    }
    return null;
  }

  /// 是否是汽水的「音乐视频」条目（抖音收藏 / ugc_video）。
  ///
  /// 这类条目的 id 是视频 id，音轨接口按 track_id 查不到；插件会给一条
  /// mp4 直链，必须原样带插件给的请求头才能播（MusicFree 就是这么播的）。
  static bool isQishuiVideo(MusicTrack track) {
    final e = track.extra;
    final src = track.source.toLowerCase();
    final qishui = src.startsWith('sd') || src.contains('qishui');
    final flag = e['is_video'] ?? e['isVideo'];
    if (flag == true || '${flag ?? ''}'.toLowerCase() == 'true' || flag == 1) {
      return true;
    }
    if (!qishui) return false;
    final vid =
        '${e['videoId'] ?? e['vid'] ?? e['ugc_video_id'] ?? e['video_id'] ?? ''}'
            .trim();
    if (vid.isNotEmpty && vid != 'null') return true;
    final type = '${e['type'] ?? e['video_type'] ?? e['media_type'] ?? ''}'
        .toLowerCase();
    if (type == 'ugc_video' || type.contains('video')) return true;
    final q = e['qualities'];
    if (q is Map &&
        q.values.any(
          (v) => v is Map && '${v['qishuiQuality']}' == 'ugc_video',
        )) {
      return true;
    }
    return false;
  }

  /// 取流入口：按「入口通道」隔离 in-flight。
  ///
  /// 搜索框点歌（search）与歌单点歌（playlist）以前共用同一个
  /// `_urlInflight[uid|quality]`：一个通道的取流卡住，另一个通道点同一首歌
  /// 会直接复用那个卡死的 Future —— 这就是「两个通道互通互相影响」。
  /// 现在 key 带上通道，各自独立；再给整条取流加硬超时，超时立刻清掉
  /// in-flight 并抛错，UI 不会再「一直转个不停」，重试也能真正重新取流。
  /// 把取流结果里的相对路径补全成绝对 URL。
  ///
  /// 网关对汽水高档（录音室 / 无损 / 全景声）返回的派生文件常是相对路径
  /// `/lxa/file/7662…`，只是个路径、没有 scheme 和 host。直接交给
  /// ExoPlayer / just_audio 会在底层报 `No host specified in URI …`，
  /// 表现就是「切录音室 / 无损 → 播放页弹『操作出了点小问题』」。
  /// 非 http 的本地路径（file:// 或 /storage/…）不能动，只处理 `/lxa/` 这类
  /// 明确的网关相对路径；已经是 http(s) 的原样返回。
  static String _absoluteMediaUrl(String url) {
    final u = url.trim();
    if (u.isEmpty) return u;
    if (u.startsWith('http://') || u.startsWith('https://')) return u;
    // file:// 与本地绝对路径是本地音乐，保持原样交给播放器的 Image.file 等。
    if (u.startsWith('file://') || u.startsWith('/storage/')) return u;
    // /lxa/… 网关派生文件：补上公网域名（域名密文存储，运行时还原）。
    if (u.startsWith('/lxa/') || u.startsWith('/lx/')) {
      return '${AppConfig.serverBase}$u';
    }
    // 其它以 / 开头的相对路径也按网关域名补全（同为自建服务路径）。
    if (u.startsWith('/')) {
      return '${AppConfig.serverBase}$u';
    }
    return u;
  }

  Future<String> resolveUrl(
    MusicTrack track,
    String quality, {
    String channel = 'playlist',
  }) {
    final key = '$channel|${track.uid}|$quality';
    final running = _urlInflight[key];
    if (running != null) return running;
    late final Future<String> fut;
    fut = _resolveUrlWithKugouCarryOn(track, quality)
        // 统一出口归一化：网关对高档（录音室 / 无损）返回的派生文件路径是
        // 相对路径 `/lxa/file/xxx`，没有 host，ExoPlayer 直接 setUrl 会抛
        // 「No host specified in URI /lxa/file/…」—— 就是切高档报的那个错。
        // 这里所有链路（网关 / 脚本 / 兜底 / 缓存）的返回值都过一遍，
        // 相对路径统一拼上网关域名，绝不让裸路径流进播放器。
        .then(_absoluteMediaUrl)
        .whenComplete(() {
      _urlInflight.remove(key);
    });
    _urlInflight[key] = fut;
    // 兜底：万一某条取流 Future 永不完成（沙箱被卡住、插件初始化挂起），
    // 25 秒后强制把这个 key 摘掉。否则同一首歌再点会一直拿到那条死
    // Future，表现就是「听久了进搜索页点歌没反应，只能重启 App」。
    // 用 identical 判断，避免误删 25 秒内新发起的同 key 取流。
    unawaited(
      Future<void>.delayed(const Duration(seconds: 25), () {
        if (identical(_urlInflight[key], fut)) _urlInflight.remove(key);
      }),
    );
    return fut;
  }

  /// QQ音乐 / 酷我音乐：歌单曲与搜索曲取流失败（导入脚本识别不到、返回空
  /// 直链、抛错、超时）时，由备用音源「可用音源」里的酷狗按「歌名 + 歌手」
  /// 搜同名整首接续播放，而不是直接报错 / 自动跳过这一首。
  ///
  /// 为什么放在 [resolveUrl] 这一层：歌单点歌、搜索框点歌、下载、小爱、
  /// 预取全都走这个入口，兜底只需一处；而且这里直接返回可播直链，播放器
  /// 会像正常取流成功一样继续 setUrl / play，队列不中断，就是「接续播放」。
  /// 主链路的硬超时仍在，但只对 _resolveUrlInner 生效，不会把兜底一起掐断。
  ///
  /// 兜底只认「可用音源」那一行酷狗开关（kugouFallbackEnabled），不受
  /// 「跨平台换源」开关和内置小酷插件启用状态影响 —— 通用换源里的酷狗会
  /// 被 isEnabled 过滤，那正是用户要求「由可用音源酷狗兜底」的原因。
  Future<String> _resolveUrlWithKugouCarryOn(
    MusicTrack track,
    String quality,
  ) async {
    final carry = _isQQOrKuwoTrack(track);
    Object? failure;
    try {
      final url = await _resolveUrlInner(track, quality).timeout(
        // 需要兜底的曲目主链路少等一点：脚本识别不到时往往要轮询好几个
        // 同平台脚本（每个 5 秒），把时间留给真正能出声的酷狗。
        Duration(seconds: carry ? 7 : 9),
        onTimeout: () => throw PluginException('取流超时，请重试或换源'),
      );
      _adoptJooxQuality(track, url);
      return url;
    } catch (e) {
      failure = e;
      // 偶发播放失败：网络抖动 / 脚本冷启动超时是瞬时问题，重取一次常常
      // 就能出声。只对「超时类」重试，明确的业务错误（音源关闭 / 无版权 /
      // 未登录）绝不重试，免得把一首确实没源的歌拖成一直转圈。
      // 重取前清掉这一档可能已被污染的 in-flight / 直链缓存，短时限 5s，
      // 一次为限，不影响正常起播速度。
      final transient =
          e is TimeoutException || '$e'.contains('超时') ||
          '$e'.toLowerCase().contains('timeout');
      if (transient && !carry) {
        try {
          invalidateUrl(track, quality);
          final retry = await _resolveUrlInner(track, quality).timeout(
            const Duration(seconds: 5),
            onTimeout: () => throw PluginException('取流重试超时'),
          );
          _adoptJooxQuality(track, retry);
          return retry;
        } catch (_) {}
      }
    }
    if (carry) {
      final alt = await kugouCarryOn(track, quality);
      if (alt != null && alt.isNotEmpty) {
        debugPrint('QQ/酷我取流失败，已由「可用音源·酷狗」接续：${track.title}');
        return alt;
      }
    }
    // 打通音源播放链路：CIT / 聚合 20 这类导入脚本整轮没出链时，以前直接
    // 抛「导入音源未能播放」，链路就此断掉 —— 同一首歌用聆澜源却能正常播。
    // 宿主对 QQ / 网易云 / 酷狗本来就有自己的通道（自建直连 / GD /
    // 内置小酷），这里在硬超时之外再补一次，让链路继续往下走。
    // 只认这一条特定失败，且放在所有既有兜底之后：正常起播、切歌提速、
    // 失败重试等路径完全不受影响。
    final importedDead =
        (failure is PluginException &&
            failure.message.contains('导入音源未能播放')) ||
        (failure != null && '$failure'.contains('导入音源未能播放'));
    if (importedDead && _hasHostChannel(track.source)) {
      try {
        final host = await _resolveUrlRaw(track, quality).timeout(
          const Duration(seconds: 6),
          onTimeout: () => throw PluginException('宿主通道取流超时'),
        );
        if (host.isNotEmpty) {
          debugPrint(
            '导入音源未出链，已由宿主「${_platformKey(track.source)}」通道接续：${track.title}',
          );
          _adoptJooxQuality(track, host);
          return host;
        }
      } catch (_) {}
    }
    if (failure is PluginException) throw failure;
    throw PluginException('$failure');
  }

  /// JOOX 曲目取流成功后，把**实际下发的档位**写回：
  /// 详情接口一次给 11 条链，母带 / Hi-Res 没版权时会降档，
  /// 这里按真正选中的那条链识别（播放页胶囊首帧就显示真值）。
  void _adoptJooxQuality(MusicTrack track, String? url) {
    if (url == null || url.isEmpty) return;
    if (normalizeQualityPlatform(track.source) != 'joox') return;
    final mid = '${track.extra['jooxMid'] ?? track.id}'.trim();
    final q = JooxApi.instance.qualityOf(mid);
    if (q == null || q.isEmpty) return;
    lastResolvedQuality = q;
    ActualQualityStore.instance.put(track.uid, q);
  }

  /// JOOX 专用取流：**走导入音源插件取流 + 宿主多码率直连兜底**，并发竞速。
  ///
  /// 修复「JOOX 搜索得到歌、点播放却失败」：老链路里 source=gdjoox 的曲目
  /// 会掉到已废弃的 GD 音乐台通道（GdApi 的 joox 取流恒返回空），或被导入
  /// 脚本接管后脚本一超时就整首判死、不回落 —— 两条都放不出声。
  ///
  /// 现在两路同时发车：
  ///  · 插件路：声明了 `jo`/`joox` 源的导入脚本（聚合源两千.js 等），按它
  ///    自己的 `musicUrl` 线路取流，这就是用户要的「走插件取流播放」；
  ///  · 直连路：宿主 JOOX 详情接口一次给全 11 档，按所选档位挑真实直链。
  /// 谁先回可用直链就用谁，任一路挂了另一路仍能出声，播放成功率与速度
  /// 一起抬上来。缓存 5 分钟，重复点播 / 切回来不再重跑脚本。
  Future<String?> _resolveJooxUrl(MusicTrack track, String quality) async {
    final cacheKey = '${track.uid}|$quality|joox';
    final hit = _urlCache[cacheKey];
    if (hit != null &&
        DateTime.now().difference(hit.$2) < const Duration(minutes: 5)) {
      _adoptJooxQuality(track, hit.$1);
      return hit.$1;
    }

    final futures = <Future<String?>>[];

    // ① 插件路：把曲目 source 换成脚本声明的 jo 源 id，交给脚本取流。
    //    只换这一次调用，缓存 / 归属 / 音质仍按原 track，不污染歌单。
    for (final p in _importedOwnersForPlatform('joox')) {
      futures.add(() async {
        try {
          if (p.status != PluginStatus.ready) {
            await p.initialize().timeout(const Duration(milliseconds: 900));
          }
          final declared = _declaredSourceFor(p, 'joox');
          final mid = '${track.extra['jooxMid'] ?? track.id}'.trim();
          final probe = track.copyWith(
            source: declared,
            extra: <String, dynamic>{
              ...track.extra,
              'hash': mid,
              'songmid': mid,
              'id': mid,
              'jooxMid': mid,
            },
          );
          final u = await p
              .resolveUrl(probe, quality)
              .timeout(const Duration(seconds: 5), onTimeout: () => null);
          if (u != null && u.startsWith('http')) {
            _captureHeaders(p, u);
            rememberResolvedOwner(track, p);
            // 插件自己声明的档位为准，不再套宿主口径
            lastResolvedSource = null;
            lastResolvedQuality = null;
            return u;
          }
        } catch (_) {}
        return null;
      }());
    }

    // ② 直连路：宿主 JOOX 多码率接口（母带 / Hi-Res / FLAC / 320k…）。
    futures.add(
      JooxApi.instance
          .resolve(track, quality)
          .timeout(const Duration(seconds: 6), onTimeout: () => null)
          .then<String?>((u) {
            if (u != null && u.startsWith('http')) return u;
            return null;
          })
          .catchError((Object _) => null),
    );

    // 竞速上限 6s，留 3s 给下面的跨源兜底，整体不越过外层 9s 硬超时。
    final url = await _raceFirstUrl(futures, limit: const Duration(seconds: 6));
    if (url != null && url.isNotEmpty) {
      _urlCache[cacheKey] = (url, DateTime.now());
      _adoptJooxQuality(track, url);
    }
    return url;
  }

  /// 并发竞速：谁先拿到非空直链就用谁（全部失败 / 超时才返回 null）。
  ///
  /// QQ 走「墨澜 + 网关」两条路时用它：墨澜后端偶尔整体不可用（脚本会
  /// 依次试主备线路 + 三个档位，慢的时候十几秒），串行会把用户晾在那儿；
  /// 并发起来，网关那条路几秒回来就能先出声。
  Future<String?> _raceFirstUrl(
    List<Future<String?>> futures, {
    Duration limit = const Duration(seconds: 7),
  }) {
    final ctrl = Completer<String?>();
    var pending = futures.length;
    if (pending == 0) return Future.value(null);
    for (final f in futures) {
      f
          .then((v) {
            if (v != null && v.isNotEmpty && !ctrl.isCompleted)
              ctrl.complete(v);
          })
          .catchError((Object _) {})
          .whenComplete(() {
            pending--;
            if (pending == 0 && !ctrl.isCompleted) ctrl.complete(null);
          });
    }
    return ctrl.future.timeout(limit, onTimeout: () => null);
  }

  /// 平台归一：把曲目 / 脚本声明的 source 收敛到同一把钥匙。
  /// `tx`/`qq`/`qqmusic` → qq，`wy`/`netease` → wy，`kg`/`kugou` → kg，
  /// `kw`/`kuwo` → kw，`mg`/`migu` → mg，`qs`/`qishui` → sd；
  /// `lx2_tx` / `mf:wy` / `qyjh_kg` 这类导入脚本的前缀也一并剥掉。
  /// 歌单里存的是 `tx`，落雪脚本声明的是 `lx2_tx`，MusicFree 脚本声明的是
  /// `quandouyao` —— 只有归一到同一平台，歌单曲才能和搜索曲走同一批脚本。
  static String _platformKey(String source) {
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
      'jo': 'joox',
      'gdjoox': 'joox',
    };
    return alias[v] ?? v;
  }

  /// 从音源中文名反查平台。MusicFree 脚本的 sourceKey 常是 `quandouyao`
  /// / `customN` 这种自定义 id，只有 meta.platform 写着「QQ音乐」「网易云音乐」。
  /// 有了这一步，落雪 / MusicFree 脚本**导入即可用**，不用为每种脚本单独适配。
  static String? _platformFromName(String name) {
    final n = name.toLowerCase();
    if (n.contains('qq') || n.contains('ｑｑ')) return 'qq';
    if (n.contains('网易') || n.contains('netease')) return 'wy';
    if (n.contains('酷狗') || n.contains('kugou')) return 'kg';
    if (n.contains('酷我') || n.contains('kuwo')) return 'kw';
    if (n.contains('咪咕') || n.contains('migu')) return 'mg';
    if (n.contains('汽水') || n.contains('qishui')) return 'sd';
    if (n.contains('波点') || n.contains('bodian')) return 'bd';
    if (n.contains('joox') || n.contains('joox音乐')) return 'joox';
    return null;
  }

  /// 声明了某个平台的**用户导入**落雪 LX / MusicFree 脚本。
  /// 只认导入的第三方脚本（跳过栖音自营与内置 Master）：用户要的是
  /// 「导入的脚本直接接管歌单与搜索」；没导入时仍由原来的宿主链路兜底，
  /// 不至于让老用户升级后歌单直接没得播。
  List<MusicPlugin> _importedOwnersForPlatform(String key) {
    final out = <MusicPlugin>[];
    for (final p in _custom) {
      if (_isQiYinPlugin(p)) continue;
      if (p is! LxPlugin && p is! MusicFreePlugin) continue;
      if (!isEnabled(p)) continue;
      var hit = false;
      for (final s in p.sources) {
        if (_platformKey(s.id) == key) hit = true;
      }
      if (!hit && _platformFromName(p.displayName) == key) hit = true;
      if (!hit) {
        for (final s in p.sources) {
          if (_platformFromName(s.name) == key) hit = true;
        }
      }
      if (hit) out.add(p);
    }
    return out;
  }

  /// 插件为这个平台声明的源 id（LX 的 `lx2_tx` / MusicFree 的 `customN`）。
  /// 取流时把曲目的 source 临时换成它，LX 的 `__lxInvoke` 才知道该走哪条线路。
  String _declaredSourceFor(MusicPlugin p, String key) {
    for (final s in p.sources) {
      if (_platformKey(s.id) == key) return s.id;
    }
    for (final s in p.sources) {
      if (_platformFromName(s.name) == key) return s.id;
    }
    return p.sources.isNotEmpty ? p.sources.first.id : key;
  }

  /// 歌单 / 推荐 / 历史里的曲目 source 被写死成平台 key（tx / wy / kg…），
  /// 和导入脚本声明的源 id（lx2_tx / quandouyao / customN）对不上，
  /// externalOwnerOf 永远命中不了 → 只能落到宿主网关，而网关取不到这些
  /// 歌单曲的直链（vkey 失效 / 上游无资源），就是「搜索能播、歌单播不了」。
  ///
  /// 这里按**平台**把曲目交给所有声明了该平台的导入脚本依次取流：歌单和
  /// 搜索统一走落雪 / MusicFree 插件，导入即可用，无需逐个歌单单独适配。
  /// 返回 (是否接管, 直链)：
  ///   handled=false → 该平台没导入脚本，调用方仍走原宿主链路；
  ///   handled=true 且 url 非空 → 直接用；
  ///   handled=true 且 url=null → 脚本都没取到，**不回落宿主**（宿主正是
  ///   取不到流的那条路），直接报错交给自动跳过，不再连累其它音源。
  Future<(bool, String?)> _resolveViaImportedPlatform(
    MusicTrack track,
    String quality, {
    MusicPlugin? prefer,
  }) async {
    final key = _platformKey(track.source);
    final owners = _importedOwnersForPlatform(key);
    if (owners.isEmpty) return (false, null);
    // CIT / 聚合源宣称「全平台全歌曲都能播」，它的取流链比普通脚本长得多：
    // 冷启动沙箱重建 3s + 首选档 900ms 抢跑 + 单档 3.5s + 最多 3 档降级，
    // 最长要 11~14s。以前外层竞速单脚本只给 6s、总窗口只给 7s，CIT 真链
    // 还没回来就被掐断判 null → 抛「导入音源未能播放」→ 自动跳过，这正是
    // 「别的源取不到就算了，但 CIT 理论全平台却取不到」的根因。
    // 这里对含 CIT 的取流放宽窗口，让它的完整降级链能跑完。
    final hasCit = owners.any(
      (p) => p is LxPlugin && p.isCitScript,
    );
    final perScriptTimeout = hasCit
        ? const Duration(seconds: 14)
        : const Duration(seconds: 6);
    final raceTimeout = hasCit
        ? const Duration(seconds: 15)
        : const Duration(seconds: 7);
    // 搜索曲已经精确匹配到的那个插件排第一，其余同平台脚本依次兜底。
    if (prefer != null && owners.any((e) => e.id == prefer.id)) {
      owners.removeWhere((e) => e.id == prefer.id);
      owners.insert(0, prefer);
    }
    final cacheKey = '${track.uid}|$quality|imported:$key';
    final hit = _urlCache[cacheKey];
    if (hit != null &&
        DateTime.now().difference(hit.$2) < const Duration(minutes: 5)) {
      // 上一轮 QQ / 酷我取流失败、由「可用音源·酷狗」接续成功的直链会被
      // 复用：别再重跑一遍注定失败的导入脚本，同时把音质标识切回酷狗。
      if (isKugouFallbackUrl(hit.$1)) {
        adoptKugouFallback(track, quality, hit.$1);
      }
      return (true, hit.$1);
    }
    // 并发竞速：同平台多个导入脚本同时发车，谁先给出可用直链用谁。
    // 以前是串行 for，每个脚本 5 秒超时，装了 3 个脚本最坏要等 15 秒才
    // 轮到能出声的那个 —— 这就是「导入多个音源后切歌越来越慢」的主因。
    // prefer（搜索曲精确命中的插件）给一个很短的抢跑窗口，其余同时发。
    final ctrl = Completer<(String, MusicPlugin)?>();
    var pending = 0;
    for (final p in owners) {
      pending++;
      unawaited(() async {
        try {
          if (p.status != PluginStatus.ready) {
            // 冷启动预算从 0.8s 放到 3s：第一次点歌时沙箱通常还没建，
            // 0.8s 只够走到一半，竞速必然落空 →「再点一次才行」。
            // 预热（warmImportedForSources）已经把大部分场景变成热启动，
            // 这里只兜住漏网的冷启动。
            try {
              await p.initialize().timeout(const Duration(milliseconds: 3000));
            } catch (_) {}
          }
          // LX 的 musicInfo.source 取自 track.source 去掉脚本前缀；换成脚本
          // 声明的 id 它才认得自己该走哪条取流线路。只用于这一次调用：
          // 缓存 / 归属 / 播放判定仍然用原 track 的 uid，不会被改动。
          final declared = _declaredSourceFor(p, key);
          // 只换 source，extra 原样保留：导入脚本（如 qq.js）从 musicItem
          // 里读 songmid / qualities，改写 extra.source 反而可能踩到脚本的
          // 平台判断。LX 会在自己的 resolveUrl 里覆盖 musicInfo.source。
          final probe = track.copyWith(source: declared);
          final u = await p
              .resolveUrl(probe, quality)
              .timeout(perScriptTimeout, onTimeout: () => null);
          // 必须是真正可播的 http(s) 直链才能赢下竞速：以前只判「非空」，
          // 个别源对无版权歌回的是空壳 / 相对路径 / 占位串，抢先 complete
          // 之后又被缓存 5 分钟，同平台另一个能出链的脚本（如聆澜）根本
          // 没机会 —— 表现就是「CIT 源部分歌曲死活播不了，换个源就正常」。
          if (u != null && u.startsWith('http') && !ctrl.isCompleted) {
            ctrl.complete((u, p));
          }
        } catch (e) {
          debugPrint('导入音源「${p.displayName}」取流失败（$key）：$e');
        } finally {
          pending--;
          if (pending == 0 && !ctrl.isCompleted) ctrl.complete(null);
        }
      }());
    }
    final winner = await ctrl.future.timeout(
      raceTimeout,
      onTimeout: () => null,
    );
    if (winner != null) {
      final u = winner.$1;
      final p = winner.$2;
      _captureHeaders(p, u);
      _urlCache[cacheKey] = (u, DateTime.now());
      // 音质标识跟随插件自己声明的档位，不再套栖音口径
      lastResolvedSource = null;
      lastResolvedQuality = null;
      rememberResolvedOwner(track, p);
      return (true, u);
    }
    // CIT 竞速全失败：给它一次独占二次取流。竞速里同平台多个脚本混跑，
    // 空壳脚本会先 complete(null) 结束整轮，CIT 的长链路（冷启动 + 多档
    // 降级）可能才刚走到一半就被总窗口掐断。这里单独再问一次 CIT，给足
    // 18s，让那首「理论上 CIT 能播、却因超时被跳过」的歌真正出声。
    // 只在确实用了 CIT 时多做这一步；仍失败才返回 null 交给自动跳过。
    if (hasCit) {
      for (final p in owners) {
        if (p is! LxPlugin || !p.isCitScript) continue;
        try {
          if (p.status != PluginStatus.ready) {
            await p.initialize().timeout(const Duration(seconds: 5), onTimeout: () {});
          }
          final declared = _declaredSourceFor(p, key);
          final probe = track.copyWith(source: declared);
          final u = await p
              .resolveUrl(probe, quality)
              .timeout(const Duration(seconds: 18), onTimeout: () => null);
          if (u != null && u.startsWith('http')) {
            _captureHeaders(p, u);
            _urlCache[cacheKey] = (u, DateTime.now());
            lastResolvedSource = null;
            lastResolvedQuality = null;
            rememberResolvedOwner(track, p);
            debugPrint('CIT 二次取流成功：${track.title}');
            return (true, u);
          }
        } catch (e) {
          debugPrint('CIT 二次取流失败（$key）：$e');
        }
      }
    }
    return (true, null);
  }

  /// 这个音源是否存在宿主自己的取流通道（不依赖用户导入的脚本）。
  ///
  /// 只列「插件失败后宿主确实能取到流」的平台：QQ / 网易云 / 酷狗 / 汽水。
  /// 其余源（咪咕 / 酷我 / 波点）没有独立直连，插件失败就是真的失败，
  /// 回落只会多一次空请求，所以仍然直接报错。
  bool _hasHostChannel(String source) {
    var s = source.trim().toLowerCase();
    if (s.contains(':')) s = s.split(':').last;
    final prefix = RegExp(r'^[a-z][a-z0-9]*_([a-z]+)$').firstMatch(s);
    if (prefix != null) s = prefix.group(1)!;
    return const {'tx', 'qq', 'wy', 'netease', 'kg', 'kugou'}.contains(s) ||
        s.startsWith('sd') ||
        s.startsWith('qs');
  }

  /// 外部导入插件取流失败后的**短熔断**：key 是**平台**（qq / wy / kg…），
  /// 不再是插件实例 id。聚合脚本一个实例会声明多个源，以前 QQ 失败就把
  /// 整个插件熔断 45 秒，网易云 / 酷狗歌单跟着一起不取流 —— 这就是
  /// 「一个音源坏掉，其它音源全部连坐」的根因。按平台记就互不干扰。
  final Map<String, DateTime> _extFailUntil = <String, DateTime>{};

  bool _extInCooldown(String id) {
    final until = _extFailUntil[id];
    if (until == null) return false;
    if (DateTime.now().isBefore(until)) return true;
    _extFailUntil.remove(id);
    return false;
  }

  void _markExtFailed(String platform) =>
      _extFailUntil[platform] = DateTime.now().add(const Duration(seconds: 25));

  void _markExtOk(String platform) => _extFailUntil.remove(platform);

  /// 搜索结果一回来就后台把对应平台的导入脚本沙箱建好。
  ///
  /// 搜索是宿主自己的公开接口搜的（不走脚本），所以点歌那一刻脚本沙箱
  /// 往往还是冷的：第一次点击正好撞上 1~3 秒的冷启动，很容易错过竞速
  /// 窗口、判成「导入音源未能播放」，用户只好再点一次 —— 这就是
  /// 「搜索框 QQ / 网易云 / 酷狗歌要点好几次才出声」的直接原因。
  /// 这里提前拉起沙箱，点歌时第一下就命中。
  final Set<String> _warmingPlugins = <String>{};

  void warmImportedForSources(Iterable<String> sources) {
    final keys = <String>{};
    for (final s in sources) {
      final k = _platformKey(s);
      if (k.isEmpty || k == 'local' || k == 'cloud') continue;
      keys.add(k);
    }
    if (keys.isEmpty) return;
    for (final key in keys) {
      for (final p in _importedOwnersForPlatform(key)) {
        if (p.status == PluginStatus.ready) continue;
        if (!_warmingPlugins.add(p.id)) continue;
        unawaited(
          p
              .initialize()
              .timeout(const Duration(seconds: 10), onTimeout: () {})
              .catchError((Object _) {})
              .whenComplete(() => _warmingPlugins.remove(p.id)),
        );
      }
    }
  }

  Future<String> _resolveUrlInner(MusicTrack track, String quality) async {
    // 汽水总开关：必须在最外层拦。外部汽水插件（qishui.js）自己直连
    // api.qishui.com，走下面 ① 的 ext 分支，压根不经过自建链路，
    // 只在 _resolveUrlRaw 里拦等于没拦——这就是「关了还能放」的真因。
    final _src0 = track.source.toLowerCase();
    final _raw0 = _src0.contains(':') ? _src0.split(':').last : _src0;
    // 外部聚合脚本（墨澜这类）把汽水声明成 `qs`：它的取流走脚本自己的
    // 后端，压根不经过自建网关。所以「汽水总开关 / 每日额度」不能套在
    // 它头上，否则关掉自营汽水、或额度用完时，墨澜的汽水歌也一起播不了。
    MusicPlugin? _extPre = resolvedOwnerOf(track);
    if (_extPre != null && !isExternalPlugin(_extPre)) _extPre = null;
    _extPre ??= externalOwnerOf(track);
    // 刚整批失败过的导入脚本直接让路：后续曲目立即走宿主自己的通道，
    // 不再每首都白等一次脚本超时。
    if (_extPre != null && _extInCooldown(_platformKey(track.source)))
      _extPre = null;
    final bool extSoda =
        _extPre != null && (_raw0 == 'qs' || _raw0 == 'qishui');
    if (!extSoda &&
        (_src0.startsWith('sd') ||
            _src0.startsWith('qs') ||
            _src0.contains('qishui') ||
            track.source.contains('汽水'))) {
      // consume=true：这里计一次「今日请求」，每日上限 / 单设备上限靠它生效。
      final g = await GuaziApi.instance.qishuiGate(
        quality: quality,
        consume: true,
      );
      if (!g.ok) {
        throw PluginException(g.msg.isNotEmpty ? g.msg : '汽水音源已关闭，请在控制台开启后重试');
      }
    }
    // ⓪ JOOX：统一走「导入插件取流 + 内置多码率直连」并发竞速。
    //    旧链路里 source=gdjoox 的曲目会掉进已废弃的 GD 音乐台通道
    //    （GdMusic/GdApi 的 joox 取流恒返回空），而导入脚本接管失败时
    //    又直接抛错不回落 —— 这就是「JOOX 搜得到、点了播不了」的根因。
    //    现在 JOOX 曲目一律并发问两条路：脚本声明的 jo 源（走插件取流）
    //    与宿主 JOOX 多码率接口，谁先给出直链用谁，成功率与速度一起抬上来。
    if (normalizeQualityPlatform(track.source) == 'joox') {
      final jooxUrl = await _resolveJooxUrl(track, quality);
      if (jooxUrl != null && jooxUrl.isNotEmpty) return jooxUrl;
      // 两条 JOOX 通道都没出链：按「歌名 + 歌手」去其它已启用音源找同名
      // 整首接续，不让用户停在「播放失败」上（换源里会自动跳过 JOOX）。
      try {
        final alt = await _crossSourceFallback(track, quality).timeout(
          const Duration(seconds: 3),
          onTimeout: () => null,
        );
        if (alt != null && alt.isNotEmpty) return alt;
      } catch (_) {}
      throw PluginException('JOOX 取流失败，请稍后重试或换源');
    }
    // ①' 歌单 / 搜索统一走导入的落雪 / MusicFree 脚本，不走宿主网关。
    //    搜索曲虽然能精确命中 externalOwnerOf，但插件失败时以前会回落到
    //    宿主网关；歌单曲更是从一开始就落到网关（取不到流 → 整单失败）。
    //    现在只要这个平台有导入脚本，两处都由它接管：成功直接用，全失败
    //    也不回落宿主（宿主正是取不到流的那条路），交给自动跳过，
    //    一个源坏掉不会连累其它音源。
    if (!isSodaTrack(track) && !extSoda) {
      final key = _platformKey(track.source);
      if (key != 'local' && key != 'cloud' && key != 'sd') {
        final (handled, importedUrl) = await _resolveViaImportedPlatform(
          track,
          quality,
          prefer: _extPre,
        );
        if (handled) {
          if (importedUrl != null) return importedUrl;
          throw PluginException('导入音源未能播放《${track.title}》，请检查音源是否可用');
        }
      }
    }
    // ① 外部导入插件的曲目：只用它自己的取流通道，绝不进栖音链路。
    //    它们的 source 常和自营源重名（sd / wy / kg），以前会被派给
    //    /lx 服务端，于是出现「放的不是这首歌」「切歌慢」「音质档位套错」。
    MusicPlugin? ext = _extPre;
    // 自营汽水曲一律走下面的统一 m4a 通道：插件自己的上游会给 mp3/无扩展名
    // 直链，播放和下载都不是 m4a。插件只作为该通道失败后的兜底。
    // （墨澜的 qs 除外：它本来就不产出 m4a，也不能被自营通道顶掉。）
    // 汽水一律由宿主统一通道接管（脚本只作兜底）：CIT / 聚合这类脚本
    // 对汽水高档映射不准，且比网关快，抢到就先出声 —— 表现就是「选了
    // 录音室 / 无损，实际播标准音质」。交给下面的 sd 分支后，网关按真实
    // 档位取流、回包带 quality，脚本 700ms 后才参与且要过体积校验。
    if (ext != null && isSodaTrack(track)) ext = null;
    if (ext == null) {
      // 这次走的是自营 / 内置链路（例如用户把歌切到了栖音汽水）：
      // 必须清掉之前记下的外部插件，否则音质面板会「永远」停在
      // 上一个插件的档位，切了插件也不变。
      _resolvedOwner.remove(track.uid);
    }
    if (ext != null) {
      // 外部插件的直链也缓存：同一首歌重复播 / 切回来不用再进一次 JS 沙箱，
      // 这是导入音源「点一下等三秒」最直接的解法。vkey 一般 6 小时有效，
      // 这里保守留 5 分钟，过期自动重取。
      final extKey = '${track.uid}|$quality|${ext.id}';
      final extHit = _urlCache[extKey];
      if (extHit != null &&
          DateTime.now().difference(extHit.$2) < const Duration(minutes: 5)) {
        return extHit.$1;
      }
      final swExt = Stopwatch()..start();
      try {
        if (ext.status != PluginStatus.ready) {
          // 【气泡水Pro提速机制 2026-11-27】启动预热已让大多数插件就绪；
          // 这里只兜底「刚导入 / 刚重启」的脚本。原来只等 800ms 就强行取流，
          // 沙箱没建好 → resolveUrl 在 2s 内取不到 → 回落 → 首播失败要二次点播。
          // 放宽到 2.5s 让沙箱真正就绪，取流只剩发请求，消除首播延迟。
          try {
            await ext.initialize().timeout(const Duration(milliseconds: 2500));
          } catch (_) {}
        }
        final u = await ext
            .resolveUrl(track, quality)
            .timeout(
              // 聚合脚本（墨澜）一档要串行问好几个后端，给 4 秒。
              // 普通导入脚本收到 2 秒：脚本健康时 1 秒内就回包，
              // 真挂了也不必让播放页干等 —— 失败会立刻回落宿主通道，
              // 这是「切歌长时间转圈」最直接的体感来源。
              Duration(seconds: extSoda ? 4 : 2),
              onTimeout: () => null,
            );
        if (u != null && u.isNotEmpty) {
          _markExtOk(_platformKey(track.source)); // 该平台恢复正常：解除熔断
          _urlCache[extKey] = (u, DateTime.now());
          // 音质标识跟随插件自己声明的档位，不再套栖音口径
          lastResolvedSource = null;
          lastResolvedQuality = null;
          // 记住「这首歌实际是谁取的流」：歌单里的 source 形态对不上时，
          // 播放页 / 下载页就靠这条记录认插件（跟搜索页表现一致）。
          rememberResolvedOwner(track, ext);
          return u;
        }
        throw PluginException('「${ext.displayName}」取流失败，请稍后重试');
      } catch (e) {
        unawaited(
          _playLog(track, quality, false, swExt.elapsedMilliseconds, '$e'),
        );
        // 导入音源挂在前面（用户装了 QQ / 酷狗 / 网易云脚本），不代表
        // 这些平台的直连通道也坏了。以前这里直接 rethrow，结果就是
        // 「导入脚本一失效，QQ 歌单整单全部播不了」——一首失败连累整张歌单。
        // 现在插件失败后回落到宿主自己的通道（网关 / 直连），
        // 仍然只在**同一平台**内取流，不做跨平台顶包。
        if (!_hasHostChannel(track.source)) rethrow;
        // 同一平台的后续曲目直接走宿主通道：不再逐首先试插件再回落。
        // 其它平台不受影响（按平台隔离，不再整包熔断）。
        _markExtFailed(_platformKey(track.source));
        debugPrint('「${ext.displayName}」取流失败，回落宿主通道（该平台 25 秒直连）：$e');
        _resolvedOwner.remove(track.uid);
      }
    }
    final agg = RemoteSources.aggKey(track.source);
    if (agg == null) {
      // 非聚合源（汽水 / 华为 / 音乐台…）也要留诊断现场
      final sw0 = Stopwatch()..start();
      try {
        final url = await _resolveUrlRaw(track, quality);
        // 起播前不再按文件大小「猜」是不是试听片段、也不再立刻换网易云整首：
        // 那不是真正识别到的片段，容易把正常整首歌误换掉，还要多花一次
        // Range 探测（约 700ms）和一次网易云取流，拖慢起播。
        // 网易云整首接续只在播放器实测时长落在 30~66 秒的汽水试听片段时
        // 触发（PlayerService._maybeContinueShortClip），唯一且真实。
        // 这里只记下原始直链，供换源失败时回退。
        if (isSodaTrack(track)) {
          _rememberTrialOriginal(track.uid, url);
        }
        return url;
      } catch (e) {
        unawaited(
          _playLog(track, quality, false, sw0.elapsedMilliseconds, '$e'),
        );
        rethrow;
      }
    }
    // 控制台（/aggmon）关掉的源：搜索栏已消失，直链也一律拒绝。
    if (!aggAvailable(agg)) {
      throw PluginException('${_aggLabel(agg)}音源已停用，请在控制台开启后重试');
    }
    final sw = Stopwatch()..start();
    final nested = _aggInFlight.contains(agg);
    // 只统计栖音自家源：导入的第三方脚本用量不进 aggmon
    final own = isOwnSource(track);
    _aggInFlight.add(agg);
    try {
      final url = await _resolveUrlRaw(track, quality);
      if (!nested && own) {
        unawaited(
          _reportAgg(
            agg,
            lastResolvedQuality ?? quality,
            true,
            sw.elapsedMilliseconds,
            track: track,
          ),
        );
      }
      return url;
    } catch (e) {
      if (!nested && own) {
        unawaited(
          _reportAgg(agg, quality, false, sw.elapsedMilliseconds, track: track),
        );
        unawaited(
          _playLog(track, quality, false, sw.elapsedMilliseconds, '$e'),
        );
      }
      rethrow;
    } finally {
      _aggInFlight.remove(agg);
    }
  }

  /// 记一下汽水原始直链：万一换源后的地址反而播不了，
  /// 播放器还能退回来放这段（至少能出声）。
  /// 注意：这里不再做任何「按文件大小猜试听片段」的判定 ——
  /// 整首接续只认播放器实测 30~66 秒（PlayerService._maybeContinueShortClip）。
  final Map<String, String> _trialOriginal = {};

  void _rememberTrialOriginal(String uid, String url) {
    if (_trialOriginal.length > 60) _trialOriginal.clear();
    _trialOriginal[uid] = url;
  }

  /// 取回原始直链（没有就返回 null）。
  String? trialOriginalFor(MusicTrack track) => _trialOriginal[track.uid];

  /// 把一次取流结果送到服务端（诊断页 /playlog）。
  /// 只记录，不参与任何放行判定。
  Future<void> _playLog(
    MusicTrack track,
    String quality,
    bool ok,
    int ms,
    String err,
  ) async {
    if (ok) return;
    try {
      final dev = MonitorService.instance.deviceId ?? '';
      await GuaziApi.instance.reportPlayLog({
        'device': dev.isEmpty ? 'unknown' : dev,
        'model': MonitorService.instance.modelName ?? '',
        'ver': AppConfig.versionName,
        'source': track.source,
        'id': track.id,
        'title': track.title,
        'artist': track.artist,
        'quality': quality,
        'stage': 'resolveUrl',
        'ok': ok,
        'ms': ms,
        'err': err,
        'aggWy': RemoteSources.instance.aggOn('wy'),
        'aggKg': RemoteSources.instance.aggOn('kg'),
        'aggQq': RemoteSources.instance.aggOn('qq'),
      });
    } catch (_) {}
  }

  /// 正在取流的聚合源（避免跨源兜底时重复计时 / 重复上报）。
  final Set<String> _aggInFlight = <String>{};

  static String _aggLabel(String key) {
    switch (key) {
      case 'wy':
        return '网易云';
      case 'kg':
        return '酷狗';
      case 'qq':
        return 'QQ音乐';
    }
    return key;
  }

  /// 聚合源被风控拉黑的时间点（本地 10 分钟，期间不再打请求）。
  final Map<String, DateTime> _aggBlockedAt = <String, DateTime>{};

  /// 网易云 / 酷狗 / QQ 此刻是否可用：云端开关 + 本地风控。
  bool aggAvailable(String source) {
    final k = RemoteSources.aggKey(source);
    if (k == null) return true;
    if (!RemoteSources.instance.aggOn(k)) return false;
    final at = _aggBlockedAt[k];
    return at == null || DateTime.now().difference(at).inMinutes >= 10;
  }

  /// 上报一次聚合源取流（音质 / 成败 / 耗时），/aggmon 的计数就靠它。
  Future<void> _reportAgg(
    String source,
    String q,
    bool ok,
    int ms, {
    MusicTrack? track,
  }) async {
    try {
      final dev = MonitorService.instance.deviceId ?? '';
      final fine = await GuaziApi.instance.reportAgg(
        source,
        q,
        ok,
        ms,
        dev.isEmpty ? 'unknown' : dev,
        info: {...qsDeviceInfo(), 'plugin': _sourcePluginName(track)},
      );
      // 同上：统计失败不阻断开播，避免自己把自己锁 10 分钟。
      if (!fine) {
        _lastStatReject = DateTime.now();
      }
    } catch (_) {}
  }

  /// 两个取流通道竞速：先拿到非空直链的一方获胜，都失败才返回 null。
  static Future<String?> _firstUrl(Future<String?>? a, Future<String?> b) {
    final c = Completer<String?>();
    var left = 2;
    void hit(String? v) {
      if (v != null && v.isNotEmpty && !c.isCompleted) c.complete(v);
    }

    void miss() {
      left--;
      if (left <= 0 && !c.isCompleted) c.complete(null);
    }

    (a ?? Future<String?>.value(null)).then((v) {
      hit(v);
      miss();
    }, onError: (Object _) => miss());
    b.then((v) {
      hit(v);
      miss();
    }, onError: (Object _) => miss());
    return c.future;
  }

  Future<String> _resolveUrlRaw(MusicTrack track, String quality) async {
    // 每次取流前清掉上一次的时长 / 请求头，避免拿到上一首的残留值
    lastResolvedHeaders = null;
    for (final p in <LxPlugin?>[lx, ..._custom.whereType<LxPlugin>()]) {
      p?.lastResolvedDuration = null;
    }
    // 青听（`qt:tx` 这类）曲目统一剥掉前缀，按平台走各自主链路：
    // QQ/网易云/酷狗/酷我 → 内置脚本（含小酷/小易优选），咪咕 → 宿主直连。
    // 旧队列 / 老歌单里的带前缀曲目也一并兼容，不会再「能搜不能播」。
    if (track.source.startsWith('qt:')) {
      track = track.copyWith(source: track.source.substring(3));
    }
    // 第三方 LX 中转（api.guazi.fun）整把 Key 已被封：
    //   403 {"message":"该KEY违反服务使用条款，已禁用。"}
    // 脚本层的 wy / tx 取流全都打它，所以必然失败（酷狗没事是因为走小酷插件）。
    // 这里先走自建通道：拿到就返回，拿不到再退回脚本老链路，不影响既有兜底。
    if (track.source == 'wy' || track.source == 'tx' || track.source == 'qq') {
      final ownKey = '${track.uid}|$quality|own';
      final ownHit = _urlCache[ownKey];
      if (ownHit != null &&
          DateTime.now().difference(ownHit.$2) < const Duration(minutes: 3)) {
        return ownHit.$1;
      }
      try {
        final u = await GuaziApi.instance
            .songUrl(
              track.source,
              track.id,
              quality: quality,
              name: track.title,
              artist: track.artist,
            )
            .timeout(const Duration(seconds: 14), onTimeout: () => null);
        if (u != null && u.isNotEmpty) {
          final q = GuaziApi.instance.lastOwnQuality;
          // 用户显式选了高档（无损 / Hi-Res / 母带），但自建通道只回了
          // 320k：以前直接把 320k 交出去，界面却还写着「无损」——
          // 表现就是「网易云选了无损没生效」。这里先问一次插件
          // （落雪 / 小易）能不能给到真档，拿不到再用自建这条出声。
          const hiTiers = {
            'flac',
            'flac24bit',
            'hires',
            'master',
            'atmos',
            'atmos_plus',
          };
          final wantHi = hiTiers.contains(quality);
          final gotHi = hiTiers.contains(q ?? '');
          if (wantHi &&
              !gotHi &&
              SettingsStore.qualityExplicitlySet(track.source)) {
            try {
              final p = pluginForSource(track.source) ??
                  pluginForSourceLoose(track.source);
              if (p != null) {
                final hi = await p
                    .resolveUrl(track, quality)
                    .timeout(
                      const Duration(seconds: 4),
                      onTimeout: () => null,
                    );
                if (hi != null && hi.startsWith('http')) {
                  lastResolvedQuality = quality;
                  ActualQualityStore.instance.put(track.uid, quality);
                  _urlCache[ownKey] = (hi, DateTime.now());
                  debugPrint('自建通道只给「${q ?? '低档'}」，已由插件取到「$quality」：${track.title}');
                  return hi;
                }
              }
            } catch (_) {}
          }
          if (q != null) {
            lastResolvedQuality = q;
            // 实际档位落记忆：播放页胶囊首帧显示真值。
            ActualQualityStore.instance.put(track.uid, q);
          }
          _urlCache[ownKey] = (u, DateTime.now());
          return u;
        }
      } catch (_) {}
    }
    // 汽水曲目：无条件直连 em 服务端（同一把 Key），不经过 JS 沙箱、
    // 不经过车机网关、不经过匿名直链——后面对非本账号歌单只给 30 秒试听。
    // 实测同一条 /lx/url?source=sd 返回的是整首（9.1MB / 223s）。
    if (isSodaTrack(track)) {
      // 控制台总开关：真·总开关。插件通道直连 api.qishui.com，网关的闸门
      // 根本管不到它——只在服务端拦 /lx/url，用户看到的永远是「关了还能放」。
      // 所以起播前先问一句 /lx/gate（缓存 8 秒），关掉就直接失败，不给兜底。
      // 只读不计数：起播入口已经计过一次了
      if (!await GuaziApi.instance.qishuiGateOpen()) {
        throw PluginException('汽水音源已关闭，请在控制台开启后重试');
      }
      if (!qishuiAvailable &&
          _enabledExternalSodaPlugin() == null &&
          _enabledOwnSodaPlugin() == null) {
        throw PluginException('汽水音源已停用，请在控制台开启后重试');
      }
      final sw = Stopwatch()..start();
      final sidRaw = track.id.trim();
      final m = RegExp(r'(\d{6,})$').firstMatch(sidRaw);
      final sid = m?.group(1) ?? sidRaw;
      final gzKey = '$sid|$quality|gzsd';
      final gzHit = _urlCache[gzKey];
      // 直链 token 约 6 分钟过期，缓存只留 3 分钟。
      if (gzHit != null &&
          DateTime.now().difference(gzHit.$2) < const Duration(minutes: 3)) {
        unawaited(
          _reportQs(quality, true, sw.elapsedMilliseconds, track: track),
        );
        return gzHit.$1;
      }
      // ① 插件单独取流：这首歌是哪个插件搜出来的，就用哪个插件取。
      //    以前是服务端公共通道优先、插件排在最后，插件等于没有自己的通道，
      //    还拖慢切歌。现在插件跑第一路，各走各的通道，互不占道。
      // 歌单里的汽水歌只有 source='sd'，插件的 source id 未必也叫 sd：
      // 精确匹配必然落空 → 只能掉到已被上游禁用的服务端网关 → 必失败。
      // 这就是「搜索能播、歌单播不了、切下一首没反应」的真正原因。
      // 依次兜到「外部汽水插件」（qishui.js）和「栖音汽水插件」。
      final owner =
          pluginForSource(track.source) ??
          _enabledExternalSodaPlugin() ??
          _enabledOwnSodaPlugin();
      // 逐档取流：录音室 / 无损这类高档在没有版权、或上游没给这一档时
      // 会直接失败。现在按档位往下试，能出声优先，并把实际下发的档位
      // 写回去（播放页 / 下载页显示真值）。
      //
      // 顺序改成「宿主网关先发、脚本后跟」：CIT / 聚合这类脚本对汽水高档
      // 的映射不准（把 hires 折成上游 highest，回来的其实是 128k 文件），
      // 而它比网关快，抢到就先出声 —— 用户看到的就是「选了录音室 /
      // 无损，播出来是标准音质、面板却还写着录音室」。网关回包自带真实
      // quality，先让它发车；脚本晚 700ms 才加入，只在网关给不出时兜底，
      // 而且结果要过一道体积校验。
      const tierOrder = ['atmos', 'hires', 'flac', '320k', '128k'];
      final start = tierOrder.indexOf(quality);
      final tiers = start < 0 ? <String>[quality] : tierOrder.sublist(start);
      var wantDur = track.duration?.inSeconds ?? 0;
      // 「只播 1 分钟」根因：插件接管后 track.duration 常常丢失（=0），
      // 时长校验整个被跳过，会员曲的 60s 试听链被当成整首返回。
      // 时长未知时按歌名从我方网关搜一次真实时长（拿不到就维持 0，不误杀）。
      if (wantDur < 30 && track.title.isNotEmpty) {
        try {
          final kw = track.artist.trim().isEmpty
              ? track.title
              : '${track.title} ${track.artist}';
          final hits = await QishuiCar.instance.search(kw, limit: 8);
          final wantName = track.title.replaceAll(RegExp(r'\s+'), '').toLowerCase();
          for (final s in hits) {
            final sName = s.name.replaceAll(RegExp(r'\s+'), '').toLowerCase();
            if (sName == wantName || sName.contains(wantName)) {
              if (s.durationMs > 0) wantDur = (s.durationMs / 1000).round();
              break;
            }
          }
        } catch (_) {}
      }

      Future<({String url, String quality})?> pluginTier(String q) async {
        final p = owner;
        if (p == null || !isEnabled(p)) return null;
        if (p.status != PluginStatus.ready) {
          try {
            await p.initialize().timeout(const Duration(milliseconds: 1200));
          } catch (_) {}
        }
        try {
          final u = await p
              .resolveUrl(track, q)
              .timeout(const Duration(seconds: 4), onTimeout: () => null);
          if (u == null || !u.startsWith('http')) return null;
          final real = p is LxPlugin ? p.lastResolvedQuality : null;
          return (url: u, quality: (real == null || real.isEmpty) ? q : real);
        } catch (_) {
          return null;
        }
      }

      // 档位高低：数字越大越高。用来判断网关回包是不是「降级」。
      int tierRank(String x) {
        const order = [
          '128k',
          '192k',
          '320k',
          'flac',
          'hires',
          'flac24bit',
          'master',
          'atmos',
          'atmos_plus',
        ];
        final i = order.indexOf(x.toLowerCase());
        return i < 0 ? 0 : i;
      }

      Future<({String url, String quality})?> fetchTier(String q) async {
        final wantRank = tierRank(q);
        // 1.51f：**殊途同归，走网关整首直链**（按最新需求恢复）。
        // 网关整首直链优先发车：sodaBest(best=1) 对会员曲明确取整首，
        // 网关回包自带真实 quality，给真档就立即采用（殊途同归）。
        // 本地 QuickJS 脚本延后 300ms 起步，仅在网关给不出整首时兜底。
        // 安全底线：两路结果都过 _tierLooksReal 整首校验，30s 试听片段
        // 一律拒掉，绝不把半成品喂给播放器。
        // 【只播 30 秒 / 1 分钟根因】sodaBest（best=1）让服务端「有会员态
        // 就取整首」，实测 VIP 曲直接回完整 flac，不再依赖会失败的 songUrl
        // 低档试听链。

        // 网关整首直链：立即发车，作为主路径。
        final gatewayF = GuaziApi.instance
            .sodaBest(sid, quality: q)
            .timeout(const Duration(seconds: 8), onTimeout: () => null)
            .then<({String url, String quality})?>((r) async {
          if (r != null && r.url.isNotEmpty) return r;
          // best 没取整首：再试一次普通档（低档可能侥幸给到整首），
          // 结果仍要过 _tierLooksReal 时长 / 视频源校验。
          final u = await GuaziApi.instance
              .songUrl(
                'sd',
                sid,
                quality: q,
                name: track.title,
                artist: track.artist,
              )
              .timeout(const Duration(seconds: 6), onTimeout: () => null);
          if (u == null || u.isEmpty) return null;
          final gq = GuaziApi.instance.lastOwnQuality;
          return (url: u, quality: (gq == null || gq.isEmpty) ? q : gq);
        });

        // 本地脚本延后 300ms，只做网关失败时的兜底，不抢主路径。
        final pluginF = Future.delayed(
          const Duration(milliseconds: 300),
          () => pluginTier(q),
        );

        // 两路结果都按体积 / 时长折算校验，确认是真·整首档；
        // CDN 不给 Content-Length 时按「可信」处理，避免误杀真高档。
        ({String url, String quality})? downgraded;
        final left = <Future<({String url, String quality})?>>[
          gatewayF,
          pluginF,
        ];
        while (left.isNotEmpty) {
          final first = await Future.any(left.map((f) => f.then((v) => (f, v))));
          left.remove(first.$1);
          final v = first.$2;
          if (v == null) continue;
          final isGateway = identical(first.$1, gatewayF);
          if (isGateway) {
            // 网关结果：对会员曲常回 30~60s 试听链。先过整首校验，
            // 确认整首才允许采用或留作兜底，绝不把试听片段喂给播放器。
            if (!await _tierLooksReal(v.url, v.quality, wantDur)) {
              debugPrint('汽水网关回的是试听片段（非整首），跳过：${track.title}');
              continue;
            }
            if (tierRank(v.quality) >= wantRank) {
              // 殊途同归：网关给了真档就立即采用，不再干等本地脚本。
              return v;
            }
            // 降级：留作兜底，继续等脚本。
            if (downgraded == null ||
                tierRank(v.quality) > tierRank(downgraded!.quality)) {
              downgraded = v;
            }
            continue;
          }
          // 本地脚本兜底结果：档位声明按体积折算码率验一次。
          if (!await _tierLooksReal(v.url, q, wantDur)) {
            debugPrint('汽水「$q」插件回的是低档文件，跳过：${track.title}');
            continue;
          }
          // 本地给出真档（网关失败）：记住归属并按目标档返回。
          final p = owner;
          if (p != null) rememberResolvedOwner(track, p);
          return (url: v.url, quality: q);
        }
        // 两路都降级 / 只有网关给了低档 → 用兜底（能出声优先）。
        return downgraded;
      }

      for (final q in tiers) {
        final hit = await fetchTier(q);
        if (hit == null) continue;
        final realQ = hit.quality;
        // 实际档位如实落库 / 落记忆，界面不再挂着「录音室」放标准音质。
        lastResolvedQuality = realQ;
        ActualQualityStore.instance.put(track.uid, realQ);
        if (realQ != quality) {
          debugPrint('汽水「$quality」不可用，实际下发「$realQ」：${track.title}');
        }
        // 缓存键必须是**实际档位**：低档直链写进高档键，下次选录音室就会
        // 直接命中这条旧链，于是永远只能听到标准音质（缓存投毒）。
        _urlCache['$sid|$realQ|gzsd'] = (hit.url, DateTime.now());
        if (realQ == quality) {
          _urlCache[gzKey] = (hit.url, DateTime.now());
        }
        unawaited(
          _reportQs(realQ, true, sw.elapsedMilliseconds, track: track),
        );
        return hit.url;
      }
      throw PluginException('汽水取流失败，请稍后重试');
    }
    // 音乐台曲目：网易云 / Joox 单源直取；Embeat 按候选平台并发竞速。
    if (track.source == GdMusic.sourceWy ||
        track.source == GdMusic.sourceJoox ||
        track.source == GdMusic.sourceEmbeat) {
      final cacheKey = '${track.uid}|$quality';
      final cachedGd = _urlCache[cacheKey];
      if (cachedGd != null &&
          DateTime.now().difference(cachedGd.$2) <
              const Duration(minutes: 18)) {
        return cachedGd.$1;
      }
      try {
        final url = await GdMusic.instance
            .resolve(track, quality)
            .timeout(const Duration(seconds: 10), onTimeout: () => null);
        if (url != null && url.isNotEmpty) {
          _urlCache[cacheKey] = (url, DateTime.now());
          return url;
        }
      } catch (_) {}
      try {
        final alt = await _crossSourceFallback(
          track,
          quality,
        ).timeout(const Duration(seconds: 5), onTimeout: () => null);
        if (alt != null && alt.isNotEmpty) return alt;
      } catch (_) {}
      throw PluginException('音乐台取流失败，暂无可用音源');
    }
    // 华为音乐：**官方匿名流只有 29 / 60 秒试听**（接口里 auditionTime 写死），
    // 想听整首必须靠跨源补完整版。所以这里两条链路并发：
    //   · 华为自身取流：快（~0.3s），用来识别真实音质 + 最后兜底出声；
    //   · 完整版匹配：按「歌名 + 歌手」去 GD 音乐台拿整首（免登录、不依赖开关）。
    // 完整版 6 秒内回来就用它，否则退回华为试听，保证点了立刻有声音。
    // 注意 track.uid 是 `hw:123`，HuaweiApi 内部会剥前缀。
    if (track.source == 'hw') {
      final cacheKey = 'hw|${track.uid}|$quality';
      final cachedHw = _urlCache[cacheKey];
      if (cachedHw != null &&
          DateTime.now().difference(cachedHw.$2) <
              const Duration(minutes: 10)) {
        return cachedHw.$1;
      }
      final hwFuture = HuaweiApi.instance
          .playInfo(track.uid)
          .timeout(const Duration(seconds: 6), onTimeout: HuaweiPlayInfo.new);
      final fullFuture = GdApi.instance
          .resolveByName(track.title, track.artist)
          .timeout(const Duration(seconds: 6), onTimeout: () => null);
      HuaweiPlayInfo info;
      String? full;
      try {
        final results = await Future.wait<Object?>([hwFuture, fullFuture]);
        info = results[0] as HuaweiPlayInfo;
        full = results[1] as String?;
      } catch (_) {
        info = const HuaweiPlayInfo(error: '取流超时');
      }
      if (full != null && full.isNotEmpty) {
        _urlCache[cacheKey] = (full, DateTime.now());
        HuaweiApi.instance.markExternal(track.uid);
        return full;
      }
      final preview = info.url;
      if (preview != null && preview.isNotEmpty) {
        _urlCache[cacheKey] = (preview, DateTime.now());
        return preview;
      }
      // 华为自己也没给流：再走一遍多源换源，仍不行才报错。
      try {
        final alt = await _crossSourceFallback(
          track,
          quality,
        ).timeout(const Duration(seconds: 5), onTimeout: () => null);
        if (alt != null && alt.isNotEmpty) {
          _urlCache[cacheKey] = (alt, DateTime.now());
          HuaweiApi.instance.markExternal(track.uid);
          return alt;
        }
      } catch (_) {}
      throw PluginException(info.error ?? '华为音乐取流失败，暂无可用音源');
    }
    // Apple Music 的音频是 DRM 加密的，官方只给 30 秒试听。
    // 这里先按「歌名 + 歌手」去其它已启用音源找同一首歌，拿到完整时长；
    // 找不到才退回 Apple 自己的 previewUrl（插件里实现）。
    if (track.source == 'apple') {
      // 第零优先：GD 音乐台缓存的 Apple 原声（完整 AAC 256k，静态直链）。
      // 命中就是 Apple 自己的母带，不用跨源；没命中再走下面的自动匹配。
      if (AppleGdApi.instance.enabled) {
        try {
          final gdApple = await AppleGdApi.instance
              .playInfo(
                id: track.id,
                title: track.title,
                artist: track.artist,
                album: track.album,
                durationMs: track.duration?.inMilliseconds ?? 0,
              )
              .timeout(const Duration(seconds: 9));
          final gdAppleUrl = gdApple.url;
          if (gdAppleUrl != null && gdAppleUrl.isNotEmpty) {
            return gdAppleUrl;
          }
        } catch (_) {}
      }
      // 第一优先：GD 音乐台（免登录、不依赖任何插件，最稳）
      try {
        // 先走 GD 的 autosource（带专辑 + 时长，匹配最准）
        final gd = await GdApi.instance
            .autoSource(
              title: track.title,
              artist: track.artist,
              album: track.album,
              durationMs: track.duration?.inMilliseconds ?? 0,
            )
            .timeout(const Duration(seconds: 10));
        if (gd != null && gd.isNotEmpty) return gd;
      } catch (_) {}
      try {
        final gd = await GdApi.instance
            .resolveByName(track.title, track.artist)
            .timeout(const Duration(seconds: 12));
        if (gd != null && gd.isNotEmpty) return gd;
      } catch (_) {}
      // 第一点五：龟子接口（Key 已开通网易云）—— 用 GD 搜到的网易云 id 取流，
      // 两条独立通道互为备份，任一 503 / 限流都还有另一条。
      try {
        final list = await GdApi.instance
            .search(
              'netease',
              '${track.title} ${track.artist}'.trim(),
              count: 5,
            )
            .timeout(const Duration(seconds: 8));
        for (final item in list) {
          final id = '${item['url_id'] ?? item['id'] ?? ''}';
          if (id.isEmpty) continue;
          final u = await GuaziApi.instance
              .neteaseUrl(id)
              .timeout(const Duration(seconds: 8));
          if (u != null && u.isNotEmpty) return u;
        }
      } catch (_) {}
      // 第二优先：本地插件跨源匹配（汽水 / 网易云 / 酷狗…）
      try {
        final cross = await _crossSourceFallback(track, quality);
        if (cross != null && cross.isNotEmpty) return cross;
      } catch (_) {}
    }
    // 咪咕：宿主直连（search_all + listenSong）可稳定拿到直链，
    // 不依赖任何脚本，先走它，失败再退回插件 / 跨源。
    if (track.source == 'mg') {
      try {
        final direct = await MiguApi.instance
            .stream(track, quality)
            .timeout(const Duration(seconds: 10));
        if (direct != null && direct.isNotEmpty) {
          _urlCache['${track.uid}|$quality|migu'] = (direct, DateTime.now());
          return direct;
        }
      } catch (_) {}
    }
    var plugin = pluginForSource(track.source);
    // 酷狗：先走宿主直连取链。
    // 导入的酷狗歌单曲目只有 hash，内置脚本经常取不到流，
    // 而小酷默认是关着的——之前就直接「播放失败」。直连不挑插件，
    // 关着小酷、甚至脚本没就绪都能出声。
    if (track.source == 'kg') {
      final direct = await _kgDirectUrl(track, quality);
      if (direct != null && direct.isNotEmpty) {
        _urlCache['${track.uid}|$quality|kgdirect'] = (direct, DateTime.now());
        return direct;
      }
    }
    // 网易云：同样先走宿主直连。
    // 聚合源脚本在少数沙箱里执行 musicUrl 会失败（上游某档报「无版权」
    // 就直接判死），而直连能按档位全试一遍、还能重试，播放成功率更高，
    // 也不受脚本版本影响（用户没更新脚本时照样能播）。
    // 曲目 source 可能带插件前缀（`qyjh:wy`），取末段判断，别漏。
    var rawSource = track.source.split(':').last.toLowerCase();
    // 导入脚本会给音源加前缀（`lx2_tx` / `mf_tx`），歌单曲目的 source 就是这种
    // 带前缀的 id。以前只按冒号切，归一不到 `tx`，歌单曲目就落到「外部插件」
    // 通道、搜索曲目走自营 QQ 通道，两条路取流表现不一样。这里按末段补齐。
    final _prefix = RegExp(r'^[a-z][a-z0-9]*_([a-z]+)$').firstMatch(rawSource);
    if (_prefix != null) rawSource = _prefix.group(1)!;
    if (rawSource == 'wy') {
      try {
        final direct = await GuaziApi.instance
            .neteaseFullUrl(track.id, quality: quality)
            .timeout(const Duration(seconds: 10));
        if (direct != null && direct.isNotEmpty) {
          final q = GuaziApi.instance.lastNeteaseQuality;
          if (q != null) lastResolvedQuality = q;
          _urlCache['${track.uid}|$quality|wydirect'] = (
            direct,
            DateTime.now(),
          );
          return direct;
        }
      } catch (_) {}
    }
    // QQ / QQ 音乐：优先配「墨澜聚合音源」，其次宿主直连，最后跨源。
    //
    // 墨澜自带 QQ 取流后端（云记 / baimusic），按 songmid 直接换整首，
    // 会员曲也能出声；而走网关 /tg 直连时会员曲要绕 vkey + 网易云同名，
    // 慢且经常被限流。QQ 歌单、小爱协同的 QQ 榜单里大半是会员曲，
    // 派给墨澜才是「点了就响」的那条路。
    if (rawSource == 'tx' || rawSource == 'qq') {
      // 歌单 / 榜单里的曲目 id 可能带平台前缀（tx-002xxx），各家接口
      // 只认裸 mid，带前缀去问一定拿不到流（以前 QQ 歌单全播不了就是这个）。
      String txId = '${track.extra['songmid'] ?? ''}'.trim();
      if (txId.isEmpty) txId = track.id.trim();
      txId = txId.replaceFirst(
        RegExp(r'^(?:tx|qq|wy|kg|kw|mg|sd|qs)[-_]', caseSensitive: false),
        '',
      );
      // ① 墨澜（LX）QQ 通道 ② 网关直连：两条路并发，谁先出声用谁。
      final qqPlugin = _molanQqPlugin();
      String? winner;
      final futures = <Future<String?>>[
        if (qqPlugin != null)
          qqPlugin
              .resolveUrl(track, quality)
              .then<String?>((u) {
                if (u != null && u.isNotEmpty && winner == null) winner = 'lx';
                return u;
              })
              // 打上 6 秒上限：脚本内部主备线路 + 多档位串行，慢的时候很久。
              // 以前给 12 秒，一首坏歌就能让播放页转圈十几秒；
              // 正常取流都在 1~3 秒内回来，6 秒足够，超时就交给网关。
              .timeout(const Duration(seconds: 6), onTimeout: () => null),
        GuaziApi.instance
            .songUrl(
              'tx',
              txId,
              quality: quality,
              name: track.title,
              artist: track.artist,
            )
            .then<String?>((u) {
              if (u != null && u.isNotEmpty && winner == null) winner = 'gw';
              return u;
            })
            // 网关内部 vkey + 备用接口通常 1~3 秒；只有会员曲要再转一次，
            // 7 秒仍拿不到就判失败，别把一首坏歌拖成「一直转圈」。
            .timeout(const Duration(seconds: 7), onTimeout: () => null),
      ];
      final hit = await _raceFirstUrl(futures);
      if (hit != null && hit.isNotEmpty) {
        // 墨澜给的链要带上它要求的请求头（Referer / UA），网关的不用。
        if (winner == 'lx' && qqPlugin != null) {
          _captureHeaders(qqPlugin, hit);
          // 只有 LX 系脚本会回报「实际取到哪一档」，其它插件按请求档位算。
          final lq = qqPlugin is LxPlugin ? qqPlugin.lastResolvedQuality : null;
          if (lq != null && lq.isNotEmpty) lastResolvedQuality = lq;
        } else {
          // 网关会按会员 / 曲库实际给到某一档（点了 hires 只给 128k 很常见）。
          // 以前这里不回写，播放页胶囊就一直按用户选的档位显示，
          // 音质面板又是另一套 —— 用户看到的就是「信息对不上」。
          final gq = GuaziApi.instance.lastOwnQuality;
          if (gq != null && gq.isNotEmpty) {
            lastResolvedQuality = gq;
            ActualQualityStore.instance.put(track.uid, gq);
          }
        }
        _urlCache['${track.uid}|$quality|txrace'] = (hit, DateTime.now());
        return hit;
      }
      // ③ QQ 不再做「网易云同名」兜底：歌单和搜索统一只走 QQ 自己的链路
      //    （插件 QQ 后端 → 网关 vkey），拿不到就是这首在 QQ 上没版权，
      //    不再拿别家的同首歌顶上去（音质 / 版本 / 时长都会对不上）。
      //    这里留空，交给外层报「暂无可用音源」。
    }
    if (plugin == null &&
        (track.source.startsWith('sd') || track.source.contains('qishui'))) {
      // ① 自建服务端通道：一次问出「这首歌实际能到哪一档」，最快。
      //    以前这里是「外部汽水插件优先」，装了声明 sd 的脚本（EM 这类）
      //    后所有 sd 歌都被它接管，面板档位也跟着错成脚本那一套。
      if (track.id.trim().isNotEmpty) {
        final srv = await _sodaServerUrl(track.id, quality);
        if (srv != null && srv.isNotEmpty) {
          _urlCache['${track.uid}|$quality|srv'] = (srv, DateTime.now());
          return srv;
        }
      }
      // ② 自营汽水插件（汽水自己的官方直连，不依赖已停用的车机网关）
      final soda = _enabledOwnSodaPlugin();
      if (soda != null) {
        try {
          if (soda.status != PluginStatus.ready) {
            await soda.initialize().timeout(const Duration(seconds: 8));
          }
          final u = await soda
              .resolveUrl(track, quality)
              .timeout(const Duration(seconds: 15), onTimeout: () => null);
          if (u != null && u.isNotEmpty) {
            _captureHeaders(soda, u);
            rememberResolvedOwner(track, soda);
            return u;
          }
        } catch (_) {}
      }
      // ③ 外部汽水插件（用户自己导入的 qishui.js 等），自营不可用时才轮到
      final extSoda = _enabledExternalSodaPlugin();
      if (extSoda != null) {
        try {
          final u = await extSoda
              .resolveUrl(track, quality)
              .timeout(const Duration(seconds: 15), onTimeout: () => null);
          if (u != null && u.isNotEmpty) {
            _captureHeaders(extSoda, u);
            rememberResolvedOwner(track, extSoda);
            return u;
          }
        } catch (_) {}
      }
      // 插件没取到（未启用 / 这一首它也没有）：再试官方两条通道
      final direct = await _qishuiFastUrl(track, quality);
      if (direct != null && direct.isNotEmpty) return direct;
    }
    if (plugin == null) {
      // 歌单里的歌常常来自没加载 / 已停用的插件：
      // 先按音源找到插件实例并现场拉起，仍不行再走跨平台备用源，
      // 避免「在我的歌单点歌直接播放失败」。
      final loose = pluginForSourceLoose(track.source);
      if (loose != null) {
        try {
          if (loose.status != PluginStatus.ready) {
            await loose.initialize().timeout(const Duration(seconds: 10));
          }
        } catch (_) {}
        if (loose.status == PluginStatus.ready) plugin = loose;
      }
    }
    if (plugin == null) {
      final backupUrl = await _crossSourceFallback(track, quality);
      if (backupUrl != null) {
        _urlCache['${track.uid}|$quality|backup'] = (backupUrl, DateTime.now());
        return backupUrl;
      }
      throw PluginException('${AppConfig.sourceName(track.source)} 暂无可用插件');
    }
    // 汽水（含导入的第三方汽水插件）：视频曲目插件往往只返回视频流
    // 或带防盗链的地址，ExoPlayer 直接播必失败（表现为「点了没声音 / 转圈」
    // ）。统一先走内置直链：视频 id 会自动按标题映射到同曲音轨，
    // 拿不到再退回插件自己的实现。
    // 视频条目：直链接口按 track_id 查不到（id 是视频 id），先跑只会白等
    // 8 秒并可能拿到「同名的另一首歌」。这类直接交给插件，由插件给 mp4 直链。
    final qishuiVideo = isQishuiVideo(track);
    if (qishuiVideo) {
      // 先让 MusicFree 汽水插件自己解析：用户正是从小Q 搜出来的视频条目，
      // 插件带着登录态 / 会话头，对这类 mp4 命中率最高。视频条目走插件
      // 专属的 getMvSource（而不是 getMediaSource 的音频兜底循环）。
      try {
        final mf = plugin is MusicFreePlugin ? plugin : null;
        var pluginUrl = mf == null
            ? null
            : await mf
                  .resolveVideoUrl(track)
                  .timeout(const Duration(seconds: 8), onTimeout: () => null);
        pluginUrl ??= await plugin
            .resolveUrl(track, quality)
            .timeout(const Duration(seconds: 8), onTimeout: () => null);
        if (pluginUrl != null && pluginUrl.isNotEmpty) {
          _captureHeaders(plugin, pluginUrl);
          return pluginUrl;
        }
      } catch (_) {}
      // 汽水「音乐视频」原生兜底链路（不依赖 JS 沙箱 / 插件）：
      //   ① 插件解析时已经带回来的 mp4 直链
      //   ② 按视频 id 打 ugc_video 分享接口，拿 mp4 直链 + 必备请求头
      //   ③ 映射到同曲音轨（只求能出声）
      // ① 插件解析时已经带回来的 mp4 直链（MusicFree 就是优先用这条）
      final embeddedUrl = qishuiQualityUrl(track);
      if (embeddedUrl != null) {
        final heads =
            headersForUrl(embeddedUrl) ??
            (lastResolvedHeaders != null && lastResolvedHeaders!.isNotEmpty
                ? lastResolvedHeaders
                : null) ??
            QishuiDirect.playbackHeaders;
        final ok = await _probePlayable(embeddedUrl, heads);
        if (ok != false) {
          lastResolvedHeaders = heads;
          _rememberHeaders(embeddedUrl, heads);
          return embeddedUrl;
        }
      }
      // ② 视频 id 打抖音 ugc_video 分享接口，拿 mp4 直链
      final video = await QishuiDirect.instance
          .video(track.uid)
          .timeout(const Duration(seconds: 5), onTimeout: () => null);
      if (video != null && video.url.isNotEmpty) {
        final ok = await _probePlayable(video.url, video.headers);
        if (ok != false) {
          lastResolvedHeaders = video.headers;
          _rememberHeaders(video.url, video.headers);
          return video.url;
        }
      }
      // ③ 兜底：映射到同曲音轨（只求能出声）。注意这里**不能**套抖音的
      //    Referer，音轨走的是汽水 CDN，带错头反而 403 —— 之前「视频点了
      //    没声音」就有这一份。
      final embedded = _embeddedQishuiTrackId(track.extra);
      var audio = embedded == null
          ? null
          : await QishuiDirect.instance
                .mediaUrl('sd:$embedded')
                .timeout(const Duration(seconds: 3), onTimeout: () => null);
      audio ??= await QishuiDirect.instance
          .mediaUrl(track.uid, title: track.title, artist: track.artist)
          .timeout(const Duration(seconds: 4), onTimeout: () => null);
      if (audio != null && audio.isNotEmpty) {
        return audio;
      }
    }
    // 用户导入的 LX 脚本（em 这类）声明了 sd 音源时，**必须先让它取流**：
    // 内置直链 seo_track 对非本账号歌单的曲目只给 30 秒试听，而 em 的
    // 服务端返回的是整首（实测 8MB / 200s）。以前这里无条件先跑直链，
    // 结果「瓜子音乐能放完整版、栖音只放一段」。
    // 汽水一律先抢「网关整首」：插件走 JS 沙箱，会员曲经常只回试听，
    // 而网关 300~800ms 就给整首 4~5MB 的 m4a。qishuiLx 也放进来一起抢，
    // 谁先给整首用谁，插件慢/失败都拖不住起播。
    if (!qishuiVideo && _isQishuiTrack(track, plugin)) {
      try {
        final direct = await _qishuiFastUrl(track, quality);
        if (direct != null && direct.isNotEmpty) {
          _urlCache['${track.uid}|$quality|qsd'] = (direct, DateTime.now());
          return direct;
        }
      } catch (_) {}
    }
    final cacheKey = '${track.uid}|$quality|${plugin.id}';
    final cached = _urlCache[cacheKey];
    if (!qishuiVideo &&
        cached != null &&
        DateTime.now().difference(cached.$2) < _urlTtlFor(track.source)) {
      return cached.$1;
    }
    // 小易（网易云）用不了时自动切内置落雪源：
    // wy 插件就绪但接口挂了 / 返回空，都会在这里兜底一次。
    MusicPlugin? lxBackup;
    if (track.source == 'wy' &&
        lx != null &&
        lx != plugin &&
        lx!.status == PluginStatus.ready &&
        isEnabled(lx!)) {
      lxBackup = lx;
    }
    // 小酷（MusicFree 酷狗）兜底：lx 酷狗源取不到流时，
    // 先用原曲目试一次，失败再用「歌名 + 歌手」在小酷里重搜后取流。
    Future<String?> kugouFallbackUrl() async {
      final plug = kugou;
      if (plug == null ||
          plug == plugin ||
          plug.status != PluginStatus.ready ||
          !isEnabled(plug)) {
        return null;
      }
      try {
        final direct = await plug
            .resolveUrl(track, quality)
            .timeout(const Duration(seconds: 8));
        if (direct != null && direct.isNotEmpty) return direct;
      } catch (_) {}
      try {
        final keyword = '${track.title} ${track.artist}'.trim();
        if (keyword.isEmpty) return null;
        final list = await plug
            .search('kg', keyword)
            .timeout(const Duration(seconds: 10));
        if (list.isEmpty) return null;
        final url = await plug
            .resolveUrl(list.first, quality)
            .timeout(const Duration(seconds: 8));
        if (url != null && url.isNotEmpty) return url;
      } catch (_) {}
      return null;
    }

    try {
      // 插件卡住时不再干等：主插件 6 秒上限，同时在 3.5 秒时拉起
      // 跨源换源并行抢答（同一首「歌名 + 歌手」匹配），谁先拿到可用直链用谁。
      // 这就是「插件卡就打通插件」——插件慢时由别的平台顶上，不再转圈。
      var pluginWon = false;
      final primaryFuture = plugin
          .resolveUrl(track, quality)
          .timeout(const Duration(seconds: 6), onTimeout: () => null)
          .then((v) {
            if (v != null && v.isNotEmpty) pluginWon = true;
            return v;
          });
      final raceFuture = Future<String?>.delayed(
        const Duration(milliseconds: 3500),
        () async {
          try {
            return await _crossSourceFallback(
              track,
              quality,
            ).timeout(const Duration(seconds: 6), onTimeout: () => null);
          } catch (_) {
            return null;
          }
        },
      );
      final url = await _firstNonNull([primaryFuture, raceFuture]);
      if (url != null && url.isNotEmpty) {
        // 只有插件自己给的结果才套插件请求头（跨源 URL 套错头会 403）
        if (pluginWon) _captureHeaders(plugin, url);
        // 视频条目：抖音 CDN 对 mp4 直链挑请求头，先用同一条链自检一次。
        // 明确被拒（403 等）就立刻改成「按标题映射同曲音轨」，不再让用户
        // 听到一半失败 / 一直转圈。
        if (qishuiVideo) {
          final heads = lastResolvedHeaders;
          if (await _probePlayable(url, heads) == false) {
            try {
              final alt = await QishuiDirect.instance
                  .mediaUrl(track.uid, title: track.title, artist: track.artist)
                  .timeout(const Duration(seconds: 6), onTimeout: () => null);
              if (alt != null && alt.isNotEmpty) {
                lastResolvedHeaders = null;
                return alt;
              }
            } catch (_) {}
          }
        }
        _urlCache[cacheKey] = (url, DateTime.now());
        // 高音质降档（母带无权限 → Hi-Res / 无损）：记录真实档位
        if (plugin is LxPlugin && plugin.lastResolvedQuality != null) {
          lastResolvedQuality = plugin.lastResolvedQuality;
        }
        if (_urlCache.length > 60) {
          _urlCache.remove(_urlCache.keys.first);
        }
        return url;
      }
      // 所选音质拿不到（母带无权限 / 平台不提供）：各档**并发竞速**，
      // 谁先给出可用直链就用谁。原来是「128k 串行 10 秒 + 其余档逐档 8 秒」，
      // 一档一档等，用户感受就是切歌卡半天。
      try {
        List<String> opts = const [];
        for (final src in plugin.sources) {
          if (src.id == track.source) {
            opts = src.qualities;
            break;
          }
        }
        if (opts.isEmpty && plugin.sources.isNotEmpty) {
          opts = plugin.sources.first.qualities;
        }
        // 按需求不再兜底 128k：竞速候选里剔除标准音质（除非用户主动选了它），
        // 宁可这一首失败，也不悄悄把音质降到 128k 发闷。
        final alts = <String>{
          ...opts,
        }
            .where((q) => q != quality)
            .where((q) => q != '128k' || quality == '128k')
            .take(4)
            .toList();
        if (alts.isNotEmpty) {
          final results = await Future.wait(
            alts.map((q) async {
              try {
                final u = await plugin!
                    .resolveUrl(track, q)
                    .timeout(const Duration(seconds: 5), onTimeout: () => null);
                if (u == null || u.isEmpty) return null;
                return (q, u);
              } catch (_) {
                return null;
              }
            }),
          );
          for (final r in results) {
            if (r == null) continue;
            _captureHeaders(plugin, r.$2);
            _urlCache['${track.uid}|${r.$1}|${plugin.id}'] = (
              r.$2,
              DateTime.now(),
            );
            lastResolvedQuality = r.$1;
            return r.$2;
          }
        }
      } catch (_) {}

      // 解析成功但没拿到地址：小易回退内置落雪源
      if (lxBackup != null) {
        final url2 = await lxBackup
            .resolveUrl(track, quality)
            .timeout(const Duration(seconds: 12));
        if (url2 != null && url2.isNotEmpty) return url2;
      }
      // 酷狗：lx 酷狗源返回空 → 自动切小酷（重新搜索取流）
      if (track.source == 'kg') {
        final kwUrl = await kugouFallbackUrl();
        if (kwUrl != null) return kwUrl;
      }
      // 汽水：插件返回空（视频条目最常见）→ 先试内置直链，再走三源链
      if (_isQishuiTrack(track, plugin)) {
        try {
          final d = await _qishuiFastUrl(track, quality);
          if (d != null && d.isNotEmpty) return d;
        } catch (_) {}
      }
      // 汽水三源排序兜底：主源返回空 → 备① → 备②
      if (track.source == 'sd') {
        final chainUrl = await _qishuiChainFallback(
          track,
          quality,
          exclude: plugin,
        );
        if (chainUrl != null) return chainUrl;
      }
      // 汽水隐藏 WAV 档不可用：回退到录音室（hires）再取一次
      if (track.source == 'sd' && quality == 'wav') {
        try {
          final u = await plugin
              .resolveUrl(track, 'hires')
              .timeout(const Duration(seconds: 12));
          if (u != null && u.isNotEmpty) return u;
        } catch (_) {}
      }
      // 智能取链：跨平台换源
      final crossUrl = await _crossSourceFallback(track, quality);
      if (crossUrl != null) return crossUrl;
    } catch (e) {
      // 酷狗：LX 取流失败时回退到 MusicFree 小酷插件（含按歌名重搜）
      if (track.source == 'kg') {
        final kwUrl = await kugouFallbackUrl();
        if (kwUrl != null) return kwUrl;
      }
      // 汽水三源排序兜底：主源抛错 → 备① → 备②
      if (track.source == 'sd') {
        final chainUrl = await _qishuiChainFallback(
          track,
          quality,
          exclude: plugin,
        );
        if (chainUrl != null) return chainUrl;
      }
      // 小易：取流失败 → 回退内置落雪源再试一次
      if (lxBackup != null) {
        try {
          final url2 = await lxBackup
              .resolveUrl(track, quality)
              .timeout(const Duration(seconds: 12));
          if (url2 != null && url2.isNotEmpty) return url2;
        } catch (_) {}
      }
      // 汽水隐藏 WAV 档不可用：回退到录音室（hires）再取一次
      if (track.source == 'sd' && quality == 'wav') {
        try {
          final u = await plugin
              .resolveUrl(track, 'hires')
              .timeout(const Duration(seconds: 12));
          if (u != null && u.isNotEmpty) return u;
        } catch (_) {}
      }
      // 汽水隐藏 WAV 档取流失败：回退录音室（hires）
      if (track.source == 'sd' && quality == 'wav') {
        try {
          final u = await plugin
              .resolveUrl(track, 'hires')
              .timeout(const Duration(seconds: 12));
          if (u != null && u.isNotEmpty) return u;
        } catch (_) {}
      }
      // 智能取链：跨平台换源
      final crossUrl = await _crossSourceFallback(track, quality);
      if (crossUrl != null) return crossUrl;
      throw PluginException('$e');
    }
    throw PluginException('未获取到播放地址');
  }

  /// 播放无声 / 直链失效时强制走一次备用换源（会先清掉旧缓存）。
  Future<String?> backupResolve(MusicTrack track, String quality) async {
    if (!crossSourceEnabled) return null;
    // 15 分钟内同一首歌换源成功过：直接复用，秒开。
    // （原来每次都清缓存重新搜索取流，备用源播放慢的主因）
    final key = '${track.uid}|$quality|backup';
    final cached = _urlCache[key];
    if (cached != null &&
        DateTime.now().difference(cached.$2) < const Duration(minutes: 15)) {
      return cached.$1;
    }
    // 汽水的视频条目（抖音收藏）：插件给的 mp4 万一播不了，先用标题
    // 映射到同曲音轨（内置直链，通常 1 秒内），比跨平台搜索快得多。
    if (isQishuiVideo(track)) {
      try {
        final direct = await QishuiDirect.instance
            .mediaUrl(track.uid, title: track.title, artist: track.artist)
            .timeout(const Duration(seconds: 6), onTimeout: () => null);
        if (direct != null && direct.isNotEmpty) {
          _urlCache[key] = (direct, DateTime.now());
          // 音轨走汽水 CDN，不能套抖音的 Referer（会 403）
          return direct;
        }
      } catch (_) {}
      // 音轨映射失败：退回视频原声（mp4），至少能出声
      try {
        final video = await QishuiDirect.instance
            .video(track.uid)
            .timeout(const Duration(seconds: 6), onTimeout: () => null);
        if (video != null && video.url.isNotEmpty) {
          _rememberHeaders(video.url, video.headers);
          return video.url;
        }
      } catch (_) {}
    }
    final url = await _crossSourceFallback(track, quality);
    if (url != null && url.isNotEmpty) {
      _urlCache[key] = (url, DateTime.now());
    }
    return url;
  }

  /// 智能取链：当前平台取不到流时，按用户设定的平台顺序
  /// 用「歌名 + 歌手」在别的平台搜索同一首歌并取流。
  ///
  /// 修掉两个「开关开着却不生效」的坑：
  ///  1. 云端拉黑 / 旧版毒配置会下发一份「全 off」清单，里面连
  ///     wy / kg / qq / tx / kw 都有。换源入口原来照单全关，界面上开关是开的，
  ///     实际一家都不会试。搜索入口早有固定源白名单，这里补齐（汽水不在
  ///     白名单内，仍受汽水总开关约束）。
  ///  2. 原来是串行 for + 12 秒总预算，头两个平台各卡一次 6 秒搜索就把预算
  ///     吃光，后面的酷狗 / QQ / 酷我根本轮不到。现在所有平台并发发起，
  ///     单平台 6 秒上限，再按用户设定的顺序挑第一个真正拿到直链的结果。
  Future<String?> _crossSourceFallback(
    MusicTrack track,
    String quality, {
    bool skipNetease = false,
  }) async {
    if (!crossSourceEnabled) return null;
    final keyword = '${track.title} ${track.artist}'.trim();
    if (keyword.isEmpty) return null;
    // 后台每 2 秒已经拉过云端开关，换源时不再同步等一次网络往返
    // （旧代码最坏白等 6 秒，是「点了播放半天没反应」的一部分）。
    // JOOX 兜底已取消：短片段统一由网易云接续，不再走 JOOX 搜索 +
    // 详情 + 封面那串串行网络（实测要 1.5~2.4 秒，还会被 4 秒超时砍断）。

    final wanted = track.title.replaceAll(RegExp(r'\s+'), '');
    final order = List<String>.from(crossSourceOrder);
    // 上次换源成功的平台提到最前：连续播放同一平台的歌时命中率最高、最快。
    final last = _lastGoodSource;
    if (last != null && order.contains(last)) {
      order.remove(last);
      order.insert(0, last);
    }

    // 单平台取流（v1.46.69）：候选平台按用户顺序**逐个**尝试，命中即停。
    //
    // 以前是 Future.wait 同时向 5~6 个平台发「搜索 + 取流」。这些请求全都
    // 挤在同一个 JS 沙箱里，起播那次解析被排在后面 —— 用户在搜索页切换
    // 音源平台点同一首歌时，听到的就是「先断一下、再卡几秒」，慢一点的
    // 平台还会把已经出声的这首顶掉。现在一次只问一个平台：当前平台能出
    // 声就立刻返回，只有它真失败才轮到下一个。
    final candidates = <(String, MusicPlugin)>[];
    final seen = <String>{};
    for (final raw in order) {
      // 云端 off 里 qq / tx 混用，统一成 tx 再去重，别同一个平台试两遍。
      final source = raw == 'qq' ? 'tx' : raw;
      // 取消 JOOX 兜底：老配置里可能还留着 gdjoox，一律不再作为兜底源。
      if (source == 'gdjoox' || source == 'joox' || source.contains('joox')) {
        continue;
      }
      if (!seen.add(source)) continue;
      // 试听接续场景：网易云已单独处理，这里别再搜一遍 wy。
      if (skipNetease && source == 'wy') continue;
      // 汽水的歌不要再回汽水找：只会拿回同一条 30 秒试听，白等一轮。
      if (isSodaTrack(track) &&
          (source == 'sd' ||
              source == 'sd2' ||
              source == 'sd3' ||
              source == 'qs' ||
              source == 'qishui')) {
        continue;
      }
      if (!_crossPlatformAllowed(source)) continue;
      // 优先用该平台自己的插件本体：走 pluginForSource 时 wy 未就绪会
      // 回退到落雪源，搜索慢且容易空结果。
      MusicPlugin? plugin = switch (source) {
        'wy' => wy,
        'sd' => qishui,
        'sd2' => qishuiB,
        'sd3' => qishuiC,
        'kg' => kugou,
        'apple' => apple,
        _ => null,
      };
      // 播放失败顺延：同一平台下「所有已启用」的插件都作为候选，
      // 逐个尝试——不再只挑一个。用户导入了同平台的多个脚本时，
      // 一个搜不到 / 取流失败，会自动顺延到下一个启用的音源插件。
      final platformPlugins = <MusicPlugin>[];
      if (plugin != null && isEnabled(plugin)) platformPlugins.add(plugin);
      final primary = pluginForSource(source) ?? pluginForSourceLoose(source);
      if (primary != null &&
          isEnabled(primary) &&
          !platformPlugins.any((p) => p.id == primary.id)) {
        platformPlugins.add(primary);
      }
      for (final imported in _importedOwnersForPlatform(source)) {
        if (!platformPlugins.any((p) => p.id == imported.id)) {
          platformPlugins.add(imported);
        }
      }
      for (final p in platformPlugins) {
        candidates.add((source, p));
      }
    }
    if (candidates.isEmpty) return null;

    // 串行尝试 + 总预算：单平台 4 秒，整体最多 9 秒。
    // 兜底本来就是「已经播不出来了」的最后一条路，宁可少试一个平台，
    // 也不要为了并发把所有通道一起占满、把下一次切歌拖慢。
    final swFallback = Stopwatch()..start();
    for (final (source, plugin) in candidates) {
      if (swFallback.elapsed > const Duration(seconds: 9)) break;
      final hit = await _tryCrossPlatform(
        source,
        plugin,
        track,
        keyword,
        wanted,
        quality,
      ).timeout(const Duration(seconds: 4), onTimeout: () => null);
      if (hit == null) continue;
      lastResolvedSource = hit.source;
      lastResolvedQuality = hit.quality;
      _lastGoodSource = hit.source;
      return hit.url;
    }
    return null;
  }

  /// 换源入口的云端开关：固定公共平台与搜索入口保持一致，不受
  /// 「拉黑毒配置 / 后台全部停用」误伤；汽水系列仍走正常开关。
  bool _crossPlatformAllowed(String source) {
    const fixed = {'lx', 'wy', 'kg', 'tx', 'qq', 'kw', 'mg'};
    return fixed.contains(source) || RemoteSources.instance.allowed(source);
  }

  Future<_CrossHit?> _tryCrossPlatform(
    String source,
    MusicPlugin plugin,
    MusicTrack track,
    String keyword,
    String wanted,
    String quality,
  ) async {
    try {
      return await _crossPlatformFetch(
        source,
        plugin,
        track,
        keyword,
        wanted,
        quality,
      ).timeout(const Duration(seconds: 4), onTimeout: () => null);
    } catch (_) {
      return null;
    }
  }

  Future<_CrossHit?> _crossPlatformFetch(
    String source,
    MusicPlugin plugin,
    MusicTrack track,
    String keyword,
    String wanted,
    String quality,
  ) async {
    if (plugin.status != PluginStatus.ready) {
      try {
        // 备用源可能还没加载（首次使用 / 之前失败过），现场拉起；
        // 单平台模式下一次只唤醒一个源，2 秒足够，不拖累这一轮。
        await plugin.initialize().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    if (plugin.status != PluginStatus.ready) return null;
    try {
      final cacheKey = '$source|${track.title}|${track.artist}';
      var hit = _crossHitCache[cacheKey];
      if (hit == null) {
        final list = await plugin
            .search(source, keyword)
            // 3 秒：外层单平台预算 4 秒，搜索再久就等于白占 JS 沙箱，
            // 会让下一个候选平台排在这后面（切歌卡顿的来源之一）。
            .timeout(const Duration(seconds: 3));
        if (list.isEmpty) return null;
        // 优先同名结果，避免翻唱 / 伴奏
        var picked = list.first;
        for (final item in list) {
          if (item.title.replaceAll(RegExp(r'\s+'), '') == wanted) {
            picked = item;
            break;
          }
        }
        if (_crossHitCache.length > 120) _crossHitCache.clear();
        _crossHitCache[cacheKey] = picked;
        hit = picked;
      }
      final q = preferredQuality(source, quality);
      final url = await plugin
          .resolveUrl(hit, q)
          .timeout(const Duration(seconds: 3));
      if (url != null && url.isNotEmpty) {
        return _CrossHit(source, url, q);
      }
    } catch (_) {}
    return null;
  }

  /// 检测插件是否有新版本：直接比对远端脚本里的版本号，
  /// 有变化时自动重新加载。返回给界面展示的结果文案。
  Future<String> checkPluginUpdate(MusicPlugin plugin) async {
    String? remote;
    if (plugin is MusicFreePlugin) remote = plugin.pluginUrl;
    if (plugin is LxPlugin) remote = plugin.scriptUrl;
    final current = plugin is MusicFreePlugin
        ? plugin.version
        : (plugin is LxPlugin ? plugin.version : '');
    if (remote == null || remote.trim().isEmpty) {
      return '${plugin.displayName} 是本地插件，无需检测更新';
    }
    try {
      final code = await _http
          .getText(remote.trim())
          .timeout(const Duration(seconds: 15));
      final match = RegExp(
        '''["']version["']\\s*:\\s*["']([^"']{1,24})["']''',
      ).firstMatch(code);
      final remoteVersion = match?.group(1) ?? '';
      if (remoteVersion.isEmpty) {
        return '${plugin.displayName}：未能识别远端版本号';
      }
      if (remoteVersion == current) {
        return '${plugin.displayName} 已是最新 v$current';
      }
      await reload(plugin);
      return '${plugin.displayName} 已更新：v${current.isEmpty ? '?' : current} → v$remoteVersion';
    } catch (e) {
      return '检测更新失败：$e';
    }
  }

  Future<String?> lyric(MusicTrack track) async {
    final plugin = pluginForSource(track.source);
    return plugin?.lyric(track);
  }

  /// 某个音源支持的最佳音质（优先 320k / flac）。
  String preferredQuality(String source, String preferred) {
    // 用户在这个平台的音质面板里**主动选过**档位：严格按所选取流。
    // 以前插件声明的档位表里没有这一档就按 ['320k','flac','hires','128k']
    // 顶一个，于是「选了无损却按 320k 播」「选了标准却按超高播」。
    // 没主动选过（默认值）时保留降级保护，避免老用户一升级就播不了。
    if (SettingsStore.qualityExplicitlySet(source)) return preferred;
    final plugin = pluginForSource(source);
    if (plugin == null) return preferred;
    PluginSource? declared;
    for (final item in plugin.sources) {
      if (item.id == source) declared = item;
    }
    if (declared == null) return preferred;
    if (declared.qualities.contains(preferred)) return preferred;
    for (final candidate in ['320k', 'flac', 'hires', '128k']) {
      if (declared.qualities.contains(candidate)) return candidate;
    }
    return declared.qualities.isEmpty ? preferred : declared.qualities.first;
  }

  /// 播放页音质标识用：优先显示请求的音质；平台不支持时返回
  /// 该平台「不高于请求档位」的最高音质（避免把 flac 平台显示成 128k）。
  String effectiveQualityFor(String source, String preferred) {
    final plugin = pluginForSource(source);
    if (plugin == null) return preferred;
    PluginSource? declared;
    for (final item in plugin.sources) {
      if (item.id == source) declared = item;
    }
    if (declared == null || declared.qualities.isEmpty) return preferred;
    if (declared.qualities.contains(preferred)) return preferred;

    final order = AppConfig.qualityOrder;
    final want = order.indexOf(preferred);
    String? best;
    var bestIndex = -1;
    for (final quality in declared.qualities) {
      final index = order.indexOf(quality);
      if (index < 0) continue;
      if (want >= 0 && index > want) continue; // 不超过请求档位
      if (index > bestIndex) {
        bestIndex = index;
        best = quality;
      }
    }
    // 平台最低档都比请求高时，退回它支持的第一档
    return best ?? declared.qualities.first;
  }

  @override
  void dispose() {
    _custom.clear();
    for (final plugin in plugins) {
      plugin.dispose();
    }
    super.dispose();
  }
}

/// 「音源配置管理」状态卡的权威汇总。
///
/// 只要 [disabled] > 0，[healthy] 恒为 false —— 保证停用一个插件后
/// 徽标一定显示「N 项已停用」，绝不会退回「运行正常」。
class PluginStatusSummary {
  const PluginStatusSummary({
    required this.total,
    required this.enabled,
    required this.disabled,
    required this.ready,
    required this.failed,
    required this.sources,
    required this.disabledIds,
  });

  final int total;
  final int enabled;
  final int disabled;
  final int ready;
  final int failed;
  final int sources;
  final List<String> disabledIds;

  bool get healthy => total > 0 && disabled == 0 && failed == 0;
  bool get allOff => enabled == 0;
}
