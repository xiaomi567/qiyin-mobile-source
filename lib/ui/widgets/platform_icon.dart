import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 音源平台：插件 / 音源里的名称或 id 自动识别，用于显示品牌图标。
enum MusicPlatform {
  netease,
  qq,
  kugou,
  kuwo,
  migu,
  soda,
  bilibili,
  huawei,
  apple,
  joox,
  bodian,
  unknown,
}

/// 从任意一组字符串（插件名、插件 id、音源 id / 名称）推断平台。
/// 名称优先，其次才是短 id，避免 'sd'、'wy' 这类短串误伤。
MusicPlatform detectPlatform(Iterable<String?> hints) {
  final texts = hints
      .whereType<String>()
      .map((e) => e.trim().toLowerCase())
      .where((e) => e.isNotEmpty)
      .toList();
  if (texts.isEmpty) return MusicPlatform.unknown;

  bool has(List<String> keys) =>
      texts.any((t) => keys.any((k) => t.contains(k)));

  // 长名称优先，避免「酷狗」被「酷我」抢先之类的问题
  if (has(['网易', 'netease', '小易', '163'])) return MusicPlatform.netease;
  if (has(['酷狗', 'kugou', '小酷'])) return MusicPlatform.kugou;
  if (has(['酷我', 'kuwo'])) return MusicPlatform.kuwo;
  if (has(['咪咕', 'migu'])) return MusicPlatform.migu;
  // 汽水歌单里的曲目 source 常是 `qishui_car` / `qishui`，以前只认中文
  // 与 soda / 抖音，拼音写法识别不出来 → 音质页回退到插件名或误判成别的
  // 平台。这里把拼音一并认作汽水。
  if (has(['汽水', 'soda', '抖音', 'douyin', 'qishui'])) {
    return MusicPlatform.soda;
  }
  if (has(['哔哩', 'bilibili', 'b站', 'bili', '小b'])) return MusicPlatform.bilibili;
  if (has(['华为', 'huawei'])) return MusicPlatform.huawei;
  if (has(['apple', '苹果'])) return MusicPlatform.apple;
  if (has(['joox'])) return MusicPlatform.joox;
  if (has(['qq', '小q', 'qq音乐'])) return MusicPlatform.qq;
  // 波点音乐（洛希的「小波」）：id 为 bd，名称含「波点 / Bodian」。
  if (has(['波点', 'bodian', '波点音乐'])) return MusicPlatform.bodian;

  // 导入脚本会给源 id 加前缀（lx2:am / lx3:wy），按「整串」和「末段」
  // 各匹配一次，否则导入的 Apple Music 源图标认不出来。
  bool hasToken(List<String> keys) => texts.any(
    (t) => keys.contains(t) || keys.contains(t.split(':').last),
  );
  if (hasToken(['gdwy'])) return MusicPlatform.netease;
  if (hasToken(['wy'])) return MusicPlatform.netease;
  if (hasToken(['kg'])) return MusicPlatform.kugou;
  if (hasToken(['kw'])) return MusicPlatform.kuwo;
  if (hasToken(['mg'])) return MusicPlatform.migu;
  if (hasToken(['sd', 'qs', 'qishui', 'qishui_car'])) return MusicPlatform.soda;
  if (hasToken(['tx'])) return MusicPlatform.qq;
  if (hasToken(['hw'])) return MusicPlatform.huawei;
  if (hasToken(['bili', 'bilibili'])) return MusicPlatform.bilibili;
  if (hasToken(['apple', 'gdapple', 'am'])) return MusicPlatform.apple;
  if (hasToken(['joox', 'gdjoox', 'jo'])) return MusicPlatform.joox;
  if (hasToken(['bd', 'gdbd'])) return MusicPlatform.bodian;
  return MusicPlatform.unknown;
}

/// 音源平台图标：按网易云 / QQ / 酷狗 / 酷我 / 咪咕 / 汽水 绘制品牌色标记，
/// 与「音源配置」里的截图风格一致（简笔 logo，不引入外部图片资源）。
class PlatformIcon extends StatelessWidget {
  const PlatformIcon({
    super.key,
    required this.platform,
    this.size = 46,
    this.showTile = true,
  });

  final MusicPlatform platform;
  final double size;

  /// 是否画圆角底板（列表里用 true，小标签里用 false）。
  final bool showTile;

  @override
  Widget build(BuildContext context) {
    // 官方 App 图标优先：网易云 / QQ 音乐 / 汽水音乐 / Apple Music 直接用
    // 应用商店的官方图标（自带底色与圆角），比手绘更还原。
    final asset = _officialAssets[platform];
    if (asset != null) {
      final radius = BorderRadius.circular(size * 0.225);
      return SizedBox(
        width: size,
        height: size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              // 小尺寸下白底图标（Apple Music / QQ）容易和浅色胶囊融在一起，
              // 加深一点点描边把轮廓交代清楚。
              color: size >= 24 ? const Color(0x1F000000) : const Color(0x33000000),
              width: size >= 24 ? 0.8 : 0.7,
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0x14000000),
                blurRadius: size * 0.10,
                offset: Offset(0, size * 0.02),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: radius,
            child: Image.asset(
              asset,
              width: size,
              height: size,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.high,
              isAntiAlias: true,
              gaplessPlayback: true,
            ),
          ),
        ),
      );
    }
    final tint = tintOf(platform);
    return Container(
      width: size,
      height: size,
      decoration: showTile
          ? BoxDecoration(
              color: tint.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(size * 0.3),
            )
          : null,
      child: CustomPaint(
        painter: _PlatformPainter(platform),
        size: Size.square(size),
      ),
    );
  }

  /// 官方图标资源（来自 App Store / 官网的官方 App 图标，已烘焙圆角）。
  static const Map<MusicPlatform, String> _officialAssets = {
    MusicPlatform.netease: 'assets/platform/netease.png',
    MusicPlatform.qq: 'assets/platform/qq.png',
    MusicPlatform.kugou: 'assets/platform/kugou.png',
    MusicPlatform.kuwo: 'assets/platform/kuwo.png',
    MusicPlatform.migu: 'assets/platform/migu.png',
    MusicPlatform.soda: 'assets/platform/soda.png',
    MusicPlatform.apple: 'assets/platform/apple.png',
    MusicPlatform.joox: 'assets/platform/joox.png',
  };

  /// 该平台是否有官方图标资源（供其它页面判断是否还需要画底色）。
  static bool hasOfficialIcon(MusicPlatform p) => _officialAssets.containsKey(p);

  /// 平台主色（供检测页 / 徽标复用）。
  static Color tintOf(MusicPlatform p) => switch (p) {
        MusicPlatform.netease => const Color(0xFFE23A34),
        MusicPlatform.qq => const Color(0xFFF7C544),
        MusicPlatform.kugou => const Color(0xFF2E7BE0),
        MusicPlatform.kuwo => const Color(0xFFFFB300),
        MusicPlatform.migu => const Color(0xFFE8386D),
        MusicPlatform.soda => const Color(0xFF3ED2A0),
        MusicPlatform.bilibili => const Color(0xFFFB7299),
        MusicPlatform.huawei => const Color(0xFFCF0A2C),
        MusicPlatform.apple => const Color(0xFFFA2B4C),
        MusicPlatform.joox => const Color(0xFF22C55E),
        MusicPlatform.bodian => const Color(0xFF8B5CF6),
        MusicPlatform.unknown => const Color(0xFF7A8194),
      };
}

class _PlatformPainter extends CustomPainter {
  _PlatformPainter(this.platform);

  final MusicPlatform platform;

  @override
  void paint(Canvas canvas, Size size) {
    final box = size.shortestSide * 0.66;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(box);

    switch (platform) {
      case MusicPlatform.netease:
        _netease(canvas);
      case MusicPlatform.qq:
        _qq(canvas);
      case MusicPlatform.kugou:
        _kugou(canvas);
      case MusicPlatform.kuwo:
        _kuwo(canvas);
      case MusicPlatform.migu:
        _migu(canvas);
      case MusicPlatform.soda:
        _soda(canvas);
      case MusicPlatform.bilibili:
        _bili(canvas);
      case MusicPlatform.huawei:
        _generic(canvas);
      case MusicPlatform.apple:
        _apple(canvas);
      case MusicPlatform.joox:
        _joox(canvas);
      case MusicPlatform.bodian:
        _bodian(canvas);
      case MusicPlatform.unknown:
        _generic(canvas);
    }
    canvas.restore();
  }

  Paint _fill(Color c) => Paint()
    ..color = c
    ..isAntiAlias = true
    ..style = PaintingStyle.fill;

  Paint _butt(Color c, double w) => Paint()
    ..color = c
    ..isAntiAlias = true
    ..strokeWidth = w
    ..strokeCap = StrokeCap.butt
    ..strokeJoin = StrokeJoin.miter
    ..style = PaintingStyle.stroke;

  Paint _stroke(Color c, double w) => Paint()
    ..color = c
    ..isAntiAlias = true
    ..strokeWidth = w
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..style = PaintingStyle.stroke;

  /// 哔哩哔哩：小电视（圆角屏 + 两只眼睛 + 头顶天线）。
  void _bili(Canvas canvas) {
    final c = const Color(0xFFFB7299);
    final screen = RRect.fromRectAndRadius(
      const Rect.fromLTRB(-0.46, -0.30, 0.46, 0.40),
      const Radius.circular(0.14),
    );
    canvas.drawRRect(screen, _stroke(c, 0.10));
    // 天线
    canvas.drawLine(const Offset(-0.22, -0.30), const Offset(-0.34, -0.48),
        _stroke(c, 0.09));
    canvas.drawLine(const Offset(0.22, -0.30), const Offset(0.34, -0.48),
        _stroke(c, 0.09));
    // 眼睛
    canvas.drawCircle(const Offset(-0.17, 0.02), 0.075, _fill(c));
    canvas.drawCircle(const Offset(0.17, 0.02), 0.075, _fill(c));
    // 嘴巴
    canvas.drawLine(const Offset(-0.14, 0.24), const Offset(0.14, 0.24),
        _stroke(c, 0.08));
  }

  /// 简笔音符：圆头 + 竖杆 + 顶部旗子。
  void _note(Canvas canvas, Color color, {double dx = 0, double dy = 0}) {
    canvas.save();
    canvas.translate(dx, dy);
    canvas.drawCircle(const Offset(-0.10, 0.20), 0.15, _fill(color));
    canvas.drawLine(const Offset(0.03, 0.16), const Offset(0.03, -0.30),
        _stroke(color, 0.09));
    final flag = Path()
      ..moveTo(0.03, -0.30)
      ..quadraticBezierTo(0.26, -0.28, 0.24, -0.06);
    canvas.drawPath(flag, _stroke(color, 0.09));
    canvas.restore();
  }

  /// 网易云音乐：红色粗圆环（左上开口带卷尾）+ 环内「6」形音符。
  void _netease(Canvas canvas) {
    const red = Color(0xFFE8342B);
    // 外圈：左上留口，顺时针绕一圈
    canvas.drawArc(
      Rect.fromCircle(center: const Offset(0, 0.04), radius: 0.42),
      3.68,
      5.30,
      false,
      _stroke(red, 0.115),
    );
    // 开口处的向心卷尾
    final tail = Path()
      ..moveTo(-0.36, -0.19)
      ..quadraticBezierTo(-0.33, -0.40, -0.08, -0.41);
    canvas.drawPath(tail, _stroke(red, 0.105));
    // 环内「6」：下方小环 + 上挑符干 + 顶部小卷
    canvas.drawArc(
      Rect.fromCircle(center: const Offset(-0.03, 0.16), radius: 0.145),
      0.60,
      5.20,
      false,
      _stroke(red, 0.10),
    );
    final stem = Path()
      ..moveTo(0.10, 0.12)
      ..quadraticBezierTo(0.16, -0.10, 0.14, -0.24)
      ..quadraticBezierTo(0.13, -0.38, 0.30, -0.33);
    canvas.drawPath(stem, _stroke(red, 0.10));
  }

  /// QQ 音乐：黄色圆底 + 绿色音符（符头 + 粗符干 + 实心符尾）。
  void _qq(Canvas canvas) {
    final bg = Paint()
      ..isAntiAlias = true
      ..shader = ui.Gradient.linear(
        const Offset(-0.2, -0.42),
        const Offset(0.2, 0.46),
        const [Color(0xFFFFE04D), Color(0xFFFFC900)],
      );
    canvas.drawCircle(const Offset(0, 0.02), 0.48, bg);
    const green = Color(0xFF2BB98A);
    // 符头
    canvas.drawCircle(const Offset(-0.16, 0.24), 0.185, _fill(green));
    // 符干
    canvas.drawLine(
      const Offset(-0.02, 0.20),
      const Offset(0.07, -0.24),
      _butt(green, 0.15),
    );
    // 符尾：从符干顶端向右上扫出的实心旗
    final flag = Path()
      ..moveTo(0.02, -0.15)
      ..lineTo(0.26, -0.50)
      ..quadraticBezierTo(0.37, -0.22, 0.30, 0.02)
      ..lineTo(0.07, -0.09)
      ..close();
    canvas.drawPath(flag, _fill(green));
  }

  /// 酷狗音乐：蓝色细圆环 + 蓝色几何 K。
  void _kugou(Canvas canvas) {
    const blue = Color(0xFF2E86E8);
    canvas.drawCircle(const Offset(0, 0.02), 0.46, _stroke(blue, 0.055));
    // 竖笔
    canvas.drawLine(
      const Offset(-0.155, -0.30),
      const Offset(-0.155, 0.30),
      _butt(blue, 0.15),
    );
    // 两斜笔：方头，交汇在竖笔右侧
    canvas.drawLine(
      const Offset(-0.075, -0.005),
      const Offset(0.21, -0.30),
      _butt(blue, 0.14),
    );
    canvas.drawLine(
      const Offset(-0.075, 0.005),
      const Offset(0.22, 0.30),
      _butt(blue, 0.14),
    );
  }

  /// 酷我音乐：黄色圆角方底 + 橙色细环 + 橙色字标（竖笔 + 三角臂）+ 左上青点。
  void _kuwo(Canvas canvas) {
    const yellow = Color(0xFFFFC61E);
    const orange = Color(0xFFF7941D);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-0.5, -0.5, 1.0, 1.0),
        const Radius.circular(0.235),
      ),
      _fill(yellow),
    );
    canvas.drawCircle(const Offset(0, 0.04), 0.345, _stroke(orange, 0.05));
    // 竖笔
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-0.225, -0.205, 0.125, 0.45),
        const Radius.circular(0.055),
      ),
      _fill(orange),
    );
    // 两条圆头粗臂：中间留出的黄底正好形成「◁」，与官方字标一致
    canvas.drawLine(
      const Offset(-0.09, -0.01),
      const Offset(0.20, -0.27),
      _stroke(orange, 0.135),
    );
    canvas.drawLine(
      const Offset(-0.09, 0.01),
      const Offset(0.20, 0.28),
      _stroke(orange, 0.135),
    );
    // 左上角青色小圆点
    canvas.drawCircle(
      const Offset(-0.33, -0.35),
      0.078,
      _fill(const Color(0xFF29C4E8)),
    );
  }

  /// 咪咕音乐：玫红圆角方底 + 白色耳机（耳罩 + 头梁 + 中间留白）。
  void _migu(Canvas canvas) {
    const pink = Color(0xFFF0356B);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-0.5, -0.5, 1.0, 1.0),
        const Radius.circular(0.235),
      ),
      _fill(pink),
    );
    // 中间留白（略靠下，让上方头梁成为独立轮廓）
    canvas.drawCircle(const Offset(0, 0.10), 0.205, _fill(Colors.white));
    // 头梁
    canvas.drawArc(
      Rect.fromCircle(center: const Offset(0, 0.10), radius: 0.30),
      3.42,
      2.60,
      false,
      _stroke(Colors.white, 0.10),
    );
    // 两侧耳罩
    canvas.drawCircle(const Offset(-0.285, 0.10), 0.105, _fill(Colors.white));
    canvas.drawCircle(const Offset(0.285, 0.10), 0.105, _fill(Colors.white));
  }

  /// 汽水音乐：绿渐变球体 + 斜穿球体的浅色环带（两端伸出）。
  void _soda(Canvas canvas) {
    final ball = Paint()
      ..isAntiAlias = true
      ..shader = ui.Gradient.linear(
        const Offset(-0.22, -0.40),
        const Offset(0.12, 0.46),
        const [Color(0xFF8CE87F), Color(0xFF22C8B4)],
      );
    canvas.drawCircle(Offset.zero, 0.40, ball);
    canvas.save();
    canvas.rotate(-0.14);
    // 球体内部的浅色带
    canvas.drawLine(
      const Offset(-0.30, -0.01),
      const Offset(0.30, -0.01),
      Paint()
        ..isAntiAlias = true
        ..color = const Color(0xFFEDFFF6).withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.07,
    );
    // 伸出去的两端细线
    canvas.drawLine(
      const Offset(-0.56, -0.02),
      const Offset(0.56, -0.02),
      Paint()
        ..isAntiAlias = true
        ..color = const Color(0xFFC8F7E2).withValues(alpha: 0.95)
        ..strokeWidth = 0.026
        ..strokeCap = StrokeCap.round,
    );
    canvas.restore();
  }

  /// Apple Music：红粉渐变圆底 + 白色音符。
  void _apple(Canvas canvas) {
    final paint = Paint()
      ..isAntiAlias = true
      ..shader = ui.Gradient.linear(
        const Offset(-0.3, -0.3),
        const Offset(0.3, 0.3),
        const [Color(0xFFFF5C7A), Color(0xFFE01B3C)],
      );
    canvas.drawCircle(Offset.zero, 0.40, paint);
    _note(canvas, Colors.white);
  }

  /// JOOX：绿色圆底 + 白色音符。
  void _joox(Canvas canvas) {
    canvas.drawCircle(Offset.zero, 0.40, _fill(const Color(0xFF22C55E)));
    _note(canvas, Colors.white);
  }

  /// 波点音乐官方 logo：青绿圆角方底 + 粗黑 b（白色负形）+
  /// 播放三角 + 右上角小圆徽标。与热更 JS 里 sources.bd.icon 同源。
  void _bodian(Canvas canvas) {
    const green = Color(0xFF0AE9A8);
    const black = Color(0xFF0B0B0B);
    // 圆角方底
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-0.5, -0.5, 1.0, 1.0),
        const Radius.circular(0.235),
      ),
      _fill(green),
    );
    // 粗黑 b：左竖 + 右下圆肚
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-0.3125, -0.3594, 0.1875, 0.7188),
        const Radius.circular(0.094),
      ),
      _fill(black),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-0.1875, -0.1406, 0.4688, 0.5),
        const Radius.circular(0.25),
      ),
      _fill(black),
    );
    // 白色 b 负形（在黑块内缩一圈）
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-0.2578, -0.3047, 0.1406, 0.625),
        const Radius.circular(0.070),
      ),
      _fill(Colors.white),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-0.1406, -0.0859, 0.3594, 0.3984),
        const Radius.circular(0.199),
      ),
      _fill(Colors.white),
    );
    // 播放三角
    final tri = Path()
      ..moveTo(-0.047, 0.023)
      ..lineTo(-0.047, 0.180)
      ..lineTo(0.078, 0.102)
      ..close();
    canvas.drawPath(tri, _fill(black));
    // 右上角小圆徽标：黑圆 + 两个对角青绿扇形 + 白心
    const badge = Offset(0.289, -0.297);
    canvas.drawCircle(badge, 0.109, _fill(black));
    canvas.drawArc(
      Rect.fromCircle(center: badge, radius: 0.101),
      -1.5708,
      1.5708,
      true,
      _fill(green),
    );
    canvas.drawArc(
      Rect.fromCircle(center: badge, radius: 0.101),
      1.5708,
      1.5708,
      true,
      _fill(green),
    );
    canvas.drawCircle(badge, 0.034, _fill(Colors.white));
  }

  void _generic(Canvas canvas) {
    const grey = Color(0xFF8A90A2);
    canvas.drawCircle(Offset.zero, 0.40, _stroke(grey, 0.08));
    _note(canvas, grey);
  }

  @override
  bool shouldRepaint(covariant _PlatformPainter oldDelegate) =>
      oldDelegate.platform != platform;
}
