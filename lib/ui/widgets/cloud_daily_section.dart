import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_track.dart';
import '../../services/cloud_daily_service.dart';
import '../../services/player_service.dart';
import '../pages/cloud_music_login_page.dart';
import '../pages/kugou_qr_login_page.dart';
import '../pages/cloud_daily_page.dart';
import '../pages/qishui_qr_login_page.dart';
import '../pages/qq_music_login_page.dart';
import '../pages/player_page.dart';
import 'add_to_sheet.dart';
import 'track_cover.dart';

/// 与首页「今日推荐」同一套问候语：早上好 / 中午好 / 下午好 / 晚上好 / 夜深了。
///
/// 原来挂在「今日推荐」标题右侧；现在整个问候语挪到「云播推荐」副标题，
/// 两处共用这一个函数，避免再出现「下午 4 点说晚上好」那种分段漂移。
String homeGreeting([DateTime? now]) {
  final hour = (now ?? DateTime.now()).hour;
  if (hour >= 5 && hour < 11) return '早上好';
  if (hour >= 11 && hour < 13) return '中午好';
  if (hour >= 13 && hour < 18) return '下午好';
  if (hour >= 18 && hour < 23) return '晚上好';
  return '夜深了';
}

/// 三家平台的品牌色（选中胶囊 / 小圆点用）。
Color cloudDailyBrand(CloudDailyProvider p) => switch (p) {
  CloudDailyProvider.qq => const Color(0xFF12B860),
  CloudDailyProvider.netease => const Color(0xFFE4393C),
  CloudDailyProvider.kugou => const Color(0xFF2A9BFB),
  CloudDailyProvider.qishui => const Color(0xFFFF2D55),
};

IconData cloudDailyIcon(CloudDailyProvider p) => switch (p) {
  CloudDailyProvider.qq => Icons.music_note_rounded,
  CloudDailyProvider.netease => Icons.cloud_rounded,
  CloudDailyProvider.kugou => Icons.graphic_eq_rounded,
  CloudDailyProvider.qishui => Icons.water_drop_rounded,
};

/// 首页「云播推荐」：上方一张平台日推卡（三家切换），下方是各平台今日 30 首。
///
/// 版式对齐首页其它板块：标题 21/w700 + 英文小字副标题，卡片与
/// 「正在流行」同款圆角 + 浅底，歌曲仍用两列小卡。
class CloudDailySection extends StatefulWidget {
  const CloudDailySection({super.key});

  @override
  State<CloudDailySection> createState() => _CloudDailySectionState();
}

class _CloudDailySectionState extends State<CloudDailySection> {
  final CloudDailyService _service = CloudDailyService.instance;

  CloudDailyProvider _provider = CloudDailyProvider.qq;
  List<MusicTrack> _tracks = const [];
  bool _loading = true;
  bool _logged = false;
  String _account = '';
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool force = false}) async {
    if (mounted) {
      setState(() {
        _loading = true;
        _failed = false;
      });
    }
    final provider = _provider;
    final logged = await _service.hasLogin(provider);
    final account = await _service.accountName(provider);
    List<MusicTrack> tracks = const [];
    if (logged) {
      try {
        tracks = await _service.fetchDaily(provider, force: force);
      } catch (_) {
        tracks = const [];
      }
    }
    if (!mounted || provider != _provider) return;
    setState(() {
      _logged = logged;
      _account = account;
      _tracks = tracks;
      _loading = false;
      _failed = logged && tracks.isEmpty;
    });
    if (force) _toastRefresh();
  }

  /// 手动刷新后的结果提示：换了一批 / 内容没变 / 失败保留旧结果。
  void _toastRefresh() {
    final msg = _service.lastRefreshHint;
    if (msg.isEmpty || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg, style: const TextStyle(fontSize: 13)),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(18, 0, 18, 24),
        ),
      );
  }

  Future<void> _switch(CloudDailyProvider p) async {
    if (p == _provider) return;
    setState(() {
      _provider = p;
      _tracks = const [];
      _loading = true;
      _failed = false;
    });
    await _load();
  }

  Future<void> _login() async {
    final provider = _provider;
    final cloud = provider.cloud;
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => switch (provider) {
          CloudDailyProvider.qq => const QqMusicLoginPage(),
          // 汽水直接复用漫游那套车机网关扫码，登完两边同时生效。
          CloudDailyProvider.qishui => const QishuiQrLoginPage(),
          // 酷狗走 App 扫码（web 登录拿的是 web token，歌单 / 日推接口不认）
          CloudDailyProvider.kugou => const KugouQrLoginPage(),
          _ => CloudMusicLoginPage(provider: cloud!),
        },
      ),
    );
    if (ok == true) await _load(force: true);
  }

  Future<void> _logout() async {
    await _service.clearCookie(_provider);
    if (!mounted) return;
    setState(() {
      _logged = false;
      _account = '';
      _tracks = const [];
    });
  }

  void _openPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CloudDailyPage(provider: _provider),
      ),
    );
  }

  Future<void> _showManage() async {
    final colors = MiuixTheme.of(context).colors;
    final brand = cloudDailyBrand(_provider);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (BuildContext ctx) => Container(
        margin: const EdgeInsets.all(10),
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
        decoration: BoxDecoration(
          color: colors.surfaceContainer,
          borderRadius: BorderRadius.circular(28),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 38,
              height: 4,
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: colors.onSurfaceVariantSummary.withValues(alpha: 0.28),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
              child: Row(
                children: <Widget>[
                  Icon(cloudDailyIcon(_provider), size: 18, color: brand),
                  const SizedBox(width: 8),
                  Text(
                    '${_provider.label} · 云播推荐',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w800,
                      color: colors.onSurface,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    _logged ? '已连接' : '未连接',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: _logged
                          ? brand
                          : colors.onSurfaceVariantSummary,
                    ),
                  ),
                ],
              ),
            ),
            if (_logged && _account.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '账号 $_account · 每天 0 点更新 30 首',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                ),
              ),
            _sheetAction(
              colors,
              icon: _logged ? Icons.sync_rounded : Icons.login_rounded,
              text: _logged ? '刷新今日推荐' : '登录${_provider.label}',
              onTap: () {
                Navigator.of(ctx).pop();
                if (_logged) {
                  _load(force: true);
                } else {
                  _login();
                }
              },
            ),
            if (_logged) ...<Widget>[
              const SizedBox(height: 10),
              _sheetAction(
                colors,
                icon: Icons.swap_horiz_rounded,
                text: '更换账号',
                onTap: () {
                  Navigator.of(ctx).pop();
                  _login();
                },
              ),
              const SizedBox(height: 10),
              _sheetAction(
                colors,
                icon: Icons.logout_rounded,
                text: '退出登录',
                danger: true,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _logout();
                },
              ),
            ],
            const SizedBox(height: 10),
            _sheetAction(
              colors,
              icon: Icons.playlist_play_rounded,
              text: '查看完整歌单',
              onTap: () {
                Navigator.of(ctx).pop();
                if (_logged) {
                  _openPage();
                } else {
                  _login();
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _sheetAction(
    MiuixColors colors, {
    required IconData icon,
    required String text,
    required VoidCallback onTap,
    bool danger = false,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: 54,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        decoration: BoxDecoration(
          color: danger
              ? const Color(0x14FF3B30)
              : colors.surfaceContainerHighest.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          children: <Widget>[
            Icon(
              icon,
              size: 21,
              color: danger ? const Color(0xFFFF3B30) : colors.onSurface,
            ),
            const SizedBox(width: 14),
            Text(
              text,
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
                color: danger ? const Color(0xFFFF3B30) : colors.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final brand = cloudDailyBrand(_provider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // 与首页其它板块一致：标题 + 英文副标题
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 10),
          child: Row(
            children: <Widget>[
              Text(
                '云播推荐',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'CLOUD DAILY · ${homeGreeting()}',
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary.withValues(alpha: 0.7),
                  fontSize: 11,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: _card(colors, brand),
        ),
        if (_logged) ...<Widget>[
          const SizedBox(height: 10),
          _preview(colors),
        ],
        const SizedBox(height: 4),
      ],
    );
  }

  // ------------------------------------------------------------------ 卡片

  Widget _card(MiuixColors colors, Color brand) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? <Color>[
                  Color.lerp(const Color(0xFF1A1D22), brand, 0.10)!,
                  const Color(0xFF14161A),
                ]
              : <Color>[
                  Color.lerp(Colors.white, brand, 0.05)!,
                  Color.lerp(const Color(0xFFF4F2ED), brand, 0.04)!,
                ],
        ),
        border: Border.all(
          color: dark ? const Color(0x14FFFFFF) : const Color(0x0F000000),
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.30 : 0.05),
            blurRadius: 24,
            spreadRadius: -10,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _tabs(colors, brand, dark),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _collage(colors, brand),
              const SizedBox(width: 14),
              Expanded(child: _copy(colors, brand)),
            ],
          ),
          const SizedBox(height: 12),
          Divider(
            height: 1,
            thickness: 1,
            color: dark ? const Color(0x14FFFFFF) : const Color(0x0A000000),
          ),
          const SizedBox(height: 10),
          _footer(colors, brand),
        ],
      ),
    );
  }

  /// 四家切换：等宽分段，选中是品牌色浅底胶囊，未选中纯文字。
  ///
  /// 四家等宽（而不是按文字宽度自适应）才能和右侧旋钮、下方封面拼贴对齐；
  /// 标签用短名（QQ / 网易云 / 酷狗 / 汽水），长名放不下会换行。
  Widget _tabs(MiuixColors colors, Color brand, bool dark) {
    return Row(
      children: <Widget>[
        for (final p in CloudDailyProvider.values) ...<Widget>[
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _switch(p),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: p == _provider
                      ? cloudDailyBrand(p).withValues(alpha: dark ? 0.22 : 0.13)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Text(
                  p.shortLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: p == _provider
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: p == _provider
                        ? cloudDailyBrand(p)
                        : colors.onSurfaceVariantSummary,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
        ],
        GestureDetector(
          onTap: _showManage,
          behavior: HitTestBehavior.opaque,
          child: Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: dark
                  ? Colors.white.withValues(alpha: 0.06)
                  : Colors.black.withValues(alpha: 0.04),
            ),
            child: Icon(
              Icons.tune_rounded,
              size: 18,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
        ),
      ],
    );
  }

  /// 2×2 封面拼贴：有歌时用真实封面（带「今日」角标），没歌时用品牌色渐变。
  Widget _collage(MiuixColors colors, Color brand) {
    const double cell = 62;
    const double gap = 6;
    final covers = _tracks
        .map((e) => e.cover)
        .where((e) => e != null && e.isNotEmpty)
        .cast<String>()
        .toList();
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox(
      width: cell * 2 + gap,
      height: cell * 2 + gap,
      child: Stack(
        children: <Widget>[
          Column(
            children: <Widget>[
              Row(
                children: <Widget>[
                  _cell(colors, brand, covers, 0, cell, dark),
                  const SizedBox(width: gap),
                  _cell(colors, brand, covers, 1, cell, dark),
                ],
              ),
              const SizedBox(height: gap),
              Row(
                children: <Widget>[
                  _cell(colors, brand, covers, 2, cell, dark),
                  const SizedBox(width: gap),
                  _cell(colors, brand, covers, 3, cell, dark),
                ],
              ),
            ],
          ),
          // 「08」式角标：这里显示实际首数，让 30 首的配额肉眼可见
          Positioned(
            right: 2,
            bottom: 2,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: dark ? const Color(0xE61A1D22) : const Color(0xF2FFFFFF),
                borderRadius: BorderRadius.circular(11),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.12),
                    blurRadius: 8,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Text(
                _loading
                    ? '··'
                    : (_tracks.isEmpty ? '—' : '${_tracks.length}'),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: _tracks.isEmpty
                      ? colors.onSurfaceVariantSummary
                      : brand,
                  height: 1.1,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cell(
    MiuixColors colors,
    Color brand,
    List<String> covers,
    int index,
    double size,
    bool dark,
  ) {
    final has = covers.isNotEmpty && index < covers.length;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: has
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  Color.lerp(brand, Colors.white, dark ? 0.62 : 0.86)!,
                  Color.lerp(brand, Colors.black, dark ? 0.24 : 0.04)!,
                ],
              ),
      ),
      clipBehavior: Clip.antiAlias,
      child: has
          ? TrackCover(url: covers[index], size: size, radius: 18)
          : Center(
              child: Icon(
                cloudDailyIcon(_provider),
                size: 20,
                color: Colors.white.withValues(alpha: 0.72),
              ),
            ),
    );
  }

  Widget _copy(MiuixColors colors, Color brand) {
    final subtitle = _loading
        ? '正在读取今日推荐…'
        : (_logged
              ? '收藏偏好 · 收听热度 · 每天 0 点更新'
              : '连接平台账号，开启专属推荐');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          'DAILY MIX',
          style: TextStyle(
            color: brand,
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 2.4,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '每日精选',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 25,
            fontWeight: FontWeight.w800,
            height: 1.1,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 7),
        Text(
          subtitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.onSurfaceVariantSummary,
            fontSize: 12,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 8),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _logged ? _openPage : _login,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                _logged ? '查看完整推荐' : '立即连接',
                style: TextStyle(
                  color: brand,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.chevron_right_rounded, size: 17, color: brand),
            ],
          ),
        ),
      ],
    );
  }

  Widget _footer(MiuixColors colors, Color brand) {
    final rotated = _service.isRotated(_provider);
    final text = _loading
        ? '正在同步今日推荐…'
        : !_logged
        ? '连接平台账号，开启专属推荐'
        : _failed
        ? '今日推荐加载失败，点此重试'
        : rotated
        ? '已换一批 · 今日 ${_tracks.length} 首 · 可再刷新'
        : '已连接 · 今日 ${_tracks.length} 首 · 每天 0 点更新';
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: !_logged
          ? _login
          : (_failed ? () => _load(force: true) : _openPage),
      child: Row(
        children: <Widget>[
          Icon(
            _logged && !_failed
                ? Icons.verified_rounded
                : (_failed ? Icons.refresh_rounded : Icons.link_rounded),
            size: 15,
            color: _logged && !_failed ? brand : colors.onSurfaceVariantSummary,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                color: _logged && !_failed ? brand : colors.onSurfaceVariantSummary,
                fontWeight: _logged && !_failed
                    ? FontWeight.w600
                    : FontWeight.w500,
              ),
            ),
          ),
          Icon(
            Icons.chevron_right_rounded,
            size: 17,
            color: colors.onSurfaceVariantSummary,
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------- 歌曲预览

  Widget _preview(MiuixColors colors) {
    if (_loading) {
      return const SizedBox(
        height: 72,
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_tracks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Text(
          '暂时拿不到今日推荐，稍后再试',
          style: TextStyle(
            fontSize: 12.5,
            color: colors.onSurfaceVariantSummary,
          ),
        ),
      );
    }
    final shown = _tracks.take(6).toList();
    // 只订阅「当前曲目 + 播放态」，避免播放进度每秒回调把整块首页重刷。
    final state = context.select<PlayerService, (String, bool)>(
      (PlayerService p) => (p.current?.uid ?? '', p.isPlaying),
    );
    final player = context.read<PlayerService>();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Column(
        children: <Widget>[
          for (var i = 0; i < shown.length; i += 2) ...<Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: _cellCard(
                    colors,
                    shown[i],
                    _tracks,
                    player,
                    state,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: i + 1 < shown.length
                      ? _cellCard(
                          colors,
                          shown[i + 1],
                          _tracks,
                          player,
                          state,
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
            if (i + 2 < shown.length) const SizedBox(height: 10),
          ],
          const SizedBox(height: 10),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _openPage,
            child: Container(
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '查看全部 ${_tracks.length} 首',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: colors.onSurfaceVariantSummary,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cellCard(
    MiuixColors colors,
    MusicTrack track,
    List<MusicTrack> queue,
    PlayerService player,
    (String, bool) state,
  ) {
    final current = state.$1 == track.uid;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // 点歌直接进播放页：日推是「听到一半想看歌词」最常见的入口
      onTap: () {
        unawaited(player.playTrack(track, queue: queue));
        unawaited(Navigator.of(context).push(playerRoute<void>()));
      },
      // 长按任意一首 → 加入歌单
      onLongPress: () =>
          showAddToSheet(context, tracks: <MusicTrack>[track]),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          children: <Widget>[
            TrackCover(url: track.cover, size: 46, radius: 12),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: current ? colors.primary : colors.onSurface,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    track.artist.isEmpty ? '未知歌手' : track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 11,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              current && state.$2
                  ? Icons.graphic_eq_rounded
                  : Icons.play_arrow_rounded,
              size: 18,
              color: current ? colors.primary : colors.onSurfaceVariantActions,
            ),
          ],
        ),
      ),
    );
  }
}
