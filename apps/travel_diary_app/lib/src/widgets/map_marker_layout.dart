import 'package:flutter/material.dart';
import 'package:td_m5_map/td_m5_map.dart';

class MapMarkerGroup {
  MapMarkerGroup(this.anchor, this.position) : members = [anchor];
  final MapMarker anchor;
  final Offset position;
  final List<MapMarker> members;
}

/// View-only grouping in logical pixels, with fixed anchors to avoid merging
/// a long chain of nearby points. The latest location gets the first anchor.
List<MapMarkerGroup> layoutMapMarkers(
    List<MapMarker> markers, Offset Function(Coordinate) project,
    {double radius = 40}) {
  assert(radius > 0);
  int priority(MapMarker m) => switch (m.kind) {
        MapFeatureKind.livePoint => 0,
        MapFeatureKind.step => 1,
        MapFeatureKind.stay => 2,
        _ => 3,
      };
  final ordered = [...markers]..sort((a, b) {
      final p = priority(a).compareTo(priority(b));
      return p == 0 ? a.featureId.compareTo(b.featureId) : p;
    });
  final groups = <MapMarkerGroup>[];
  final cells = <(int, int), List<MapMarkerGroup>>{};
  for (final marker in ordered) {
    final point = project(marker.coordinate);
    if (!point.dx.isFinite || !point.dy.isFinite) continue;
    final x = (point.dx / radius).floor(), y = (point.dy / radius).floor();
    MapMarkerGroup? nearest;
    var distance = radius * radius;
    for (var dx = -1; dx <= 1; dx++) {
      for (var dy = -1; dy <= 1; dy++) {
        for (final group in cells[(x + dx, y + dy)] ?? <MapMarkerGroup>[]) {
          final d = (point - group.position).distanceSquared;
          if (d <= distance) {
            nearest = group;
            distance = d;
          }
        }
      }
    }
    if (nearest != null) {
      nearest.members.add(marker);
    } else {
      final group = MapMarkerGroup(marker, point);
      groups.add(group);
      (cells[(x, y)] ??= []).add(group);
    }
  }
  return groups;
}

Color markerColor(MapFeatureKind kind, bool dark) => switch (kind) {
      MapFeatureKind.livePoint => const Color(0xFF4293E8),
      MapFeatureKind.step =>
        dark ? const Color(0xFFE6A080) : const Color(0xFFB4552D),
      MapFeatureKind.suggestion ||
      MapFeatureKind.issue =>
        const Color(0xFFC49133),
      _ => dark ? const Color(0xFF7DBBA2) : const Color(0xFF2D6657),
    };
