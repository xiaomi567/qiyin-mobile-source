import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../core/app_config.dart';
import '../../core/script_text.dart';
import '../../plugins/music_plugin.dart';
import '../../plugins/lx_plugin.dart';
import '../../plugins/musicfree_plugin.dart';
import '../../plugins/plugin_manager.dart';
import '../widgets/page_bg.dart';
import '../widgets/quality_sheet.dart';
import '../widgets/platform_icon.dart';
import '../widgets/plugin_batch_import.dart';
import 'quality_probe_page.dart';
import 'qr_import_page.dart';

enum _CheckState { ok, fail, skip }

class _SourceCheck {
  _SourceCheck({
    required this.name,
    required this.state,
    this.id = '',
    this.elapsedMs,
    this.message,
    this.qualities = const <String>[],
    this.song = '',
    this.quality = '',
    this.qualityOk = const <String>[],
    this.urlOk = false,
  });

  final String name;

  /// 音源 id（wy / kg / sd …），用于识别平台图标。
  final String id;
  final _CheckState state;
  final int? elapsedMs;
  final String? message;

  /// 该音源声明的完整音质标识（如 128k / 320k / flac / hires）。
  final List<String> qualities;

  /// 检测时实搜到的第一首歌（歌名 - 歌手）。
  final String song;

  /// 实测取到的音质档位（取流成功时才有值）。
  final String quality;

  /// 实测**每一档都能取到流**的列表（按音源声明顺序），用来展示「识别到的全音质」。
  final List<String> qualityOk;

  /// 取流测试是否成功（搜索成功但取流失败时仍算「仅搜索可用」）。
  final bool urlOk;

  /// 结果行副标题：第一行是实搜到的歌，第二行是实测可用的全部音质，
  /// 取流一档都没成功的音源退回展示它声明的档位（并标注「未知」）。
  String get detail {
    final parts = <String>[];
    if (song.isNotEmpty) parts.add(song);
    if (qualityOk.isNotEmpty) {
      parts.add(
        '可用音质：${qualityOk.map((q) => qualityNameForPlatform(id, q)).join(' · ')}',
      );
    } else if (qualities.isNotEmpty) {
      parts.add(
        '支持音质：${qualities.map((q) => qualityNameForPlatform(id, q)).join(' · ')}',
      );
    }
    return parts.join('\n');
  }
}

/// 音源配置管理：开关、音源标签、检测。
class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key});

  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

class _PluginsPageState extends State<PluginsPage> {
  final Set<String> _checking = <String>{};
  String? _importing;
  bool _sorting = false;

  @override
  void initState() {
    super.initState();
    // 冷启动偶发网络瞬断会让内置源停在「加载失败」。
    // 进入音源页时对失败项自动补一次初始化（只重试失败项，
    // 不碰正在播放/已就绪的源，避免中断取流）。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final manager = context.read<PluginManager>();
      // 青听：上一次导入过但内存里丢了（启动恢复被并发 bootstrap 抢掉），
      // 进页面时按本地配置重建，保证卡片一定在。
      await manager.ensureQingtingRestored();
      if (!mounted) return;
      // 启动阶段不再自动初始化音源（避免白屏），进这个页面时补上。
      // bootstrap 幂等：已在跑就等它跑完，别跳过（跳过会显示「加载失败」）。
      if (!manager.anyReady) {
        await manager.bootstrap();
        if (mounted) setState(() {});
      }
      if (!mounted) return;
      // 不只是 error：idle（从没加载过，比如默认关闭、刚被手动打开）也要补，
      // 这类插件以前永远显示「加载失败 · 未加载」。
      final failed = manager.plugins
          .where(
            (p) =>
                p.status != PluginStatus.ready &&
                p.status != PluginStatus.loading &&
                manager.isEnabled(p),
          )
          .toList();
      if (failed.isEmpty) return;
      var recovered = false;
      // 最多补三次（0 / 0.8s / 1.7s）：冷启动偶发网络瞬断或沙箱没起来时，
      // 一次重试仍会停在「加载失败」，用户看到的就是一屏红字。
      //
      // 关键：**并发**补，别一个插件一个插件排队等。
      // 原来是串行 3 次带延迟，五个源全失败时要等十几秒，整页就卡在那里。
      await Future.wait(
        failed.map((plugin) async {
          for (var attempt = 0; attempt < 3; attempt++) {
            if (attempt > 0) {
              await Future<void>.delayed(
                Duration(milliseconds: 600 + attempt * 700),
              );
            }
            try {
              await plugin.initialize();
              if (plugin.status == PluginStatus.ready) {
                recovered = true;
                break;
              }
            } catch (_) {}
          }
        }),
      );
      if (recovered && mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<PluginManager>();
    final colors = MiuixTheme.of(context).colors;

    // 只列「在用」的音源：停用后整条不再展示（含默认关掉的 Apple Music），
    // 状态卡也就不会出现「已停用」字样。
    final plugins = manager.plugins;

    final pageBg = settingsPageBackground(context);
    return Scaffold(
      backgroundColor: pageBg,
      appBar: AppBar(
        backgroundColor: pageBg,
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded, color: colors.onSurface),
        ),
        title: Text(
          '音源配置管理',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 19,
            fontWeight: FontWeight.w700,
          ),
        ),
        // 聚合源账号登录入口已按需求整页移除（含 QQ 扫码 / Cookie 粘贴）。
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 40),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '已安装',
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '已配置 ${plugins.length} 个源',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _statusCard(manager, colors),
          ),
          const SizedBox(height: 18),
          _importSection(manager),
          const SizedBox(height: 20),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: colors.primary,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '音源插件',
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                GestureDetector(
                  onTap: () => setState(() => _sorting = !_sorting),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: _sorting
                          ? colors.primary.withValues(alpha: 0.16)
                          : colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _sorting
                              ? Icons.check_rounded
                              : Icons.swap_vert_rounded,
                          size: 14,
                          color: _sorting
                              ? colors.primary
                              : colors.onSurfaceVariantSummary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _sorting ? '完成' : '排序',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: _sorting
                                ? colors.primary
                                : colors.onSurfaceVariantSummary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '${plugins.length}',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          if (_sorting)
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              padding: EdgeInsets.zero,
              itemCount: plugins.length,
              onReorderItem: (oldIndex, newIndex) =>
                  manager.reorderPlugins(oldIndex, newIndex),
              itemBuilder: (context, index) {
                final plugin = plugins[index];
                return KeyedSubtree(
                  key: ValueKey(plugin.id),
                  child: Stack(
                    children: [
                      _pluginCard(manager, plugin),
                      Positioned(
                        right: 26,
                        top: 28,
                        child: ReorderableDragStartListener(
                          index: index,
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: colors.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Icon(
                              Icons.drag_handle_rounded,
                              size: 18,
                              color: colors.onSurfaceVariantSummary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            )
          else ...[
            // 就按用户排好的顺序显示：置顶 / 上移 / 下移 / 拖动都写进同一份顺序，
            // 以前这里按「内置在前、自定义在后」分组渲染，改了顺序也看不出来。
            // 内置源已整体移除：这里只列用户自己导入的插件，
            // 每个插件各走自己的取流通道，不再有内置源悄悄兜底。
            _sectionTitle(
              '音源',
              '${manager.importedPlugins.length} 个 · 顺序可调',
              colors,
            ),
            const SizedBox(height: 8),
            ...manager.importedPlugins.map(
              (plugin) => _pluginCard(manager, plugin, showIcon: false),
            ),
            if (manager.importedPlugins.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 18,
                ),
                child: Text(
                  '还没有导入任何音源。点下方「导入音源」，粘贴 kg / qq / wy / qishui 插件链接即可。',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ),
          ],
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(
              'LX 脚本只负责取流，搜索与歌词由客户端补全；'
              '关闭某个音源后，搜索与播放都会跳过它。',
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 12,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // 音源检测状态卡
  // ------------------------------------------------------------------
  /// 分区标题（自定义导入 / 内置音源）。
  Widget _sectionTitle(String title, String subtitle, dynamic colors) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: colors.primary,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            title,
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          const Spacer(),
          Flexible(
            child: Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusCard(PluginManager manager, dynamic colors) {
    // 统一用 PluginManager 的权威汇总：直接以「停用集合」为准统计。
    // 以前这里自己拿 plugins / isEnabled 算，停用的内置源会被藏起来，
    // 个别分支偏差也会把停用项算成启用 —— 结果就是「停用一个插件
    // 仍显示运行正常」。现在停用数不会被任何分支吞掉。
    final s = manager.statusSummary;
    final total = s.total;
    final running = s.ready;
    final sources = s.sources;
    final failed = s.failed;
    final checking = _checking.isNotEmpty;
    final allOff = s.allOff;

    // 停用的音源不再展示、也不参与统计：全部可用就是「运行正常」，
    // 只有确实有加载失败的才提示「N 项待加载」。
    final badgeText = checking
        ? '检测中…'
        : allOff
        ? '全部停用'
        : failed > 0
        ? '$failed 项待加载'
        : '运行正常';
    final badgeFg = s.healthy
        ? const Color(0xFF1F9D55)
        : allOff
        ? const Color(0xFF8A8A94)
        : const Color(0xFFB7791F);
    final badgeBg = s.healthy
        ? const Color(0xFFE7F6EE)
        : allOff
        ? const Color(0xFFF0F0F4)
        : const Color(0xFFFCF3E3);

    final isDark = Theme.of(context).brightness == Brightness.dark;
    return GestureDetector(
      onTap: checking ? null : () => _showStatus(manager),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 16, 14, 16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isDark
                ? const [Color(0xFF1E2230), Color(0xFF1A2433)]
                : const [Color(0xFFEDEBFF), Color(0xFFE6F1FF)],
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF5B8DEF), Color(0xFF3FBFDF)],
                ),
              ),
              child: const Icon(
                Icons.extension_rounded,
                color: Colors.white,
                size: 28,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '$total 个音源',
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: 21,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '运行中：$running/$total   音源：$sources'
                    '${failed > 0 ? '   待加载：$failed' : ''}',
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: badgeBg,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (checking)
                    SizedBox(
                      width: 9,
                      height: 9,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.6,
                        color: badgeFg,
                      ),
                    )
                  else
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: badgeFg,
                        shape: BoxShape.circle,
                      ),
                    ),
                  const SizedBox(width: 6),
                  Text(
                    badgeText,
                    style: TextStyle(
                      color: badgeFg,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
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

  /// 点击状态卡：展示各插件当前状态（不发起网络探测，避免卡顿闪退）。
  Future<void> _showStatus(PluginManager manager) async {
    final colors = MiuixTheme.of(context).colors;
    final s = manager.statusSummary;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: colors.surfaceContainer,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '音源运行状态',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '右侧「检测」可对单个插件试搜',
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary,
                  fontSize: 11.5,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '共 ${s.total} 个音源 · 运行中 ${s.ready} · '
                '${s.failed > 0 ? '待加载 ${s.failed}' : '无异常'}',
                style: TextStyle(
                  color: s.failed > 0
                      ? const Color(0xFFB7791F)
                      : colors.onSurfaceVariantSummary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              for (final plugin in manager.plugins)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Row(
                    children: [
                      PlatformIcon(
                        platform: detectPlatform([
                          plugin.displayName,
                          plugin.id,
                          ...plugin.sources.map((e) => e.id),
                        ]),
                        size: 24,
                        showTile: false,
                      ),
                      const SizedBox(width: 8),
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: !manager.isEnabled(plugin)
                              ? colors.outline
                              : plugin.status == PluginStatus.ready
                              ? const Color(0xFF1F9D55)
                              : const Color(0xFFB7791F),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          plugin.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.onSurface,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                      Text(
                        !manager.isEnabled(plugin)
                            ? '已停用'
                            : plugin.status == PluginStatus.ready
                            ? '运行中 · ${plugin.sources.length} 个音源'
                            : plugin.statusMessage,
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // 导入音源配置
  // ------------------------------------------------------------------
  Widget _importSection(PluginManager manager) {
    final colors = MiuixTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 4),
          Row(
            children: [
              Text(
                '导入音源配置',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                ),
              ),
              // 智能取链入口已按需求移除（不再提供跨平台换源设置）。
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '支持网络地址或本地文件，自动识别类型',
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _ImportCard(
                  icon: Icons.link_rounded,
                  iconColor: const Color(0xFF5B8DEF),
                  title: '网络导入',
                  subtitle: '从 URL 加载',
                  busy: _importing == 'url',
                  onTap: _importing != null
                      ? null
                      : () => _import(fromUrl: true),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _ImportCard(
                  icon: Icons.description_outlined,
                  iconColor: const Color(0xFF3FBF9F),
                  title: '本地导入',
                  subtitle: '读取本地 .js 文件 · 长按批量',
                  busy: _importing == 'local',
                  onTap: _importing != null
                      ? null
                      : () => _import(fromUrl: false),
                  onLongPress: _importing != null ? null : _importBatchLocal,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _ImportCard(
            icon: Icons.qr_code_scanner_rounded,
            iconColor: const Color(0xFFB07CFF),
            title: '扫码导入 / 生成二维码',
            subtitle: '把音源链接变成二维码，或扫对方的码直接导入',
            busy: _importing == 'qr',
            onTap: _importing != null ? null : _importQr,
          ),
        ],
      ),
    );
  }

  Future<String?> _pickLocalFile() async {
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: '选择音源脚本',
        type: FileType.custom,
        allowedExtensions: ['js', 'txt', 'json'],
      );
      if (file == null) return null;
      return decodeScriptBytes(await file.xFile.readAsBytes());
    } catch (e) {
      debugPrint('读取本地文件失败：$e');
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('读取文件失败：$e')));
      }
    }
    return null;
  }

  Future<void> _import({required bool fromUrl}) async {
    String? picked;
    if (!fromUrl) {
      picked = await _pickLocalFile();
      if (!mounted) return;
      if (picked == null) return; // 用户取消
      if (picked.trim().isEmpty) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('文件内容为空')));
        return;
      }
    }

    final controller = TextEditingController();
    final dialogInput = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        final colors = MiuixTheme.of(dialogContext).colors;
        return AlertDialog(
          backgroundColor: colors.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Text(
            fromUrl ? '网络导入' : '本地导入',
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 17,
              fontWeight: FontWeight.w600,
            ),
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  minLines: fromUrl ? 1 : 6,
                  maxLines: fromUrl ? 2 : 10,
                  keyboardType: fromUrl
                      ? TextInputType.url
                      : TextInputType.multiline,
                  style: TextStyle(color: colors.onSurface, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: fromUrl
                        ? 'https://example.com/plugin.js'
                        : '粘贴 .js 脚本全文',
                    hintStyle: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '自动识别 LX 脚本与 MusicFree 插件；LX 脚本会替换当前音源脚本，'
                  'MusicFree 插件会新增为一个独立音源。',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(controller.text.trim()),
              child: const Text('导入'),
            ),
          ],
        );
      },
    );
    final input = picked?.trim() ?? dialogInput?.trim();
    if (input == null || input.isEmpty || !mounted) return;

    final manager = context.read<PluginManager>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _importing = fromUrl ? 'url' : 'local');
    try {
      final message = await manager.importPlugin(input);
      if (!mounted) return;
      setState(() => _importing = null);
      messenger.showSnackBar(SnackBar(content: Text(message)));
    } catch (e) {
      if (!mounted) return;
      setState(() => _importing = null);
      messenger.showSnackBar(SnackBar(content: Text('导入失败：$e')));
    }
  }

  /// 长按「本地导入」：一次挑多个 .js 音源，逐个导入并显示每个文件的结果。
  ///
  /// 单文件失败不打断后续文件；LX 脚本各成一个独立音源，MusicFree 插件
  /// 按内置同源合并，和单击导入走的是同一套判定，不会出现两套行为。
  Future<void> _importBatchLocal() async {
    List<PlatformFile> files;
    try {
      files = await FilePicker.pickFiles(
        dialogTitle: '选择音源脚本（可多选）',
        type: FileType.custom,
        allowedExtensions: ['js', 'txt', 'json'],
      );
    } catch (e) {
      debugPrint('批量选择文件失败：$e');
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('批量选择文件失败：$e')));
      return;
    }
    if (files.isEmpty || !mounted) return;

    final manager = context.read<PluginManager>();
    final messenger = ScaffoldMessenger.of(context);
    final items = <BatchSourceFile>[];
    for (final file in files) {
      try {
        final code = decodeScriptBytes(await file.xFile.readAsBytes());
        items.add(
          code.trim().isEmpty
              ? BatchSourceFile(name: file.name, error: '文件内容为空')
              : BatchSourceFile(name: file.name, code: code),
        );
      } catch (e) {
        items.add(BatchSourceFile(name: file.name, error: '读取失败：$e'));
      }
    }
    if (!mounted) return;

    setState(() => _importing = 'local');
    await showPluginBatchImport(context, files: items, manager: manager);
    if (!mounted) return;
    setState(() => _importing = null);
    messenger.showSnackBar(
      SnackBar(content: Text('批量导入结束，已处理 ${items.length} 个文件')),
    );
  }

  /// 扫码导入：扫到二维码里的链接（或整段脚本）后直接导入，
  /// 省掉在手机上手动粘贴一长串带 key 的地址。
  Future<void> _importQr() async {
    final code = await Navigator.of(
      context,
    ).push<String>(MaterialPageRoute<String>(builder: (_) => QrImportPage()));
    if (!mounted || code == null || code.trim().isEmpty) return;
    final manager = context.read<PluginManager>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _importing = 'qr');
    try {
      final message = await manager.importPlugin(code.trim());
      if (!mounted) return;
      setState(() => _importing = null);
      messenger.showSnackBar(SnackBar(content: Text(message)));
    } catch (e) {
      if (!mounted) return;
      setState(() => _importing = null);
      messenger.showSnackBar(SnackBar(content: Text('导入失败：$e')));
    }
  }

  /// 插件 / 音源卡片。[showIcon] 为 false 时不显示左侧大图标（「音源」区只要
  /// 标题与平台小标签，图标重复且占地方）。
  Widget _pluginCard(
    PluginManager manager,
    MusicPlugin plugin, {
    bool showIcon = true,
  }) {
    final colors = MiuixTheme.of(context).colors;
    final enabled = manager.isEnabled(plugin);
    final ready = plugin.status == PluginStatus.ready;
    final checking = _checking.contains(plugin.id);

    final removable = manager.canRemove(plugin);
    // 补出来的 Apple Music 源（CIT 这类聚合脚本）不代表插件本身，
    // 别因为它把整张卡片认成 Apple Music。
    final ownSources = plugin.sources.where((e) => e.id != 'am');
    final platform = detectPlatform(<String?>[
      plugin.displayName,
      plugin.id,
      plugin.description,
      ...ownSources.map((e) => e.id),
      ...ownSources.map((e) => e.name),
    ]);
    return GestureDetector(
      onLongPress: removable ? () => _confirmRemove(plugin) : null,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
        padding: const EdgeInsets.fromLTRB(16, 14, 10, 0),
        decoration: BoxDecoration(
          color: colors.surfaceContainer,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (showIcon) ...[
                  if (platform == MusicPlatform.unknown)
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(
                        Icons.extension_rounded,
                        size: 24,
                        color: colors.primary,
                      ),
                    )
                  else
                    PlatformIcon(
                      platform: platform,
                      size: 44,
                      showTile: false,
                    ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              plugin.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.onSurface,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        '${enabled ? (ready ? '已启用' : (plugin.status == PluginStatus.idle ? '待加载 · 正在准备' : '加载失败 · ${plugin.statusMessage}')) : '已停用'}'
                        '${plugin.description.isEmpty ? '' : ' · ${plugin.description}'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: ready
                              ? colors.onSurfaceVariantSummary
                              : colors.error,
                          fontSize: 12,
                        ),
                      ),
                      if (plugin.sources.isNotEmpty) ...[
                        const SizedBox(height: 7),
                        Wrap(
                          spacing: 10,
                          runSpacing: 4,
                          children: plugin.sources.take(8).map((source) {
                            return Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Builder(
                                  builder: (_) {
                                    final sp = detectPlatform(<String?>[
                                      source.id,
                                      source.name,
                                    ]);
                                    if (sp == MusicPlatform.unknown) {
                                      return Container(
                                        width: 3,
                                        height: 3,
                                        margin: const EdgeInsets.only(right: 4),
                                        decoration: BoxDecoration(
                                          color: colors.onSurfaceVariantSummary,
                                          shape: BoxShape.circle,
                                        ),
                                      );
                                    }
                                    return Padding(
                                      padding: const EdgeInsets.only(right: 4),
                                      child: PlatformIcon(
                                        platform: sp,
                                        size: 13,
                                        showTile: false,
                                      ),
                                    );
                                  },
                                ),
                                Text(
                                  source.name,
                                  style: TextStyle(
                                    color: colors.onSurfaceVariantSummary,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            );
                          }).toList(),
                        ),
                      ],
                      // 加载失败：直接给一个重试按钮（部分机型冷启动网络瞬断，
                      // 重试一般立刻就好，不用再去长按菜单里找）。
                      if (enabled && !ready) ...[
                        const SizedBox(height: 6),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () => manager.reload(plugin),
                            icon: Icon(
                              Icons.refresh_rounded,
                              size: 15,
                              color: colors.primary,
                            ),
                            label: Text(
                              '重新加载',
                              style: TextStyle(
                                color: colors.primary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 2,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Column(
                  children: [
                    Transform.scale(
                      scale: 0.82,
                      child: Switch(
                        value: enabled,
                        onChanged: (value) async {
                          // 可用音源不再需要密码 / 卡密解锁：开关直接生效。
                          manager.setEnabled(plugin, value);
                        },
                        activeTrackColor: colors.primary,
                      ),
                    ),
                    SizedBox(
                      height: 26,
                      width: 40,
                      child: PopupMenuButton<String>(
                        padding: EdgeInsets.zero,
                        icon: Icon(
                          Icons.more_vert_rounded,
                          size: 20,
                          color: colors.onSurfaceVariantSummary,
                        ),
                        color: colors.surfaceContainerHighest,
                        onSelected: (value) async {
                          if (value == 'top')
                            await manager.movePlugin(plugin, -999);
                          if (value == 'up')
                            await manager.movePlugin(plugin, -1);
                          if (value == 'down')
                            await manager.movePlugin(plugin, 1);
                          if (value == 'reload') manager.reload(plugin);
                          if (value == 'probe') {
                            await _openProbe(manager, plugin);
                          }
                          if (value == 'config') {
                            await _openPluginConfig(manager, plugin);
                          }
                          if (value == 'disable') {
                            manager.setEnabled(plugin, !enabled);
                          }
                          if (value == 'remove') {
                            _confirmRemove(plugin);
                          }
                        },
                        itemBuilder: (_) => [
                          const PopupMenuItem(
                            value: 'top',
                            child: Text('置顶显示'),
                          ),
                          const PopupMenuItem(value: 'up', child: Text('上移一位')),
                          const PopupMenuItem(
                            value: 'down',
                            child: Text('下移一位'),
                          ),
                          const PopupMenuItem(
                            value: 'probe',
                            child: Text('全档检测 · 全部平台'),
                          ),
                          const PopupMenuItem(
                            value: 'config',
                            child: Text('插件配置'),
                          ),
                          const PopupMenuItem(
                            value: 'reload',
                            child: Text('重新加载'),
                          ),
                          PopupMenuItem(
                            value: 'disable',
                            child: Text(enabled ? '停用音源' : '启用音源'),
                          ),
                          if (removable)
                            const PopupMenuItem(
                              value: 'remove',
                              child: Text(
                                '移除音源',
                                style: TextStyle(color: Color(0xFFFF5C5C)),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 6),
            Divider(height: 18, color: colors.dividerLine),
            SizedBox(
              width: double.infinity,
              child: InkWell(
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(20),
                ),
                onTap: checking || !ready ? null : () => _runCheck(plugin),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (checking)
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: colors.primary,
                          ),
                        )
                      else
                        Icon(
                          Icons.tune_rounded,
                          size: 16,
                          color: ready
                              ? colors.primary
                              : colors.onSurfaceVariantSummary,
                        ),
                      const SizedBox(width: 6),
                      Text(
                        checking ? '检测中…' : '检测',
                        style: TextStyle(
                          color: ready
                              ? colors.primary
                              : colors.disabledOnSurface,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _confirmRemove(MusicPlugin plugin) {
    final builtin = plugin.id == 'lx' ||
        plugin.id.startsWith('mf:') ||
        plugin.id == 'apple' ||
        plugin.id == 'huibi';
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('移除音源'),
        content: Text(
          '确定移除「${plugin.displayName}」吗？'
          '移除后搜索与播放都会跳过它，'
          '${builtin ? '需要用的时候再重新导入音源即可' : '脚本与配置会一并删除'}。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              context.read<PluginManager>().removeCustom(plugin);
            },
            child: const Text('移除', style: TextStyle(color: Color(0xFFFF5C5C))),
          ),
        ],
      ),
    );
  }

  /// 「全档检测」：一次跑完**全部已启用音源**的所有音质档位。
  ///
  /// 以前进来要先选平台、再逐个平台检测；聚合脚本一亮就是六七个源，
  /// 点十次才看完。现在直接进页面，平台之间 3 路并发、平台内全档并发。
  Future<void> _openProbe(PluginManager manager, MusicPlugin plugin) async {
    // 全档检测改为「一次跑完全部平台」：不再让用户先选平台，也不再因为
    // 「这个插件还在加载 / 没有声明源」就挡住 —— 页面自己按已启用音源
    // 分组并发跑，一屏看全部。
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const QualityProbePage()),
    );
  }

  Future<void> _openPluginConfig(
    PluginManager manager,
    MusicPlugin plugin,
  ) async {
    final colors = MiuixTheme.of(context).colors;
    final vars = manager.pluginVars(plugin);
    final keyCtrl = TextEditingController(
      text: vars['key'] ?? (vars.isEmpty ? AppConfig.wanxiangDefaultKey : ''),
    );
    final urlCtrl = TextEditingController(
      text: (plugin is MusicFreePlugin ? (plugin.pluginUrl ?? '') : ''),
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surfaceContainer,
        title: Text('${plugin.displayName} · 插件配置'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              plugin is MusicFreePlugin
                  ? '万象 / 聚合类插件需要导入 Key 才能搜索和取流，填好后保存会立即重新加载。'
                  : '当前音源没有可配置项。若要添加万象音源，在下面填 Key 后点「添加万象音源」。',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: colors.onSurfaceVariantSummary,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: urlCtrl,
              style: const TextStyle(fontSize: 12.5),
              decoration: const InputDecoration(
                labelText: '插件地址（万象 / 聚合源的 .js 链接）',
                hintText: 'https://…/plugins/xx.js',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: keyCtrl,
              autofocus: true,
              style: const TextStyle(fontSize: 13.5),
              decoration: const InputDecoration(
                labelText: 'Key（sk- 开头）',
                hintText: 'sk-xxxxxxxxxxxx',
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () async {
              final m = ScaffoldMessenger.of(context);
              final msg = await manager.addWanxiang(
                keyCtrl.text,
                endpoint: urlCtrl.text,
              );
              if (!mounted) return;
              Navigator.of(dialogContext).pop(false);
              m.showSnackBar(SnackBar(content: Text(msg)));
            },
            child: const Text('添加万象音源'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final msg = await manager.setPluginVars(plugin, {
      'key': keyCtrl.text.trim(),
    });
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _runCheck(MusicPlugin plugin) async {
    setState(() => _checking.add(plugin.id));
    final manager = context.read<PluginManager>();
    try {
      // 插件还没加载完就先等它（之前直接点检测会卡在「检测中」）
      if (plugin.status != PluginStatus.ready) {
        await manager
            .reload(plugin)
            .timeout(const Duration(seconds: 25), onTimeout: () {});
      }
      final results = await _probeSources(plugin);
      // 落雪脚本未声明汽水源时，用内置汽水插件补一条检测结果
      if (plugin is LxPlugin && !plugin.sources.any((e) => e.id == 'sd')) {
        final soda = manager.qishui;
        if (soda != null && soda.status == PluginStatus.ready) {
          final watch = Stopwatch()..start();
          var ok = false;
          var count = 0;
          try {
            final list = await soda
                .search('sd', '晴天', page: 1)
                .timeout(const Duration(seconds: 8));
            ok = list.isNotEmpty;
            count = list.length;
          } catch (_) {}
          watch.stop();
          results.add(
            _SourceCheck(
              name: '汽水音乐',
              id: 'sd',
              state: ok ? _CheckState.ok : _CheckState.fail,
              elapsedMs: watch.elapsedMilliseconds,
              message: ok ? '$count 条' : '不可用',
              qualities: const ['128k', '320k', 'flac'],
            ),
          );
        }
      }
      if (!mounted) return;
      setState(() => _checking.remove(plugin.id));
      _showResult(plugin, results);
    } catch (e) {
      if (!mounted) return;
      setState(() => _checking.remove(plugin.id));
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('检测失败：$e')));
    }
  }

  /// 并行试搜：每个音源独立 8 秒超时，互不阻塞。
  /// 之前串行检测时多个源依次等 12 秒，小易这种源多的插件会长时间卡在「检测中」。
  Future<List<_SourceCheck>> _probeSources(MusicPlugin plugin) async {
    // LX（Master / Master）走沙箱 + 多平台串行取流，本来就慢：
    // 之前统一 8 秒搜索 / 5 秒取流，Master 每次都卡在超时上，
    // 检测结果里就全变成「失败」，看起来像插件没被识别。
    // 检测只用来「判断这个源通不通」，不需要把所有音质都试一遍：
    // 搜索 7s / 取流 4s、最多 3 档，实测 3~5 秒就能出结果。
    // 之前 LX 给到 18s+12s×5 档，点一下检测要等十几秒。
    final isLx = plugin is LxPlugin;
    final searchTimeout = Duration(seconds: isLx ? 7 : 5);
    final urlTimeout = Duration(seconds: isLx ? 4 : 3);
    final maxQuals = 3;
    final futures = <Future<_SourceCheck>>[];
    for (final source in plugin.sources) {
      if (!source.searchable) {
        futures.add(
          Future.value(
            _SourceCheck(
              name: source.name,
              id: source.id,
              state: _CheckState.skip,
              message: '仅取流',
              qualities: List<String>.from(source.qualities),
            ),
          ),
        );
        continue;
      }
      futures.add(() async {
        final watch = Stopwatch()..start();
        try {
          final tracks = await plugin
              .search(source.id, '晴天', page: 1)
              .timeout(searchTimeout);
          // 实搜到的第一首：给出「歌名 - 歌手」，再把该音源声明的**每一档音质**
          // 都真取一次流，报告「这一档到底能不能拿到」。并发测，最多 6 档，
          // 每档 5 秒超时，避免个别平台卡住整轮检测。
          var song = '';
          var quality = '';
          var urlOk = false;
          var okQuals = <String>[];
          if (tracks.isNotEmpty) {
            final first = tracks.first;
            song = first.artist.isEmpty
                ? first.title
                : '${first.title} - ${first.artist}';
            final quals = source.qualities.isEmpty
                ? <String>['320k']
                : source.qualities.take(maxQuals).toList();
            final hits = await Future.wait(
              quals.map((q) async {
                try {
                  final url = await plugin
                      .resolveUrl(first, q)
                      .timeout(urlTimeout);
                  return url != null && url.trim().isNotEmpty ? q : '';
                } catch (_) {
                  return '';
                }
              }),
            );
            final got = hits.where((e) => e.isNotEmpty).toSet();
            // 按音源声明顺序回排，显示才是「从高到低」或平台自己的顺序
            okQuals = [
              for (final q in quals)
                if (got.contains(q)) q,
            ];
            urlOk = okQuals.isNotEmpty;
            if (okQuals.isNotEmpty) quality = okQuals.last;
          }
          watch.stop();
          return _SourceCheck(
            name: source.name,
            id: source.id,
            state: tracks.isEmpty ? _CheckState.fail : _CheckState.ok,
            elapsedMs: watch.elapsedMilliseconds,
            message: tracks.isEmpty ? '无结果' : '${tracks.length} 条',
            qualities: List<String>.from(source.qualities),
            song: song,
            quality: quality,
            qualityOk: okQuals,
            urlOk: urlOk,
          );
        } catch (e) {
          watch.stop();
          return _SourceCheck(
            name: source.name,
            id: source.id,
            state: _CheckState.fail,
            elapsedMs: watch.elapsedMilliseconds,
            message: e is TimeoutException ? '超时' : '$e',
            qualities: List<String>.from(source.qualities),
          );
        }
      }());
    }
    final results = await Future.wait(futures);
    // 保持插件声明的音源顺序
    final order = {
      for (var i = 0; i < plugin.sources.length; i++) plugin.sources[i].id: i,
    };
    results.sort((a, b) => (order[a.id] ?? 0).compareTo(order[b.id] ?? 0));
    return results;
  }

  void _showResult(MusicPlugin plugin, List<_SourceCheck> results) {
    final colors = MiuixTheme.of(context).colors;
    final okCount = results.where((e) => e.state == _CheckState.ok).length;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: colors.surfaceContainer,
      // 音源多 + 每行两三行文字，结果列表要能上下滑动
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(sheetContext).size.height * 0.82,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${plugin.displayName} 检测结果',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.onSurface,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Text(
                            '$okCount/${results.length} 可用',
                            style: TextStyle(
                              color: colors.onSurfaceVariantSummary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    for (final result in results)
                      ListTile(
                        dense: true,
                        leading: SizedBox(
                          width: 34,
                          height: 34,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              PlatformIcon(
                                platform: detectPlatform([
                                  result.name,
                                  result.id,
                                ]),
                                size: 30,
                                showTile: false,
                              ),
                              Positioned(
                                right: -2,
                                bottom: -2,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: colors.surfaceContainer,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    result.state == _CheckState.ok
                                        ? Icons.check_circle_rounded
                                        : result.state == _CheckState.skip
                                        ? Icons.remove_circle_outline_rounded
                                        : Icons.error_outline_rounded,
                                    size: 14,
                                    color: result.state == _CheckState.ok
                                        ? const Color(0xFF31C27C)
                                        : result.state == _CheckState.skip
                                        ? colors.outline
                                        : colors.error,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        title: Text(
                          result.name,
                          style: TextStyle(
                            color: colors.onSurface,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: result.detail.isEmpty
                            ? null
                            : Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  result.detail,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color:
                                        result.urlOk ||
                                            result.state != _CheckState.ok
                                        ? colors.onSurfaceVariantSummary
                                        : colors.onSurfaceVariantSummary,
                                    fontSize: 11.5,
                                    height: 1.4,
                                  ),
                                ),
                              ),
                        trailing: Text(
                          result.state == _CheckState.ok
                              ? '${result.elapsedMs} ms'
                              : (result.message ?? '失败'),
                          style: TextStyle(
                            color: colors.onSurfaceVariantSummary,
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ],
          ),
        ),
      ),
    );
  }
}

class _ImportCard extends StatelessWidget {
  const _ImportCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.onLongPress,
    this.busy = false,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: BoxDecoration(
          color: colors.surfaceContainer,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(12),
              ),
              child: busy
                  ? Padding(
                      padding: const EdgeInsets.all(11),
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: iconColor,
                      ),
                    )
                  : Icon(icon, size: 21, color: iconColor),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 11,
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
}
