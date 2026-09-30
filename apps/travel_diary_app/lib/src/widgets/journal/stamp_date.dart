import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// 圆形印章日期：陶土红双圈 + 日期文字，轻微做旧感。
class StampDate extends StatelessWidget {
  const StampDate({super.key, required this.text, this.diameter = 64});

  final String text;
  final double diameter;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: diameter,
      height: diameter,
      child: CustomPaint(
        painter: _StampPainter(),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.primary,
                fontSize: diameter * 0.2,
                fontWeight: FontWeight.w700,
                height: 1.25,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StampPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2 - 2;
    final outer = Paint()
      ..color = AppColors.primary
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    canvas.drawCircle(c, r, outer);
    // 内虚线圈（做旧感）
    final inner = Paint()
      ..color = AppColors.primary.withValues(alpha: 0.7)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    const dash = 4.0;
    const gap = 3.0;
    final innerR = r - 5;
    var angle = 0.0;
    while (angle < 6.2832) {
      final sweep = dash / innerR;
      canvas.drawArc(
        Rect.fromCircle(center: c, radius: innerR),
        angle,
        sweep,
        false,
        inner,
      );
      angle += sweep + gap / innerR;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
