import 'package:flutter_test/flutter_test.dart';
import 'package:td_m5_map/td_m5_map.dart';
import 'package:travel_diary_app/src/widgets/map_marker_layout.dart';

MapMarker marker(String id, double x,
        {MapFeatureKind kind = MapFeatureKind.stay}) =>
    MapMarker(
        featureId: id,
        entityId: id,
        kind: kind,
        coordinate: Coordinate(0, x),
        label: id);

void main() {
  test(
      'near points group, latest position wins, zoom separates without data loss',
      () {
    final points = [
      marker('stay', 10),
      marker('live', 0, kind: MapFeatureKind.livePoint),
      marker('far', 100)
    ];
    final small = layoutMapMarkers(points, (c) => Offset(c.lng, 0));
    expect(small.length, 2);
    expect(small.first.anchor.kind, MapFeatureKind.livePoint);
    expect(small.first.members.length, 2);
    final large = layoutMapMarkers(points, (c) => Offset(c.lng * 5, 0));
    expect(large.length, 3);
    expect(points.length, 3);
    expect(points.first.featureId, 'stay');
  });
  test('fixed anchors do not chain a whole route into one cluster', () {
    final groups = layoutMapMarkers(
        [marker('a', 0), marker('b', 30), marker('c', 60)],
        (c) => Offset(c.lng, 0));
    expect(groups.map((g) => g.members.length), [2, 1]);
  });
  test('same-place markers and screen-cell boundaries retain every member', () {
    final points = [marker('a', -1), marker('b', 1), marker('c', 1)];
    final groups = layoutMapMarkers(points, (c) => Offset(c.lng, 0));
    expect(groups.single.members.length, 3);
    expect(layoutMapMarkers([], (_) => Offset.zero), isEmpty);
  });
}
