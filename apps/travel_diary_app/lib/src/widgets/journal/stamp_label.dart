import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// 小印章分组标题：圆角描边 + 文字，微倾斜，贴在卡片左上角用。
class StampLabel extends StatelessWidget {
  const StampLabel({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Transform.rotate(
      angle: -0.07, // ≈ -4°
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: AppColors.primarySoft,
          border: Border.all(color: AppColors.primary, width: 1.5),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          text,
          style: const TextStyle(
            color: AppColors.primary,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
