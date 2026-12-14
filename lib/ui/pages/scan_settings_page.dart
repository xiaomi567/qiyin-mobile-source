import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../services/local_music_service.dart';
import '../../services/settings_store.dart';
import '../widgets/page_bg.dart';

/// 扫描设置：打通手机本地目录。
///
/// 解决两类情况：
///  1. 音乐没进系统媒体库 → 授权「所有文件访问」后全盘扫描；
///  2. 想指定某个文件夹（连同里面的 .lrc 一起读）→ 手动选目录扫描。
class ScanSettingsPage extends StatefulWidget {
  const ScanSettingsPage({super.key});

  @override
  State<ScanSettingsPage> createState() => _ScanSettingsPageState();
}

class _ScanSettingsPageState extends State<ScanSettingsPage>
    with WidgetsBindingObserver {
  final LocalMusicService _svc = LocalMusicService.instance;

  bool _allFiles = false;
  bool _busy = false;
  String _status = '';
  List<String> _excluded = <String>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshAllFiles();
    _refreshExcluded();
  }

  Future<void> _refreshExcluded() async {
    // 顺手触发一次加载：冷启动直接进设置页时，排除表可能还没读过。
    await _svc.load();
    if (!mounted) return;
    setState(() => _excluded = _svc.excludedFolders);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 从系统设置页返回时自动刷新授权状态（用户不必手动退出重进）
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshAllFiles();
      // 从系统授权页返回：立刻补扫一次，把刚能读到的歌合并进曲库，
      // 不用再手动点「全盘扫描」或退出重进。
      unawaited(_svc.mergeDirectoryScan(force: true));
    }
  }

  Future<void> _refreshAllFiles() async {
    final v = await _svc.hasAllFilesAccess();
    if (!mounted) return;
    setState(() => _allFiles = v);
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _grantAllFiles() async {
    if (_allFiles) {
      _toast('已开启「所有文件访问」，可以直接全盘扫描了');
      return;
    }
    // 先把「音乐和音频」权限要到手：直接跳「所有文件」设置页会把还没
    // 确认的系统权限框顶掉（表现为弹窗闪一下就消失，小米上必现）。
    await _svc.ensureAudioPermission();
    if (!mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('开启全部文件访问'),
        content: const Text(
          '栖音需要两步授权才能扫描到全部歌曲：\n\n'
          '1. 音乐和音频：读取歌曲信息、封面与歌词；\n'
          '2. 允许访问所有文件：读取下载目录、其它 App 保存的音乐。\n\n'
          '下一步会打开系统的「所有文件访问」页面，找到栖音并打开开关，'
          '返回后会自动刷新。',
          style: TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('稍后'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('去开启'),
          ),
        ],
      ),
    );
    if (go != true || !mounted) return;
    final ok = await _svc.requestAllFilesAccess();
    if (!ok) {
      // 拉不起系统授权页时不再弹说明（有的 ROM 直接返回失败，用户点了
      // 弹一条「请到系统设置里找」既挡视线又没用）；卡片上的「去开启」
      // 状态本身就能说明还没授权，用户下次再点即可。
      return;
    }
    _toast('在系统页面里打开「允许访问所有文件」，返回后会自动刷新');
    // 部分机型不会触发 resumed，这里再兜一次
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await _refreshAllFiles();
  }

  Future<void> _pickFolder() async {
    if (_busy) return;
    String? dir;
    try {
      dir = await FilePicker.getDirectoryPath(dialogTitle: '选择包含音乐的文件夹');
    } catch (e) {
      _toast('无法打开目录选择：$e');
      return;
    }
    if (dir == null || dir.isEmpty) return;
    // 先问扫描方式：增量只补新歌；覆盖会先清空该文件夹原有记录再重扫，
    // 用来清掉铃声残留 / 改名后的旧条目 / 已删除文件留下的空壳。
    final overwrite = await _askScanMode(dir);
    if (overwrite == null || !mounted) return;
    setState(() {
      _busy = true;
      _status = overwrite ? '正在覆盖扫描（先清空该文件夹旧记录）…' : '正在扫描所选文件夹…';
    });
    final added = await _svc.scanDirectory(dir, overwrite: overwrite);
    if (!mounted) return;
    final removed = _svc.lastScanRemoved;
    setState(() {
      _busy = false;
      _status = overwrite
          ? '覆盖扫描完成：清理 $removed 首旧记录，新增 $added 首'
          : (added > 0 ? '新增 $added 首' : '没有发现新的音频文件');
    });
    _toast(overwrite
        ? '覆盖扫描完成：清理 $removed 首，新增 $added 首'
        : (added > 0 ? '已扫描到 $added 首新歌' : '该文件夹没有新的音频'));
  }

  /// 选扫描方式。返回 true=覆盖扫描，false=增量扫描，null=取消。
  Future<bool?> _askScanMode(String dir) async {
    final colors = MiuixTheme.of(context).colors;
    final parts = dir.split('/').where((e) => e.isNotEmpty).toList();
    final name = parts.isEmpty ? dir : parts.last;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: colors.surfaceContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('扫描「$name」', style: TextStyle(color: colors.onSurface)),
        content: Text(
          '增量扫描：只把新出现的歌加进来，原有记录不动。\n'
          '覆盖扫描：先清空这个文件夹已扫描到的记录，再完整重扫一遍，'
          '能清掉铃声残留、改名后的旧条目和已删除文件。',
          style: TextStyle(
            fontSize: 13,
            height: 1.6,
            color: colors.onSurfaceVariantSummary,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('增量扫描'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('覆盖扫描'),
          ),
        ],
      ),
    );
  }

  /// 把一个文件夹加入黑名单（不再参与任何扫描），并立刻从曲库移除。
  Future<void> _addExcluded() async {
    if (_busy) return;
    String? dir;
    try {
      dir = await FilePicker.getDirectoryPath(dialogTitle: '选择要排除的文件夹');
    } catch (e) {
      _toast('无法打开目录选择：$e');
      return;
    }
    if (dir == null || dir.isEmpty) return;
    final removed = await _svc.excludeFolder(dir);
    await _refreshExcluded();
    if (!mounted) return;
    _toast(removed > 0 ? '已排除，并移除 $removed 首' : '已加入排除名单');
  }

  Future<void> _scanAll() async {
    if (_busy) return;
    // 不再强制要求「所有文件访问」：小米 / HyperOS 上这个开关经常拿不到，
    // 但 Download / Music / Android/media 等公共目录本来就能读。
    setState(() {
      _busy = true;
      _status = '正在扫描手机里所有可读取的目录…（歌曲多时稍等）';
    });
    final added = await _svc.scanAllStorage();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = added > 0 ? '新增 $added 首' : '没有发现新的音频文件';
    });
    _toast(
      added > 0
          ? '全盘扫描完成，新增 $added 首'
          : (_allFiles ? '全盘没有新的音频' : '公共目录已扫完；若仍不全，可开启「所有文件访问」后重试'),
    );
  }

  Future<void> _rescan() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = '正在重新扫描媒体库…';
    });
    final total = await _svc.rescanMediaStore();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = '媒体库共 $total 首';
    });
    _toast('媒体库扫描完成：共 $total 首');
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      // 顶栏也要吃「封面取色」的底色：留默认 Surface 会在最上面压出一条
      // 和正文不同的色带（就是之前「上面那块没覆盖到」）。
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(
            Icons.arrow_back_ios_new_rounded,
            size: 18,
            color: colors.onSurface,
          ),
        ),
        title: Text(
          '扫描设置',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          _hint(colors),
          const SizedBox(height: 14),
          _card(
            colors,
            icon: Icons.folder_open_rounded,
            title: '所有文件访问权限',
            subtitle: _allFiles
                ? '已授权，可读取其它 App 私有目录与全部文件夹'
                : '未开启也能扫描公共目录；开启后可读取其它 App 私有目录',
            trailing: _allFiles
                ? _pill(colors, '已开启', true)
                : _pill(colors, '去开启', false),
            onTap: _busy ? null : _grantAllFiles,
          ),
          const SizedBox(height: 10),
          _card(
            colors,
            icon: Icons.folder_copy_outlined,
            title: '选择文件夹扫描',
            subtitle: '可选择「增量扫描」或「覆盖扫描（清空该文件夹旧记录再重扫）」',
            onTap: _busy ? null : _pickFolder,
          ),
          const SizedBox(height: 10),
          // 文件夹黑名单：排除整个目录（含子目录），长期生效。
          _card(
            colors,
            icon: Icons.block_rounded,
            title: '文件夹黑名单',
            subtitle: _excluded.isEmpty
                ? '开启后，加入黑名单的文件夹（如铃声 / 微信语音目录）不再参与扫描'
                : '已排除 ${_excluded.length} 个文件夹，扫描时自动跳过',
            trailing: Switch.adaptive(
              value: _svc.blacklistEnabled,
              onChanged: _busy
                  ? null
                  : (v) async {
                      await _svc.setBlacklistEnabled(v);
                      if (v) {
                        await _svc.load(force: true);
                      }
                      if (!mounted) return;
                      setState(() {});
                      _toast(v ? '已启用文件夹黑名单' : '黑名单已停用（排除目录会重新参与扫描）');
                    },
            ),
            onTap: _busy ? null : _addExcluded,
          ),
          if (_excluded.isNotEmpty) ...[
            const SizedBox(height: 10),
            _excludedCard(colors),
          ],
          const SizedBox(height: 10),
          _card(
            colors,
            icon: Icons.travel_explore_rounded,
            title: '全盘扫描',
            subtitle: '遍历内置存储与 SD 卡，找出所有可读取的音频文件',
            onTap: _busy ? null : _scanAll,
          ),
          const SizedBox(height: 10),
          _card(
            colors,
            icon: Icons.refresh_rounded,
            title: '重新扫描媒体库',
            subtitle: '重新读取系统媒体库的歌曲、封面与时长',
            onTap: _busy ? null : _rescan,
          ),
          const SizedBox(height: 10),
          // 默认开启：提示音、铃声、微信语音条都不到 1 分钟，
          // 不过滤的话本地列表会被几十条噪音歌塞满。
          _card(
            colors,
            icon: Icons.timer_outlined,
            title: '不扫描 1 分钟以下的音频',
            subtitle: '过滤提示音、铃声、语音条，本地列表更干净',
            trailing: Switch.adaptive(
              value: context.watch<SettingsStore>().scanSkipShort,
              onChanged: (v) async {
                await context.read<SettingsStore>().setScanSkipShort(v);
                if (v) {
                  await _svc.load(force: true);
                  if (mounted) setState(() => _status = '已过滤 1 分钟以下的音频');
                } else if (mounted) {
                  setState(() => _status = '重新扫描后短音频会重新出现');
                }
              },
            ),
          ),
          if (_busy || _status.isNotEmpty) ...[
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (_busy) ...[
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                ],
                Text(
                  _status,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: colors.onSurfaceVariantSummary,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _hint(MiuixColors colors) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(
        '小米 / HyperOS 等机型的系统媒体库常漏掉下载目录和其它 App 保存的歌曲。'
        '栖音会自动补扫公共目录（Music / Download / Android/media 等），'
        '只给「音乐和音频」权限也能把歌扫全；'
        '若仍有遗漏，再开启「所有文件访问」后用「全盘扫描」，或直接「选择文件夹扫描」。',
        style: TextStyle(
          fontSize: 12,
          height: 1.5,
          color: colors.onSurfaceVariantSummary,
        ),
      ),
    );
  }

  Widget _pill(MiuixColors colors, String text, bool on) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: on
            ? colors.primary.withValues(alpha: 0.14)
            : colors.onSurface.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: on ? colors.primary : colors.onSurfaceVariantSummary,
        ),
      ),
    );
  }

  /// 已排除的文件夹：列出来点一下就能恢复（长按本地文件夹排除后的回退入口）。
  Widget _excludedCard(MiuixColors colors) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 6),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.block_rounded,
                size: 18,
                color: colors.onSurfaceVariantSummary,
              ),
              const SizedBox(width: 8),
              Text(
                '已排除的文件夹（${_excluded.length}）',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            '不参与扫描。点「恢复」后会重新收录里面的歌。',
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 11.5,
            ),
          ),
          const SizedBox(height: 4),
          for (final dir in _excluded)
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () async {
                await _svc.includeFolder(dir);
                await _svc.mergeDirectoryScan(force: true);
                await _refreshExcluded();
                if (!mounted) return;
                _toast('已恢复：${dir.split('/').last}');
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        dir,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '恢复',
                      style: TextStyle(color: colors.primary, fontSize: 12.5),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _card(
    MiuixColors colors, {
    required IconData icon,
    required String title,
    required String subtitle,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    return MiuixCard(
      onPressed: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 13, 12, 13),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 20, color: colors.primary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.35,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              trailing,
            ] else
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: colors.onSurfaceVariantActions.withValues(alpha: 0.7),
              ),
          ],
        ),
      ),
    );
  }
}
