import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import 'hand_drawn.dart';

/// 手绘波浪分隔线：陶土色笔触，多遍叠出粗细变化，两端渐隐。
///
/// 对齐设计稿：分隔线是随手画的一笔，不是均匀的金色正弦波。
class WavyDivider extends StatelessWidget {
  const WavyDivider({
    super.key,
    this.height = 14,
    this.margin = EdgeInsets.zero,
    this.seed = 11,
  });

  final double height;
  final EdgeInsetsGeometry margin;
  final int seed;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: margin,
      child: CustomPaint(
        size: Size(double.infinity, height),
        painter: _WavyBrushPainter(seed: seed),
      ),
    );
  }
}

class _WavyBrushPainter extends CustomPainter {
  _WavyBrushPainter({required this.seed});

  final int seed;

  Path _wavePath(Size size) {
    final hd = HandDrawn(seed);
    final path = Path();
    const waves = 5;
    final waveW = size.width / waves;
    final midY = size.height / 2;
    path.moveTo(0, midY);
    for (var i = 0; i < waves; i++) {
      final x = i * waveW;
      // 每段波的振幅/相位略有不同，像手画的
      final amp1 = size.height * (0.32 + hd.r(i * 2) * 0.18);
      final amp2 = size.height * (0.32 + hd.r(i * 2 + 1) * 0.18);
      path.quadraticBezierTo(
        x + waveW * (0.22 + hd.r(i) * 0.08),
        midY - amp1,
        x + waveW / 2,
        midY + (hd.r(i + 40) - 0.5) * 2,
      );
      path.quadraticBezierTo(
        x + waveW * (0.72 + hd.r(i + 9) * 0.08),
        midY + amp2,
        x + waveW,
        midY + (hd.r(i + 50) - 0.5) * 2,
      );
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final path = _wavePath(size);
    // 三遍笔触：宽淡打底 → 中等 → 细实收锋，模拟毛笔粗细变化
    const passes = [
      (5.5, 0.16),
      (3.2, 0.30),
      (1.8, 0.75),
    ];
    for (final (w, a) in passes) {
      canvas.drawPath(
        path,
        Paint()
          ..shader = LinearGradient(
            colors: [
              AppColors.primary.withValues(alpha: 0),
              AppColors.primary.withValues(alpha: a),
              AppColors.primary.withValues(alpha: a),
              AppColors.primary.withValues(alpha: 0),
            ],
            stops: const [0, 0.12, 0.88, 1],
          ).createShader(Offset.zero & size)
          ..style = PaintingStyle.stroke
          ..strokeWidth = w
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
    // 末端顿笔小点
    canvas.drawCircle(
      Offset(size.width - 2, size.height / 2),
      2.2,
      Paint()..color = AppColors.primary.withValues(alpha: 0.5),
    );
  }

  @override
  bool shouldRepaint(covariant _WavyBrushPainter oldDelegate) =>
      oldDelegate.seed != seed;
}
