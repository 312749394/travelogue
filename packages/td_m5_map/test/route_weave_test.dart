import 'package:td_core/td_core.dart';
import 'package:td_m5_map/td_m5_map.dart';
import 'package:test/test.dart';

import 'test_helper.dart';

void main() {
  group('手动足迹织入路线折线(修②)', () {
    // 锯齿形几何:每个中间点偏离弦约 111 米,远大于 zoom13 的 12 米
    // 简化容差,保证 _thin 不吞点,断言才稳定。
    List<List<double>> geometry() => [
          [30.0, 120.0],
          [30.001, 120.01],
          [29.999, 120.02],
          [30.001, 120.03],
          [29.999, 120.04],
          [30.0, 120.05],
        ];

    String insertStep(Harness h, String tripId,
        {required int startUtc,
        double lat = 30.009,
        double lng = 120.009,
        String status = 'confirmed',
        String visibility = 'visible',
        int? deletedAt,
        bool noCoord = false}) {
      final id = newId('step');
      h.adb.db.execute('''
        INSERT INTO step (id, trip_id, title, body, start_utc, end_utc,
          time_quality, local_date, time_zone, lat, lng, place_name_snapshot,
          status, visibility, revision, deleted_at, created_at, updated_at)
        VALUES (?, ?, '打卡', '正文', ?, ?, 'known', '2024-09-22', '+08:00',
          ?, ?, '某地', ?, ?, 1, ?, ?, ?)
      ''', [
        id,
        tripId,
        startUtc,
        startUtc + minute,
        noCoord ? null : lat,
        noCoord ? null : lng,
        status,
        visibility,
        deletedAt,
        h.nowMs,
        h.nowMs
      ]);
      return id;
    }

    test('无足迹:折线点与路段几何一字不差', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip,
          start: day, end: day + 60 * minute, geometry: geometry());
      final scene = h.m5.mapQuery.tripScene(trip);
      expect(scene.routes, hasLength(1));
      final pts = scene.routes.single.points;
      expect(pts, hasLength(6));
      for (var i = 0; i < 6; i++) {
        expect(pts[i].lat, geometry()[i][0]);
        expect(pts[i].lng, geometry()[i][1]);
      }
    });

    test('足迹落在路段时间范围内:按时间比例插到几何点之间', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip,
          start: day, end: day + 60 * minute, geometry: geometry());
      insertStep(h, trip, startUtc: day + 30 * minute);
      final scene = h.m5.mapQuery.tripScene(trip);
      final pts = scene.routes.single.points;
      expect(pts, hasLength(7));
      // 30min/60min=0.5,插到第 round(0.5*5)=3 个位置(第 4 个点)。
      expect(pts[3].lat, 30.009);
      expect(pts[3].lng, 120.009);
      // 插点前后仍是原几何点,顺序不变。
      expect(pts[2].lat, 29.999);
      expect(pts[2].lng, 120.02);
      expect(pts[4].lat, 30.001);
      expect(pts[4].lng, 120.03);
      // 标记不受影响,仍在。
      expect(scene.markers.where((m) => m.kind == MapFeatureKind.step),
          hasLength(1));
    });

    test('足迹早于首段接到折线开头,晚于末段接到折线末尾', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip,
          start: day, end: day + 60 * minute, geometry: geometry());
      insertStep(h, trip, startUtc: day - 10 * minute, lat: 29.9, lng: 119.9);
      insertStep(h, trip, startUtc: day + 70 * minute, lat: 30.9, lng: 120.9);
      final scene = h.m5.mapQuery.tripScene(trip);
      final pts = scene.routes.single.points;
      expect(pts, hasLength(8));
      expect([pts.first.lat, pts.first.lng], [29.9, 119.9]);
      expect([pts.last.lat, pts.last.lng], [30.9, 120.9]);
    });

    test('足迹落在两段之间的时间缝隙:接到时间更近的一端', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip,
          start: day, end: day + 60 * minute, geometry: geometry());
      h.segment(run, trip,
          start: day + 120 * minute,
          end: day + 180 * minute,
          geometry: [
            [30.1, 120.1],
            [30.1, 120.11]
          ]);
      // 离前段末尾(60min)10 分钟,离后段开头(120min)50 分钟。
      insertStep(h, trip, startUtc: day + 70 * minute, lat: 30.05, lng: 120.05);
      final scene = h.m5.mapQuery.tripScene(trip);
      expect(scene.routes, hasLength(2));
      final first = scene.routes[0].points;
      expect(first.last.lat, 30.05);
      expect(first.last.lng, 120.05);
      // 后段不动。
      expect(scene.routes[1].points, hasLength(2));
    });

    test('草稿/隐藏/已删除/无坐标足迹不织入', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip,
          start: day, end: day + 60 * minute, geometry: geometry());
      insertStep(h, trip, startUtc: day + 30 * minute, status: 'draft');
      insertStep(h, trip, startUtc: day + 30 * minute, visibility: 'hidden');
      insertStep(h, trip, startUtc: day + 30 * minute, deletedAt: h.nowMs);
      insertStep(h, trip, startUtc: day + 30 * minute, noCoord: true);
      final scene = h.m5.mapQuery.tripScene(trip);
      expect(scene.routes.single.points, hasLength(6));
      expect(scene.markers, isEmpty);
    });

    test('足迹无时间戳:只做标记,不织入折线', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip,
          start: day, end: day + 60 * minute, geometry: geometry());
      final id = newId('step');
      h.adb.db.execute('''
        INSERT INTO step (id, trip_id, title, body, start_utc, end_utc,
          time_quality, local_date, time_zone, lat, lng, place_name_snapshot,
          status, visibility, revision, created_at, updated_at)
        VALUES (?, ?, '打卡', '正文', NULL, NULL, 'unknown', '2024-09-22',
          '+08:00', 30.009, 120.009, '某地', 'confirmed', 'visible', 1, ?, ?)
      ''', [id, trip, h.nowMs, h.nowMs]);
      final scene = h.m5.mapQuery.tripScene(trip);
      expect(scene.routes.single.points, hasLength(6));
      expect(scene.markers.where((m) => m.kind == MapFeatureKind.step),
          hasLength(1));
    });
  });
}
