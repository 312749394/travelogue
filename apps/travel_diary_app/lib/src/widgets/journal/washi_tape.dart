import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// 和纸胶带装饰：半透明暖黄底 + 斜纹，自带 -8° 倾斜。
class WashiTape extends StatelessWidget {
  const WashiTape({super.key, this.width = 64, this.height = 20});

  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Transform.rotate(
      angle: -0.14, // ≈ -8°
      child: CustomPaint(
        size: Size(width, height),
        painter: _WashiTapePainter(),
      ),
    );
  }
}

class _WashiTapePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()..color = AppColors.tape.withValues(alpha: 0.85);
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(2),
    );
    canvas.drawRRect(rrect, bg);
    // 斜纹
    final line = Paint()
      ..color = Colors.white.withValues(alpha: 0.35)
      ..strokeWidth = 3;
    for (var x = -size.height; x < size.width + size.height; x += 10) {
      canvas.drawLine(
        Offset(x, size.height),
        Offset(x + size.height, 0),
        line,
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
