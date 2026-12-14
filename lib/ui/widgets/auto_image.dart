import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/net_image.dart';

/// 封面 / 背景图统一入口：自动区分「本地文件」和「网络图片」。
///
/// 本地音乐的封面是从音频文件里抠出来的 jpg（`file:///...`），
/// CachedNetworkImage 只认 http(s)，直接用会一直显示占位图 ——
/// 播放页/歌词页大背景就是这么空掉的。
class AutoImage extends StatelessWidget {
  const AutoImage({
    super.key,
    required this.imageUrl,
    this.httpHeaders,
    this.fit,
    this.alignment = Alignment.center,
    this.width,
    this.height,
    this.fadeInDuration = const Duration(milliseconds: 200),
    this.memCacheWidth,
    this.placeholder,
    this.errorWidget,
  });

  final String imageUrl;
  final Map<String, String>? httpHeaders;
  final BoxFit? fit;
  final Alignment alignment;
  final double? width;
  final double? height;
  final Duration fadeInDuration;
  final int? memCacheWidth;
  final Widget Function(BuildContext, String)? placeholder;
  final Widget Function(BuildContext, String, Object)? errorWidget;

  static String? localPathOf(String url) {
    if (url.startsWith('file://')) return url.substring(7);
    if (url.startsWith('/')) return url;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final local = localPathOf(imageUrl);
    if (local != null) {
      return Image.file(
        File(local),
        fit: fit,
        alignment: alignment,
        width: width,
        height: height,
        cacheWidth: memCacheWidth,
        errorBuilder: (c, e, s) => errorWidget?.call(c, imageUrl, e) ??
            const SizedBox.expand(),
      );
    }
    return CachedNetworkImage(
      // 与列表封面同一套归一化：http→https（部分机型禁明文）、缩尺寸。
      // 之前大封面直接用原始地址，http 图在 Android 9+ 会被系统拦掉，
      // 播放页/歌词页大封面就是这么空掉的。
      imageUrl: normalizeCoverUrl(imageUrl),
      httpHeaders: httpHeaders ?? imageHeaders(normalizeCoverUrl(imageUrl)),
      fit: fit,
      alignment: alignment,
      width: width,
      height: height,
      fadeInDuration: fadeInDuration,
      memCacheWidth: memCacheWidth,
      placeholder: placeholder,
      errorWidget: errorWidget ?? (_, __, ___) => const SizedBox.expand(),
    );
  }
}
