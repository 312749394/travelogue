import 'package:flutter/material.dart';

/// Theme-aware primary action with immediate, restrained press feedback.
class JournalButton extends StatefulWidget {
  const JournalButton(
      {super.key,
      required this.label,
      this.onPressed,
      this.icon,
      this.secondary = false,
      this.expanded = true});
  final String label;
  final VoidCallback? onPressed;
  final Widget? icon;
  final bool secondary;
  final bool expanded;

  @override
  State<JournalButton> createState() => _JournalButtonState();
}

class _JournalButtonState extends State<JournalButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final button = FilledButton(
      onPressed: widget.onPressed,
      style: FilledButton.styleFrom(
        backgroundColor:
            widget.secondary ? colors.primaryContainer : colors.primary,
        foregroundColor:
            widget.secondary ? colors.onPrimaryContainer : colors.onPrimary,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
        minimumSize: const Size(48, 54),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        textStyle: Theme.of(context)
            .textTheme
            .labelLarge
            ?.copyWith(fontSize: 16, fontWeight: FontWeight.w700),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (widget.icon != null) ...[widget.icon!, const SizedBox(width: 8)],
          Flexible(child: Text(widget.label, textAlign: TextAlign.center)),
        ],
      ),
    );
    return Listener(
      onPointerDown: widget.onPressed == null
          ? null
          : (_) => setState(() => _pressed = true),
      onPointerUp: (_) => setState(() => _pressed = false),
      onPointerCancel: (_) => setState(() => _pressed = false),
      child: AnimatedScale(
        scale: _pressed && !reduce && widget.onPressed != null ? .98 : 1,
        duration: reduce ? Duration.zero : const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
        child: widget.expanded
            ? SizedBox(width: double.infinity, child: button)
            : button,
      ),
    );
  }
}
