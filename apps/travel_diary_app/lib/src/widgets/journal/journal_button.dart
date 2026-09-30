import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// 手账大胶囊按钮：陶土红底白字；次按钮用浅底 + 陶土字。
class JournalButton extends StatelessWidget {
  const JournalButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.secondary = false,
    this.expanded = true,
  });

  final String label;
  final VoidCallback? onPressed;
  final Widget? icon;
  final bool secondary;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final style = FilledButton.styleFrom(
      minimumSize: Size(expanded ? double.infinity : 0, 52),
      backgroundColor: secondary ? AppColors.primarySoft : AppColors.primary,
      foregroundColor: secondary ? AppColors.primary : Colors.white,
      textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      shape: const StadiumBorder(),
      elevation: 0,
    );
    final child = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (icon != null) ...[icon!, const SizedBox(width: 8)],
        Text(label),
      ],
    );
    return FilledButton(
      onPressed: onPressed,
      style: style,
      child: child,
    );
  }
}
