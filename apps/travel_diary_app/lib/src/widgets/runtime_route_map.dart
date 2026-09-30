import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:td_m5_map/td_m5_map.dart';

import '../theme/app_theme.dart';
import 'map_marker_layout.dart';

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
    final emptyLabel =
        scene.rawPointCount > 0 ? '已记录定位点，路线生成中' : '记录位置后，这里会显示真实路线';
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
                  child: CustomPaint(
                      painter:
                          _RoutePainter(scene, Theme.of(context).colorScheme))),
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
  final ColorScheme colors;
  const _RoutePainter(this.scene, this.colors);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = colors.surfaceContainerLow,
    );
    final grid = Paint()
      ..color = colors.outline.withValues(alpha: .25)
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
          ..color = colors.surface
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
    final dark = colors.brightness == Brightness.dark;
    for (final group in layoutMapMarkers(scene.markers, project)) {
      final point = group.position;
      final kind = group.anchor.kind;
      final color = markerColor(kind, dark);
      if (kind == MapFeatureKind.livePoint) {
        canvas.drawCircle(
            point, 22, Paint()..color = color.withValues(alpha: .18));
      }
      canvas.drawCircle(point, kind == MapFeatureKind.step ? 13 : 10,
          Paint()..color = colors.surface);
      canvas.drawCircle(
          point, kind == MapFeatureKind.step ? 10 : 7, Paint()..color = color);
      if (kind == MapFeatureKind.stay || kind == MapFeatureKind.suggestion) {
        canvas.drawCircle(point, 3, Paint()..color = colors.surface);
      }
      if (kind == MapFeatureKind.step) {
        canvas.drawPath(
            Path()
              ..moveTo(point.dx - 4, point.dy)
              ..lineTo(point.dx - 1, point.dy + 3)
              ..lineTo(point.dx + 4, point.dy - 3),
            Paint()
              ..color = colors.surface
              ..strokeWidth = 2
              ..style = PaintingStyle.stroke);
      }
      if (group.members.length > 1) {
        final center = point + const Offset(13, -14);
        canvas.drawCircle(center, 11, Paint()..color = colors.onSurface);
        final label = TextPainter(
            text: TextSpan(
                text: group.members.length > 99
                    ? '99+'
                    : '${group.members.length}',
                style: TextStyle(
                    color: colors.surface,
                    fontSize: 11,
                    fontWeight: FontWeight.w700)),
            textDirection: TextDirection.ltr)
          ..layout();
        label.paint(canvas, center - Offset(label.width / 2, label.height / 2));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _RoutePainter oldDelegate) =>
      oldDelegate.scene != scene ||
      oldDelegate.colors != colors ||
      oldDelegate.scene.updating != scene.updating;
}
