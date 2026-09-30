import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import 'hand_drawn.dart';

/// 实心印章日期：陶土红做旧印泥 + 白色衬线日期文字，轻微倾斜。
///
/// 对齐设计稿：时间线上的日期是盖上去的红印章，不是描边圆圈。
class StampDate extends StatelessWidget {
  const StampDate({
    super.key,
    required this.text,
    this.diameter = 64,
    this.seed = 7,
  });

  final String text;
  final double diameter;
  final int seed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: diameter,
      height: diameter,
      child: Transform.rotate(
        angle: -0.05, // 印章随手一盖的倾斜
        child: CustomPaint(
          painter: _InkStampPainter(seed: seed),
          child: Center(
            child: Padding(
              padding: EdgeInsets.all(diameter * 0.16),
              child: Text(
                text,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontFamily: 'JournalSerif',
                  fontSize: diameter * 0.21,
                  fontWeight: FontWeight.w700,
                  height: 1.25,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _InkStampPainter extends CustomPainter {
  _InkStampPainter({required this.seed});

  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    final hd = HandDrawn(seed);
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2 - 2;

    // 印泥底：抖动圆实心填充
    canvas.drawPath(
      hd.wobblyCircle(c, r),
      Paint()..color = AppColors.primary,
    );

    // 内圈细线（印章常见双线）
    canvas.drawPath(
      hd.wobblyCircle(c, r - 5, wobble: 0.05),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    // 磨损斑点：印泥没盖匀的地方，露出浅色
    final worn = Paint()
      ..color = AppColors.primarySoft.withValues(alpha: 0.5);
    for (final s in hd.speckles(Offset.zero & size, 26, salt: seed)) {
      canvas.drawCircle(s.center, s.radius, worn);
    }
    // 少量深色斑点增加层次
    final dark = Paint()
      ..color = const Color(0xFF7E3A1C).withValues(alpha: 0.5);
    for (final s in hd.speckles(Offset.zero & size, 10, salt: seed + 99)) {
      canvas.drawCircle(s.center, s.radius * 0.7, dark);
    }
  }

  @override
  bool shouldRepaint(covariant _InkStampPainter oldDelegate) =>
      oldDelegate.seed != seed;
}
