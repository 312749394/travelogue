import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

class PageFrame extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;

  const PageFrame({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: AppSpace.lg),
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

class ScreenHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool showBack;
  final List<Widget> actions;

  const ScreenHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.showBack = true,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showBack)
          Padding(
            padding: const EdgeInsets.only(right: AppSpace.xs),
            child: IconButton(
              tooltip: '返回',
              onPressed: () => Navigator.maybePop(context),
              icon: const Icon(Icons.chevron_left_rounded, size: 34),
            ),
          ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(top: showBack ? AppSpace.xs : 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.headlineMedium),
                if (subtitle != null) ...[
                  const SizedBox(height: AppSpace.xxs),
                  Text(
                    subtitle!,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ],
            ),
          ),
        ),
        ...actions,
      ],
    );
  }
}

class SectionLabel extends StatelessWidget {
  final String text;
  const SectionLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Container(
            width: 4,
            height: 20,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(width: AppSpace.sm),
          Text(
            text,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontSize: 19,
                  letterSpacing: -.3,
                ),
          ),
        ],
      );
}

enum StatusTone { success, pending, neutral, error }

class StatusPill extends StatelessWidget {
  final String label;
  final StatusTone tone;
  final IconData? icon;

  const StatusPill(
    this.label, {
    super.key,
    this.tone = StatusTone.neutral,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final (background, foreground) = switch (tone) {
      StatusTone.success => (
          dark ? const Color(0xFF203A30) : AppColors.greenSoft,
          dark ? const Color(0xFF80C7AA) : AppColors.greenDark,
        ),
      StatusTone.pending => (
          dark ? const Color(0xFF43351F) : AppColors.amberSoft,
          dark ? const Color(0xFFE4BA70) : AppColors.amber,
        ),
      StatusTone.neutral => (
          dark ? const Color(0xFF383630) : AppColors.primarySoft,
          Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      StatusTone.error => (
          dark ? const Color(0xFF4D2925) : const Color(0xFFF9E5E1),
          Theme.of(context).colorScheme.error,
        ),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 16, color: foreground),
              const SizedBox(width: AppSpace.xxs),
            ],
            Text(
              label,
              style: TextStyle(
                color: foreground,
                fontWeight: FontWeight.w700,
                height: 1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum ScenicMood { westLake, willow, sunset, dali, street, cafe }

class ScenicPhoto extends StatelessWidget {
  final ScenicMood mood;
  final double? height;
  final BorderRadius borderRadius;
  final Widget? overlay;

  const ScenicPhoto({
    super.key,
    required this.mood,
    this.height,
    this.borderRadius = const BorderRadius.all(Radius.circular(AppRadius.md)),
    this.overlay,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      image: true,
      label: _label,
      child: ClipRRect(
        borderRadius: borderRadius,
        child: SizedBox(
          height: height,
          width: double.infinity,
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(painter: _ScenicPainter(mood)),
              if (overlay != null) overlay!,
            ],
          ),
        ),
      ),
    );
  }

  String get _label => switch (mood) {
        ScenicMood.westLake => '西湖水面与亭子的旅行照片',
        ScenicMood.willow => '西湖畔柳树的旅行照片',
        ScenicMood.sunset => '湖边日落照片',
        ScenicMood.dali => '大理湖山照片',
        ScenicMood.street => '树荫街道照片',
        ScenicMood.cafe => '湖边咖啡座位照片',
      };
}

class _ScenicPainter extends CustomPainter {
  final ScenicMood mood;
  const _ScenicPainter(this.mood);

  @override
  void paint(Canvas canvas, Size size) {
    final sunset = mood == ScenicMood.sunset || mood == ScenicMood.cafe;
    final sky = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: sunset
            ? const [Color(0xFFF4C58C), Color(0xFFF6E8CC)]
            : const [Color(0xFFDCEBF0), Color(0xFFF4F4E8)],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, sky);

    final hill = Path()
      ..moveTo(0, size.height * .5)
      ..quadraticBezierTo(
        size.width * .22,
        size.height * .32,
        size.width * .42,
        size.height * .5,
      )
      ..quadraticBezierTo(
        size.width * .7,
        size.height * .28,
        size.width,
        size.height * .48,
      )
      ..lineTo(size.width, size.height * .64)
      ..lineTo(0, size.height * .64)
      ..close();
    canvas.drawPath(hill, Paint()..color = const Color(0xFF7C9D83));

    if (mood == ScenicMood.street) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, size.width, size.height),
        Paint()..color = const Color(0xFF567B59),
      );
      final road = Path()
        ..moveTo(size.width * .43, size.height)
        ..lineTo(size.width * .49, size.height * .3)
        ..lineTo(size.width * .54, size.height * .3)
        ..lineTo(size.width * .72, size.height)
        ..close();
      canvas.drawPath(road, Paint()..color = const Color(0xFFB6B19F));
      for (var i = 0; i < 8; i++) {
        final x = i.isEven ? size.width * .13 : size.width * .86;
        final y = size.height * (.12 + (i ~/ 2) * .2);
        canvas.drawCircle(
          Offset(x, y),
          size.shortestSide * .22,
          Paint()..color = const Color(0xFF315B39),
        );
      }
      return;
    }

    final waterRect = Rect.fromLTWH(
      0,
      size.height * .52,
      size.width,
      size.height * .48,
    );
    canvas.drawRect(
      waterRect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFAAC8C5), Color(0xFF658C88)],
        ).createShader(waterRect),
    );
    for (var i = 0; i < 6; i++) {
      final y = size.height * (.62 + i * .055);
      canvas.drawLine(
        Offset(size.width * .08, y),
        Offset(size.width * (.55 + i * .05), y),
        Paint()..color = Colors.white.withValues(alpha: .22),
      );
    }

    if (mood == ScenicMood.dali) return;
    if (mood == ScenicMood.cafe) {
      canvas.drawCircle(
        Offset(size.width * .72, size.height * .72),
        size.shortestSide * .18,
        Paint()..color = const Color(0xFF3F4B34),
      );
      canvas.drawRect(
        Rect.fromCenter(
          center: Offset(size.width * .72, size.height * .82),
          width: size.width * .36,
          height: 5,
        ),
        Paint()..color = const Color(0xFF54402F),
      );
      return;
    }

    final pavilion = Paint()..color = const Color(0xFF263C32);
    final cx = size.width * .52;
    final baseY = size.height * .6;
    canvas.drawRect(Rect.fromLTWH(cx - 2, baseY - 28, 4, 32), pavilion);
    canvas.drawRect(Rect.fromLTWH(cx - 24, baseY, 48, 3), pavilion);
    final roof = Path()
      ..moveTo(cx - 30, baseY - 28)
      ..quadraticBezierTo(cx, baseY - 45, cx + 30, baseY - 28)
      ..quadraticBezierTo(cx, baseY - 36, cx - 30, baseY - 28)
      ..close();
    canvas.drawPath(roof, pavilion);
    if (mood == ScenicMood.willow || mood == ScenicMood.westLake) {
      final foliage = Paint()..color = const Color(0xFF416D45);
      canvas.drawCircle(
        Offset(size.width * .08, size.height * .1),
        size.shortestSide * .25,
        foliage,
      );
      for (var i = 0; i < 7; i++) {
        final x = size.width * (.04 + i * .035);
        canvas.drawLine(
          Offset(x, 0),
          Offset(x + 12, size.height * .48),
          Paint()
            ..color = const Color(0xFF315F39)
            ..strokeWidth = 2,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ScenicPainter oldDelegate) =>
      oldDelegate.mood != mood;
}

class MapPreview extends StatelessWidget {
  final double height;
  final bool compact;
  const MapPreview({super.key, this.height = 220, this.compact = false});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      image: true,
      label: '西湖路线图，包含两个已观测停留点',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: SizedBox(
          height: height,
          width: double.infinity,
          child: CustomPaint(painter: _MapPainter(compact: compact)),
        ),
      ),
    );
  }
}

class _MapPainter extends CustomPainter {
  final bool compact;
  const _MapPainter({required this.compact});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFF1F1E8),
    );
    final park = Paint()..color = const Color(0xFFDCEAD8);
    canvas.drawCircle(
      Offset(size.width * .15, size.height * .2),
      size.shortestSide * .3,
      park,
    );
    canvas.drawCircle(
      Offset(size.width * .82, size.height * .72),
      size.shortestSide * .36,
      park,
    );
    final water = Path()
      ..moveTo(size.width * .24, size.height * .12)
      ..cubicTo(
        size.width * .52,
        0,
        size.width * .83,
        size.height * .16,
        size.width * .78,
        size.height * .47,
      )
      ..cubicTo(
        size.width * .74,
        size.height * .83,
        size.width * .35,
        size.height * .92,
        size.width * .18,
        size.height * .67,
      )
      ..cubicTo(
        size.width * .04,
        size.height * .44,
        size.width * .08,
        size.height * .2,
        size.width * .24,
        size.height * .12,
      )
      ..close();
    canvas.drawPath(water, Paint()..color = const Color(0xFFB9D2CE));
    final street = Paint()
      ..color = Colors.white.withValues(alpha: .9)
      ..strokeWidth = 4;
    for (var i = 1; i < 5; i++) {
      final x = size.width * i / 5;
      canvas.drawLine(Offset(x, 0), Offset(x * .85, size.height), street);
    }
    final route = Path()
      ..moveTo(size.width * .15, size.height * .5)
      ..cubicTo(
        size.width * .2,
        size.height * .2,
        size.width * .43,
        size.height * .32,
        size.width * .51,
        size.height * .15,
      )
      ..cubicTo(
        size.width * .7,
        size.height * .08,
        size.width * .78,
        size.height * .28,
        size.width * .79,
        size.height * .52,
      )
      ..cubicTo(
        size.width * .78,
        size.height * .72,
        size.width * .57,
        size.height * .82,
        size.width * .39,
        size.height * .88,
      );
    canvas.drawPath(
      route,
      Paint()
        ..color = AppColors.greenDark
        ..style = PaintingStyle.stroke
        ..strokeWidth = compact ? 4 : 6
        ..strokeCap = StrokeCap.round,
    );
    _marker(canvas, Offset(size.width * .35, size.height * .35), '1');
    _marker(canvas, Offset(size.width * .52, size.height * .18), '2');
    _label(
      canvas,
      '西湖',
      Offset(size.width * .45, size.height * .49),
      compact ? 12 : 16,
    );
    if (!compact) {
      _label(canvas, '断桥', Offset(size.width * .69, size.height * .67), 13);
    }
  }

  void _marker(Canvas canvas, Offset center, String text) {
    canvas.drawCircle(
      center,
      compact ? 11 : 16,
      Paint()..color = AppColors.greenDark,
    );
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: Colors.white,
          fontSize: compact ? 10 : 13,
          fontWeight: FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(
      canvas,
      center - Offset(painter.width / 2, painter.height / 2),
    );
  }

  void _label(Canvas canvas, String value, Offset center, double size) {
    final painter = TextPainter(
      text: TextSpan(
        text: value,
        style: TextStyle(
          color: const Color(0xFF4A5F55),
          fontSize: size,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(
      canvas,
      center - Offset(painter.width / 2, painter.height / 2),
    );
  }

  @override
  bool shouldRepaint(covariant _MapPainter oldDelegate) =>
      oldDelegate.compact != compact;
}

class RecordingBar extends StatelessWidget {
  final VoidCallback? onPause;
  final VoidCallback? onAdd;
  final bool showAdd;
  final String statusText;
  final IconData actionIcon;
  final String actionTooltip;
  final bool active;

  const RecordingBar({
    super.key,
    this.onPause,
    this.onAdd,
    this.showAdd = true,
    this.statusText = '正在记录 · 刚刚收到位置',
    this.actionIcon = Icons.pause_rounded,
    this.actionTooltip = '暂停记录',
    this.active = true,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(
        AppSpace.md,
        AppSpace.sm,
        AppSpace.md,
        AppSpace.sm,
      ),
      child: Row(
        children: [
          _LiveDot(active: active),
          const SizedBox(width: AppSpace.xs),
          Expanded(
            child: Text(
              statusText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          IconButton.filledTonal(
            tooltip: actionTooltip,
            onPressed: onPause,
            icon: AnimatedSwitcher(
              duration: MediaQuery.of(context).disableAnimations
                  ? Duration.zero
                  : const Duration(milliseconds: 140),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeOutCubic,
              child: Icon(actionIcon, key: ValueKey(actionIcon)),
            ),
          ),
          if (showAdd) ...[
            const SizedBox(width: AppSpace.xs),
            FilledButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add_rounded),
              label: const Text('添加足迹'),
            ),
          ],
        ],
      ),
    );
  }
}

class _LiveDot extends StatelessWidget {
  final bool active;
  const _LiveDot({required this.active});

  @override
  Widget build(BuildContext context) {
    final color = active
        ? (Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF80C7AA)
            : AppColors.green)
        : AppColors.amber;
    return AnimatedSwitcher(
      duration: MediaQuery.of(context).disableAnimations
          ? Duration.zero
          : const Duration(milliseconds: 140),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeOutCubic,
      child: Container(
        key: ValueKey(active),
        width: 11,
        height: 11,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
                color: color.withValues(alpha: .35),
                blurRadius: 8,
                spreadRadius: 2),
          ],
        ),
      ),
    );
  }
}

class AppSnack {
  static void show(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

double responsivePhotoHeight(BuildContext context, double preferred) {
  final width = math.min(MediaQuery.sizeOf(context).width, 620);
  return math.min(preferred, width * .55);
}
