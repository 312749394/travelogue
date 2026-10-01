/// TrackCorrections / TrackCorrectionsQuery(M2 文档 §4)与修正的生效语义。
///
/// 修正永不改写 M1 原始观测:ignore/restore 只影响派生计算的有效点集,
/// mark_gap/set_stay_center/set_mode 作为分析输入参与重算。
/// undo 通过 superseded_id 指向原修正;带 superseded_id 的行只作废目标,
/// 自身不再参与生效(避免「撤销忽略」反而再次忽略)。
library;

import 'dart:convert';

import 'package:td_core/td_core.dart';

import 'dedupe.dart';
import 'geo.dart';
import 'models.dart';

/// 停留中心人工覆盖。
class StayCenterOverride {
  final UtcRange range;
  final double lat;
  final double lng;

  const StayCenterOverride(this.range, this.lat, this.lng);
}

/// 交通方式人工指定。
class ModeOverride {
  final UtcRange range;
  final String mode;

  const ModeOverride(this.range, this.mode);
}

/// 一趟分析需要感知的全部生效修正。
class EffectiveCorrections {
  /// 被忽略的原始点 ID(有效观测之外,不参与距离与几何)。
  final Set<String> ignoredPointIds = {};

  /// 人工标记的缺口(mark_gap):段在此截断,不连线。
  final List<GapSpan> extraGaps = [];
  final List<StayCenterOverride> stayCenterOverrides = [];
  final List<ModeOverride> modeOverrides = [];
}

/// 修正仓储与生效计算。跨包只读 M1 的 raw_track_point(按契约列名)。
class CorrectionStore {
  final AppDatabase adb;

  CorrectionStore(this.adb);

  /// 旅行当前修正版本号(单调递增计数,无修正为 0)。
  int revisionOf(String tripId) {
    final rows = adb.rows(
        'SELECT MAX(revision) AS m FROM track_correction WHERE trip_id = ?',
        [tripId]);
    return (rows.first['m'] as int?) ?? 0;
  }

  List<TrackCorrection> allFor(String tripId) => adb
      .rows('SELECT * FROM track_correction WHERE trip_id = ? ORDER BY revision',
          [tripId])
      .map(TrackCorrection.fromRow)
      .toList();

  /// 生效修正:未删除、未被撤销、自身不是撤销标记。
  List<TrackCorrection> activeFor(String tripId) {
    final all = allFor(tripId);
    final supersededIds = <String>{
      for (final c in all)
        if (c.supersededId != null) c.supersededId!,
    };
    return [
      for (final c in all)
        if (c.deletedAt == null &&
            c.supersededId == null &&
            !supersededIds.contains(c.id))
          c,
    ];
  }

  /// 汇总生效修正对分析的影响。
  EffectiveCorrections effectiveFor(String tripId) {
    final eff = EffectiveCorrections();
    for (final c in activeFor(tripId)) {
      final p = c.payloadJson;
      switch (c.kind) {
        case CorrectionKind.ignorePoints:
          eff.ignoredPointIds.addAll(_pointIds(tripId, p));
          break;
        case CorrectionKind.restorePoints:
          eff.ignoredPointIds.removeAll(_pointIds(tripId, p));
          break;
        case CorrectionKind.markGap:
          final s = p['startUtc'];
          final e = p['endUtc'];
          if (s is int && e is int) eff.extraGaps.add(GapSpan(s, e));
          break;
        case CorrectionKind.setStayCenter:
          final s = p['startUtc'];
          final e = p['endUtc'];
          final lat = p['lat'];
          final lng = p['lng'];
          if (s is int && e is int && lat is num && lng is num) {
            eff.stayCenterOverrides
                .add(StayCenterOverride(UtcRange(s, e), lat.toDouble(), lng.toDouble()));
          }
          break;
        case CorrectionKind.setMode:
          final s = p['startUtc'];
          final e = p['endUtc'];
          final mode = p['mode'];
          if (s is int && e is int && mode is String) {
            eff.modeOverrides.add(ModeOverride(UtcRange(s, e), mode));
          }
          break;
        default:
          break; // 未知类型保留在历史中,不影响当前计算
      }
    }
    return eff;
  }

  /// 修正命中的原始点 ID:优先 payload.pointIds,否则按时间范围圈定。
  Set<String> _pointIds(String tripId, Map<String, Object?> payload) {
    final ids = payload['pointIds'];
    if (ids is List && ids.isNotEmpty) {
      return {for (final i in ids) i as String};
    }
    final s = payload['startUtc'];
    final e = payload['endUtc'];
    if (s is! int || e is! int) return const {};
    return {
      for (final r in adb.rows(
          'SELECT id FROM raw_track_point WHERE trip_id = ? AND captured_at_utc BETWEEN ? AND ?',
          [tripId, s, e]))
        r['id'] as String,
    };
  }
}

/// 预览任务 kind(preview 同步完成,result 即 CorrectionPreview)。
const String m2PreviewJobKind = 'm2_preview';

/// 分析任务 kind(与 AnalysisEngine.jobKind 一致,避免循环依赖在此声明)。
const String m2AnalyzeJobKind = 'm2_analyze';

class TrackCorrections {
  final AppDatabase adb;
  final JobQueue jobs;
  final NowMs now;
  final DedupeStore dedupe;
  final CorrectionStore store;

  TrackCorrections({
    required this.adb,
    required this.jobs,
    required this.now,
    required this.dedupe,
    required this.store,
  });

  /// preview(tripId, correction, ctx) -> JobRef:
  /// 同步计算并完成一个预览任务(不写任何正式修正),返回已完成任务引用。
  JobRef preview(String tripId, CorrectionInput correction, CommandContext ctx) {
    _validateInput(tripId, correction);
    final preview = _buildPreview(tripId, correction);
    final job = jobs.enqueue(
      kind: m2PreviewJobKind,
      dedupeKey: 'm2_preview|${ctx.requestId}',
      tripId: tripId,
      payload: jsonEncode(correction.toJson()),
    );
    // 修复:预览在入队后同调用内同步完成,不经队列认领;先 markRunning
    // 再 complete,否则 complete 的 running 守卫使结果写入成为空操作,
    // previewResult 永远看到 queued(与 GPX 导入相同的任务生命周期)。
    jobs.markRunning(job.jobId);
    jobs.complete(job.jobId, resultJson: jsonEncode(preview.toJson()));
    return JobRef(
        jobId: job.jobId, state: 'succeeded', inputRevision: job.inputRevision);
  }

  /// apply(tripId, correction, previewId?, ctx) -> CorrectionResult。
  /// 校验基准(修正版本)未变,变了抛 ConflictError;
  /// 同 requestId + 同输入幂等返回上次结果。
  CorrectionResult apply(
    String tripId,
    CorrectionInput correction,
    CommandContext ctx, {
    String? previewId,
  }) {
    _validateInput(tripId, correction);
    final inputHash = stableHash(jsonEncode({
      'op': 'm2correction.apply',
      'tripId': tripId,
      'correction': correction.toJson(),
      'previewId': previewId,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return CorrectionResult.fromJson(
          jsonDecode(done) as Map<String, Object?>);
    }

    final currentRevision = store.revisionOf(tripId);
    if (ctx.expectedRevision != null && ctx.expectedRevision != currentRevision) {
      throw ConflictError(currentRevision, '修正基准已变化,请刷新后重试');
    }
    final warnings = <String>[];
    if (previewId != null) {
      final base = _previewBaseRevision(previewId, tripId);
      if (base == null) {
        throw InvalidInput('预览任务不存在或类型不匹配', {'previewId': previewId});
      }
      if (base.$1 != currentRevision) {
        throw ConflictError(
            currentRevision, '相关数据已变化,请重新预览,不套用过期影响说明');
      }
      if (base.$2 != _tripWatermark(tripId)) {
        // 入库水位变化只提示:录制期间点持续入库,不作为确认冲突的硬条件。
        warnings.add('base_watermark_changed');
      }
    }

    final ts = now();
    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      final revision = currentRevision + 1;
      final row = TrackCorrection(
        id: newId('cor'),
        tripId: tripId,
        kind: correction.kind,
        sourceAnchor: _sourceAnchorOf(tripId, correction),
        payload: jsonEncode(correction.payload),
        revision: revision,
        createdAt: ts,
        updatedAt: ts,
      );
      adb.db.execute('''
        INSERT INTO track_correction (id, trip_id, kind, source_anchor, payload,
            revision, superseded_id, deleted_at, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, NULL, NULL, ?, ?)
      ''', [
        row.id, row.tripId, row.kind, row.sourceAnchor, row.payload,
        row.revision, row.createdAt, row.updatedAt,
      ]);
      final range = correction.range;
      if (range != null) {
        _insertPendingRange(tripId, range, PendingReason.correction);
      }
      final job = jobs.enqueue(
        kind: m2AnalyzeJobKind,
        dedupeKey: '$m2AnalyzeJobKind|$tripId',
        tripId: tripId,
        inputRevision: _tripRevision(tripId),
      );
      final result = CorrectionResult(
        correction: row,
        job: JobRef(
            jobId: job.jobId,
            state: job.state.name,
            inputRevision: job.inputRevision),
        warnings: warnings,
      );
      dedupe.complete(ctx.requestId, jsonEncode(result.toJson()));
      return result;
    });
    return result;
  }

  /// undo(correctionId, ctx) -> CorrectionResult:
  /// 新修正 superseded_id 指向原修正,再安排受影响区间。
  CorrectionResult undo(String correctionId, CommandContext ctx) {
    final rows =
        adb.rows('SELECT * FROM track_correction WHERE id = ?', [correctionId]);
    if (rows.isEmpty) {
      throw InvalidInput('修正不存在', {'correctionId': correctionId});
    }
    final original = TrackCorrection.fromRow(rows.first);
    if (original.deletedAt != null) {
      throw InvalidStateError('修正已删除,不能撤销', {'correctionId': correctionId});
    }
    final undone = adb.rows(
        'SELECT id FROM track_correction WHERE superseded_id = ?',
        [correctionId]);
    if (undone.isNotEmpty) {
      throw InvalidStateError('修正已被撤销', {'correctionId': correctionId});
    }

    final inputHash = stableHash(jsonEncode({
      'op': 'm2correction.undo',
      'correctionId': correctionId,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return CorrectionResult.fromJson(
          jsonDecode(done) as Map<String, Object?>);
    }

    final tripRows = adb.rows(
        'SELECT revision, deleted_at FROM trip WHERE id = ?', [original.tripId]);
    if (tripRows.isEmpty) {
      throw InvalidInput('旅行不存在', {'tripId': original.tripId});
    }

    final ts = now();
    return adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      final revision = store.revisionOf(original.tripId) + 1;
      final row = TrackCorrection(
        id: newId('cor'),
        tripId: original.tripId,
        kind: original.kind,
        sourceAnchor: original.sourceAnchor,
        payload: jsonEncode({
          ...original.payloadJson,
          'undoOf': original.id,
        }),
        revision: revision,
        supersededId: original.id,
        createdAt: ts,
        updatedAt: ts,
      );
      adb.db.execute('''
        INSERT INTO track_correction (id, trip_id, kind, source_anchor, payload,
            revision, superseded_id, deleted_at, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, NULL, ?, ?)
      ''', [
        row.id, row.tripId, row.kind, row.sourceAnchor, row.payload,
        row.revision, row.supersededId, row.createdAt, row.updatedAt,
      ]);
      final range = original.range;
      if (range != null) {
        _insertPendingRange(original.tripId, range, PendingReason.correction);
      }
      final job = jobs.enqueue(
        kind: m2AnalyzeJobKind,
        dedupeKey: '$m2AnalyzeJobKind|${original.tripId}',
        tripId: original.tripId,
        inputRevision: _tripRevision(original.tripId),
      );
      final result = CorrectionResult(
        correction: row,
        job: JobRef(
            jobId: job.jobId,
            state: job.state.name,
            inputRevision: job.inputRevision),
      );
      dedupe.complete(ctx.requestId, jsonEncode(result.toJson()));
      return result;
    });
  }

  // ---- 内部工具 ----

  void _validateInput(String tripId, CorrectionInput correction) {
    final tripRows =
        adb.rows('SELECT deleted_at FROM trip WHERE id = ?', [tripId]);
    if (tripRows.isEmpty) throw InvalidInput('旅行不存在', {'tripId': tripId});
    if (tripRows.first['deleted_at'] != null) {
      throw InvalidStateError('旅行已删除', {'tripId': tripId});
    }
    final error = correction.validate();
    if (error != null) throw InvalidInput(error, {'kind': correction.kind});
  }

  CorrectionPreview _buildPreview(String tripId, CorrectionInput correction) {
    final range = correction.range ?? const UtcRange(0, 0);
    final curRun = adb.rows('''
      SELECT r.id FROM analysis_run r
      JOIN current_analysis c ON c.run_id = r.id WHERE c.trip_id = ?
    ''', [tripId]);
    final stayRanges = <UtcRange>[];
    final segmentRanges = <UtcRange>[];
    if (curRun.isNotEmpty) {
      final runId = curRun.first['id'] as String;
      for (final r in adb.rows('''
          SELECT arrival_utc, departure_utc FROM stay
          WHERE analysis_run_id = ? AND arrival_utc <= ? AND
                COALESCE(departure_utc, arrival_utc) >= ?
          ORDER BY arrival_utc
        ''', [runId, range.endUtc, range.startUtc])) {
        stayRanges.add(UtcRange(r['arrival_utc'] as int,
            (r['departure_utc'] ?? r['arrival_utc']) as int));
      }
      for (final r in adb.rows('''
          SELECT start_utc, end_utc FROM segment
          WHERE analysis_run_id = ? AND start_utc <= ? AND end_utc >= ?
          ORDER BY start_utc
        ''', [runId, range.endUtc, range.startUtc])) {
        segmentRanges.add(UtcRange(r['start_utc'] as int, r['end_utc'] as int));
      }
    }

    double? before;
    double? after;
    double? delta;
    if (correction.kind == CorrectionKind.ignorePoints ||
        correction.kind == CorrectionKind.restorePoints) {
      final impact = distanceImpact(tripId, range, correction);
      before = impact.$1;
      after = impact.$2;
      delta = before - after;
    }

    return CorrectionPreview(
      correction: correction,
      baseCorrectionRevision: store.revisionOf(tripId),
      baseWatermark: _tripWatermark(tripId),
      affectedRanges: [range],
      affectedStayRanges: stayRanges,
      affectedSegmentRanges: segmentRanges,
      distanceBeforeM: before,
      distanceAfterM: after,
      distanceDeltaM: delta,
      triggersReanalysis: true,
    );
  }

  /// 忽略/恢复类修正的距离影响(米):与重算同一口径——
  /// 有效观测连续区间、不跨缺口;移除点后剩余点重新连接,不虚构直线之外的距离。
  /// 返回 (修正前, 修正后)。
  (double, double) distanceImpact(
      String tripId, UtcRange range, CorrectionInput candidate,
      {double maxAccuracyM = 100}) {
    final eff = store.effectiveFor(tripId);
    final gaps = _recordingGaps(tripId) + eff.extraGaps;
    final ctxMs = 30 * 60 * 1000;
    final points =
        _pointsIn(tripId, range.startUtc - ctxMs, range.endUtc + ctxMs);
    final touched = _pointIdsFor(tripId, candidate.payload);

    double sumOf(List<List<Object?>> sequence) {
      var total = 0.0;
      for (var i = 1; i < sequence.length; i++) {
        final a = sequence[i - 1];
        final b = sequence[i];
        final ta = a[1] as int;
        final tb = b[1] as int;
        // 与修正范围相交的观测腿才计入影响窗口。
        if (tb < range.startUtc || ta > range.endUtc) continue;
        if (gapBetweenSpans(gaps, ta, tb)) continue;
        total += haversineM(a[2] as double, a[3] as double,
            b[2] as double, b[3] as double);
      }
      return total;
    }

    if (candidate.kind == CorrectionKind.ignorePoints) {
      // 修正前:当前有效序列;修正后:候选命中的点从序列移除。
      final before = <List<Object?>>[];
      for (final p in points) {
        if (eff.ignoredPointIds.contains(p['id'])) continue;
        if (!_isGeometric(p, maxAccuracyM)) continue;
        before.add([p['id'], p['captured_at_utc'], p['lat'], p['lng']]);
      }
      final after = [
        for (final row in before)
          if (!touched.contains(row[0] as String)) row,
      ];
      return (sumOf(before), sumOf(after));
    }

    // restore_points:修正前 = 当前有效序列(被忽略者缺位);
    // 修正后 = 候选命中的被忽略点恢复回序列。
    final before = <List<Object?>>[];
    final after = <List<Object?>>[];
    for (final p in points) {
      final ignored = eff.ignoredPointIds.contains(p['id']);
      final restored = ignored && touched.contains(p['id']);
      if (!_isGeometric(p, maxAccuracyM)) continue;
      if (!ignored) {
        before.add([p['id'], p['captured_at_utc'], p['lat'], p['lng']]);
        after.add([p['id'], p['captured_at_utc'], p['lat'], p['lng']]);
      } else if (restored) {
        after.add([p['id'], p['captured_at_utc'], p['lat'], p['lng']]);
      }
    }
    return (sumOf(before), sumOf(after));
  }

  /// 时间范围内的原始点(含边界上下文,只读 M1 表)。
  List<Map<String, Object?>> _pointsIn(String tripId, int s, int e) =>
      adb.rows('''
        SELECT id, captured_at_utc, lat, lng, accuracy FROM raw_track_point
        WHERE trip_id = ? AND captured_at_utc >= ? AND captured_at_utc <= ?
        ORDER BY captured_at_utc, ingest_seq
      ''', [tripId, s, e]);

  bool _isGeometric(Map<String, Object?> p, double maxAccuracyM) {
    if (p['lat'] == null || p['lng'] == null) return false;
    final acc = p['accuracy'];
    if (acc is num && acc.toDouble() > maxAccuracyM) return false;
    return true;
  }

  /// 修正 payload 命中的点 ID(时间范围或显式 pointIds)。
  Set<String> _pointIdsFor(String tripId, Map<String, Object?> payload) {
    final ids = payload['pointIds'];
    if (ids is List && ids.isNotEmpty) {
      return {for (final i in ids) i as String};
    }
    final s = payload['startUtc'];
    final e = payload['endUtc'];
    if (s is! int || e is! int) return const {};
    return {
      for (final r in adb.rows(
          'SELECT id FROM raw_track_point WHERE trip_id = ? AND captured_at_utc BETWEEN ? AND ?',
          [tripId, s, e]))
        r['id'] as String,
    };
  }

  List<GapSpan> _recordingGaps(String tripId) => [
        for (final r in adb.rows(
            'SELECT start_utc, end_utc FROM recording_gap WHERE trip_id = ?',
            [tripId]))
          GapSpan(r['start_utc'] as int, r['end_utc'] as int?),
      ];

  (int, int)? _previewBaseRevision(String previewId, String tripId) {
    final job = jobs.byId(previewId);
    if (job == null || job.kind != m2PreviewJobKind) return null;
    if (job.tripId != tripId) return null;
    final result = job.result;
    if (result == null) return null;
    final decoded = jsonDecode(result) as Map<String, Object?>;
    return (
      decoded['baseCorrectionRevision'] as int,
      decoded['baseWatermark'] as int,
    );
  }

  int _tripWatermark(String tripId) {
    final rows = adb.rows(
        'SELECT last_ingest_seq FROM track_ingest_watermark WHERE trip_id = ?',
        [tripId]);
    return rows.isEmpty ? 0 : rows.first['last_ingest_seq'] as int;
  }

  int _tripRevision(String tripId) {
    final rows =
        adb.rows('SELECT revision FROM trip WHERE id = ?', [tripId]);
    return rows.isEmpty ? 0 : rows.first['revision'] as int;
  }

  String _sourceAnchorOf(String tripId, CorrectionInput correction) {
    final range = correction.range;
    final span = adb.rows('''
      SELECT MIN(captured_at_utc) AS mn, MAX(captured_at_utc) AS mx
      FROM raw_track_point WHERE trip_id = ? AND captured_at_utc BETWEEN ? AND ?
    ''', [tripId, range?.startUtc ?? 0, range?.endUtc ?? 0]).first;
    return jsonEncode({
      'tripId': tripId,
      'startUtc': range?.startUtc,
      'endUtc': range?.endUtc,
      'pointCount': span['mn'] == null
          ? 0
          : _countPoints(tripId, range!.startUtc, range.endUtc),
    });
  }

  int _countPoints(String tripId, int s, int e) {
    final rows = adb.rows(
        'SELECT COUNT(*) AS c FROM raw_track_point WHERE trip_id = ? AND captured_at_utc BETWEEN ? AND ?',
        [tripId, s, e]);
    return rows.first['c'] as int;
  }

  void _insertPendingRange(String tripId, UtcRange range, String reason) {
    adb.db.execute('''
      INSERT INTO pending_range (id, trip_id, start_utc, end_utc, reason, created_at)
      VALUES (?, ?, ?, ?, ?, ?)
    ''', [newId('pdr'), tripId, range.startUtc, range.endUtc, reason, now()]);
  }
}

class TrackCorrectionsQuery {
  final AppDatabase adb;
  final JobQueue jobs;

  TrackCorrectionsQuery({required this.adb, required this.jobs});

  /// previewResult(jobId) -> CorrectionPreview。
  CorrectionPreview previewResult(String jobId) {
    final job = jobs.byId(jobId);
    if (job == null) throw InvalidInput('任务不存在', {'jobId': jobId});
    if (job.kind != m2PreviewJobKind) {
      throw InvalidInput('任务不是纠错预览', {'jobId': jobId, 'kind': job.kind});
    }
    if (job.state != JobState.succeeded || job.result == null) {
      throw InvalidStateError('预览尚未完成', {'jobId': jobId, 'state': job.state.name});
    }
    return CorrectionPreview.fromJson(
        jsonDecode(job.result!) as Map<String, Object?>);
  }
}
