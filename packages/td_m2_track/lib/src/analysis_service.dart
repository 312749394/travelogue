/// TrackAnalysis / TrackAnalysisQuery(M2 文档 §4):
/// 分析任务的安排(schedule/rebuild)与当前版本查询(getCurrent/listIssues)。
library;

import 'dart:convert';

import 'package:td_core/td_core.dart';

import 'analysis_engine.dart';
import 'models.dart';

class TrackAnalysis {
  final AppDatabase adb;
  final JobQueue jobs;
  final NowMs now;

  TrackAnalysis({required this.adb, required this.jobs, required this.now});

  /// schedule(tripId, dirtyRange?, reason, ctx) -> JobRef:
  /// 写入待处理区间并入队(kind='m2_analyze',dedupeKey 含 tripId,
  /// 同旅行任务靠 JobQueue 去重串行/合并)。重复安排同一旅行返回既有任务。
  JobRef schedule(
    String tripId, {
    UtcRange? dirtyRange,
    String reason = PendingReason.newPoints,
    required CommandContext ctx,
  }) {
    if (!PendingReason.all.contains(reason)) {
      throw InvalidInput('未知待处理原因', {'reason': reason});
    }
    final trip = _requireTrip(tripId);
    if (dirtyRange != null && dirtyRange.endUtc < dirtyRange.startUtc) {
      throw const InvalidInput('区间结束时间不能早于开始时间');
    }
    return adb.transaction(() {
      if (dirtyRange != null) {
        adb.db.execute('''
          INSERT INTO pending_range (id, trip_id, start_utc, end_utc, reason, created_at)
          VALUES (?, ?, ?, ?, ?, ?)
        ''', [
          newId('pdr'), tripId, dirtyRange.startUtc, dirtyRange.endUtc, reason,
          now(),
        ]);
      }
      final job = jobs.enqueue(
        kind: AnalysisEngine.jobKind,
        dedupeKey: '${AnalysisEngine.jobKind}|$tripId',
        tripId: tripId,
        inputRevision: trip['revision'] as int,
      );
      return JobRef(
        jobId: job.jobId,
        state: job.state.name,
        inputRevision: job.inputRevision,
      );
    });
  }

  /// rebuild(tripId, config?, ctx) -> JobRef:全量重算(reason='rebuild')。
  /// 参数随任务负载传递,执行器优先使用;若并入已在途任务则沿用该任务的参数。
  JobRef rebuild(
    String tripId, {
    TrackAnalysisConfig? config,
    required CommandContext ctx,
  }) {
    final trip = _requireTrip(tripId);
    final span = adb.rows('''
      SELECT MIN(captured_at_utc) AS mn, MAX(captured_at_utc) AS mx
      FROM raw_track_point WHERE trip_id = ?
    ''', [tripId]).first;
    return adb.transaction(() {
      if (span['mn'] != null) {
        adb.db.execute('''
          INSERT INTO pending_range (id, trip_id, start_utc, end_utc, reason, created_at)
          VALUES (?, ?, ?, ?, 'rebuild', ?)
        ''', [
          newId('pdr'),
          tripId,
          (span['mn'] as int) - 1,
          (span['mx'] as int) + 1,
          now(),
        ]);
      }
      final job = jobs.enqueue(
        kind: AnalysisEngine.jobKind,
        dedupeKey: '${AnalysisEngine.jobKind}|$tripId',
        tripId: tripId,
        inputRevision: trip['revision'] as int,
        payload:
            config == null ? null : jsonEncode({'config': config.toJson()}),
      );
      return JobRef(
        jobId: job.jobId,
        state: job.state.name,
        inputRevision: job.inputRevision,
      );
    });
  }

  Map<String, Object?> _requireTrip(String tripId) {
    final rows =
        adb.rows('SELECT * FROM trip WHERE id = ?', [tripId]);
    if (rows.isEmpty) throw InvalidInput('旅行不存在', {'tripId': tripId});
    if (rows.first['deleted_at'] != null) {
      throw InvalidStateError('旅行已删除', {'tripId': tripId});
    }
    return rows.first;
  }
}

class TrackAnalysisQuery {
  final AppDatabase adb;
  final JobQueue jobs;

  TrackAnalysisQuery({required this.adb, required this.jobs});

  /// getCurrent(tripId) -> AnalysisSnapshot:
  /// 当前版本全景 + 已处理水位 + 待更新区间 + updating 标记。
  /// 计算期间返回上一个完整结果并置 updating=true。
  AnalysisSnapshot getCurrent(String tripId) {
    final tripRows =
        adb.rows('SELECT id FROM trip WHERE id = ?', [tripId]);
    if (tripRows.isEmpty) throw InvalidInput('旅行不存在', {'tripId': tripId});

    final cur = adb.rows('''
      SELECT r.* FROM analysis_run r
      JOIN current_analysis c ON c.run_id = r.id WHERE c.trip_id = ?
    ''', [tripId]);

    final watermark = _watermark(tripId);
    final pending = adb
        .rows('SELECT * FROM pending_range WHERE trip_id = ? ORDER BY start_utc',
            [tripId])
        .map(PendingRange.fromRow)
        .toList();
    final updating = _hasActiveJob(tripId) || _hasComputingRun(tripId);
    final correctionRevision = _correctionRevision(tripId);

    if (cur.isEmpty) {
      return AnalysisSnapshot(
        tripId: tripId,
        hasCurrent: false,
        stays: const [],
        segments: const [],
        issues: const [],
        inputHighWatermark: 0,
        tripIngestWatermark: watermark,
        pendingRanges: pending,
        updating: updating,
        correctionRevision: correctionRevision,
        observedDistanceM: 0,
      );
    }
    final run = AnalysisRun.fromRow(cur.first);
    final runId = run.id;
    final stays = adb
        .rows('SELECT * FROM stay WHERE analysis_run_id = ? ORDER BY arrival_utc',
            [runId])
        .map(Stay.fromRow)
        .toList();
    final segments = adb
        .rows(
            'SELECT * FROM segment WHERE analysis_run_id = ? ORDER BY start_utc',
            [runId])
        .map(Segment.fromRow)
        .toList();
    final issues = adb
        .rows(
            'SELECT * FROM track_issue WHERE analysis_run_id = ? ORDER BY created_at, id',
            [runId])
        .map(TrackIssue.fromRow)
        .toList();
    var observed = 0.0;
    for (final s in segments) {
      observed += s.distance ?? 0;
    }
    return AnalysisSnapshot(
      tripId: tripId,
      hasCurrent: true,
      run: run,
      stays: stays,
      segments: segments,
      issues: issues,
      inputHighWatermark: run.inputHighWatermark,
      tripIngestWatermark: watermark,
      pendingRanges: pending,
      updating: updating,
      correctionRevision: correctionRevision,
      observedDistanceM: observed,
    );
  }

  /// listIssues(tripId, cursor?, limit) -> `Page<TrackIssue>`:
  /// 当前版本的异常按 (created_at, id) 稳定 keyset 分页。
  Page<TrackIssue> listIssues(String tripId,
      {String? cursor, int limit = 50}) {
    final tripRows =
        adb.rows('SELECT id FROM trip WHERE id = ?', [tripId]);
    if (tripRows.isEmpty) throw InvalidInput('旅行不存在', {'tripId': tripId});
    final effLimit = limit < 1 ? 1 : (limit > 200 ? 200 : limit);
    Map<String, Object?>? cur;
    if (cursor != null) {
      try {
        cur = CursorCodec.decode(cursor);
      } on FormatException {
        throw const InvalidInput('游标不合法');
      }
    }
    final curRun = adb.rows('''
      SELECT r.id FROM analysis_run r
      JOIN current_analysis c ON c.run_id = r.id WHERE c.trip_id = ?
    ''', [tripId]);
    if (curRun.isEmpty) {
      return Page(const [], nextCursor: null, revision: 0);
    }
    final runId = curRun.first['id'] as String;
    final where = <String>['analysis_run_id = ?'];
    final params = <Object?>[runId];
    if (cur != null) {
      if (cur['o'] != 'i') throw const InvalidInput('游标与查询不匹配');
      where.add('(created_at > ? OR (created_at = ? AND id > ?))');
      params
        ..add(cur['c'] as int)
        ..add(cur['c'] as int)
        ..add(cur['i'] as String);
    }
    final rows = adb.rows('''
      SELECT * FROM track_issue WHERE ${where.join(' AND ')}
      ORDER BY created_at, id LIMIT ${effLimit + 1}
    ''', params);
    final hasMore = rows.length > effLimit;
    final pageRows = hasMore ? rows.sublist(0, effLimit) : rows;
    final items = pageRows.map(TrackIssue.fromRow).toList();
    String? nextCursor;
    if (hasMore && pageRows.isNotEmpty) {
      final last = pageRows.last;
      nextCursor = CursorCodec.encode({
        'o': 'i',
        'c': last['created_at'] as int,
        'i': last['id'] as String,
      });
    }
    return Page(items,
        nextCursor: nextCursor, revision: _correctionRevision(tripId));
  }

  int _watermark(String tripId) {
    final rows = adb.rows(
        'SELECT last_ingest_seq FROM track_ingest_watermark WHERE trip_id = ?',
        [tripId]);
    return rows.isEmpty ? 0 : rows.first['last_ingest_seq'] as int;
  }

  bool _hasActiveJob(String tripId) {
    final rows = adb.rows('''
      SELECT 1 FROM job WHERE trip_id = ? AND kind = ? AND state IN ('queued','running','waiting') LIMIT 1
    ''', [tripId, AnalysisEngine.jobKind]);
    return rows.isNotEmpty;
  }

  bool _hasComputingRun(String tripId) {
    final rows = adb.rows(
        "SELECT 1 FROM analysis_run WHERE trip_id = ? AND state = 'computing' LIMIT 1",
        [tripId]);
    return rows.isNotEmpty;
  }

  int _correctionRevision(String tripId) {
    final rows = adb.rows(
        'SELECT MAX(revision) AS m FROM track_correction WHERE trip_id = ?',
        [tripId]);
    return (rows.first['m'] as int?) ?? 0;
  }
}
