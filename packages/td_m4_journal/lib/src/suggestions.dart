/// 建议生成(M4 §2、§4):Suggestions.schedule 安排任务,
/// SuggestionEngine 执行(current_analysis → analysis_run → stay 只读 SQL),
/// SuggestionsQuery.listPending 查询待处理建议。
///
/// 生成规则:
/// 1. 只读 M2 当前分析版本的 stay;停留时长(departure-arrival)达到
///    [SuggestionConfig.minStayMs] 的停留生成建议;开放停留时长未知,跳过。
/// 2. source_anchor 逐字复用 stay 的 source_anchor JSON(重算对齐唯一依据);
///    (trip_id, source_anchor) 唯一索引保证任意状态的建议不重复生成。
/// 3. 已有 pending 建议在重算后内容变化时更新建议值并递增 source_revision
///    (编辑期间的变化由此可检测);已 accepted/dismissed 的建议永不改写
///    (用户决定长期保留,算法不覆盖)。
/// 4. 已被忽略的决定(dismissal)不再生成新建议。
/// 5. media_candidates:该停留时间窗口内 M3 match_candidate 中
///    reject_reason IS NULL 且置信度达标的 mediaId(SQL 只读)。
library;

import 'dart:convert';

import 'package:td_core/td_core.dart';

import 'models.dart';

/// 建议生成任务 kind。
const String m4SuggestJobKind = 'm4_suggest';

/// 建议阈值(实验初值,不作准确性承诺;可注入)。
class SuggestionConfig {
  /// 最短停留时长(毫秒),默认 20 分钟。
  final int minStayMs;

  /// 媒体候选纳入 media_candidates 的最低置信度。
  final double minMatchConfidence;

  const SuggestionConfig({
    this.minStayMs = 20 * 60 * 1000,
    this.minMatchConfidence = 0.5,
  });
}

/// 一次建议生成任务的结果汇总。
class SuggestExecution {
  final String jobId;

  /// completed / cancelled / failed。
  final String outcome;
  final int considered;
  final int created;
  final int updated;
  final int skipped;
  final String? runId;

  const SuggestExecution({
    required this.jobId,
    required this.outcome,
    this.considered = 0,
    this.created = 0,
    this.updated = 0,
    this.skipped = 0,
    this.runId,
  });
}

/// Suggestions.schedule:写入建议生成任务(kind='m4_suggest',
/// dedupeKey 含 tripId,同旅行任务靠 JobQueue 去重串行/合并)。
class Suggestions {
  final AppDatabase adb;
  final JobQueue jobs;
  final NowMs now;

  Suggestions({required this.adb, required this.jobs, required this.now});

  /// schedule(tripId, changedRange?, ctx) -> JobRef。
  /// changedRange 是本次重算涉及的时间区间(来自 AnalysisPublished 的
  /// rangeStart/rangeEnd),执行器只处理与其搭界的停留;为空则全量。
  JobRef schedule(
    String tripId, {
    UtcRange? changedRange,
    required CommandContext ctx,
  }) {
    final trip = _requireTrip(tripId);
    if (changedRange != null && changedRange.endUtc < changedRange.startUtc) {
      throw const InvalidInput('区间结束时间不能早于开始时间');
    }
    return adb.transaction(() {
      final job = jobs.enqueue(
        kind: m4SuggestJobKind,
        dedupeKey: '$m4SuggestJobKind|$tripId',
        tripId: tripId,
        inputRevision: trip['revision'] as int,
        payload: changedRange == null ? null : jsonEncode(changedRange.toJson()),
      );
      return JobRef(
        jobId: job.jobId,
        state: job.state.name,
        inputRevision: job.inputRevision,
      );
    });
  }

  Map<String, Object?> _requireTrip(String tripId) {
    final rows = adb.rows('SELECT * FROM trip WHERE id = ?', [tripId]);
    if (rows.isEmpty) throw InvalidInput('旅行不存在', {'tripId': tripId});
    if (rows.first['deleted_at'] != null) {
      throw InvalidStateError('旅行已删除', {'tripId': tripId});
    }
    return rows.first;
  }
}

/// 建议生成执行器(应用层任务循环驱动:executeNext / drain)。
class SuggestionEngine {
  static const String jobKind = m4SuggestJobKind;

  final AppDatabase adb;
  final JobQueue jobs;
  final EventBus bus;
  final NowMs now;
  final SuggestionConfig config;

  SuggestionEngine({
    required this.adb,
    required this.jobs,
    required this.bus,
    required this.now,
    SuggestionConfig? config,
  }) : config = config ?? const SuggestionConfig();

  /// 领取并执行下一个待处理的建议生成任务;无可领取任务返回 null。
  SuggestExecution? executeNext() {
    final job = jobs.claimNext(kind: jobKind);
    if (job == null) return null;
    return executeJob(job.jobId);
  }

  /// 执行到没有可领取的建议任务为止(测试/应用启动排空用)。
  int drain() {
    var n = 0;
    while (executeNext() != null) {
      n++;
    }
    return n;
  }

  /// executeJob(jobId):执行指定任务。生成过程天然幂等
  /// ((trip_id, source_anchor) 唯一索引 + 决定长期保留),可安全重试。
  SuggestExecution executeJob(String jobId) {
    final job = jobs.byId(jobId);
    if (job == null) throw InvalidInput('任务不存在', {'jobId': jobId});
    if (job.kind != jobKind) {
      throw InvalidInput('任务类型不匹配', {'jobId': jobId, 'kind': job.kind});
    }
    if (job.isTerminal) {
      throw InvalidStateError('任务已结束',
          {'jobId': jobId, 'state': job.state.name});
    }
    final tripId = job.tripId;
    if (tripId == null) throw InvalidInput('任务缺少 tripId', {'jobId': jobId});
    if (job.state != JobState.running) {
      adb.db.execute(
          "UPDATE job SET state = 'running', attempts = attempts + 1, updated_at = ? WHERE job_id = ?",
          [now(), jobId]);
    }
    // 提交前复核取消标记(A14:删除/取消不得让旧结果提交)。
    if (jobs.isCancelRequested(jobId)) {
      adb.db.execute(
          "UPDATE job SET state = 'cancelled', updated_at = ? WHERE job_id = ?",
          [now(), jobId]);
      return SuggestExecution(jobId: jobId, outcome: 'cancelled');
    }

    UtcRange? changedRange;
    if (job.payload != null) {
      try {
        changedRange = UtcRange.fromJson(
            (jsonDecode(job.payload!) as Map).cast<String, Object?>());
      } on FormatException {
        changedRange = null; // 坏负载退回全量,由数据本身决定结果
      }
    }

    final counts = _generateForTrip(tripId, changedRange);
    final result = SuggestExecution(
      jobId: jobId,
      outcome: 'completed',
      considered: counts.$1,
      created: counts.$2,
      updated: counts.$3,
      skipped: counts.$4,
      runId: counts.$5,
    );
    jobs.complete(jobId, resultJson: jsonEncode({
      'outcome': result.outcome,
      'considered': result.considered,
      'created': result.created,
      'updated': result.updated,
      'skipped': result.skipped,
      'runId': result.runId,
    }));
    bus.emit(AppEvent.journalChanged,
        tripId: tripId,
        entityId: result.runId,
        payload: {
          'action': 'suggestions_generated',
          'created': result.created,
          'updated': result.updated,
          'skipped': result.skipped,
        });
    return result;
  }

  /// 生成逻辑(单事务):返回 (considered, created, updated, skipped, runId)。
  (int, int, int, int, String?) _generateForTrip(
      String tripId, UtcRange? changedRange) {
    return adb.transaction<(int, int, int, int, String?)>(() {
      final trip = adb.rows(
          'SELECT deleted_at FROM trip WHERE id = ?', [tripId]);
      if (trip.isEmpty || trip.first['deleted_at'] != null) {
        return (0, 0, 0, 0, null); // 旅行不存在或已删除:如实跳过
      }
      final curRun = adb.rows('''
        SELECT r.* FROM analysis_run r
        JOIN current_analysis c ON c.run_id = r.id WHERE c.trip_id = ?
      ''', [tripId]);
      if (curRun.isEmpty) return (0, 0, 0, 0, null); // 尚无当前分析版本

      final run = curRun.first;
      final runId = run['id'] as String;
      final stays = adb.rows('''
        SELECT * FROM stay WHERE analysis_run_id = ? ORDER BY arrival_utc, id
      ''', [runId]);

      var created = 0, updated = 0, skipped = 0;
      final ts = now();
      for (final stay in stays) {
        final arrival = stay['arrival_utc'] as int;
        final departure = stay['departure_utc'] as int?;
        if (departure == null) {
          skipped++; // 开放停留时长未知,不生成
          continue;
        }
        final durationMs = departure - arrival;
        if (durationMs < config.minStayMs) {
          skipped++;
          continue;
        }
        if (changedRange != null &&
            !UtcRange(arrival, departure).overlaps(changedRange)) {
          skipped++; // 本次重算区间之外的停留留待全量轮
          continue;
        }
        final anchor = stay['source_anchor'] as String;
        final mediaIds = _mediaCandidates(tripId, arrival, departure);
        final lat = (stay['center_lat'] as num).toDouble();
        final lng = (stay['center_lng'] as num).toDouble();
        final reasons = <String, Object?>{
          'stayDurationMs': durationMs,
          'photoCount': mediaIds.length,
          'stayConfidence': (stay['confidence'] as num?)?.toDouble(),
          'stayId': stay['id'],
          'analysisRunId': runId,
        };

        final existing = adb.rows('''
          SELECT * FROM step_suggestion WHERE trip_id = ? AND source_anchor = ?
        ''', [tripId, anchor]);
        if (existing.isNotEmpty) {
          final row = existing.first;
          if (row['status'] != SuggestionStatus.pending) {
            skipped++; // 已接受/已忽略:决定长期保留,不改写
            continue;
          }
          final changed = _suggestionChanged(row, arrival, departure, lat, lng,
              mediaIds);
          if (!changed) {
            skipped++;
            continue;
          }
          final previous = StepSuggestion.fromRow(row).snapshot()
            ..['sourceRevision'] = row['source_revision'];
          adb.db.execute('''
            UPDATE step_suggestion SET source_revision = ?, suggested_start_utc = ?,
                suggested_end_utc = ?, suggested_lat = ?, suggested_lng = ?,
                suggested_place = NULL, media_candidates = ?, reasons = ?,
                updated_at = ?
            WHERE id = ?
          ''', [
            (row['source_revision'] as int? ?? 1) + 1,
            arrival, departure, lat, lng,
            jsonEncode(mediaIds),
            jsonEncode({...reasons, 'previous': previous}),
            ts,
            row['id'],
          ]);
          updated++;
          continue;
        }

        // 无建议行:已被忽略的来源不再生成新建议(决定历史优先)。
        final lastDecision = adb.rows('''
          SELECT decision FROM suggestion_decision
          WHERE trip_id = ? AND source_anchor = ?
          ORDER BY decided_at_utc DESC, created_at DESC LIMIT 1
        ''', [tripId, anchor]);
        if (lastDecision.isNotEmpty &&
            lastDecision.first['decision'] == SuggestionDecisionKind.dismissed) {
          skipped++;
          continue;
        }

        adb.db.execute('''
          INSERT INTO step_suggestion (id, trip_id, source_anchor, source_revision,
              suggested_start_utc, suggested_end_utc, suggested_lat, suggested_lng,
              suggested_place, media_candidates, reasons, status, created_at, updated_at)
          VALUES (?, ?, ?, 1, ?, ?, ?, ?, NULL, ?, ?, 'pending', ?, ?)
        ''', [
          newId('sg'), tripId, anchor, arrival, departure, lat, lng,
          jsonEncode(mediaIds), jsonEncode(reasons), ts, ts,
        ]);
        created++;
      }
      return (stays.length, created, updated, skipped, runId);
    });
  }

  /// 该时间窗口内可匹配的媒体候选(M3 表只读):
  /// reject_reason IS NULL 且置信度达标,按拍摄规范化时间落在停留窗口内。
  List<String> _mediaCandidates(String tripId, int startUtc, int endUtc) {
    final rows = adb.rows('''
      SELECT DISTINCT c.media_id FROM match_candidate c
      JOIN media_asset a ON a.id = c.media_id
      WHERE c.trip_id = ? AND c.reject_reason IS NULL
        AND c.confidence IS NOT NULL AND c.confidence >= ?
        AND a.normalized_time_utc IS NOT NULL
        AND a.normalized_time_utc BETWEEN ? AND ?
      ORDER BY c.media_id
    ''', [tripId, config.minMatchConfidence, startUtc, endUtc]);
    return [for (final r in rows) r['media_id'] as String];
  }

  bool _suggestionChanged(
      Map<String, Object?> row,
      int arrival,
      int departure,
      double lat,
      double lng,
      List<String> mediaIds) {
    bool neq(Object? a, Object? b) => a.toString() != b.toString();
    if (neq(row['suggested_start_utc'], arrival)) return true;
    if (neq(row['suggested_end_utc'], departure)) return true;
    if (neq((row['suggested_lat'] as num?)?.toDouble(), lat)) return true;
    if (neq((row['suggested_lng'] as num?)?.toDouble(), lng)) return true;
    if (neq(row['media_candidates'] as String?, jsonEncode(mediaIds))) {
      return true;
    }
    return false;
  }
}

/// SuggestionsQuery.listPending(tripId, cursor, limit) -> `Page<SuggestionDetail>`。
class SuggestionsQuery {
  final AppDatabase adb;

  const SuggestionsQuery(this.adb);

  Page<SuggestionDetail> listPending(String tripId,
      {String? cursor, int limit = 50}) {
    final effLimit = limit < 1 ? 1 : (limit > 200 ? 200 : limit);
    Map<String, Object?>? cur;
    if (cursor != null) {
      try {
        cur = CursorCodec.decode(cursor);
      } on FormatException {
        throw const InvalidInput('游标不合法');
      }
    }
    final where = <String>['trip_id = ?', "status = 'pending'"];
    final params = <Object?>[tripId];
    if (cur != null) {
      if (cur['o'] != 'sg') throw const InvalidInput('游标与查询不匹配');
      where.add('(created_at > ? OR (created_at = ? AND id > ?))');
      params
        ..add(cur['c'] as int)
        ..add(cur['c'] as int)
        ..add(cur['i'] as String);
    }
    final rows = adb.rows('''
      SELECT * FROM step_suggestion WHERE ${where.join(' AND ')}
      ORDER BY created_at, id LIMIT ${effLimit + 1}
    ''', params);
    final hasMore = rows.length > effLimit;
    final pageRows = hasMore ? rows.sublist(0, effLimit) : rows;
    final items = [
      for (final r in pageRows)
        SuggestionDetail(
          suggestion: StepSuggestion.fromRow(r),
          draftStep: _draftOf(r['id'] as String),
          lastDecision: _lastDecision(tripId, r['source_anchor'] as String),
        ),
    ];
    String? nextCursor;
    if (hasMore && pageRows.isNotEmpty) {
      final last = pageRows.last;
      nextCursor = CursorCodec.encode({
        'o': 'sg',
        'c': last['created_at'] as int,
        'i': last['id'] as String,
      });
    }
    final rev = adb.rows(
        'SELECT COUNT(*) AS c FROM step_suggestion WHERE trip_id = ?', [tripId]);
    return Page(items, nextCursor: nextCursor, revision: rev.first['c'] as int);
  }

  Step? _draftOf(String suggestionId) {
    final rows = adb.rows('''
      SELECT * FROM step WHERE suggestion_id = ? AND status = 'draft'
        AND deleted_at IS NULL
      ORDER BY created_at DESC, id DESC LIMIT 1
    ''', [suggestionId]);
    return rows.isEmpty ? null : Step.fromRow(rows.first);
  }

  SuggestionDecision? _lastDecision(String tripId, String anchor) {
    final rows = adb.rows('''
      SELECT * FROM suggestion_decision WHERE trip_id = ? AND source_anchor = ?
      ORDER BY decided_at_utc DESC, created_at DESC LIMIT 1
    ''', [tripId, anchor]);
    return rows.isEmpty ? null : SuggestionDecision.fromRow(rows.first);
  }
}
