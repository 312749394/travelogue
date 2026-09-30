import 'package:flutter/material.dart';

import 'washi_tape.dart';

/// 拍立得照片：白边（下边更宽留 caption）、轻微倾斜、暖阴影、可选和纸胶带。
///
/// 倾斜角度按 [seed] 的 hash 固定，避免 rebuild 时抖动。
class PolaroidPhoto extends StatelessWidget {
  const PolaroidPhoto({
    super.key,
    required this.image,
    this.caption,
    this.seed = 0,
    this.width = 120,
    this.showTape = true,
    this.borderRadius = 4,
  });

  final Widget image;
  final String? caption;
  final int seed;
  final double width;
  final bool showTape;
  final double borderRadius;

  double get _tilt => ((seed * 2654435761) % 100 / 100 - 0.5) * 0.105; // ±3°

  @override
  Widget build(BuildContext context) {
    return Transform.rotate(
      angle: _tilt,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: width,
            // 拍立得：下边更宽，留 caption 位
            padding: EdgeInsets.fromLTRB(6, 6, 6, caption == null ? 10 : 8),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(borderRadius),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x1F8A6B4A),
                  blurRadius: 12,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: AspectRatio(aspectRatio: 1, child: image),
                ),
                if (caption != null && caption!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 2),
                    child: Text(
                      caption!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        height: 1.2,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (showTape)
            const Positioned(
              top: -8,
              left: 0,
              right: 0,
              child: Center(child: WashiTape()),
            ),
        ],
      ),
    );
  }
}
