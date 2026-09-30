import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:td_m5_map/td_m5_map.dart';

import '../theme/app_theme.dart';

/// Draws the actual M5 route geometry without requiring a network basemap.
class RuntimeRouteMap extends StatelessWidget {
  final MapScene scene;
  final double height;

  const RuntimeRouteMap({
    super.key,
    required this.scene,
    this.height = 220,
  });

  @override
  Widget build(BuildContext context) {
    final hasGeometry = scene.routes.any((route) => route.points.isNotEmpty) ||
        scene.markers.isNotEmpty;
    // B01:空态按是否有定位数据区分。首点已入库但路线未生成时不显示误导文案,
    // 此时 markers 里已有 livePoint/stay 标记,hasGeometry 为 true。
    final emptyLabel = scene.rawPointCount > 0 ? '已记录定位点，路线生成中' : '记录位置后，这里会显示真实路线';
    return Semantics(
      image: true,
      label: '旅行路线图，${scene.routes.length} 段路线，${scene.markers.length} 个标记',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: SizedBox(
          height: height,
          width: double.infinity,
          child: Stack(
            children: [
              Positioned.fill(
                  child: CustomPaint(painter: _RoutePainter(scene))),
              if (!hasGeometry)
                Center(
                  child: Card(
                    color: Theme.of(context)
                        .colorScheme
                        .surface
                        .withValues(alpha: .92),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpace.md,
                        vertical: AppSpace.sm,
                      ),
                      child: Text(emptyLabel),
                    ),
                  ),
                ),
              if (scene.updating)
                const Positioned(
                  right: AppSpace.sm,
                  top: AppSpace.sm,
                  child: Chip(label: Text('路线更新中')),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RoutePainter extends CustomPainter {
  final MapScene scene;
  const _RoutePainter(this.scene);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFF1F1E8),
    );
    final grid = Paint()
      ..color = const Color(0xFFD8E0D6)
      ..strokeWidth = 1;
    for (var i = 1; i < 6; i++) {
      final x = size.width * i / 6;
      final y = size.height * i / 6;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    final coords = <Coordinate>[
      for (final route in scene.routes) ...route.points,
      for (final marker in scene.markers) marker.coordinate,
    ];
    if (coords.isEmpty) return;
    var minLat = coords.first.lat;
    var maxLat = coords.first.lat;
    var minLng = coords.first.lng;
    var maxLng = coords.first.lng;
    for (final point in coords.skip(1)) {
      minLat = math.min(minLat, point.lat);
      maxLat = math.max(maxLat, point.lat);
      minLng = math.min(minLng, point.lng);
      maxLng = math.max(maxLng, point.lng);
    }
    const inset = 28.0;
    final latSpan = math.max(maxLat - minLat, .0005);
    final lngSpan = math.max(maxLng - minLng, .0005);
    final drawWidth = math.max(1.0, size.width - inset * 2);
    final drawHeight = math.max(1.0, size.height - inset * 2);
    Offset project(Coordinate point) {
      final x = (point.lng - (minLng + maxLng) / 2) / lngSpan;
      final y = (point.lat - (minLat + maxLat) / 2) / latSpan;
      return Offset(
          size.width / 2 + x * drawWidth, size.height / 2 - y * drawHeight);
    }

    for (final route in scene.routes) {
      if (route.points.length < 2) continue;
      final path = Path()
        ..moveTo(
            project(route.points.first).dx, project(route.points.first).dy);
      for (final point in route.points.skip(1)) {
        final offset = project(point);
        path.lineTo(offset.dx, offset.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.white
          ..strokeWidth = 9
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke,
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = route.estimated ? AppColors.amber : AppColors.green
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke,
      );
    }
    for (final marker in scene.markers) {
      final point = project(marker.coordinate);
      canvas.drawCircle(point, 9, Paint()..color = Colors.white);
      canvas.drawCircle(
        point,
        6,
        Paint()
          ..color = switch (marker.kind) {
            // B01:实时定位点用蓝色,区别于足迹绿点/建议黄点/停留。
            MapFeatureKind.livePoint => Colors.blue,
            MapFeatureKind.suggestion => AppColors.amber,
            _ => AppColors.green,
          },
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RoutePainter oldDelegate) =>
      oldDelegate.scene.revision != scene.revision ||
      oldDelegate.scene.updating != scene.updating;
}
