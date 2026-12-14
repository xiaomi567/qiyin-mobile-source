import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../services/hx_tuning.dart';
import '../../services/player_service.dart';
import '../../services/settings_store.dart';
import '../widgets/page_bg.dart';
import '../../platform/app_form.dart';

/// 栖音调音Pro：苹果 / Bose / JBL / Harman / DY 五家品牌调音，叠加在 SP 音频输出的均衡器上。
class HxAudioProPage extends StatelessWidget {
  const HxAudioProPage({super.key});

  Future<void> _pick(
    BuildContext context,
    SettingsStore settings,
    int index,
  ) async {
    await settings.setHxTuning(index);
    if (!context.mounted) return;
    await context
        .read<PlayerService>()
        .applyHxTuning(index, settings.hxStrength);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(index == 0
            ? '已关闭调音，回到原声'
            : '已切换调音：${hxTunings[index].name}'),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    final colors = MiuixTheme.of(context).colors;
    final current = settings.hxTuning.clamp(0, hxTunings.length - 1);
    final strength = settings.hxStrength;

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded, color: colors.onSurface),
        ),
        title: Text(
          '栖音调音Pro',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 6, 18, 40),
        children: [
          Row(
            children: [
              Text(
                '品牌调音',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  hxTunings[current].name,
                  style: TextStyle(
                    color: colors.primary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            current == 0
                ? (DeviceForm.current == AppForm.car
                      ? '车内声学版曲线：低频收、中频托、高频柔，行车更耐听'
                      : '五套 house sound，选一个即可听到区别')
                : (DeviceForm.current == AppForm.car
                      ? '已生效 · 车机版按车厢声场校正，优先于「声效」预设'
                      : '已生效，优先于「声效」里的均衡器预设'),
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 16),
          _tuningGrid(
            context: context,
            settings: settings,
            colors: colors,
            start: 0,
            count: kPhoneTuningStart,
            current: current,
          ),
          const SizedBox(height: 22),
          Row(
            children: [
              Text(
                '手机调音',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '按机型还原',
                  style: TextStyle(
                    color: colors.primary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '按各机型外放的实测音色取向还原：同一首歌，能听出「这是哪台手机的声音」',
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 14),
          _tuningGrid(
            context: context,
            settings: settings,
            colors: colors,
            start: kPhoneTuningStart,
            count: kPhoneTunings.length,
            current: current,
          ),
          const SizedBox(height: 18),
          MiuixSmallTitle('调音强度'),
          MiuixCard(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '曲线比例',
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${(strength * 100).round()}%',
                        style: TextStyle(
                          color: colors.primary,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    value: strength,
                    divisions: 20,
                    label: '${(strength * 100).round()}%',
                    onChanged: current == 0
                        ? null
                        : (v) => settings.setHxStrength(v),
                    onChangeEnd: current == 0
                        ? null
                        : (v) => context
                            .read<PlayerService>()
                            .applyHxTuning(current, v),
                  ),
                  Text(
                    '强度按比例缩放整条曲线：100% 为厂商原味，调低则更接近原声，'
                    '觉得低频过头或高频太亮时往下拉即可。',
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 11.5,
                      height: 1.55,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
            child: Text(
              '品牌调音与手机调音共用一个入口，二者只能选一个，且优先于「声效」预设。'
              '每套调音包含四段处理：均衡器曲线（按频点插值）→ 低频增强（BassBoost，'
              '小喇叭也能听出鼓点下压）→ 声场展宽（Virtualizer，人声与乐器分层、发通透）'
              '→ 响度补偿（LoudnessEnhancer，解决「声音小」这一项）。'
              '手机调音按各机型外放音色还原，不代表厂商原厂参数。',
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 11.5,
                height: 1.65,
              ),
            ),
          ),
        ],
      ),
    );
  }  Widget _tuningGrid({
    required BuildContext context,
    required SettingsStore settings,
    required dynamic colors,
    required int start,
    required int count,
    required int current,
  }) {
    return GridView.builder(

        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 0.86,
        ),
        itemCount: count,
        itemBuilder: (context, index) {
          final tuning = hxTunings[start + index];
          final global = start + index;
          final selected = global == current;
          return GestureDetector(
        onTap: () => _pick(context, settings, global),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.surfaceContainer,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? colors.primary : Colors.transparent,
              width: 1.4,
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x0A000000),
                blurRadius: 10,
                offset: Offset(0, 3),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      tuning.brand,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected
                            ? colors.primary
                            : colors.onSurface
                                .withValues(alpha: 0.72),
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ),
                  if (selected)
                    Icon(Icons.check_circle_rounded,
                        size: 16, color: colors.primary),
                ],
              ),
              const SizedBox(height: 6),
              SizedBox(
                height: 34,
                width: double.infinity,
                child: CustomPaint(
                  painter: _CurvePainter(
                    gains: tuning.gains,
                    color: selected
                        ? colors.primary
                        : colors.onSurfaceVariantSummary,
                    fill: selected
                        ? colors.primary.withValues(alpha: 0.14)
                        : colors.onSurfaceVariantSummary
                            .withValues(alpha: 0.10),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                tuning.name,
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Expanded(
                child: Text(
                  tuning.description,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11.5,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),
          );
        },
          );
  }
}

/// 频响曲线缩略图：把 -1~1 的增益画成一条平滑折线。
class _CurvePainter extends CustomPainter {
  _CurvePainter({required this.gains, required this.color, required this.fill});

  final List<double> gains;
  final Color color;
  final Color fill;

  @override
  void paint(Canvas canvas, Size size) {
    if (gains.isEmpty) return;
    final path = Path();
    final points = <Offset>[];
    final step = size.width / (gains.length - 1);
    for (var i = 0; i < gains.length; i++) {
      final x = step * i;
      final y = size.height / 2 - gains[i] * size.height * 0.42;
      points.add(Offset(x, y));
    }
    path.moveTo(points.first.dx, points.first.dy);
    for (var i = 1; i < points.length; i++) {
      final prev = points[i - 1];
      final cur = points[i];
      final midX = (prev.dx + cur.dx) / 2;
      path.cubicTo(midX, prev.dy, midX, cur.dy, cur.dx, cur.dy);
    }

    // 中线
    canvas.drawLine(
      Offset(0, size.height / 2),
      Offset(size.width, size.height / 2),
      Paint()
        ..color = color.withValues(alpha: 0.18)
        ..strokeWidth = 1,
    );

    // 填充
    final area = Path.from(path)
      ..lineTo(size.width, size.height / 2)
      ..lineTo(0, size.height / 2)
      ..close();
    canvas.drawPath(area, Paint()..color = fill);

    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _CurvePainter old) =>
      old.color != color || old.fill != fill || old.gains != gains;
}
