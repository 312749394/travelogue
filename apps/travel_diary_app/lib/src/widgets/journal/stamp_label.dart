import 'package:flutter/material.dart';

import 'hand_drawn.dart';

/// 小印章分组标题：做旧印章描边 + 文字，微倾斜，贴在卡片左上角用。
///
/// 自带 [Align] 收紧横向尺寸：在 ListView 等紧约束容器里也不会被横向拉满。
class StampLabel extends StatelessWidget {
  const StampLabel({super.key, required this.text, this.seed = 3});

  final String text;
  final int seed;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Transform.rotate(
        angle: -0.07, // ≈ -4°
        child: CustomPaint(
          painter: _StampLabelPainter(
              seed: seed, colors: Theme.of(context).colorScheme),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: Text(
              text,
              style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontFamily: 'JournalSerif',
                fontSize: 15,
                fontWeight: FontWeight.w700,
                letterSpacing: 2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StampLabelPainter extends CustomPainter {
  _StampLabelPainter({required this.seed, required this.colors});
  final ColorScheme colors;

  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    final hd = HandDrawn(seed);
    final rect = Offset.zero & size;

    // 浅色印泥底（盖重了的透印感）
    canvas.drawPath(
      hd.wobblyRRect(rect, 6, wobble: 1.1),
      Paint()..color = colors.primaryContainer.withValues(alpha: 0.65),
    );

    // 做旧描边：主线 + 一道错位淡影，模拟印章盖得不匀
    final main = Paint()
      ..color = colors.primary.withValues(alpha: 0.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(hd.wobblyRRect(rect, 6, wobble: 1.4), main);

    canvas.save();
    canvas.translate(1.2, 0.8);
    canvas.drawPath(
      hd.wobblyRRect(rect, 6, wobble: 1.8),
      Paint()
        ..color = colors.primary.withValues(alpha: 0.25)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StampLabelPainter oldDelegate) =>
      oldDelegate.seed != seed || oldDelegate.colors != colors;
}
