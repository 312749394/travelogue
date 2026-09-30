import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// 手绘波浪分隔线：line→gold 渐变，两端渐隐。
class WavyDivider extends StatelessWidget {
  const WavyDivider({super.key, this.height = 12, this.margin = EdgeInsets.zero});

  final double height;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: margin,
      child: CustomPaint(
        size: Size(double.infinity, height),
        painter: _WavyPainter(),
      ),
    );
  }
}

class _WavyPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    const waves = 6;
    final waveW = size.width / waves;
    path.moveTo(0, size.height / 2);
    for (var i = 0; i < waves; i++) {
      final x = i * waveW;
      path.quadraticBezierTo(
        x + waveW / 4,
        0,
        x + waveW / 2,
        size.height / 2,
      );
      path.quadraticBezierTo(
        x + waveW * 3 / 4,
        size.height,
        x + waveW,
        size.height / 2,
      );
    }
    final paint = Paint()
      ..shader = LinearGradient(
        colors: [
          AppColors.border.withValues(alpha: 0),
          AppColors.gold.withValues(alpha: 0.8),
          AppColors.gold.withValues(alpha: 0.8),
          AppColors.border.withValues(alpha: 0),
        ],
        stops: const [0, 0.15, 0.85, 1],
      ).createShader(Offset.zero & size)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
