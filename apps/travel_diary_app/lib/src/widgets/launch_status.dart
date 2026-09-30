import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// A lightweight first Flutter frame that matches the Android launch window.
class LaunchStatus extends StatelessWidget {
  final String message;

  const LaunchStatus({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                label: '旅行日记',
                image: true,
                child: const _LaunchMark(),
              ),
              const SizedBox(height: AppSpace.lg),
              Text('旅行', style: theme.textTheme.headlineMedium),
              const SizedBox(height: AppSpace.xxl),
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: AppSpace.md),
              Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LaunchMark extends StatelessWidget {
  const _LaunchMark();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return CustomPaint(
      size: const Size(88, 88),
      painter: _LaunchMarkPainter(
        background: colors.primary,
        routeColor: colors.onPrimary,
      ),
    );
  }
}

class _LaunchMarkPainter extends CustomPainter {
  final Color background;
  final Color routeColor;

  const _LaunchMarkPainter({
    required this.background,
    required this.routeColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 88, size.height / 88);
    canvas.drawCircle(
      const Offset(44, 44),
      44,
      Paint()..color = background,
    );
    final route = Path()
      ..moveTo(27, 57)
      ..cubicTo(36, 54, 37, 31, 48, 31)
      ..cubicTo(57, 31, 56, 51, 65, 43);
    canvas.drawPath(
      route,
      Paint()
        ..color = routeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round,
    );
    final dot = Paint()..color = routeColor;
    canvas.drawCircle(const Offset(27, 57), 6, dot);
    canvas.drawCircle(const Offset(65, 43), 6, dot);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LaunchMarkPainter oldDelegate) =>
      oldDelegate.background != background ||
      oldDelegate.routeColor != routeColor;
}
