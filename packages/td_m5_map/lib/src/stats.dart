library;

import 'package:td_core/td_core.dart';

import 'db_util.dart';
import 'models.dart';

class TripStatsQuery {
  final AppDatabase adb;
  const TripStatsQuery(this.adb);

  TripStatistics get(String tripId, {DateRange? scope}) {
    final trips = adb.rows('SELECT * FROM trip WHERE id = ?', [tripId]);
    if (trips.isEmpty || dbInt(trips.first['deleted_at']) != null) {
      throw InvalidInput('旅行不存在或已删除: $tripId');
    }
    final current = adb.rows(
        'SELECT run_id FROM current_analysis WHERE trip_id = ?', [tripId]);
    final runId = current.isEmpty ? null : current.first['run_id'] as String;
    var observed = 0.0, estimated = 0.0, moving = 0, unknown = 0, staying = 0;
    if (runId != null) {
      for (final r in adb
          .rows('SELECT * FROM segment WHERE analysis_run_id = ?', [runId])) {
        if (!(scope ?? const DateRange())
            .overlaps(dbInt(r['start_utc']), dbInt(r['end_utc']))) {
          continue;
        }
        final distance = dbDouble(r['distance']) ?? 0;
        if (dbInt(r['is_estimated']) == 1) {
          estimated += distance;
        } else {
          observed += distance;
        }
        final duration =
            (dbInt(r['end_utc'])! - dbInt(r['start_utc'])!).clamp(0, 1 << 62);
        if (r['mode'] == 'unknown') {
          unknown += duration;
        } else {
          moving += duration;
        }
      }
      for (final r in adb
          .rows('SELECT * FROM stay WHERE analysis_run_id = ?', [runId])) {
        if (!(scope ?? const DateRange())
            .overlaps(dbInt(r['arrival_utc']), dbInt(r['departure_utc']))) {
          continue;
        }
        final end = dbInt(r['departure_utc']);
        if (end != null) {
          staying += (end - dbInt(r['arrival_utc'])!).clamp(0, 1 << 62);
        }
      }
    }
    var recording = 0;
    for (final r in adb.rows(
        'SELECT started_at_utc, stopped_at_utc FROM recording_session WHERE trip_id = ?',
        [tripId])) {
      final s = dbInt(r['started_at_utc']);
      final e = dbInt(r['stopped_at_utc']);
      if (s != null && e != null) recording += (e - s).clamp(0, 1 << 62);
    }
    for (final r in adb.rows(
        'SELECT start_utc, end_utc FROM recording_gap WHERE trip_id = ?',
        [tripId])) {
      final e = dbInt(r['end_utc']);
      if (e != null) {
        recording -= (e - dbInt(r['start_utc'])!).clamp(0, 1 << 62);
      }
    }
    if (recording < 0) recording = 0;

    final stepCounts = adb.rows('''
      SELECT
        SUM(CASE WHEN status='confirmed' AND visibility='visible' AND deleted_at IS NULL THEN 1 ELSE 0 END) AS visible,
        SUM(CASE WHEN status='confirmed' AND visibility='hidden' AND deleted_at IS NULL THEN 1 ELSE 0 END) AS hidden,
        SUM(CASE WHEN status='draft' AND deleted_at IS NULL THEN 1 ELSE 0 END) AS drafts,
        COALESCE(MAX(revision),0) AS max_revision
      FROM step WHERE trip_id = ?
    ''', [tripId]).first;
    final media = adb.rows('''
      SELECT COUNT(DISTINCT sm.media_id) AS total,
        COUNT(DISTINCT CASE WHEN mm.copy_state IS NULL OR mm.copy_state != 'ready' THEN sm.media_id END) AS incomplete
      FROM step_media sm JOIN step s ON s.id = sm.step_id
      LEFT JOIN managed_media mm ON mm.media_id = sm.media_id
      WHERE s.trip_id = ? AND s.deleted_at IS NULL
    ''', [tripId]).first;
    final t = trips.first;
    final start = dbInt(t['actual_start_utc']) ?? dbInt(t['planned_start_utc']);
    final end =
        dbInt(t['actual_end_utc']) ?? dbInt(t['planned_end_utc']) ?? start;
    final days = start == null || end == null
        ? 0
        : ((end - start).clamp(0, 1 << 62) ~/ Duration.millisecondsPerDay) + 1;
    return TripStatistics(
        tripId: tripId,
        observedDistanceMeters: observed,
        estimatedDistanceMeters: estimated,
        travelDays: days,
        recordingDurationMs: recording,
        movingDurationMs: moving,
        stayDurationMs: staying,
        unknownDurationMs: unknown,
        visibleConfirmedSteps: dbInt(stepCounts['visible']) ?? 0,
        hiddenSteps: dbInt(stepCounts['hidden']) ?? 0,
        draftSteps: dbInt(stepCounts['drafts']) ?? 0,
        uniqueMedia: dbInt(media['total']) ?? 0,
        incompleteMedia: dbInt(media['incomplete']) ?? 0,
        revision:
            '${dbInt(t['revision']) ?? 0}:${runId ?? 'none'}:${dbInt(stepCounts['max_revision']) ?? 0}');
  }
}
