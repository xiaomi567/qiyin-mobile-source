import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:provider/provider.dart';

import '../../models/music_track.dart';
import '../../services/cloud_drive_service.dart';
import '../../services/player_service.dart';
import 'player_page.dart';

/// 网盘品牌视觉：夸克蓝、123 绿。
extension CloudBrand on CloudProvider {
  Color get brand =>
      this == CloudProvider.quark ? const Color(0xFF3B7BFF) : const Color(0xFF00B27A);

  IconData get brandIcon => this == CloudProvider.quark
      ? Icons.bolt_rounded
      : Icons.cloud_queue_rounded;

  String get brandTip => this == CloudProvider.quark
      ? '手机号 / 夸克 App 扫码'
      : '手机号 / 微信扫码';
}

/// 网盘歌单：网页登录夸克 / 123 云盘，读取音频文件并播放。
class CloudDrivePage extends StatefulWidget {
  const CloudDrivePage({super.key});

  @override
  State<CloudDrivePage> createState() => _CloudDrivePageState();
}

class _CloudDrivePageState extends State<CloudDrivePage> {
  CloudProvider _provider = CloudProvider.quark;
  bool _hasCookie = false;
  bool _loading = false;
  String? _error;
  List<CloudFile> _files = <CloudFile>[];
  List<CloudFile> _dirs = <CloudFile>[];
  bool _scanning = false;
  String _scanHint = '';
  String _playingFid = '';
  bool _autoScanned = false;

  /// 当前浏览路径（网盘 fid + 显示名），第一个永远是根目录。
  final List<({String id, String name})> _stack = <({String id, String name})>[
    (id: '0', name: '根目录'),
  ];

  bool get _atRoot => _stack.length <= 1;

  @override
  void initState() {
    super.initState();
    _refreshCookie();
  }

  Future<void> _refreshCookie() async {
    final ck = await CloudDriveService.instance.cookie(_provider);
    final tk = await CloudDriveService.instance.token(_provider);
    // 123 云盘的鉴权是 localStorage 里的 JWT，只有 Cookie 等于半登录状态。
    // 123 云盘没有 Cookie 是正常的（登录态只在 localStorage/sessionStorage
    // 的 authorToken 里）；只要拿到令牌就算已登录。
    final ok = _provider == CloudProvider.pan123
        ? tk.isNotEmpty
        : ck.isNotEmpty;
    if (!mounted) return;
    setState(() {
      _hasCookie = ok;
      _files = <CloudFile>[];
      _dirs = <CloudFile>[];
      _stack
        ..clear()
        ..add((id: '0', name: '根目录'));
      _error = null;
    });
  }

  Future<void> _login() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => CloudLoginPage(provider: _provider),
      ),
    );
    await _refreshCookie();
    if (_hasCookie) await _load();
  }

  Future<void> _logout() async {
    await CloudDriveService.instance.clearCookie(_provider);
    await CloudDriveService.instance.setHost(_provider, '');
    await _refreshCookie();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await CloudDriveService.instance
          .list(_provider, parent: _stack.last.id);
      final dirs = list.where((CloudFile f) => f.isDir).toList()
        ..sort((CloudFile a, CloudFile b) => a.name.compareTo(b.name));
      final audio = list.where((CloudFile f) => !f.isDir && f.isAudio).toList()
        ..sort((CloudFile a, CloudFile b) => a.name.compareTo(b.name));
      if (!mounted) return;
      setState(() {
        _dirs = dirs;
        _files = audio;
        // 目录里只有文件夹时给出明确指引，而不是「没有音频文件」
        if (list.isEmpty) {
          _error = '这个目录是空的';
        } else if (audio.isEmpty) {
          _error = dirs.isEmpty
              ? '当前目录没有可播放的音频文件'
              : '当前目录只有 ${dirs.length} 个文件夹，点进去看看，或点「扫描子目录」';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    // 夸克：进去就自动把子目录里的歌曲全部捞出来（用户要的是「全部歌曲」，
    // 不是根目录那几首）。
    if (_provider == CloudProvider.quark &&
        _atRoot &&
        !_autoScanned &&
        _dirs.isNotEmpty) {
      _autoScanned = true;
      await _scanAll();
    }
  }

  /// 递归扫描全部子目录里的音频（最多 3 层）。
  Future<void> _scanAll() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _error = null;
      _scanHint = '正在扫描子目录…';
    });
    try {
      final audios = await CloudDriveService.instance.scanAudios(
        _provider,
        onProgress: (dirs, found) {
          if (!mounted) return;
          setState(() => _scanHint = '已扫描 $dirs 个目录 · 找到 $found 首');
        },
      );
      if (!mounted) return;
      setState(() {
        _files = audios;
        _dirs = <CloudFile>[];
        _stack
          ..clear()
          ..add((id: '0', name: '全部歌曲'));
        if (audios.isEmpty) {
          _error = '子目录里也没找到音频文件（mp3 / flac / m4a / wav 等）';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted) {
        setState(() {
          _scanning = false;
          _scanHint = '';
        });
      }
    }
  }

  Future<void> _enterDir(CloudFile dir) async {
    setState(() {
      _stack.add((id: dir.fid, name: dir.name));
      _files = <CloudFile>[];
      _dirs = <CloudFile>[];
      _error = null;
    });
    await _load();
  }

  Future<void> _goUp() async {
    if (_atRoot) return;
    setState(() {
      _stack.removeLast();
      _files = <CloudFile>[];
      _dirs = <CloudFile>[];
      _error = null;
    });
    await _load();
  }

  MusicTrack _toTrack(CloudFile f) {
    // 文件名一般是「歌手 - 歌名」：先解析出来，播放页/歌词才有正确元信息。
    final parsed = CloudDriveService.parseName(f.name);
    return MusicTrack(
      id: '${f.provider.key}:${f.fid}',
      source: 'cloud',
      title: parsed.title.isEmpty ? f.title : parsed.title,
      artist: parsed.artist.isEmpty ? f.provider.label : parsed.artist,
      album: '网盘歌单',
      extra: <String, dynamic>{
        'cloudProvider': f.provider.key,
        'cloudFid': f.fid,
        'cloudName': f.name,
        'cloudSize': f.size,
        'cloudRaw': f.raw,
        'quality': '128k',
      },
    );
  }

  Future<void> _playAll({required bool shuffle}) async {
    if (_files.isEmpty) return;
    await _startPlay(_files, shuffle: shuffle);
  }

  Future<void> _playOne(CloudFile f) async {
    await _startPlay(_files, first: f);
  }

  /// 统一起播：先取直链再播（失败能给出明确原因，而不是「点了没反应」），
  /// 成功后退回音乐库并打开播放页。
  Future<void> _startPlay(
    List<CloudFile> all, {
    CloudFile? first,
    bool shuffle = false,
  }) async {
    if (all.isEmpty || _playingFid.isNotEmpty) return;
    final list = List<CloudFile>.from(all);
    if (shuffle) list.shuffle();
    final target = first ?? list.first;
    // 播放器（ExoPlayer / AVPlayer）解不了的格式：直接说清楚，
    // 否则用户只看到「加载了却放不出来」。
    final lower = target.name.toLowerCase();
    for (final ext in const <String>['.ape', '.dsf', '.dff', '.wma', '.aiff', '.aif']) {
      if (lower.endsWith(ext)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$ext 格式播放器不支持，请换成 mp3 / flac / m4a')),
        );
        return;
      }
    }
    // 点的就是正在播的这首：跟当前进度走，不再重新签发直链（会白转一圈）
    final player = context.read<PlayerService>();
    if (player.current?.uid == 'cloud:${target.fid}') {
      await player.playTrack(player.current!);
      if (!mounted) return;
      Navigator.of(context).push(playerRoute<void>());
      return;
    }
    setState(() => _playingFid = target.fid);
    try {
      final targetTrack = _toTrack(target);
      final url =
          await CloudDriveService.instance.directUrlForTrack(targetTrack.extra);
      if (url == null || url.isEmpty) {
        throw Exception('没取到播放地址，请重新登录网盘后再试');
      }
      targetTrack.extra['directUrl'] = url;
      // 先起播（不阻塞）：封面 / 歌词的智能识别交给播放器在后台补，
      // 补全后会自动替换队列项并刷新播放页。
      final queue = <MusicTrack>[
        targetTrack,
        ...list.where((CloudFile f) => f.fid != target.fid).map(_toTrack),
      ];
      await player.playTrack(targetTrack, queue: queue);
      if (!mounted) return;
      Navigator.of(context).push(playerRoute<void>());
    } catch (e) {
      if (!mounted) return;
      final msg = '$e'.replaceFirst('Exception: ', '');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('播放失败：$msg')),
      );
    } finally {
      if (mounted) setState(() => _playingFid = '');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        // 明确给一个返回键：目录里先回上一级，根目录再回音乐库
        leading: IconButton(
          tooltip: _atRoot ? '返回上一页' : '返回上一级',
          onPressed: () {
            if (_atRoot) {
              Navigator.of(context).maybePop();
            } else {
              _goUp();
            }
          },
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 19),
        ),
        title: const Text('网盘歌单'),
        actions: [
          if (_hasCookie)
            IconButton(
              tooltip: '退出登录',
              onPressed: _logout,
              icon: const Icon(Icons.logout_rounded, size: 20),
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          Text(
            '选择网盘，网页登录后即可把云盘里的歌当歌单播放',
            style: TextStyle(fontSize: 12, color: colors.outline),
          ),
          const SizedBox(height: 12),
          // 两张精致的网盘入口卡
          _brandCard(CloudProvider.quark),
          const SizedBox(height: 10),
          _brandCard(CloudProvider.pan123),
          const SizedBox(height: 18),
          _loginCard(colors),
          // 目录导航：返回上级 + 当前路径 / 扫描进度
          if (!_atRoot || _scanning) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                if (!_atRoot)
                  GestureDetector(
                    onTap: _goUp,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHighest
                            .withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.arrow_upward_rounded,
                              size: 14, color: colors.onSurfaceVariant),
                          const SizedBox(width: 4),
                          Text('上一级',
                              style: TextStyle(
                                  fontSize: 11.5,
                                  color: colors.onSurfaceVariant)),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _scanning
                        ? _scanHint
                        : _stack.map((e) => e.name).join(' / '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: colors.outline),
                  ),
                ),
              ],
            ),
          ],
          if (_dirs.isNotEmpty) ...[
            const SizedBox(height: 10),
            ..._dirs.map(_dirTile),
            const SizedBox(height: 4),
            Center(
              child: TextButton.icon(
                onPressed: _scanning ? null : _scanAll,
                icon: _scanning
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.manage_search_rounded, size: 17),
                label: Text(_scanning ? '扫描中…' : '扫描全部子目录的音频',
                    style: const TextStyle(fontSize: 12.5)),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.errorContainer.withValues(alpha: 0.32),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline_rounded,
                      size: 16, color: colors.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _error!,
                      style: TextStyle(
                          fontSize: 12.5, height: 1.5, color: colors.error),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_files.isNotEmpty) ...[
            const SizedBox(height: 20),
            Row(
              children: [
                Text(
                  '共 ${_files.length} 首',
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                ),
                const Spacer(),
                Icon(Icons.sort_rounded, size: 14, color: colors.outline),
                const SizedBox(width: 4),
                Text('按文件名', style: TextStyle(fontSize: 11.5, color: colors.outline)),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => _playAll(shuffle: false),
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: const Text('播放全部'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _playAll(shuffle: true),
                    icon: const Icon(Icons.shuffle_rounded, size: 19),
                    label: const Text('随机播放'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ..._files.map(_fileTile),
          ],
        ],
      ),
    );
  }

  Widget _brandCard(CloudProvider p) {
    final colors = Theme.of(context).colorScheme;
    final selected = _provider == p;
    final brand = p.brand;
    return GestureDetector(
      onTap: () async {
        if (_provider == p) return;
        setState(() => _provider = p);
        await _refreshCookie();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              brand.withValues(alpha: selected ? 0.20 : 0.09),
              brand.withValues(alpha: selected ? 0.06 : 0.02),
            ],
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected ? brand.withValues(alpha: 0.80) : Colors.transparent,
            width: 1.5,
          ),
          boxShadow: selected
              ? <BoxShadow>[
                  BoxShadow(
                    color: brand.withValues(alpha: 0.20),
                    blurRadius: 20,
                    offset: const Offset(0, 7),
                  ),
                ]
              : null,
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: <Color>[brand, Color.lerp(brand, Colors.black, 0.22)!],
                ),
                borderRadius: BorderRadius.circular(13),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: brand.withValues(alpha: 0.32),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Icon(p.brandIcon, color: Colors.white, size: 23),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.label,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: selected ? brand : colors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    p.brandTip,
                    style: TextStyle(fontSize: 11, color: colors.outline),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: selected
                    ? brand.withValues(alpha: 0.16)
                    : colors.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: (selected && _hasCookie)
                          ? const Color(0xFF2FBF71)
                          : colors.outline,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    (selected && _hasCookie) ? '已登录' : '未登录',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: selected ? brand : colors.outline,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _loginCard(ColorScheme colors) {
    final brand = _provider.brand;
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.32),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                _hasCookie ? Icons.verified_rounded : Icons.link_off_rounded,
                size: 17,
                color: _hasCookie ? const Color(0xFF2FBF71) : colors.outline,
              ),
              const SizedBox(width: 7),
              Text(
                _hasCookie ? '已获取登录 Cookie' : '${_provider.label}未登录',
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 9),
          Text(
            '点「网页登录」在应用内打开网盘官网，完成登录后会自动抓取 Cookie 并保存；'
            '再点「加载文件」读取云盘根目录的音频。',
            style: TextStyle(fontSize: 11.5, height: 1.55, color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 13),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: brand,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: _login,
                  icon: const Icon(Icons.login_rounded, size: 18),
                  label: Text(_hasCookie ? '重新登录' : '网页登录'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: (!_hasCookie || _loading) ? null : _load,
                  icon: _loading
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.folder_open_rounded, size: 18),
                  label: Text(_loading ? '加载中' : '加载文件'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _dirTile(CloudFile d) {
    final colors = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _enterDir(d),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: const Color(0xFFE5A32B).withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(11),
              ),
              child: const Icon(Icons.folder_rounded,
                  size: 21, color: Color(0xFFE5A32B)),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Text(
                d.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                size: 20, color: colors.outline),
          ],
        ),
      ),
    );
  }

  Widget _fileTile(CloudFile f) {
    final colors = Theme.of(context).colorScheme;
    final ext = f.name.contains('.')
        ? f.name.split('.').last.toUpperCase()
        : 'AUDIO';
    final hiRes = ext == 'FLAC' || ext == 'APE' || ext == 'DSF' || ext == 'WAV';
    final tint = hiRes ? const Color(0xFFB07BFF) : colors.primary;
    final busy = _playingFid == f.fid;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: busy ? null : () => _playOne(f),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Text(
                ext.length > 4 ? ext.substring(0, 4) : ext,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w800,
                  color: tint,
                  letterSpacing: 0.2,
                ),
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    f.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    f.sizeText,
                    style: TextStyle(fontSize: 11, color: colors.outline),
                  ),
                ],
              ),
            ),
            if (busy)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Icon(Icons.play_circle_outline_rounded,
                  size: 22, color: colors.outline),
          ],
        ),
      ),
    );
  }
}

/// 网盘网页登录：内嵌 WebView，登录完成后读取 Cookie 保存。
///
/// 顶部是「标题 + 副标题 + 圆形刷新」，页面异常时给出换线路 / 重试入口；
/// 123 云盘主域在部分网络下会白屏，支持多镜像域名依次回落。
class CloudLoginPage extends StatefulWidget {
  const CloudLoginPage({super.key, required this.provider});

  final CloudProvider provider;

  @override
  State<CloudLoginPage> createState() => _CloudLoginPageState();
}

class _CloudLoginPageState extends State<CloudLoginPage> {
  static const String _pcUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';
  static const String _mobileUa =
      'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

  late InAppWebViewController _controller;

  /// 夸克必须用桌面 UA：手机 UA 会被 302 到 h5.sm.cn 推广页，根本到不了登录。
  late bool _desktopUa = widget.provider == CloudProvider.quark;
  double _progress = 0;
  bool _saving = false;
  bool _detected = false;
  String? _fatal;
  int _routeIndex = 0;
  bool _slow = false;

  List<String> get _routes => widget.provider.loginFallbacks;

  String get _currentUrl => _routes[_routeIndex.clamp(0, _routes.length - 1)];

  String get _title => '${widget.provider.label}登录';

  String get _subtitle => widget.provider == CloudProvider.quark
      ? '请用手机号或夸克 App 扫码登录'
      : '请用手机号或验证码登录 123 云盘';

  @override
  void initState() {
    super.initState();
    // 12 秒还没加载完就提示可以换线路（123 主域偶发超时）
    Future<void>.delayed(const Duration(seconds: 12), () {
      if (!mounted) return;
      if (_fatal == null && _progress < 0.95) {
        setState(() => _slow = true);
      }
    });
  }

  Future<void> _reload() async {
    setState(() {
      _fatal = null;
      _slow = false;
      _progress = 0;
    });
    try {
      await _controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(_currentUrl)),
      );
    } catch (_) {}
  }

  Future<void> _toggleUa() async {
    setState(() => _desktopUa = !_desktopUa);
    try {
      await _controller.setSettings(
        settings: InAppWebViewSettings(
          userAgent: _desktopUa ? _pcUa : _mobileUa,
          useShouldOverrideUrlLoading: false,
        ),
      );
    } catch (_) {}
    await _reload();
  }

  Future<void> _nextRoute() async {
    if (_routeIndex >= _routes.length - 1) return;
    _routeIndex++;
    await _reload();
  }

  /// 检查登录态 Cookie，命中即提示可直接保存。
  Future<void> _checkLogin() async {
    try {
      // 123 的登录态在 storage 里，Cookie 可能一个都没有：
      // 先直接问页面，命中就不必等 Cookie 了。
      if (widget.provider == CloudProvider.pan123) {
        final hitStorage = await _controller.evaluateJavascript(source: '''
(() => {
  const k = ['authorToken', 'authorization'];
  for (const key of k) {
    let v = null;
    try { v = localStorage.getItem(key); } catch (e) {}
    if (!v) { try { v = sessionStorage.getItem(key); } catch (e) {} }
    if (v && v.length > 20) return '1';
  }
  return '';
})()
''');
        if ('$hitStorage'.contains('1')) {
          if (!_detected && mounted) setState(() => _detected = true);
          return;
        }
      }
      final urls = <String>{
        _currentUrl,
        widget.provider.siteUrl,
        if (widget.provider == CloudProvider.quark) ...<String>[
          'https://drive.quark.cn/',
          'https://passport.quark.cn/',
        ],
      };
      final names = <String>[];
      for (final u in urls) {
        final cookies = await CookieManager.instance().getCookies(url: WebUri(u));
        for (final c in cookies) {
          if (c.value.isNotEmpty) names.add(c.name);
        }
      }
      final hit = widget.provider == CloudProvider.quark
          ? (names.contains('__pus') || names.contains('b-user-id'))
          : (names.contains('authorToken') ||
              names.contains('author_token') ||
              names.contains('userToken'));
      if (hit != _detected && mounted) {
        setState(() => _detected = hit);
      }
    } catch (_) {}
  }

  /// 从网页 localStorage 抓鉴权 token（123 云盘必备）。
  ///
  /// 不同时期的网页把 JWT 放在不同键里（authorization / token / userInfo），
  /// 所以这里把所有像 token 的值都捞出来，**逐个探测**，谁能真的列出文件用谁。
  Future<bool> _grabLocalToken() async {
    try {
      // 第一优先：站点自己的键名。123 云盘把 JWT 存在 authorToken 里，
      // 「不记住我」时会写进 sessionStorage 并删掉 localStorage 的同名键，
      // 所以两处都要查；值可能是带引号的 JSON 字符串。
      final exact = await _controller.evaluateJavascript(source: '''
(() => {
  const out = [];
  const keys = ['authorToken', 'authorization', 'accessToken', 'token'];
  for (const k of keys) {
    let raw = null;
    try { raw = localStorage.getItem(k); } catch (e) {}
    if (!raw) { try { raw = sessionStorage.getItem(k); } catch (e) {} }
    if (!raw) continue;
    let tok = raw;
    try { const j = JSON.parse(raw); if (typeof j === 'string') tok = j; } catch (e) {}
    tok = String(tok).trim();
    if (tok.startsWith(String.fromCharCode(34))) tok = tok.substring(1);
    if (tok.endsWith(String.fromCharCode(34))) {
      tok = tok.substring(0, tok.length - 1);
    }
    tok = tok.trim();
    if (tok) out.push(tok);
  }
  return JSON.stringify(out);
})()
''');
      final exactRaw = '$exact'.trim();
      if (exactRaw.isNotEmpty && exactRaw != 'null') {
        final list = (jsonDecode(exactRaw) as List).cast<dynamic>();
        final svc = CloudDriveService.instance;
        for (final v in list) {
          final t = '$v'.replaceAll('Bearer ', '').trim();
          if (t.length > 20 && await svc.probeToken(t)) return true;
        }
      }
      final js = await _controller.evaluateJavascript(source: '''
(() => {
  const out = [];
  const stores = [];
  try { stores.push(localStorage); } catch (e) {}
  try { stores.push(sessionStorage); } catch (e) {}
  for (const st of stores) {
    for (let i = 0; i < st.length; i++) {
      const k = st.key(i);
      const v = st.getItem(k) || '';
      if (!v) continue;
      if (/author|token|jwt|login/i.test(k) || v.split('.').length >= 3) {
        out.push(v);
      }
      if (v.trim().startsWith('{')) {
        try {
          const o = JSON.parse(v);
          const walk = (obj) => {
            for (const key in obj) {
              const val = obj[key];
              if (typeof val === 'string' && val.length > 20) out.push(val);
              else if (val && typeof val === 'object') walk(val);
            }
          };
          walk(o);
        } catch (e) {}
      }
    }
    for (let i = 0; i < st.length; i++) {
      const v = st.getItem(st.key(i)) || '';
      if (v.length > 40) out.push(v);
    }
  }
  return JSON.stringify(out);
})()
''');
      final raw = '$js'.trim();
      if (raw.isEmpty || raw == 'null') return false;
      final list = (jsonDecode(raw) as List).cast<dynamic>();
      final candidates = <String>[];
      for (final v in list) {
        final t = '$v'
            .replaceAll('Bearer ', '')
            .replaceAll('bearer ', '')
            .replaceAll('"', '')
            .trim();
        if (t.length > 20 && !candidates.contains(t)) candidates.add(t);
      }
      if (candidates.isEmpty) return false;
      final svc = CloudDriveService.instance;
      // 先按「像 JWT（三段）」优先排序，再逐个验证。
      candidates.sort((a, b) {
        final az = a.split('.').length >= 3 ? 0 : 1;
        final bz = b.split('.').length >= 3 ? 0 : 1;
        if (az != bz) return az - bz;
        return b.length - a.length;
      });
      for (final c in candidates) {
        if (await svc.probeToken(c)) return true;
      }
      // 都不通：留最像 JWT 的一个，下次可以人工重试
      await svc.setToken(widget.provider, candidates.first);
    } catch (_) {}
    return false;
  }

  Future<void> _finish() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final urls = <String>{
        _currentUrl,
        widget.provider.siteUrl,
        if (widget.provider == CloudProvider.quark) ...<String>[
          'https://drive.quark.cn/',
          'https://passport.quark.cn/',
        ],
      };
      final parts = <String>[];
      final seen = <String>{};
      for (final u in urls) {
        final cookies = await CookieManager.instance().getCookies(url: WebUri(u));
        for (final c in cookies) {
          if (c.value.isEmpty) continue;
          final kv = '${c.name}=${c.value}';
          if (seen.add(c.name)) parts.add(kv);
        }
      }
      final ck = parts.join('; ');
      final svc = CloudDriveService.instance;
      if (widget.provider == CloudProvider.pan123) {
        // 123 的登录态只在网页 storage 里（Cookie 可能一个都没有），
        // 所以必须先把令牌抓到再判成败 —— 之前先判 Cookie，Cookie 为空
        // 就直接 return，点「完成」等于什么都没保存。
        await svc.setCookie(widget.provider, ck);
        final got = await _grabLocalToken();
        if (!got) {
          // 兜底：Cookie 里带 authorToken 也能用
          final m = RegExp(
            r'(?:^|;\s*)(?:authorToken|author_token|token)=([^;]+)',
          ).firstMatch(ck);
          final fromCookie = m?.group(1) ?? '';
          if (fromCookie.isNotEmpty) {
            await svc.setToken(
              widget.provider,
              Uri.decodeComponent(fromCookie),
            );
          } else {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('没抓到 123 云盘登录令牌，请在网页里确认已登录后再点完成'),
                ),
              );
            }
            return;
          }
        }
      } else {
        if (ck.isEmpty) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('还没有拿到登录 Cookie，请先完成登录')),
            );
          }
          return;
        }
        await svc.setCookie(widget.provider, ck);
      }
      // 记住真正登录成功的镜像域名，后面列表 / 直链接口按它拼
      try {
        final uri = Uri.parse(_currentUrl);
        if (uri.host.isNotEmpty) {
          await CloudDriveService.instance
              .setHost(widget.provider, '${uri.scheme}://${uri.host}');
        }
      } catch (_) {}
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存登录失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final brand = widget.provider.brand;
    return Scaffold(
      backgroundColor: colors.surface,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(62),
        child: AppBar(
          toolbarHeight: 62,
          backgroundColor: colors.surface,
          elevation: 0,
          scrolledUnderElevation: 0,
          leadingWidth: 52,
          leading: Padding(
            padding: const EdgeInsets.only(left: 8),
            child: IconButton(
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 19),
            ),
          ),
          titleSpacing: 2,
          title: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _title,
                style: const TextStyle(fontSize: 17.5, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 2),
              Text(
                _subtitle,
                style: TextStyle(fontSize: 11, color: colors.outline),
              ),
            ],
          ),
          actions: [
            IconButton(
              tooltip: _desktopUa ? '切到手机版页面' : '切到电脑版页面',
              onPressed: _toggleUa,
              icon: Icon(
                _desktopUa
                    ? Icons.smartphone_rounded
                    : Icons.desktop_windows_rounded,
                size: 19,
              ),
            ),
            // 圆形刷新按钮（图标在浅色圆底上）
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Material(
                shape: const CircleBorder(),
                color: colors.surfaceContainerHighest.withValues(alpha: 0.75),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: _reload,
                  child: const SizedBox(
                    width: 36,
                    height: 36,
                    child: Icon(Icons.refresh_rounded, size: 19),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: _detected ? brand : colors.surfaceContainerHighest,
                  foregroundColor: _detected ? Colors.white : colors.onSurfaceVariant,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  minimumSize: const Size(0, 34),
                  textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
                onPressed: _saving ? null : _finish,
                child: Text(_saving ? '保存中' : '完成'),
              ),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          SizedBox(
            height: 2,
            child: _progress > 0 && _progress < 1
                ? LinearProgressIndicator(
                    value: _progress,
                    minHeight: 2,
                    backgroundColor: Colors.transparent,
                    color: brand,
                  )
                : const SizedBox.shrink(),
          ),
          if (_detected)
            Container(
              width: double.infinity,
              color: brand.withValues(alpha: 0.10),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.check_circle_rounded, size: 15, color: brand),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      '已检测到登录状态，点右上角「完成」保存',
                      style: TextStyle(fontSize: 11.5, color: brand),
                    ),
                  ),
                ],
              ),
            )
          else if (_slow)
            Container(
              width: double.infinity,
              color: colors.surfaceContainerHighest.withValues(alpha: 0.6),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  Icon(Icons.speed_rounded, size: 15, color: colors.outline),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      '加载较慢？可换一条线路',
                      style: TextStyle(fontSize: 11.5, color: colors.outline),
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 28),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: _nextRoute,
                    child: const Text('换线路', style: TextStyle(fontSize: 11.5)),
                  ),
                ],
              ),
            ),
          Expanded(
            child: Stack(
              children: [
                InAppWebView(
                  initialUrlRequest: URLRequest(url: WebUri(_currentUrl)),
                  initialSettings: InAppWebViewSettings(
                    javaScriptEnabled: true,
                    javaScriptCanOpenWindowsAutomatically: true,
                    domStorageEnabled: true,
                    databaseEnabled: true,
                    thirdPartyCookiesEnabled: true,
                    sharedCookiesEnabled: true,
                    mediaPlaybackRequiresUserGesture: false,
                    supportMultipleWindows: false,
                    useShouldOverrideUrlLoading: false,
                    mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
                    allowFileAccess: true,
                    useWideViewPort: _desktopUa,
                    loadWithOverviewMode: _desktopUa,
                    supportZoom: true,
                    builtInZoomControls: true,
                    displayZoomControls: false,
                    userAgent: _desktopUa ? _pcUa : _mobileUa,
                  ),
                  onWebViewCreated: (controller) => _controller = controller,
                  onProgressChanged: (controller, progress) {
                    if (!mounted) return;
                    setState(() {
                      _progress = progress / 100.0;
                      if (progress >= 100) _slow = false;
                    });
                  },
                  onLoadStop: (controller, url) async {
                    if (!mounted) return;
                    setState(() {
                      _fatal = null;
                      _slow = false;
                    });
                    await _checkLogin();
                  },
                  onReceivedError: (controller, request, error) {
                    if (!mounted) return;
                    if (request.isForMainFrame != true) return;
                    setState(() => _fatal = error.description.isEmpty
                        ? '页面打不开（${error.type}）'
                        : error.description);
                  },
                ),
                if (_fatal != null)
                  Positioned.fill(
                    child: ColoredBox(
                      color: colors.surface,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(28),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.cloud_off_rounded,
                                  size: 42, color: colors.outline),
                              const SizedBox(height: 14),
                              Text(
                                '${widget.provider.label}登录页加载失败',
                                style: const TextStyle(
                                    fontSize: 15, fontWeight: FontWeight.w700),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                _fatal!,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    fontSize: 12, height: 1.5, color: colors.outline),
                              ),
                              const SizedBox(height: 18),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  FilledButton.icon(
                                    onPressed: _reload,
                                    icon: const Icon(Icons.refresh_rounded, size: 18),
                                    label: const Text('重试'),
                                  ),
                                  if (_routeIndex < _routes.length - 1) ...[
                                    const SizedBox(width: 10),
                                    OutlinedButton(
                                      onPressed: _nextRoute,
                                      child: const Text('换线路'),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
