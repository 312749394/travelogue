import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// 手账大胶囊按钮：陶土红底白字；次按钮用浅底 + 陶土字。
///
/// 立体层次：顶部高光渐变 + 下方深色实色错位"纸厚"层 + 暖柔投影，
/// 看起来像从纸面上浮起的印章纽扣，而不是一片扁平色块。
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

  static const _edgePrimary = Color(0xFF8A3D1D); // 主按钮纸厚层：深陶土
  static const _edgeSecondary = Color(0xFFD9BFA4); // 次按钮纸厚层
  static const _disabledBg = Color(0xFFDCD2C2);
  static const _disabledFg = Color(0xFFA99B88);

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final bg = !enabled
        ? _disabledBg
        : (secondary ? AppColors.primarySoft : AppColors.primary);
    final fg = !enabled
        ? _disabledFg
        : (secondary ? AppColors.primary : Colors.white);
    final edge = secondary ? _edgeSecondary : _edgePrimary;

    return Opacity(
      opacity: enabled ? 1 : 0.8,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(100),
          child: Ink(
            height: 52,
            width: expanded ? double.infinity : null,
            padding: const EdgeInsets.symmetric(horizontal: 24),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(100),
              // 顶部微光 → 本色 → 底部微暗，模拟受光（保持哑光纸感，不过亮）
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.white.withValues(alpha: enabled ? 0.08 : 0),
                  bg,
                  bg,
                  Colors.black.withValues(alpha: enabled ? 0.05 : 0),
                ],
                stops: const [0, 0.3, 0.82, 1],
              ),
              boxShadow: [
                // 实色错位底层：按钮的"纸厚度"
                BoxShadow(
                  color: enabled
                      ? edge
                      : _disabledFg.withValues(alpha: 0.5),
                  offset: const Offset(0, 3),
                ),
                // 暖柔投影
                const BoxShadow(
                  color: Color(0x338A6B4A),
                  blurRadius: 16,
                  offset: Offset(0, 8),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  IconTheme(
                    data: IconThemeData(color: fg, size: 20),
                    child: icon!,
                  ),
                  const SizedBox(width: 8),
                ],
                Text(
                  label,
                  style: TextStyle(
                    color: fg,
                    fontFamily: 'JournalSerif',
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 3,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
