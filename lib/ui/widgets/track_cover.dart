import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/net_image.dart';

class TrackCover extends StatefulWidget {
  const TrackCover({
    super.key,
    required this.url,
    this.size = 48,
    this.radius = 12,
    this.shadow = false,
  });

  final String? url;
  final double size;
  final double radius;

  /// 极淡的低透明度投影，让卡片从白底上浮，不与背景融在一起。
  final bool shadow;

  @override
  State<TrackCover> createState() => _TrackCoverState();
}

class _TrackCoverState extends State<TrackCover> {
  /// 归一化（缩尺寸 / 升协议）后的地址加载失败时，回退到**原图地址**再试一次。
  /// 部分图床不吃 `param=` / `crop-center=` 这类缩图参数，或者 https 不通，
  /// 以前一失败就只剩灰块；回退原地址能把这些封面救回来。
  bool _rawFallback = false;

  @override
  void didUpdateWidget(covariant TrackCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) _rawFallback = false;
  }

  Widget _placeholder(double size, double radius) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF3A3F52), Color(0xFF23262F)],
      ),
    ),
    child: Icon(
      Icons.music_note_rounded,
      size: size * 0.42,
      color: Colors.white.withValues(alpha: 0.55),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final radius = widget.radius;
    final placeholder = _placeholder(size, radius);

    final source = widget.url;
    // 本地音乐封面是缓存目录里的文件（file:// 或绝对路径），
    // CachedNetworkImage 只认 http(s)，这里单独走 Image.file。
    final localPath = source == null
        ? null
        : (source.startsWith('file://')
              ? source.substring(7)
              : (source.startsWith('/') ? source : null));
    final normalized = (source == null || source.isEmpty)
        ? source
        : normalizeCoverUrl(source);
    final target = (_rawFallback && source != null && source.isNotEmpty)
        ? source
        : normalized;
    final image = target == null || target.isEmpty
        ? placeholder
        : ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: localPath != null
                ? Image.file(
                    File(localPath),
                    width: size,
                    height: size,
                    fit: BoxFit.cover,
                    cacheWidth: (size * 3).round().clamp(64, 720),
                    errorBuilder: (_, __, ___) => placeholder,
                  )
                : CachedNetworkImage(
                    key: ValueKey<String>(target),
                    imageUrl: target,
                    httpHeaders: imageHeaders(target),
                    width: size,
                    height: size,
                    fit: BoxFit.cover,
                    // 列表里的封面只做极短的淡入（100ms）：默认 500ms 会让每个
                    // 新出现的行各起一个动画，快速滑动时几十条 Opacity 叠加，
                    // 帧时间直接翻倍。留 100ms 是为了「滑回来的封面重新解码」时
                    // 不再硬切一下，看起来是柔和过渡。
                    fadeInDuration: const Duration(milliseconds: 100),
                    // 按显示尺寸解码：38px 的封面不再解 1000px 原图，直接减内存与掉帧
                    memCacheWidth: (size * 3).round().clamp(64, 720),
                    placeholder: (_, __) => placeholder,
                    errorWidget: (_, __, ___) {
                      // 归一化地址失败 → 换原图地址重试一次（只重试一次）。
                      if (!_rawFallback &&
                          source != null &&
                          source.isNotEmpty &&
                          normalized != source) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted && !_rawFallback) {
                            setState(() => _rawFallback = true);
                          }
                        });
                      }
                      return placeholder;
                    },
                  ),
          );

    if (!widget.shadow) return image;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 8,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: image,
    );
  }
}
