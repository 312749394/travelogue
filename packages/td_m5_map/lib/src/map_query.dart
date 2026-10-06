library;

import 'dart:convert';

import 'package:td_core/td_core.dart';

import 'db_util.dart';
import 'douglas_peucker.dart';
import 'models.dart';

class MapQuery {
  final AppDatabase adb;
  const MapQuery(this.adb);

  MapScene tripScene(String tripId,
      {DateRange? dateRange,
      GeoBounds? viewport,
      double zoom = 13,
      String? revision,
      bool baseMapAvailable = true}) {
    final trip = adb.rows('SELECT * FROM trip WHERE id = ?', [tripId]);
    if (trip.isEmpty || dbInt(trip.first['deleted_at']) != null) {
      throw InvalidInput('旅行不存在或已删除: $tripId');
    }
    final current = adb.rows(
        'SELECT run_id, published_at_utc FROM current_analysis WHERE trip_id = ?',
        [tripId]);
    final runId = current.isEmpty ? null : current.first['run_id'] as String;
    final routes = <MapRoute>[];
    if (runId != null) {
      for (final row in adb.rows(
          'SELECT * FROM segment WHERE analysis_run_id = ? ORDER BY start_utc, id',
          [runId])) {
        if (!(dateRange ?? const DateRange())
            .overlaps(dbInt(row['start_utc']), dbInt(row['end_utc']))) {
          continue;
        }
        final points = _geometry(dbText(row['geometry']));
        final visible = viewport == null
            ? points
            : [
                for (final p in points)
                  if (viewport.contains(p)) p
              ];
        if (visible.isEmpty) continue;
        routes.add(MapRoute(
            featureId: 'segment:${row['id']}',
            segmentId: row['id'] as String,
            points: _thin(visible, zoom),
            estimated: dbInt(row['is_estimated']) == 1,
            mode: row['mode'] as String,
            distanceMeters: dbDouble(row['distance']) ?? 0));
      }
    }

    final gaps = <MapGap>[];
    for (final row in adb.rows(
        'SELECT * FROM recording_gap WHERE trip_id = ? ORDER BY start_utc',
        [tripId])) {
      if (!(dateRange ?? const DateRange())
          .overlaps(dbInt(row['start_utc']), dbInt(row['end_utc']))) {
        continue;
      }
      gaps.add(MapGap(
          featureId: 'gap:${row['id']}',
          gapId: row['id'] as String,
          startUtc: dbInt(row['start_utc'])!,
          endUtc: dbInt(row['end_utc']),
          reason: row['reason'] as String));
    }

    final markers = <MapMarker>[];
    // B01:原始定位点与停留必须可见。routes 只来自已分析的 segment,
    // markers 之前只来自足迹/建议——新建旅行首点入库后地图一片空白。
    // 这里补上:最新原始点(livePoint 标记)+当前分析轮的停留(stay 标记)。
    final rawPoints = adb.rows('''
      SELECT id, lat, lng, captured_at_utc, ingest_seq FROM raw_track_point
      WHERE trip_id = ? AND lat IS NOT NULL AND lng IS NOT NULL
      ORDER BY ingest_seq DESC LIMIT 1
    ''', [tripId]);
    var rawPointCount = 0;
    final rawCountRow = adb.rows(
        'SELECT COUNT(*) AS c, COALESCE(MAX(ingest_seq), 0) AS wm'
        ' FROM raw_track_point WHERE trip_id = ? AND lat IS NOT NULL'
        ' AND lng IS NOT NULL',
        [tripId]);
    rawPointCount = dbInt(rawCountRow.first['c']) ?? 0;
    final rawWatermark = dbInt(rawCountRow.first['wm']) ?? 0;
    for (final row in rawPoints) {
      final c = Coordinate(dbDouble(row['lat'])!, dbDouble(row['lng'])!);
      if (viewport != null && !viewport.contains(c)) continue;
      if (dateRange != null &&
          !(dateRange).overlaps(
              dbInt(row['captured_at_utc']), dbInt(row['captured_at_utc']))) {
        continue;
      }
      markers.add(MapMarker(
          featureId: 'livepoint:${row['id']}',
          kind: MapFeatureKind.livePoint,
          entityId: row['id'] as String,
          coordinate: c,
          label: '当前位置',
          atUtc: dbInt(row['captured_at_utc'])));
    }
    var stayCount = 0;
    if (runId != null) {
      for (final row in adb.rows('''
        SELECT id, center_lat, center_lng, arrival_utc, departure_utc
        FROM stay WHERE analysis_run_id = ? AND trip_id = ?
        ORDER BY arrival_utc, id
      ''', [runId, tripId])) {
        stayCount++;
        final c = Coordinate(
            dbDouble(row['center_lat'])!, dbDouble(row['center_lng'])!);
        if (viewport != null && !viewport.contains(c)) continue;
        if (!(dateRange ?? const DateRange()).overlaps(
            dbInt(row['arrival_utc']), dbInt(row['departure_utc']))) {
          continue;
        }
        final arrival = dbInt(row['arrival_utc']);
        final departure = dbInt(row['departure_utc']);
        final label = (arrival != null && departure != null)
            ? '停留 ${((departure - arrival) / 60000).round()} 分钟'
            : '停留中';
        markers.add(MapMarker(
            featureId: 'stay:${row['id']}',
            kind: MapFeatureKind.stay,
            entityId: row['id'] as String,
            coordinate: c,
            label: label,
            atUtc: arrival));
      }
    }
    for (final row in adb.rows('''
      SELECT id, lat, lng, title, place_name_snapshot, start_utc FROM step
      WHERE trip_id = ? AND status = 'confirmed' AND visibility = 'visible'
        AND deleted_at IS NULL AND lat IS NOT NULL AND lng IS NOT NULL
      ORDER BY local_date, start_utc, id
    ''', [tripId])) {
      if (!(dateRange ?? const DateRange())
          .overlaps(dbInt(row['start_utc']), dbInt(row['start_utc']))) {
        continue;
      }
      final c = Coordinate(dbDouble(row['lat'])!, dbDouble(row['lng'])!);
      if (viewport != null && !viewport.contains(c)) continue;
      markers.add(MapMarker(
          featureId: 'step:${row['id']}',
          kind: MapFeatureKind.step,
          entityId: row['id'] as String,
          coordinate: c,
          label: dbText(row['title']) ?? dbText(row['place_name_snapshot']),
          atUtc: dbInt(row['start_utc'])));
    }
    for (final row in adb.rows('''
      SELECT id, suggested_lat, suggested_lng, suggested_place, suggested_start_utc
      FROM step_suggestion WHERE trip_id = ? AND status = 'pending'
        AND suggested_lat IS NOT NULL AND suggested_lng IS NOT NULL
    ''', [tripId])) {
      final c = Coordinate(
          dbDouble(row['suggested_lat'])!, dbDouble(row['suggested_lng'])!);
      if (viewport != null && !viewport.contains(c)) continue;
      markers.add(MapMarker(
          featureId: 'suggestion:${row['id']}',
          kind: MapFeatureKind.suggestion,
          entityId: row['id'] as String,
          coordinate: c,
          label: dbText(row['suggested_place']),
          atUtc: dbInt(row['suggested_start_utc'])));
    }
    final queued = adb.rows(
        "SELECT COUNT(*) AS c FROM job WHERE trip_id = ? AND kind = 'm2_analyze' "
        "AND state IN ('queued','running','waiting')",
        [tripId]);
    // 修复:场景输出包含缺口与 pending 建议标记,其变化(新增/关闭缺口、
    // 建议重算 source_revision 递增)不碰旅行修订/水位/停留数,旧公式下
    // 携带旧 revision 的客户端会漏刷新。
    final gapRev = adb.rows(
        "SELECT COUNT(*) AS c, COALESCE(MAX(updated_at), 0) AS u "
        "FROM recording_gap WHERE trip_id = ?",
        [tripId]).first;
    final suggRev = adb.rows(
        "SELECT COUNT(*) AS c, COALESCE(MAX(source_revision), 0) AS r "
        "FROM step_suggestion WHERE trip_id = ? AND status = 'pending' "
        "AND suggested_lat IS NOT NULL AND suggested_lng IS NOT NULL",
        [tripId]).first;
    final sceneRevision =
        '${dbInt(trip.first['revision']) ?? 0}:${runId ?? 'none'}:${_stepRevision(tripId)}'
        ':raw$rawWatermark:stay$stayCount'
        ':gap${dbInt(gapRev['c'])}:${dbInt(gapRev['u'])}'
        ':sug${dbInt(suggRev['c'])}:${dbInt(suggRev['r'])}';
    if (revision != null && revision != sceneRevision) {
      throw ConflictError(0, '地图内容版本已变化');
    }
    return MapScene(
        tripId: tripId,
        revision: sceneRevision,
        routes: routes,
        gaps: gaps,
        markers: markers,
        baseMapState: baseMapAvailable ? 'available' : 'unavailable',
        updating: dbInt(queued.first['c'])! > 0,
        rawPointCount: rawPointCount);
  }

  MapFocus focusStep(String stepId) {
    final rows = adb.rows(
        'SELECT id, lat, lng FROM step WHERE id = ? AND deleted_at IS NULL',
        [stepId]);
    if (rows.isEmpty ||
        rows.first['lat'] == null ||
        rows.first['lng'] == null) {
      throw InvalidInput('足迹不存在或没有地图位置: $stepId');
    }
    return MapFocus(
        'step:$stepId',
        Coordinate(dbDouble(rows.first['lat'])!, dbDouble(rows.first['lng'])!),
        stepId);
  }

  SelectionTarget resolveFeature(String featureId) {
    final split = featureId.indexOf(':');
    if (split <= 0 || split == featureId.length - 1) {
      throw const InvalidInput('无效 featureId');
    }
    final type = featureId.substring(0, split);
    final id = featureId.substring(split + 1);
    final (table, kind) = switch (type) {
      'step' => ('step', MapFeatureKind.step),
      'suggestion' => ('step_suggestion', MapFeatureKind.suggestion),
      'issue' => ('track_issue', MapFeatureKind.issue),
      'stay' => ('stay', MapFeatureKind.stay),
      'livepoint' => ('raw_track_point', MapFeatureKind.livePoint),
      _ => throw InvalidInput('未知 feature 类型: $type'),
    };
    if (adb.rows('SELECT id FROM $table WHERE id = ?', [id]).isEmpty) {
      throw InvalidInput('feature 对应数据不存在: $featureId');
    }
    return SelectionTarget(featureId, kind, id);
  }

  int _stepRevision(String tripId) {
    final r = adb.rows(
        'SELECT COALESCE(MAX(revision), 0) AS r FROM step WHERE trip_id = ?',
        [tripId]);
    return dbInt(r.first['r']) ?? 0;
  }

  List<Coordinate> _geometry(String? value) {
    if (value == null || value.isEmpty) return const [];
    final raw = jsonDecode(value) as List;
    return [
      for (final p in raw) Coordinate((p as List)[0] as double, p[1] as double)
    ];
  }

  List<Coordinate> _thin(List<Coordinate> points, double zoom) {
    final maxPoints = zoom >= 15 ? 1000 : (zoom >= 11 ? 400 : 120);
    return adaptiveSimplify(points, zoom: zoom, maxPoints: maxPoints);
  }
}
