import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_sheet.dart';
import '../../models/music_track.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../../services/rank_service.dart';
import '../../services/xiaoai_service.dart';
import '../../core/cover_palette.dart';
import '../widgets/platform_icon.dart';
import 'player_page.dart';
import 'xiaoai_login_page.dart';
import 'xiaoai_rank_page.dart';

/// 小爱协同：小米账号 / 音箱设备 / 语音点歌 / 通知栏保活 /
/// 各平台热门榜单 / 小爱歌单与收藏。
class XiaoaiPage extends StatefulWidget {
  const XiaoaiPage({super.key});

  @override
  State<XiaoaiPage> createState() => _XiaoaiPageState();
}

class _XiaoaiPageState extends State<XiaoaiPage> {
  final XiaoaiService _svc = XiaoaiService.instance;

  static const List<({String id, String name})> _platforms = [
    (id: 'tx', name: 'QQ音乐'),
    (id: 'wy', name: '网易云音乐'),
    (id: 'kg', name: '酷狗音乐'),
  ];

  /// 首页卡片：每个榜单前 3 首（横向卡片，样式对齐小米音乐）。
  List<({RankItem rank, List<MusicTrack> songs})> _previews = const [];
  bool _loadingRanks = true;
  bool _busy = false;

  /// 页面主色：跟随正在播放的歌曲封面（没歌时用默认蓝紫）。
  Color _seed = const Color(0xFF3B4A6B);
  String? _seedCover;

  @override
  void initState() {
    super.initState();
    _svc.addListener(_onChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncSeed();
      _svc.load().then((_) {
        // 酷我榜单已移除：老用户存过 'kw' 的话回落到 QQ 音乐
        if (!_platforms.any((p) => p.id == _svc.platform)) {
          unawaited(_svc.setPlatform('tx'));
        }
        _loadRanks();
        // 已配过设备就直接探一次连接状态，卡片上能立刻看到「已连接」
        if (_svc.loggedIn && _svc.hasDevice) unawaited(_svc.ping());
      });
    });
  }

  @override
  void dispose() {
    _svc.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadRanks() async {
    setState(() => _loadingRanks = true);
    try {
      final all = await context.read<RankService>().fetchChartPreviews(
        _svc.platform,
        limit: 3,
      );
      if (!mounted) return;
      setState(() {
        _previews = all;
        _loadingRanks = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingRanks = false);
    }
  }

  /// 全页强调色：有正在播放的歌就跟随封面，否则回落到主题色。
  Color _accent(MiuixColors colors) {
    if (_seedCover == null || _seedCover!.isEmpty) return colors.primary;
    final hsl = HSLColor.fromColor(_seed);
    return hsl
        .withLightness(hsl.lightness < 0.55 ? 0.58 : hsl.lightness)
        .withSaturation(hsl.saturation.clamp(0.45, 0.95))
        .toColor();
  }

  /// 封面取色：换歌时整页主色跟着变。
  void _syncSeed() {
    final cover = context.read<PlayerService>().current?.cover;
    if (cover == _seedCover) return;
    _seedCover = cover;
    CoverPalette.of(cover, fallback: const Color(0xFF3B4A6B)).then((c) {
      if (mounted) setState(() => _seed = c);
    });
  }

  Future<void> _login() async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => const XiaoaiLoginPage()),
    );
    if (ok == true && mounted) {
      // 登录后自动同步：收藏歌单 / 自建歌单直接刷新，再顺手拉一次设备。
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('小米账号已登录，收藏与自建歌单已同步')),
      );
      await _loadRanks();
      await _pickDevice();
    }
  }

  Future<void> _pickDevice() async {
    if (!_svc.loggedIn) {
      await _login();
      return;
    }
    setState(() => _busy = true);
    try {
      final list = await _svc.devices();
      if (!mounted) return;
      setState(() => _busy = false);
      if (list.isEmpty) {
        _toast('这个账号下没有找到小爱音箱，可手动填写设备 ID');
        return;
      }
      final picked = await showModalBottomSheet<XiaoaiDevice>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '选择小爱音箱',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              for (final d in list)
                ListTile(
                  leading: const Icon(Icons.speaker_rounded),
                  title: Text(d.label),
                  subtitle: Text(
                    '${d.hardware.isEmpty ? '小爱音箱' : d.hardware} · ${d.id}',
                  ),
                  onTap: () => Navigator.of(ctx).pop(d),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
      if (picked != null) {
        await _svc.setDevice(picked.id, picked.label);
        _toast('已选择 ${picked.label}，正在连接…');
        setState(() => _busy = true);
        final ok = await _svc.ping();
        if (!mounted) return;
        setState(() => _busy = false);
        _toast(
          ok
              ? '已连接「${picked.label}」，点歌会同步到音箱播放'
              : '已保存设备，但连接失败：${_svc.lastError.isEmpty ? '检查音箱是否在线' : _svc.lastError}',
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      // 取不到设备时不再只丢一句异常，给出可继续操作的两个出口。
      final msg = '$e'.replaceFirst('Exception: ', '');
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('获取设备列表失败'),
          content: SingleChildScrollView(
            child: Text(msg, style: const TextStyle(fontSize: 13, height: 1.5)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('retry'),
              child: const Text('重试'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('manual'),
              child: const Text('手动填写 ID'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('diag'),
              child: const Text('诊断'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop('login'),
              child: const Text('重新登录'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (action == 'retry') {
        await _pickDevice();
      } else if (action == 'manual') {
        await _manualDevice();
      } else if (action == 'diag') {
        await _showDiagnose();
      } else if (action == 'login') {
        await _login();
      }
    }
  }


  /// 把诊断信息摊开：token 指纹 / 各域名返回码与响应片段。
  Future<void> _showDiagnose() async {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const AlertDialog(
        content: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 12),
            Text('正在检测…'),
          ],
        ),
      ),
    );
    final text = await _svc.diagnose();
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('小爱协同诊断'),
        content: SingleChildScrollView(
          child: SelectableText(
            text,
            style: const TextStyle(fontSize: 12, height: 1.6),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _manualDevice() async {
    final ctrl = TextEditingController(text: _svc.deviceId);
    final id = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('手动填写设备 ID'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            hintText: '例如 3C1A2B4D5E6F',
            helperText: '可在小爱音箱 App 设备详情 / 路由器后台查看',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (id != null && id.isNotEmpty) {
      await _svc.setDevice(id, _svc.deviceName);
      _toast('设备 ID 已保存');
    }
  }

  void _showHelp() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('小爱协同使用说明'),
        content: const SingleChildScrollView(
          child: Text(
            '1. 点「登录小米账号」，用与音箱绑定的同一个小米账号登录，'
            '登录完成后点右上角「完成」。\n\n'
            '2. 回到本页点「获取设备列表」，选中要协同的小爱音箱；'
            '选中后会自动连接，卡片上显示「已连接」。'
            '列表为空时可手动填写设备 ID。\n\n'
            '3. 连接后点歌：点榜单里的任意一首，App 会把这首的音频直链'
            '直接推给小爱音箱播放（和 App 里同一首、同一音质）；'
            '直链取不到时自动退回「让小爱自己搜」。\n\n'
            '4. 对着音箱说「小爱同学，播放 xxx」：手机 App 会在这首歌开播后'
            '自动跳到播放页跟着放。\n\n'
            '5. 打开「通知栏保活」：播放中通知栏常驻，切后台不会被系统回收，'
            '语音协同也更稳。\n\n'
            '6. 下方榜单按所选平台展示，点进去就能直接播放；'
            '音质按该平台最高档取流，与音箱 App 听到的一致。\n\n'
            '说明：账号需与音箱绑定的是同一个小米账号；'
            '登录态失效会返回 401，点「重新登录」重登一次即可。',
            style: TextStyle(fontSize: 13, height: 1.6),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _play(MusicTrack track, List<MusicTrack> queue) async {
    final player = context.read<PlayerService>();
    await player.playTrack(track, queue: queue);
    if (!mounted) return;
    unawaited(_castToDevice(track));
    await Navigator.of(context).push(playerRoute());
  }

  /// 把正在点的这首同时推给小爱音箱（直链推流优先，失败退回语音点歌）。
  Future<void> _castToDevice(MusicTrack track) async {
    if (!_svc.voiceOn || !_svc.loggedIn || !_svc.hasDevice) return;
    if (!mounted) return;
    await castTrackToXiaoai(context.read<PlayerService>().plugins, track);
  }

  /// 测试与音箱的通道是否打通。
  Future<void> _testDevice() async {
    if (!_svc.hasDevice) {
      _toast('请先选择小爱音箱');
      return;
    }
    setState(() => _busy = true);
    final ok = await _svc.ping();
    if (!mounted) return;
    setState(() => _busy = false);
    _toast(
      ok
          ? '已连接「${_svc.deviceName.isEmpty ? _svc.deviceId : _svc.deviceName}」'
          : '连接失败：${_svc.lastError.isEmpty ? '检查音箱是否在线、账号是否一致' : _svc.lastError}',
    );
  }

  /// 首页卡片里点播：整榜前 3 首做队列。
  Future<void> _playChart(List<MusicTrack> queue, int index) =>
      _play(queue[index], queue);

  void _openRankSquare() {
    final p = _platforms.firstWhere(
      (e) => e.id == _svc.platform,
      orElse: () => _platforms.first,
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => XiaoaiRankPage(
          platform: p.id,
          platformName: p.name,
        ),
      ),
    );
  }

  /// 把本机已有歌单复制一份标记为「小爱歌单」，出现在列表里。
  Future<void> _importSheet(LibraryStore library, MiuixColors colors) async {
    final candidates = library.sheets
        .where((s) => !s.source.contains('xiaoai'))
        .toList();
    if (candidates.isEmpty) {
      _toast('还没有可导入的歌单，先去导入一个歌单再回来');
      return;
    }
    final picked = await showModalBottomSheet<MusicSheet>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '选择要导入的歌单',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
            ),
            for (final s in candidates.take(20))
              ListTile(
                title: Text(s.title),
                subtitle: Text('${s.tracks.length} 首'),
                onTap: () => Navigator.of(ctx).pop(s),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null) return;
    await library.addSheet(
      MusicSheet(
        id: 'xiaoai:${picked.id}',
        title: picked.title,
        author: picked.author.isEmpty ? '小爱协同' : picked.author,
        cover: picked.cover,
        source: 'xiaoai',
        tracks: picked.tracks,
      ),
    );
    if (mounted) setState(() {});
    _toast('已导入「${picked.title}」');
  }

  String _platformName(String id) {
    for (final p in _platforms) {
      if (p.id == id) return p.name;
    }
    return '排行榜';
  }

  Widget _emptyRank(MiuixColors colors) {
    return Container(
      height: 96,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Text(
          _svc.platform == 'kw'
              ? '酷我官方榜单接口已关闭（返回 request is illegal），换个平台看看'
              : '榜单暂时取不到，点右上角「全部榜单」或稍后重试',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: colors.onSurfaceVariantSummary,
            fontSize: 12,
            height: 1.4,
          ),
        ),
      ),
    );
  }

  Future<void> _pickBuiltSheet(LibraryStore library, MiuixColors colors) async {
    final sheets =
        library.sheets.where((s) => s.source.contains('xiaoai')).toList();
    final picked = await showModalBottomSheet<MusicSheet>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '自建歌单',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
            ),
            for (final s in sheets)
              ListTile(
                leading: const Icon(Icons.queue_music_rounded),
                title: Text(s.title),
                subtitle: Text('${s.tracks.length} 首'),
                onTap: () => Navigator.of(ctx).pop(s),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null) return;
    if (picked.tracks.isEmpty) {
      _toast('这个歌单还没有歌曲');
      return;
    }
    await _play(picked.tracks.first, picked.tracks);
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final library = context.watch<LibraryStore>();
    final currentCover = context.select<PlayerService, String?>(
      (p) => p.current?.cover,
    );
    if (currentCover != _seedCover) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncSeed();
      });
    }
    final xiaoaiSheets =
        library.sheets.where((s) => s.source.contains('xiaoai')).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('小爱协同'),
        centerTitle: true,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
        children: [
          _heroCard(colors),
          const SizedBox(height: 14),
          _accountCard(colors),
          const SizedBox(height: 12),
          _deviceCard(colors),
          if (_svc.hasDevice) ...[
            const SizedBox(height: 12),
            _remoteCard(colors),
          ],
          const SizedBox(height: 12),
          _switchCard(colors),
          const SizedBox(height: 16),
          _sectionTitle(
            '热门榜单',
            colors,
            trailing: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _openRankSquare,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '全部榜单',
                      style: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 12,
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ],
                ),
              ),
            ),
          ),
          _platformChips(colors),
          const SizedBox(height: 10),
          if (_loadingRanks)
            const SizedBox(
              height: 200,
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (_previews.isEmpty)
            _emptyRank(colors)
          else
            SizedBox(
              height: 206,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 2),
                itemCount: _previews.length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (context, i) {
                  final item = _previews[i];
                  return GestureDetector(
                    onLongPress: () => _pushPlaylist(item.songs),
                    child: ChartCard(
                    rank: item.rank,
                    songs: item.songs,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => XiaoaiRankPage(
                          platform: item.rank.platform,
                          platformName:
                              _platformName(item.rank.platform),
                        ),
                      ),
                    ),
                    onPlay: (idx) => _playChart(item.songs, idx),
                    ),
                  );
                },
              ),
            ),
          const SizedBox(height: 18),
          _sectionTitle(
            '小爱歌单',
            colors,
            trailing: Text(
              _svc.loggedIn ? '已登录 · 自动同步' : '未登录 · 仅本机',
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 11.5,
              ),
            ),
          ),
          MiuixCard(
            child: Column(
              children: [
                _libraryRow(
                  colors,
                  icon: Icons.favorite_rounded,
                  title: '收藏歌单',
                  subtitle: library.favorites.isEmpty
                      ? '还没有收藏歌曲'
                      : '${library.favorites.length} 首 · 登录后自动同步到小爱协同',
                  onTap: library.favorites.isEmpty
                      ? null
                      : () => _play(
                          library.favorites.first,
                          library.favorites,
                        ),
                ),
                Divider(height: 1, color: colors.dividerLine),
                _libraryRow(
                  colors,
                  icon: Icons.queue_music_rounded,
                  title: '自建歌单',
                  subtitle: xiaoaiSheets.isEmpty
                      ? '还没有自建歌单，可从本机歌单导入'
                      : '${xiaoaiSheets.length} 个 · 点开选择播放',
                  onTap: xiaoaiSheets.isEmpty
                      ? () => _importSheet(library, colors)
                      : () => _pickBuiltSheet(library, colors),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (xiaoaiSheets.isNotEmpty)
                        TextButton(
                          onPressed: () => _importSheet(library, colors),
                          child: const Text('导入'),
                        ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: colors.onSurfaceVariantSummary,
                      ),
                    ],
                  ),
                ),
                if (xiaoaiSheets.isNotEmpty) ...[
                  for (final SheetLike s in xiaoaiSheets.cast<SheetLike>())
                    _libraryRow(
                      colors,
                      icon: Icons.playlist_play_rounded,
                      title: '　${s.title}',
                      subtitle: '${s.tracks.length} 首',
                      onTap: s.tracks.isEmpty
                          ? null
                          : () => _play(s.tracks.first, s.tracks),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _heroCard(MiuixColors colors) {
    // 不再用固定的橙色和音箱图标：整卡颜色跟随当前播放歌曲的封面主色，
    // 换歌时渐变一起变，和播放页保持同一种取色逻辑。
    final hsl = HSLColor.fromColor(_seed);
    final light = hsl
        .withLightness((hsl.lightness + 0.16).clamp(0.28, 0.82))
        .withSaturation(hsl.saturation.clamp(0.34, 1.0))
        .toColor();
    final deep = hsl.withLightness((hsl.lightness * 0.55).clamp(0.12, 0.4)).toColor();
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [light, deep],
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '小爱协同',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _svc.loggedIn
                      ? (_svc.hasDevice
                            ? '${_svc.deviceName} · 已连接'
                            : '账号已登录 · 待选择音箱')
                      : '登录小米账号，把手机和小爱音箱连起来',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.9),
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _accountCard(MiuixColors colors) {
    final logged = _svc.loggedIn;
    return MiuixCard(
      child: Column(
        children: [
          _libraryRow(
            colors,
            icon: logged ? Icons.verified_user_rounded : Icons.person_rounded,
            title: logged ? '小米账号已登录' : '登录小米账号',
            subtitle: logged
                ? 'UID ${_svc.userId.length > 6 ? _svc.userId.substring(0, 6) : _svc.userId}****'
                : '登录后可获取音箱设备、语音点歌',
            onTap: logged ? null : _login,
            trailing: logged
                ? TextButton(
                    onPressed: () async {
                      await _svc.logout();
                      _toast('已退出小米账号');
                    },
                    child: const Text('退出'),
                  )
                : null,
          ),
        ],
      ),
    );
  }

  Widget _deviceCard(MiuixColors colors) {
    final online = _svc.connected;
    return MiuixCard(
      child: Column(
        children: [
          _libraryRow(
            colors,
            icon: Icons.speaker_rounded,
            title: _svc.hasDevice ? _svc.deviceName : '小爱音箱设备',
            subtitle: _svc.hasDevice
                ? (online
                    ? '已连接 · 设备 ID ${_svc.deviceId}'
                    : '未连接 · 设备 ID ${_svc.deviceId}')
                : '获取设备列表或手动填写设备 ID',
            onTap: _busy ? null : _pickDevice,
            trailing: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : (_svc.hasDevice
                    ? TextButton(
                        onPressed: _testDevice,
                        child: Text(online ? '重连' : '连接'),
                      )
                    : null),
          ),
          Divider(height: 1, color: colors.dividerLine),
          _libraryRow(
            colors,
            icon: Icons.list_alt_rounded,
            title: '获取设备列表',
            subtitle: '登录同一小米账号后自动列出音箱',
            onTap: _busy ? null : _pickDevice,
          ),
          Divider(height: 1, color: colors.dividerLine),
          _libraryRow(
            colors,
            icon: Icons.keyboard_rounded,
            title: '手动填写设备 ID',
            subtitle: '设备列表取不到时用',
            onTap: _manualDevice,
          ),
          Divider(height: 1, color: colors.dividerLine),
          _libraryRow(
            colors,
            icon: Icons.help_outline_rounded,
            title: '使用说明',
            subtitle: '登录 / 设备 / 语音点歌 / 保活怎么用',
            onTap: _showHelp,
          ),
        ],
      ),
    );
  }

  double _volume = 35;
  bool _volSending = false;

  Future<void> _remote(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      _toast('$e'.replaceFirst('Exception: ', ''));
    }
  }

  /// 整张歌单推给小爱（本地解析直链 → 逐个推，音箱自动接着放）。
  Future<void> _pushPlaylist(List<MusicTrack> queue) async {
    if (!_svc.loggedIn) {
      await _login();
      return;
    }
    if (!_svc.hasDevice) {
      await _pickDevice();
      if (!_svc.hasDevice) return;
    }
    if (queue.isEmpty) {
      _toast('这个歌单还没有歌曲');
      return;
    }
    if (!mounted) return;
    final plugins = context.read<PlayerService>().plugins;
    _toast('正在推送到音箱…');
    try {
      await _svc.castPlaylist(queue, (track) async {
        await plugins.ensureReadyFor(track.source);
        final q = plugins.effectiveQualityFor(
          track.source,
          plugins.preferredQuality(track.source, '320k'),
        );
        return plugins.resolveUrl(track, q);
      });
      if (mounted) setState(() {});
      _toast('已推送 ${queue.length} 首到音箱');
    } catch (e) {
      _toast('推送失败：${'$e'.replaceFirst('Exception: ', '')}');
    }
  }

  Widget _remoteCard(MiuixColors colors) {
    final on = _svc.connected;
    return MiuixCard(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.settings_remote_rounded,
                    size: 17, color: on ? colors.primary : colors.outline),
                const SizedBox(width: 7),
                Text(
                  on ? '音箱遥控 · 已连接' : '音箱遥控 · 未连接',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                if (_svc.casting)
                  Text(
                    '推送 ${_svc.castIndex + 1}/${_svc.castTotal}',
                    style: TextStyle(fontSize: 11, color: colors.primary),
                  ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  onPressed: () => _remote(_svc.prev),
                  icon: const Icon(Icons.skip_previous_rounded, size: 28),
                  color: colors.onSurfaceVariantSummary,
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: () => _remote(_svc.pause),
                  icon: Icon(
                    Icons.pause_circle_filled_rounded,
                    size: 42,
                    color: colors.primary,
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: () => _remote(_svc.resume),
                  icon: const Icon(Icons.play_circle_fill_rounded, size: 42),
                  color: colors.primary,
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: () => _remote(_svc.next),
                  icon: const Icon(Icons.skip_next_rounded, size: 28),
                  color: colors.onSurfaceVariantSummary,
                ),
              ],
            ),
            Row(
              children: [
                Icon(Icons.volume_down_rounded,
                    size: 18, color: colors.outline),
                Expanded(
                  child: Slider(
                    value: _volume,
                    min: 0,
                    max: 100,
                    onChanged: (v) => setState(() => _volume = v),
                    onChangeEnd: (v) async {
                      if (_volSending) return;
                      _volSending = true;
                      await _remote(() => _svc.setVolume(v.round()));
                      _volSending = false;
                    },
                  ),
                ),
                Icon(Icons.volume_up_rounded, size: 18, color: colors.outline),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _switchCard(MiuixColors colors) {
    return MiuixCard(
      child: Column(
        children: [
          _switchRow(
            colors,
            icon: Icons.record_voice_over_rounded,
            title: '语音点歌',
            subtitle: _svc.voiceOn
                ? '已开启 · 点歌时同步让小爱音箱播放'
                : '已关闭 · 语音服务不再下发指令',
            value: _svc.voiceOn,
            onChanged: (v) async {
              await _svc.setVoiceOn(v);
              _toast(v ? '语音服务已开启' : '语音服务已关闭');
            },
          ),
          Divider(height: 1, color: colors.dividerLine),
          _switchRow(
            colors,
            icon: Icons.notifications_active_rounded,
            title: '通知栏保活',
            subtitle: _svc.keepAlive
                ? '已开启 · 播放时通知栏常驻，后台不被清理'
                : '已关闭 · 后台可能被系统回收',
            value: _svc.keepAlive,
            onChanged: (v) async {
              await _svc.setKeepAlive(v);
              _toast(v ? '后台保活已开启' : '后台保活已关闭');
            },
          ),
        ],
      ),
    );
  }

  Widget _platformChips(MiuixColors colors) {
    return Wrap(
      spacing: 6,
      children: [
        for (final p in _platforms)
          GestureDetector(
            onTap: () async {
              await _svc.setPlatform(p.id);
              setState(() {
                _previews = const [];
                _loadingRanks = true;
              });
              await _loadRanks();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: _svc.platform == p.id
                    ? colors.primary.withValues(alpha: 0.14)
                    : colors.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PlatformIcon(
                    platform: detectPlatform([p.id, p.name]),
                    size: 14,
                    showTile: false,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    p.name,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: _svc.platform == p.id
                          ? colors.primary
                          : colors.onSurfaceVariantSummary,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _libraryRow(
    MiuixColors colors, {
    required IconData icon,
    required String title,
    String subtitle = '',
    VoidCallback? onTap,
    Widget? trailing,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Row(
          children: [
            Icon(icon, size: 20, color: _accent(colors)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null)
              trailing
            else
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: colors.onSurfaceVariantSummary,
              ),
          ],
        ),
      ),
    );
  }

  Widget _switchRow(
    MiuixColors colors, {
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      child: Row(
        children: [
          Icon(icon, size: 20, color: _accent(colors)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          MiuixSwitch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text, MiuixColors colors, {Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
      child: Row(
        children: [
          Text(
            text,
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const Spacer(),
          if (trailing != null) trailing,
        ],
      ),
    );
  }
}

/// 只是为了在 for 循环里同时接受 MusicSheet（避免泛型擦除告警）。
typedef SheetLike = MusicSheet;
