import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import 'hand_drawn.dart';

/// 手账纸片卡片：暖纸底 + 纸张纹理 + 柔阴影，无硬边框。
class JournalCard extends StatelessWidget {
  const JournalCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(AppSpace.md),
    this.borderRadius = AppRadius.lg,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(borderRadius);
    // 底色由 Material 绘制(而非 DecoratedBox),让卡片内的 ListTile/SwitchListTile
    // 能找到 Material 祖先来画 ink 水波纹,避免"ink splashes may be invisible"断言。
    // 阴影留在外层透明容器上,视觉与之前完全一致。
    final card = Container(
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(
            color:
                Theme.of(context).colorScheme.outline.withValues(alpha: .35)),
        boxShadow: [
          BoxShadow(
            color: Theme.of(context).brightness == Brightness.dark
                ? Colors.black.withValues(alpha: .16)
                : const Color(0x108A6B4A), // 暖棕 12%
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: Stack(
            children: [
              Padding(
                padding: padding,
                child: child,
              ),
              // 纸张纹理浮层：极淡的纤维与斑点，盖在内容上才有"纸"的感觉
              Positioned.fill(
                child: IgnorePointer(
                  child: ClipRRect(
                    borderRadius: radius,
                    child: const CustomPaint(painter: _PaperGrainPainter()),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return card;
  }
}

/// 纸张纹理：确定性分布的淡色纤维短线与斑点。
class _PaperGrainPainter extends CustomPainter {
  const _PaperGrainPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final hd = HandDrawn(20260930);
    // 纤维短线
    final fiber = Paint()
      ..color = const Color(0xFF8A6B4A).withValues(alpha: 0.05)
      ..strokeWidth = 0.8;
    for (var i = 0; i < 90; i++) {
      final x = hd.r(i * 2) * size.width;
      final y = hd.r(i * 2 + 1) * size.height;
      final len = 3 + hd.r(i * 3 + 5) * 9;
      final ang = hd.r(i * 4 + 9) * 3.1416;
      canvas.drawLine(
        Offset(x, y),
        Offset(x + len * math.cos(ang), y + len * math.sin(ang)),
        fiber,
      );
    }
    // 淡斑点
    final dot = Paint()
      ..color = const Color(0xFF8A6B4A).withValues(alpha: 0.04);
    for (var i = 0; i < 60; i++) {
      canvas.drawCircle(
        Offset(hd.r(500 + i * 2) * size.width, hd.r(501 + i * 2) * size.height),
        0.6 + hd.r(502 + i) * 1.4,
        dot,
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
