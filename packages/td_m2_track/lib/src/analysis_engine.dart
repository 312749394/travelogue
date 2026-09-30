/// 分析执行器(M2 文档 §5):任务执行、增量窗口规划、轨迹算法与版本切换保护。
///
/// 执行流程(executeJob,内部用 JobQueue):
/// 1. 规划处理窗口:pending_range ∪ 水位之后的新点;回看扩展覆盖与窗口
///    起点搭界的旧停留/移动段(含未结束停留),区间前后各加载边界上下文。
/// 2. 计算:新 analysis_run(state=computing)+ 前缀保留结果 + 窗口内重算的
///    stay/segment/track_issue;计算期间 getCurrent 仍返回上一个完整结果。
/// 3. 发布(短事务校验,重算保护):
///    (a) 本次窗口内没有更新的 ingest_seq 点(有 → 该区间重试);
///    (b) correction_revision 未变(变 → 重试)。
///    通过才切 current_analysis、旧 run 标 superseded、消掉 pending_range、
///    发 AnalysisPublished;执行器提交前复核取消标记,不发布(A14)。
///
/// 校验范围仅限本次窗口与边界上下文:窗口外新数据留待下一轮,由水位在
/// 同一任务的下一轮计算中继续处理,不以全旅行持续追加为由无限作废。
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:td_core/td_core.dart';

import 'corrections.dart';
import 'dedupe.dart';
import 'geo.dart';
import 'models.dart';

/// 一次执行的结果。
class EngineExecution {
  final String jobId;

  /// completed / cancelled / failed。
  final String outcome;
  final int computeRounds;
  final int publishedRuns;
  final String? lastRunId;

  const EngineExecution({
    required this.jobId,
    required this.outcome,
    required this.computeRounds,
    required this.publishedRuns,
    this.lastRunId,
  });
}

/// 加载窗口内的原始观测点(只读 M1)。
class WindowPoint {
  final String id;
  final String sessionId;
  final int ingestSeq;
  final int t;
  final double? lat;
  final double? lng;
  final double? accuracy;

  const WindowPoint({
    required this.id,
    required this.sessionId,
    required this.ingestSeq,
    required this.t,
    this.lat,
    this.lng,
    this.accuracy,
  });
}

/// 一轮计算的计划。
class WindowPlan {
  final String tripId;
  final String? prevRunId;

  /// 实际加载的数据边界(含上下文)。
  final int contextStart;
  final int contextEnd;
  final List<WindowPoint> points;
  final List<String> plannedPendingIds;

  /// 计算开始时的输入快照。
  final int snapshotWatermark;
  final int snapshotTripRevision;
  final int snapshotCorrectionRevision;

  /// 全旅行最后一个点的采集时间(判定开放停留)。
  final int tripMaxCaptured;

  const WindowPlan({
    required this.tripId,
    required this.prevRunId,
    required this.contextStart,
    required this.contextEnd,
    required this.points,
    required this.plannedPendingIds,
    required this.snapshotWatermark,
    required this.snapshotTripRevision,
    required this.snapshotCorrectionRevision,
    required this.tripMaxCaptured,
  });
}

/// 计算产物(落库后的计数 + 保留结果的迁移计划)。
/// 保留行沿用原 ID;迁移(改挂到新 run)在发布事务中执行,
/// 校验失败或取消时旧版本保持完整,重试安全。
class CarrySegmentPlan {
  final String id;
  final String? fromStayId;
  final String? toStayId;

  const CarrySegmentPlan(this.id, this.fromStayId, this.toStayId);
}

class CarryPlan {
  final String prevRunId;
  final List<String> stayIds;
  final List<String> issueIds;
  final List<CarrySegmentPlan> segments;

  const CarryPlan({
    required this.prevRunId,
    required this.stayIds,
    required this.issueIds,
    required this.segments,
  });
}

class ComputedRun {
  final String? runId;
  final CarryPlan? carry;
  final int stayCount;
  final int segmentCount;
  final int issueCount;

  const ComputedRun({
    this.runId,
    this.carry,
    this.stayCount = 0,
    this.segmentCount = 0,
    this.issueCount = 0,
  });
}

/// 算法草稿(内存)。
class StayDraft {
  final String id = newId('stay');
  final int arrivalUtc;
  final int? departureUtc;
  final List<WindowPoint> points;
  double centerLat;
  double centerLng;
  double? radius;
  double confidence;
  final bool isOpen;
  bool centerOverridden = false;

  StayDraft({
    required this.arrivalUtc,
    required this.departureUtc,
    required this.points,
    required this.centerLat,
    required this.centerLng,
    required this.confidence,
    required this.isOpen,
  });

  int get endUtc => departureUtc ?? points.last.t;

  Set<String> get sessionIds => {for (final p in points) p.sessionId};
}

class SegmentDraft {
  final String id = newId('seg');
  final int startUtc;
  final int endUtc;
  final String? fromStayId;
  String? toStayId;
  final List<List<double>> geometry;
  final double distance;
  String mode;
  String modeSource;
  double confidence;
  final List<WindowPoint> points;
  final Set<String> sessionIds;

  SegmentDraft({
    required this.startUtc,
    required this.endUtc,
    required this.fromStayId,
    required this.toStayId,
    required this.geometry,
    required this.distance,
    required this.mode,
    required this.modeSource,
    required this.confidence,
    required this.points,
    required this.sessionIds,
  });
}

class IssueDraft {
  final int? rangeStartUtc;
  final int? rangeEndUtc;
  final String kind;
  final Map<String, Object?> evidence;

  const IssueDraft({
    this.rangeStartUtc,
    this.rangeEndUtc,
    required this.kind,
    required this.evidence,
  });
}

class AnalyzedWindow {
  final List<StayDraft> stays;
  final List<SegmentDraft> segments;
  final List<IssueDraft> issues;

  const AnalyzedWindow({required this.stays, required this.segments, required this.issues});
}

class AnalysisEngine {
  static const String jobKind = m2AnalyzeJobKind;

  final AppDatabase adb;
  final JobQueue jobs;
  final EventBus bus;
  final NowMs now;
  final TrackAnalysisConfig defaultConfig;
  final CorrectionStore corrections;

  /// 测试/宿主注入的阶段钩子:
  /// 'computed'(本轮已写入 computing run,尚未校验发布)、
  /// 'published'、'retryScheduled'、'cancelled'。
  final void Function(String phase, Map<String, Object?> info)? onPhase;

  /// 单次执行内的最大计算轮数(重算保护重试上限)。
  static const int _maxComputeRounds = 8;

  AnalysisEngine({
    required this.adb,
    required this.jobs,
    required this.bus,
    required this.now,
    required this.defaultConfig,
    required this.corrections,
    this.onPhase,
  });

  /// 领取并执行下一个待处理分析任务;无可领取任务时返回 null。
  EngineExecution? executeNext() {
    final job = jobs.claimNext(kind: jobKind);
    if (job == null) return null;
    return executeJob(job.jobId);
  }

  /// 执行到没有可领取的分析任务为止(测试/应用启动排空用)。
  int drain() {
    var n = 0;
    while (executeNext() != null) {
      n++;
    }
    return n;
  }

  /// executeJob(jobId):执行指定任务直到本次输入全部处理完、取消或失败。
  EngineExecution executeJob(String jobId) {
    final job = jobs.byId(jobId);
    if (job == null) throw InvalidInput('任务不存在', {'jobId': jobId});
    if (job.kind != jobKind) {
      throw InvalidInput('任务类型不匹配', {'jobId': jobId, 'kind': job.kind});
    }
    if (job.isTerminal) {
      throw InvalidStateError('任务已结束', {'jobId': jobId, 'state': job.state.name});
    }
    final tripId = job.tripId;
    if (tripId == null) throw InvalidInput('任务缺少 tripId', {'jobId': jobId});
    if (job.state != JobState.running) {
      adb.db.execute(
          "UPDATE job SET state = 'running', attempts = attempts + 1, updated_at = ? WHERE job_id = ?",
          [now(), jobId]);
    }
    final config = _configOf(job);

    var computeRounds = 0;
    var publishedRuns = 0;
    String? lastRunId;
    while (true) {
      if (jobs.isCancelRequested(jobId)) {
        return _abortCancelled(jobId, tripId, computeRounds, publishedRuns);
      }
      final plan = _planWindow(tripId, config);
      if (plan == null) break;
      computeRounds++;
      if (computeRounds > _maxComputeRounds) {
        jobs.fail(jobId, '重算保护重试超过 $_maxComputeRounds 轮');
        return EngineExecution(
            jobId: jobId,
            outcome: 'failed',
            computeRounds: computeRounds - 1,
            publishedRuns: publishedRuns);
      }

      final computed = _computeRun(plan, config);
      lastRunId = computed.runId ?? lastRunId;
      onPhase?.call('computed', {
        'runId': computed.runId,
        'startUtc': plan.contextStart,
        'endUtc': plan.contextEnd,
        'round': computeRounds,
      });
      // 提交前复核取消标记(A14:删除/取消不得让旧结果发布)。
      if (jobs.isCancelRequested(jobId)) {
        return _abortCancelled(jobId, tripId, computeRounds, publishedRuns);
      }
      final published = _validateAndPublish(plan, computed, config);
      if (published) {
        publishedRuns++;
        onPhase?.call('published', {
          'runId': computed.runId,
          'round': computeRounds,
        });
      } else {
        onPhase?.call('retryScheduled', {
          'runId': computed.runId,
          'round': computeRounds,
        });
      }
    }

    jobs.complete(jobId, resultJson: jsonEncode({
      'outcome': 'completed',
      'computeRounds': computeRounds,
      'publishedRuns': publishedRuns,
      'inputHighWatermark': _tripWatermark(tripId),
    }));
    return EngineExecution(
      jobId: jobId,
      outcome: 'completed',
      computeRounds: computeRounds,
      publishedRuns: publishedRuns,
      lastRunId: lastRunId,
    );
  }

  // -------------------------------------------------------------------------
  // 窗口规划
  // -------------------------------------------------------------------------

  /// 规划本轮处理窗口;无可处理输入时返回 null。
  WindowPlan? _planWindow(String tripId, TrackAnalysisConfig cfg) {
    final tripRows =
        adb.rows('SELECT revision, deleted_at FROM trip WHERE id = ?', [tripId]);
    if (tripRows.isEmpty || tripRows.first['deleted_at'] != null) return null;

    final prevRun = _currentRunRow(tripId);
    final prevWm =
        prevRun == null ? 0 : prevRun['input_high_watermark'] as int;
    final pending = adb.rows(
        'SELECT * FROM pending_range WHERE trip_id = ? ORDER BY start_utc',
        [tripId]);
    final ranges = [
      for (final r in pending)
        UtcRange(r['start_utc'] as int, r['end_utc'] as int),
    ];
    // 以入库序号发现新增点(架构总览 §3.1 ingest_seq),再按采集时间圈区间。
    final fresh = adb.rows('''
      SELECT MIN(captured_at_utc) AS mn, MAX(captured_at_utc) AS mx
      FROM raw_track_point WHERE trip_id = ? AND ingest_seq > ?
    ''', [tripId, prevWm]).first;
    if (fresh['mn'] != null) {
      ranges.add(UtcRange(fresh['mn'] as int, fresh['mx'] as int));
    }
    if (ranges.isEmpty) return null;

    var wStart = ranges.first.startUtc;
    var wEnd = ranges.first.endUtc;
    for (final r in ranges) {
      if (r.startUtc < wStart) wStart = r.startUtc;
      if (r.endUtc > wEnd) wEnd = r.endUtc;
    }

    // 回看扩展:上一版本中与窗口起点搭界的停留/移动段整体纳入,
    // 使跨处理边界的一个停留不会变成两份(开放停留由 departure IS NULL 覆盖)。
    // 前瞻扩展:与窗口终点搭界的旧结果整体纳入,保证重算覆盖旧段的全部观测。
    if (prevRun != null) {
      final prevRunId = prevRun['id'] as String;
      final prevRangeEnd = prevRun['range_end_utc'] as int? ?? wEnd;
      for (var guard = 0; guard < 10; guard++) {
        final cs = _contextStartUtc(tripId, wStart, cfg);
        final msRow = adb.rows('''
          SELECT MIN(x.s) AS ms FROM (
            SELECT arrival_utc AS s, departure_utc AS e FROM stay WHERE analysis_run_id = ?
            UNION ALL
            SELECT start_utc AS s, end_utc AS e FROM segment WHERE analysis_run_id = ?
          ) x WHERE x.e IS NULL OR x.e >= ?
        ''', [prevRunId, prevRunId, cs]).first;
        final ms = msRow['ms'] as int?;
        if (ms == null || ms >= wStart) break;
        wStart = ms - 1;
      }
      for (var guard = 0; guard < 10; guard++) {
        final ce = _contextEndUtc(tripId, wEnd, cfg);
        final meRow = adb.rows('''
          SELECT MAX(x.e2) AS me FROM (
            SELECT COALESCE(end_utc, ?) AS e2, start_utc AS s FROM segment WHERE analysis_run_id = ?
            UNION ALL
            SELECT COALESCE(departure_utc, ?) AS e2, arrival_utc AS s FROM stay WHERE analysis_run_id = ?
          ) x WHERE x.s <= ?
        ''', [prevRangeEnd, prevRunId, prevRangeEnd, prevRunId, ce]).first;
        final me = meRow['me'] as int?;
        if (me == null || me <= wEnd) break;
        wEnd = me + 1;
      }
    }

    final ctxStartBound = _contextStartUtc(tripId, wStart, cfg);
    final ctxEndBound = _contextEndUtc(tripId, wEnd, cfg);
    final points = _loadPoints(tripId, ctxStartBound, ctxEndBound);
    final actualStart = points.isEmpty ? wStart : points.first.t;
    final actualEnd = points.isEmpty ? wEnd : points.last.t;
    final maxRow = adb.rows(
            'SELECT MAX(captured_at_utc) AS m FROM raw_track_point WHERE trip_id = ?',
            [tripId])
        .first;

    return WindowPlan(
      tripId: tripId,
      prevRunId: prevRun?['id'] as String?,
      contextStart: actualStart,
      contextEnd: actualEnd,
      points: points,
      plannedPendingIds: [
        for (final r in pending) r['id'] as String,
      ],
      snapshotWatermark: _tripWatermark(tripId),
      snapshotTripRevision: tripRows.first['revision'] as int,
      snapshotCorrectionRevision: corrections.revisionOf(tripId),
      tripMaxCaptured: (maxRow['m'] as int?) ?? actualEnd,
    );
  }

  Map<String, Object?>? _currentRunRow(String tripId) {
    final rows = adb.rows('''
      SELECT r.* FROM analysis_run r
      JOIN current_analysis c ON c.run_id = r.id WHERE c.trip_id = ?
    ''', [tripId]);
    return rows.isEmpty ? null : rows.first;
  }

  /// 窗口起点前的边界上下文:最近 K 个且在 contextTimeMs 内的点。
  int _contextStartUtc(String tripId, int wStart, TrackAnalysisConfig cfg) {
    final rows = adb.rows('''
      SELECT MAX(captured_at_utc) AS m FROM (
        SELECT captured_at_utc FROM raw_track_point
        WHERE trip_id = ? AND captured_at_utc < ? AND captured_at_utc >= ?
        ORDER BY captured_at_utc DESC LIMIT ?
      )
    ''', [tripId, wStart, wStart - cfg.contextTimeMs, cfg.contextPointCount]);
    return (rows.first['m'] as int?) ?? wStart;
  }

  /// 窗口终点后的边界上下文:最近 K 个且在 contextTimeMs 内的点(最远边界)。
  int _contextEndUtc(String tripId, int wEnd, TrackAnalysisConfig cfg) {
    final rows = adb.rows('''
      SELECT MAX(captured_at_utc) AS m FROM (
        SELECT captured_at_utc FROM raw_track_point
        WHERE trip_id = ? AND captured_at_utc > ? AND captured_at_utc <= ?
        ORDER BY captured_at_utc ASC LIMIT ?
      )
    ''', [tripId, wEnd, wEnd + cfg.contextTimeMs, cfg.contextPointCount]);
    return (rows.first['m'] as int?) ?? wEnd;
  }

  List<WindowPoint> _loadPoints(String tripId, int startUtc, int endUtc) {
    return [
      for (final r in adb.rows('''
        SELECT id, session_id, ingest_seq, captured_at_utc, lat, lng, accuracy
        FROM raw_track_point
        WHERE trip_id = ? AND captured_at_utc >= ? AND captured_at_utc <= ?
        ORDER BY captured_at_utc, ingest_seq
      ''', [tripId, startUtc, endUtc]))
        WindowPoint(
          id: r['id'] as String,
          sessionId: r['session_id'] as String,
          ingestSeq: r['ingest_seq'] as int,
          t: r['captured_at_utc'] as int,
          lat: (r['lat'] as num?)?.toDouble(),
          lng: (r['lng'] as num?)?.toDouble(),
          accuracy: (r['accuracy'] as num?)?.toDouble(),
        ),
    ];
  }

  List<GapSpan> _loadGaps(String tripId, EffectiveCorrections eff) => [
        for (final r in adb.rows(
            'SELECT start_utc, end_utc FROM recording_gap WHERE trip_id = ?',
            [tripId]))
          GapSpan(r['start_utc'] as int, r['end_utc'] as int?),
        ...eff.extraGaps,
      ];

  TrackAnalysisConfig _configOf(Job job) {
    if (job.payload == null) return defaultConfig;
    try {
      final decoded = jsonDecode(job.payload!) as Map<String, Object?>;
      final c = decoded['config'];
      if (c is Map<String, Object?>) return TrackAnalysisConfig.fromJson(c);
    } on FormatException {
      // 坏负载退回默认参数;任务失败语义由数据本身决定。
    }
    return defaultConfig;
  }

  // -------------------------------------------------------------------------
  // 计算与落库
  // -------------------------------------------------------------------------

  ComputedRun _computeRun(WindowPlan plan, TrackAnalysisConfig cfg) {
    if (plan.points.isEmpty) {
      // 窗口内没有任何观测:消费待处理区间即可,不产生新版本。
      adb.transaction(() => _consumePending(plan));
      return const ComputedRun();
    }
    final eff = corrections.effectiveFor(plan.tripId);
    final gaps = _loadGaps(plan.tripId, eff);

    // 保留结果:完全在加载边界之前或之后的旧结果原样带入新版本;
    // 与窗口搭界的旧结果由本轮重算覆盖(其全部观测点已通过回看/前瞻扩展加载)。
    final carriedStays = <Map<String, Object?>>[];
    final carriedSegments = <Map<String, Object?>>[];
    final carriedIssues = <Map<String, Object?>>[];
    if (plan.prevRunId != null) {
      carriedStays.addAll(adb.rows('''
        SELECT * FROM stay WHERE analysis_run_id = ?
          AND (
            (departure_utc IS NOT NULL
              AND (departure_utc < ? OR arrival_utc > ?))
            -- 修复:与窗口之间隔着缺口、既不会被前瞻扩展拉入窗口也不会被
            -- 重算重建的尾部开放停留,必须原样保留;否则发布时会被当作
            -- 残余行删除,尾部开放停留静默丢失。
            OR (departure_utc IS NULL AND arrival_utc > ?)
          )
        ORDER BY arrival_utc
      ''', [plan.prevRunId, plan.contextStart, plan.contextEnd, plan.contextEnd]));
      carriedSegments.addAll(adb.rows('''
        SELECT * FROM segment WHERE analysis_run_id = ?
          AND (end_utc < ? OR start_utc > ?)
        ORDER BY start_utc
      ''', [plan.prevRunId, plan.contextStart, plan.contextEnd]));
      carriedIssues.addAll(adb.rows('''
        SELECT * FROM track_issue WHERE analysis_run_id = ?
          AND (COALESCE(range_end_utc, range_start_utc, created_at) < ?
               OR COALESCE(range_start_utc, range_end_utc, created_at) > ?)
        ORDER BY created_at, id
      ''', [plan.prevRunId, plan.contextStart, plan.contextEnd]));
    }

    // 边界续接种子(只取窗口之前的保留结果):延续上一段(补上跨窗口起点的
    // 观测腿),或链接上一停留。窗口之后的保留结果不参与种子。
    List<double>? seedVertex;
    int? seedVertexAt;
    String? seedFromStayId;
    Map<String, Object?>? backwardLastSeg;
    final backwardSegs = [
      for (final r in carriedSegments)
        if ((r['end_utc'] as int) <= plan.contextStart) r,
    ];
    final backwardStays = [
      for (final r in carriedStays)
        // 开放停留(departure NULL)只会是窗口之后的尾部停留,不参与回看种子;
        // 判空避免把窗口之后的开放停留误当种子。
        if (r['departure_utc'] != null &&
            (r['departure_utc'] as int) <= plan.contextStart) r,
    ];
    if (backwardSegs.isNotEmpty) {
      backwardLastSeg = backwardSegs.reduce((a, b) =>
          (a['end_utc'] as int) >= (b['end_utc'] as int) ? a : b);
    }
    Map<String, Object?>? backwardLastStay;
    if (backwardStays.isNotEmpty) {
      backwardLastStay = backwardStays.reduce((a, b) =>
          (a['departure_utc'] as int) >= (b['departure_utc'] as int) ? a : b);
    }
    if (backwardLastSeg != null &&
        (backwardLastStay == null ||
            (backwardLastSeg['end_utc'] as int) >=
                (backwardLastStay['departure_utc'] as int))) {
      final geo = _decodeGeometry(backwardLastSeg['geometry'] as String?);
      if (geo.isNotEmpty) {
        seedVertex = geo.last;
        seedVertexAt = backwardLastSeg['end_utc'] as int;
      }
    } else if (backwardLastStay != null) {
      seedFromStayId = backwardLastStay['id'] as String;
    }

    final analysis = analyzeWindow(
      points: plan.points,
      gaps: gaps,
      ignoredPointIds: eff.ignoredPointIds,
      config: cfg,
      tripMaxCapturedUtc: plan.tripMaxCaptured,
      centerOverrides: eff.stayCenterOverrides,
      modeOverrides: eff.modeOverrides,
      seedVertex: seedVertex,
      seedVertexAt: seedVertexAt,
      seedFromStayId: seedFromStayId,
    );

    final ts = now();
    final configHash = stableHash(jsonEncode(cfg.toJson()));

    // 前瞻链接:最后一个重算段若紧随其后有保留停留,补上 to_stay。
    if (analysis.segments.isNotEmpty) {
      final lastSeg = analysis.segments.last;
      if (lastSeg.toStayId == null) {
        for (final r in carriedStays) {
          final arrival = r['arrival_utc'] as int;
          if (arrival > plan.contextEnd && arrival >= lastSeg.endUtc) {
            lastSeg.toStayId = r['id'] as String?;
            break;
          }
        }
      }
    }

    // 保留结果迁移计划:沿用原 ID(稳定业务 ID),发布时以 UPDATE 改挂新 run;
    // 指向被重算停留的引用按时间范围证据重新对应,无法可靠对应时置空
    // (M2 文档 §5:关联待核对,不静默伪造)。
    final carriedStayIds = {for (final r in carriedStays) r['id'] as String};
    final prevStays = plan.prevRunId == null
        ? const <Map<String, Object?>>[]
        : adb.rows(
            'SELECT * FROM stay WHERE analysis_run_id = ?', [plan.prevRunId]);
    final carrySegments = <CarrySegmentPlan>[];
    for (final r in carriedSegments) {
      var toStayId = r['to_stay_id'] as String?;
      if (toStayId != null && !carriedStayIds.contains(toStayId)) {
        toStayId = _matchStayId(prevStays, analysis.stays, toStayId);
      }
      if (toStayId == null && identical(r, backwardLastSeg)) {
        // 旧段尾部开放:若本轮算出了紧随其后的停留,补上链接。
        final segEnd = r['end_utc'] as int;
        for (final s in analysis.stays) {
          if (s.arrivalUtc >= segEnd) {
            toStayId = s.id;
            break;
          }
        }
      }
      var fromStayId = r['from_stay_id'] as String?;
      if (fromStayId != null && !carriedStayIds.contains(fromStayId)) {
        fromStayId = _matchStayId(prevStays, analysis.stays, fromStayId);
      }
      carrySegments.add(CarrySegmentPlan(r['id'] as String, fromStayId, toStayId));
    }
    final carry = plan.prevRunId == null
        ? null
        : CarryPlan(
            prevRunId: plan.prevRunId!,
            stayIds: carriedStayIds.toList(),
            issueIds: [for (final r in carriedIssues) r['id'] as String],
            segments: carrySegments,
          );

    return adb.transaction(() {
      final runId = newId('run');
      adb.db.execute('''
        INSERT INTO analysis_run (id, trip_id, input_high_watermark, track_revision,
            correction_revision, algorithm_version, config_hash, range_start_utc,
            range_end_utc, state, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'computing', ?, ?)
      ''', [
        runId, plan.tripId, plan.snapshotWatermark, plan.snapshotTripRevision,
        plan.snapshotCorrectionRevision, TrackAnalysisConfig.algorithmVersion,
        configHash, plan.contextStart, plan.contextEnd, ts, ts,
      ]);

      // 本轮重算结果(保留结果不在此落库,发布事务中迁移)。
      for (final s in analysis.stays) {
        final anchor = jsonEncode({
          'sessionId': s.points.first.sessionId,
          'sessionIds': s.sessionIds.toList(),
          'startUtc': s.arrivalUtc,
          'endUtc': s.endUtc,
        });
        adb.db.execute('''
          INSERT INTO stay (id, analysis_run_id, trip_id, source_anchor, arrival_utc,
              departure_utc, center_lat, center_lng, radius, confidence, is_open, created_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ''', [
          s.id, runId, plan.tripId, anchor, s.arrivalUtc, s.departureUtc,
          s.centerLat, s.centerLng, s.radius, s.confidence,
          s.isOpen ? 1 : 0, ts,
        ]);
      }
      for (final seg in analysis.segments) {
        final anchor = jsonEncode({
          'sessionId': seg.points.first.sessionId,
          'sessionIds': seg.sessionIds.toList(),
          'startUtc': seg.startUtc,
          'endUtc': seg.endUtc,
        });
        adb.db.execute('''
          INSERT INTO segment (id, analysis_run_id, trip_id, source_anchor, start_utc,
              end_utc, from_stay_id, to_stay_id, geometry, distance, mode, mode_source,
              confidence, is_estimated, created_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
        ''', [
          seg.id, runId, plan.tripId, anchor, seg.startUtc, seg.endUtc,
          seg.fromStayId, seg.toStayId, jsonEncode(seg.geometry), seg.distance,
          seg.mode, seg.modeSource, seg.confidence, ts,
        ]);
      }
      for (final issue in analysis.issues) {
        adb.db.execute('''
          INSERT INTO track_issue (id, analysis_run_id, trip_id, range_start_utc,
              range_end_utc, kind, evidence, resolution_state, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, 'open', ?, ?)
        ''', [
          newId('iss'), runId, plan.tripId, issue.rangeStartUtc,
          issue.rangeEndUtc, issue.kind, jsonEncode(issue.evidence), ts, ts,
        ]);
      }
      return ComputedRun(
        runId: runId,
        carry: carry,
        stayCount: carriedStays.length + analysis.stays.length,
        segmentCount: carriedSegments.length + analysis.segments.length,
        issueCount: carriedIssues.length + analysis.issues.length,
      );
    });
  }

  /// 新旧停留按时间范围证据对应(M2 文档 §5);对应不上返回 null(待核对)。
  String? _matchStayId(List<Map<String, Object?>> prevStays,
      List<StayDraft> newStays, String oldStayId) {
    Map<String, Object?>? old;
    for (final s in prevStays) {
      if (s['id'] == oldStayId) {
        old = s;
        break;
      }
    }
    if (old == null) return null;
    final oldStart = old['arrival_utc'] as int;
    final oldEnd =
        (old['departure_utc'] ?? old['arrival_utc']) as int;
    for (final s in newStays) {
      final sEnd = s.endUtc;
      if (oldStart <= sEnd && s.arrivalUtc <= oldEnd) return s.id;
    }
    return null;
  }

  List<List<double>> _decodeGeometry(String? json) {
    if (json == null) return const [];
    try {
      final decoded = jsonDecode(json) as List;
      return [
        for (final v in decoded)
          [((v as List)[0] as num).toDouble(), (v[1] as num).toDouble()],
      ];
    } on FormatException {
      return const [];
    }
  }

  // -------------------------------------------------------------------------
  // 发布(短事务校验与版本切换)
  // -------------------------------------------------------------------------

  /// 校验并发布;返回是否发布成功(false = 已安排重试,由下一轮继续)。
  bool _validateAndPublish(
      WindowPlan plan, ComputedRun computed, TrackAnalysisConfig cfg) {
    final tripId = plan.tripId;
    final published = adb.transaction(() {
      // (a) 本次窗口内不得有更新的 ingest_seq 点(迟到点 → 重试该区间)。
      final late = adb.rows('''
        SELECT COUNT(*) AS c, MIN(captured_at_utc) AS mn, MAX(captured_at_utc) AS mx
        FROM raw_track_point
        WHERE trip_id = ? AND ingest_seq > ? AND captured_at_utc >= ? AND captured_at_utc <= ?
      ''', [tripId, plan.snapshotWatermark, plan.contextStart, plan.contextEnd]).first;
      if ((late['c'] as int) > 0) {
        adb.db.execute('''
          INSERT INTO pending_range (id, trip_id, start_utc, end_utc, reason, created_at)
          VALUES (?, ?, ?, ?, 'late_points', ?)
        ''', [
          newId('pdr'), tripId,
          math.max(0, (late['mn'] as int) - 1),
          (late['mx'] as int) + 1,
          now(),
        ]);
        _discardComputedRun(computed.runId);
        return false;
      }
      // (b) 人工修正版本未变。
      if (corrections.revisionOf(tripId) != plan.snapshotCorrectionRevision) {
        adb.db.execute('''
          INSERT INTO pending_range (id, trip_id, start_utc, end_utc, reason, created_at)
          VALUES (?, ?, ?, ?, 'correction', ?)
        ''', [
          newId('pdr'), tripId, plan.contextStart, plan.contextEnd, now(),
        ]);
        _discardComputedRun(computed.runId);
        return false;
      }

      // 通过:保留结果迁移 → 切换当前版本,旧版本标 superseded。
      if (computed.runId != null) {
        final runId = computed.runId!;
        final ts = now();
        final prev = adb.rows(
            'SELECT run_id FROM current_analysis WHERE trip_id = ?', [tripId]);
        final prevRunId = prev.isEmpty ? null : prev.first['run_id'] as String;

        // 保留结果改挂新 run(UPDATE 迁移,ID 不变,引用完整);
        // 窗口内的旧结果已被本轮重算取代,清理残余行(analysis_run 行保留为 superseded)。
        final carry = computed.carry;
        if (carry != null && carry.prevRunId == prevRunId) {
          for (final id in carry.stayIds) {
            adb.db.execute(
                'UPDATE stay SET analysis_run_id = ? WHERE id = ? AND analysis_run_id = ?',
                [runId, id, carry.prevRunId]);
          }
          for (final seg in carry.segments) {
            adb.db.execute('''
              UPDATE segment SET analysis_run_id = ?, from_stay_id = ?, to_stay_id = ?
              WHERE id = ? AND analysis_run_id = ?
            ''', [runId, seg.fromStayId, seg.toStayId, seg.id, carry.prevRunId]);
          }
          for (final id in carry.issueIds) {
            adb.db.execute(
                'UPDATE track_issue SET analysis_run_id = ? WHERE id = ? AND analysis_run_id = ?',
                [runId, id, carry.prevRunId]);
          }
        }
        if (prevRunId != null && prevRunId != runId) {
          adb.db.execute('DELETE FROM stay WHERE analysis_run_id = ?', [prevRunId]);
          adb.db.execute('DELETE FROM segment WHERE analysis_run_id = ?', [prevRunId]);
          adb.db.execute('DELETE FROM track_issue WHERE analysis_run_id = ?', [prevRunId]);
        }

        adb.db.execute(
            "UPDATE analysis_run SET state = 'ready', updated_at = ? WHERE id = ?",
            [ts, runId]);
        adb.db.execute('''
          INSERT INTO current_analysis (trip_id, run_id, published_at_utc)
          VALUES (?, ?, ?)
          ON CONFLICT(trip_id) DO UPDATE SET
            run_id = excluded.run_id, published_at_utc = excluded.published_at_utc
        ''', [tripId, runId, ts]);
        if (prevRunId != null && prevRunId != runId) {
          adb.db.execute(
              "UPDATE analysis_run SET state = 'superseded', updated_at = ? WHERE id = ?",
              [ts, prevRunId]);
        }
        // 清理本旅行其他遗留的非终态 run(旧任务不得把新版本改回去)。
        adb.db.execute('''
          UPDATE analysis_run SET state = 'superseded', updated_at = ?
          WHERE trip_id = ? AND state = 'computing' AND id != ?
        ''', [ts, tripId, runId]);
      }
      _consumePending(plan);
      return true;
    });

    if (published && computed.runId != null) {
      bus.emit(AppEvent.analysisPublished,
          tripId: tripId,
          entityId: computed.runId,
          revision: plan.snapshotCorrectionRevision,
          payload: {
            'runId': computed.runId,
            'inputHighWatermark': plan.snapshotWatermark,
            'configHash': stableHash(jsonEncode(cfg.toJson())),
            'stays': computed.stayCount,
            'segments': computed.segmentCount,
            'rangeStart': plan.contextStart,
            'rangeEnd': plan.contextEnd,
          });
    }
    return published;
  }

  void _discardComputedRun(String? runId) {
    if (runId == null) return;
    final ts = now();
    adb.db.execute('DELETE FROM stay WHERE analysis_run_id = ?', [runId]);
    adb.db.execute('DELETE FROM segment WHERE analysis_run_id = ?', [runId]);
    adb.db.execute('DELETE FROM track_issue WHERE analysis_run_id = ?', [runId]);
    adb.db.execute(
        "UPDATE analysis_run SET state = 'failed', updated_at = ? WHERE id = ?",
        [ts, runId]);
  }

  /// 消费待处理区间:计划内的区间,以及被本轮窗口完整覆盖的其他区间。
  void _consumePending(WindowPlan plan) {
    for (final id in plan.plannedPendingIds) {
      adb.db.execute('DELETE FROM pending_range WHERE id = ?', [id]);
    }
    adb.db.execute('''
      DELETE FROM pending_range
      WHERE trip_id = ? AND start_utc >= ? AND end_utc <= ?
    ''', [plan.tripId, plan.contextStart, plan.contextEnd]);
  }

  EngineExecution _abortCancelled(
      String jobId, String tripId, int computeRounds, int publishedRuns) {
    adb.transaction(() {
      final stale = adb.rows(
          "SELECT id FROM analysis_run WHERE trip_id = ? AND state = 'computing'",
          [tripId]);
      for (final r in stale) {
        _discardComputedRun(r['id'] as String);
      }
    });
    adb.db.execute(
        "UPDATE job SET state = 'cancelled', updated_at = ? WHERE job_id = ?",
        [now(), jobId]);
    onPhase?.call('cancelled', {'jobId': jobId});
    return EngineExecution(
      jobId: jobId,
      outcome: 'cancelled',
      computeRounds: computeRounds,
      publishedRuns: publishedRuns,
    );
  }

  int _tripWatermark(String tripId) {
    final rows = adb.rows(
        'SELECT last_ingest_seq FROM track_ingest_watermark WHERE trip_id = ?',
        [tripId]);
    return rows.isEmpty ? 0 : rows.first['last_ingest_seq'] as int;
  }

  // -------------------------------------------------------------------------
  // 轨迹算法(纯函数,可独立测试)
  // -------------------------------------------------------------------------

  /// 对已加载的窗口点执行分析。步骤:
  /// 精度过滤 → 相邻异常(重复/跳点/疑似缺口)→ 群聚集合(停留)→
  /// 移动段(跨缺口截断、速度推测方式)→ 人工覆盖(中心/方式)。
  static AnalyzedWindow analyzeWindow({
    required List<WindowPoint> points,
    required List<GapSpan> gaps,
    required Set<String> ignoredPointIds,
    required TrackAnalysisConfig config,
    required int tripMaxCapturedUtc,
    List<StayCenterOverride> centerOverrides = const [],
    List<ModeOverride> modeOverrides = const [],
    List<double>? seedVertex,
    int? seedVertexAt,
    String? seedFromStayId,
  }) {
    final issues = <IssueDraft>[];
    bool gapBetween(int a, int b) => gapBetweenSpans(gaps, a, b);

    // 1. 有效观测:有坐标、未被忽略、精度达标;低精度点记异常且不参与几何。
    final valid = <WindowPoint>[];
    for (final p in points) {
      if (p.lat == null || p.lng == null) continue; // 无坐标:如实缺位
      if (ignoredPointIds.contains(p.id)) continue; // 被忽略:用户决定,不记异常
      final acc = p.accuracy;
      if (acc != null && acc > config.maxAccuracyM) {
        issues.add(IssueDraft(
          rangeStartUtc: p.t,
          rangeEndUtc: p.t,
          kind: IssueKind.lowAccuracy,
          evidence: {
            'pointId': p.id,
            'ingestSeq': p.ingestSeq,
            'accuracyM': acc,
          },
        ));
        continue;
      }
      valid.add(p);
    }

    // 2. 相邻异常:重复点、隐含速度超标的跳点、无缺口记录的长间隔。
    for (var i = 1; i < valid.length; i++) {
      final a = valid[i - 1];
      final b = valid[i];
      final dtMs = b.t - a.t;
      final distM =
          haversineM(a.lat!, a.lng!, b.lat!, b.lng!);
      if (dtMs <= config.duplicateMaxDtMs && distM <= config.duplicateMaxDistM) {
        issues.add(IssueDraft(
          rangeStartUtc: b.t,
          rangeEndUtc: b.t,
          kind: IssueKind.duplicate,
          evidence: {
            'pointId': b.id,
            'fromPointId': a.id,
            'distM': distM,
            'dtMs': dtMs,
          },
        ));
        continue;
      }
      final crossesGap = gapBetween(a.t, b.t);
      if (!crossesGap && dtMs > 0) {
        final speedMps = distM / (dtMs / 1000);
        if (speedMps > config.teleportMaxSpeedMps) {
          // 只标记不剔除:高速移动(如飞机)是真实观测,由用户决定忽略。
          issues.add(IssueDraft(
            rangeStartUtc: a.t,
            rangeEndUtc: b.t,
            kind: IssueKind.teleport,
            evidence: {
              'fromPointId': a.id,
              'toPointId': b.id,
              'distM': distM,
              'dtMs': dtMs,
              'speedMps': speedMps,
            },
          ));
        }
        if (dtMs >= config.suspectGapMs) {
          issues.add(IssueDraft(
            rangeStartUtc: a.t,
            rangeEndUtc: b.t,
            kind: IssueKind.gapSuspect,
            evidence: {'dtMs': dtMs, 'fromPointId': a.id, 'toPointId': b.id},
          ));
        }
      }
    }

    // 3. 群聚集合:半径内持续聚集为停留;考虑精度、采样间隔与缺口。
    final clusters = <List<WindowPoint>>[];
    var current = <WindowPoint>[];
    for (final p in valid) {
      if (current.isEmpty) {
        current = [p];
        continue;
      }
      final last = current.last;
      final dtMs = p.t - last.t;
      var cLat = 0.0;
      var cLng = 0.0;
      for (final m in current) {
        cLat += m.lat!;
        cLng += m.lng!;
      }
      cLat /= current.length;
      cLng /= current.length;
      final distM = haversineM(cLat, cLng, p.lat!, p.lng!);
      final allowedRadius =
          config.stayRadiusM + (p.accuracy ?? 0) * config.accuracyRadiusWeight;
      if (dtMs > config.maxIntraStayGapMs ||
          gapBetween(last.t, p.t) ||
          distM > allowedRadius) {
        clusters.add(current);
        current = [p];
      } else {
        current.add(p);
      }
    }
    if (current.isNotEmpty) clusters.add(current);

    // 4. 停留草稿:群聚时长达到最短停留时长;窗口末尾未离开为开放停留。
    final stays = <StayDraft>[];
    final stayPointIds = <String>{};
    for (var ci = 0; ci < clusters.length; ci++) {
      final c = clusters[ci];
      final spanMs = c.last.t - c.first.t;
      if (spanMs < config.stayMinMs) continue;
      var lat = 0.0;
      var lng = 0.0;
      for (final m in c) {
        lat += m.lat!;
        lng += m.lng!;
      }
      final isOpen =
          ci == clusters.length - 1 && c.last.t == tripMaxCapturedUtc;
      final draft = StayDraft(
        arrivalUtc: c.first.t,
        departureUtc: isOpen ? null : c.last.t,
        points: c,
        centerLat: lat / c.length,
        centerLng: lng / c.length,
        confidence: c.length >= 6
            ? 0.9
            : c.length >= 3
                ? 0.75
                : 0.55,
        isOpen: isOpen,
      );
      stays.add(draft);
      for (final m in c) {
        stayPointIds.add(m.id);
      }
    }

    // 5. 停留中心人工覆盖。
    for (final o in centerOverrides) {
      for (final s in stays) {
        if (o.range.endUtc >= s.arrivalUtc && o.range.startUtc <= s.endUtc) {
          s.centerLat = o.lat;
          s.centerLng = o.lng;
          s.centerOverridden = true;
        }
      }
    }
    for (final s in stays) {
      var radius = 0.0;
      for (final m in s.points) {
        final d = haversineM(s.centerLat, s.centerLng, m.lat!, m.lng!);
        if (d > radius) radius = d;
      }
      s.radius = radius;
      if (s.centerOverridden) s.confidence = 1.0;
    }

    // 6. 移动段:停留之外的有效点按时间顺序连缀,缺口处截断不连线。
    final runs = <List<WindowPoint>>[];
    final runStayBefore = <String?>[];
    var run = <WindowPoint>[];
    var lastStayId = seedFromStayId;
    var stayBeforeRun = seedFromStayId;
    void flushRun() {
      if (run.isEmpty) return;
      runs.add(run);
      runStayBefore.add(stayBeforeRun);
      run = <WindowPoint>[];
    }

    for (final p in valid) {
      if (stayPointIds.contains(p.id)) {
        flushRun();
        for (final s in stays) {
          if (s.points.any((m) => m.id == p.id)) {
            lastStayId = s.id;
            break;
          }
        }
        continue;
      }
      if (run.isNotEmpty &&
          (gapBetween(run.last.t, p.t) ||
              p.t - run.last.t >= config.suspectGapMs)) {
        // 已记录缺口断开;未记录但超过疑似缺口阈值的长间隔同样不连线
        // (UI 原则:这段时间没有记录到位置,不显示伪造的连续路线)。
        flushRun();
      }
      if (run.isEmpty) stayBeforeRun = lastStayId;
      run.add(p);
    }
    flushRun();

    final segments = <SegmentDraft>[];
    for (var ri = 0; ri < runs.length; ri++) {
      final r = runs[ri];
      final sessions = <String>{};
      for (final p in r) {
        sessions.add(p.sessionId);
      }
      // 边界续接:首段延续上一保留段时,补上跨窗口起点的观测腿。
      List<double>? attachedSeed;
      if (ri == 0 &&
          seedVertex != null &&
          seedVertexAt != null &&
          r.first == valid.first &&
          !gapBetween(seedVertexAt, r.first.t)) {
        attachedSeed = seedVertex;
      }
      final geometry = <List<double>>[
        if (attachedSeed != null) attachedSeed,
        for (final p in r) [p.lat!, p.lng!],
      ];
      var distance = 0.0;
      if (attachedSeed != null) {
        distance +=
            haversineM(attachedSeed[0], attachedSeed[1], r.first.lat!, r.first.lng!);
      }
      for (var i = 1; i < r.length; i++) {
        distance += haversineM(r[i - 1].lat!, r[i - 1].lng!, r[i].lat!, r[i].lng!);
      }
      final durationMs = r.last.t - (attachedSeed != null ? seedVertexAt! : r.first.t);

      String mode;
      double confidence;
      if (r.length >= 2 &&
          durationMs > 0 &&
          distance >= config.minModeDistanceM) {
        final speed = distance / (durationMs / 1000);
        if (speed < config.walkMaxSpeedMps) {
          mode = SegmentMode.walk;
        } else if (speed < config.bikeMaxSpeedMps) {
          mode = SegmentMode.bike;
        } else {
          mode = SegmentMode.motor;
        }
        final margin = math.min(
          (speed - config.walkMaxSpeedMps).abs(),
          (speed - config.bikeMaxSpeedMps).abs(),
        );
        confidence = margin < 0.3 ? 0.5 : 0.8;
      } else {
        mode = SegmentMode.unknown; // 数据不足不做低可信判断
        confidence = 0.3;
      }

      String? toStayId;
      for (final s in stays) {
        if (s.arrivalUtc >= r.last.t) {
          toStayId = s.id;
          break;
        }
      }
      segments.add(SegmentDraft(
        startUtc: r.first.t,
        endUtc: r.last.t,
        fromStayId: attachedSeed != null ? null : runStayBefore[ri],
        toStayId: toStayId,
        geometry: geometry,
        distance: distance,
        mode: mode,
        modeSource: 'algorithm',
        confidence: confidence,
        points: r,
        sessionIds: sessions,
      ));
    }

    // 7. 交通方式人工指定(优先于算法建议)。
    for (final o in modeOverrides) {
      for (final seg in segments) {
        if (o.range.endUtc >= seg.startUtc && o.range.startUtc <= seg.endUtc) {
          seg.mode = o.mode;
          seg.modeSource = 'user';
          seg.confidence = 1.0;
        }
      }
    }

    return AnalyzedWindow(stays: stays, segments: segments, issues: issues);
  }
}
