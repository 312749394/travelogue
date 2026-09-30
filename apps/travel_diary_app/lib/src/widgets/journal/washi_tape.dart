import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import 'hand_drawn.dart';

/// 和纸胶带装饰：半透明暖黄底 + 图案（斜纹/圆点）+ 手撕边，自带 -8° 倾斜。
class WashiTape extends StatelessWidget {
  const WashiTape({
    super.key,
    this.width = 64,
    this.height = 20,
    this.dots = false,
    this.seed = 5,
  });

  final double width;
  final double height;
  final bool dots;
  final int seed;

  @override
  Widget build(BuildContext context) {
    return Transform.rotate(
      angle: -0.14, // ≈ -8°
      child: CustomPaint(
        size: Size(width, height),
        painter: _WashiTapePainter(dots: dots, seed: seed),
      ),
    );
  }
}

class _WashiTapePainter extends CustomPainter {
  _WashiTapePainter({required this.dots, required this.seed});

  final bool dots;
  final int seed;

  /// 两端手撕边的胶带轮廓
  Path _tornTapePath(Size size) {
    final hd = HandDrawn(seed);
    final path = Path();
    const teeth = 3; // 每端撕口数
    // 上边：左 → 右
    path.moveTo(0, hd.r(1) * 3);
    path.lineTo(size.width, hd.r(2) * 3);
    // 右端撕边：上 → 下，锯齿
    for (var i = 1; i <= teeth; i++) {
      final y = size.height * i / teeth;
      final x = size.width - (i.isOdd ? 3 + hd.r(10 + i) * 3 : 0.0);
      path.lineTo(x, y);
    }
    // 下边：右 → 左
    path.lineTo(0, size.height - hd.r(3) * 3);
    // 左端撕边：下 → 上，锯齿
    for (var i = 1; i <= teeth; i++) {
      final y = size.height - size.height * i / teeth;
      final x = (i.isOdd ? 3 + hd.r(20 + i) * 3 : 0.0);
      path.lineTo(x, y);
    }
    path.close();
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final tapePath = _tornTapePath(size);
    canvas.save();
    canvas.clipPath(tapePath);

    // 底色
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = AppColors.tape.withValues(alpha: 0.88),
    );

    if (dots) {
      // 圆点图案（设计稿里的波点胶带）
      final dot = Paint()
        ..color = const Color(0xFFB98A3E).withValues(alpha: 0.55);
      for (var row = 0; row < 3; row++) {
        for (var col = 0; col < 9; col++) {
          canvas.drawCircle(
            Offset(
              6 + col * 7 + (row.isOdd ? 3.5 : 0),
              4 + row * 6,
            ),
            1.6,
            dot,
          );
        }
      }
    } else {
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

    // 顶部一抹亮，模拟胶带反光
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, size.height * 0.3),
      Paint()..color = Colors.white.withValues(alpha: 0.12),
    );
    canvas.restore();

    // 描出撕边轮廓，边缘更"纸"
    canvas.drawPath(
      tapePath,
      Paint()
        ..color = const Color(0xFFB98A3E).withValues(alpha: 0.5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant _WashiTapePainter oldDelegate) =>
      oldDelegate.dots != dots || oldDelegate.seed != seed;
}
