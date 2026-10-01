/// 持久化任务队列(架构总览 §5.2)。
/// 任务随数据事务落盘;重启后从表继续;数据/文件修改必须可重复执行。
library;

import 'db.dart';
import 'ids.dart';
import 'time.dart';

enum JobState {
  queued,
  running,
  waiting,
  succeeded,
  failed,
  cancelled;

  String get name => switch (this) {
        JobState.queued => 'queued',
        JobState.running => 'running',
        JobState.waiting => 'waiting',
        JobState.succeeded => 'succeeded',
        JobState.failed => 'failed',
        JobState.cancelled => 'cancelled',
      };

  static JobState parse(String s) =>
      JobState.values.firstWhere((v) => v.name == s);
}

/// 任务记录。字段对应架构总览 §5.2。
class Job {
  final String jobId;
  final String kind;
  final String? tripId;
  final String dedupeKey;
  final int? inputRevision;
  final JobState state;
  final String? checkpoint; // JSON,断点续跑
  final String? payload; // JSON,任务输入
  final String? result; // JSON,任务输出
  final int attempts;
  final int? nextRunAtMs; // waiting/queued 的预定时间;null 表示尽快
  final String? lastError;
  final bool cancelRequested;
  final int createdAtMs;
  final int updatedAtMs;

  const Job({
    required this.jobId,
    required this.kind,
    this.tripId,
    required this.dedupeKey,
    this.inputRevision,
    required this.state,
    this.checkpoint,
    this.payload,
    this.result,
    required this.attempts,
    this.nextRunAtMs,
    this.lastError,
    required this.cancelRequested,
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  bool get isTerminal =>
      state == JobState.succeeded ||
      state == JobState.failed ||
      state == JobState.cancelled;
}

/// 共享任务队列。所有模块的任务共用一张表,通过 kind 区分。
class JobQueue {
  final AppDatabase adb;
  final NowMs now;

  JobQueue(this.adb, {NowMs? clock}) : now = clock ?? systemNowMs {
    adb.db.execute('''
      CREATE TABLE IF NOT EXISTS job (
        job_id TEXT NOT NULL PRIMARY KEY,
        kind TEXT NOT NULL,
        trip_id TEXT,
        dedupe_key TEXT NOT NULL,
        input_revision INTEGER,
        state TEXT NOT NULL,
        checkpoint TEXT,
        payload TEXT,
        result TEXT,
        attempts INTEGER NOT NULL DEFAULT 0,
        next_run_at INTEGER,
        last_error TEXT,
        cancel_requested INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    adb.db.execute(
        'CREATE INDEX IF NOT EXISTS idx_job_state_run ON job (state, next_run_at)');
    adb.db.execute(
        'CREATE INDEX IF NOT EXISTS idx_job_dedupe ON job (dedupe_key, state)');
    adb.db.execute(
        'CREATE INDEX IF NOT EXISTS idx_job_trip ON job (trip_id, state)');
  }

  /// 入队。同一 dedupeKey 已有活动任务(queued/running/waiting)时直接返回
  /// 既有任务(合并重复请求);否则创建新任务。
  Job enqueue({
    required String kind,
    required String dedupeKey,
    String? tripId,
    int? inputRevision,
    String? payload,
    int delayMs = 0,
  }) {
    final existing = adb.rows(
        "SELECT * FROM job WHERE dedupe_key = ? AND state IN ('queued','running','waiting')",
        [dedupeKey]);
    if (existing.isNotEmpty) return _fromRow(existing.first);

    final job = Job(
      jobId: newId('job'),
      kind: kind,
      tripId: tripId,
      dedupeKey: dedupeKey,
      inputRevision: inputRevision,
      state: JobState.queued,
      payload: payload,
      attempts: 0,
      cancelRequested: false,
      createdAtMs: now(),
      updatedAtMs: now(),
      nextRunAtMs: delayMs > 0 ? now() + delayMs : null,
    );
    adb.transaction(() {
      adb.db.execute('''
        INSERT INTO job (job_id, kind, trip_id, dedupe_key, input_revision, state,
                         payload, attempts, next_run_at, cancel_requested, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?, 0, ?, ?)
      ''', [
        job.jobId,
        kind,
        tripId,
        dedupeKey,
        inputRevision,
        job.state.name,
        payload,
        job.nextRunAtMs,
        job.createdAtMs,
        job.updatedAtMs,
      ]);
    });
    return job;
  }

  /// 领取下一个可执行任务:queued/waiting、到达预定时间、未被请求取消。
  Job? claimNext({String? kind, String? tripId}) {
    final ts = now();
    final conds = [
      "state IN ('queued','waiting')",
      'cancel_requested = 0',
      '(next_run_at IS NULL OR next_run_at <= ?)',
    ];
    final params = <Object?>[ts];
    if (kind != null) {
      conds.add('kind = ?');
      params.add(kind);
    }
    if (tripId != null) {
      conds.add('trip_id = ?');
      params.add(tripId);
    }
    final rows = adb.rows(
        'SELECT * FROM job WHERE ${conds.join(' AND ')} ORDER BY created_at LIMIT 1',
        params);
    if (rows.isEmpty) return null;
    // 修复:领取更新带状态与取消条件,只有仍处于可执行状态才转为 running。
    adb.db.execute(
        "UPDATE job SET state = 'running', attempts = attempts + 1, updated_at = ? "
        "WHERE job_id = ? AND state IN ('queued','waiting') AND cancel_requested = 0",
        [ts, rows.first['job_id']]);
    if (adb.db.updatedRows == 0) return null;
    return byId(rows.first['job_id'] as String);
  }

  /// 检查运行中的任务是否已请求取消,执行器应在可中断点轮询。
  bool isCancelRequested(String jobId) => byId(jobId)?.cancelRequested ?? false;

  bool requestCancel(String jobId) {
    final j = byId(jobId);
    if (j == null) return false;
    if (j.state == JobState.queued || j.state == JobState.waiting) {
      adb.db.execute(
          "UPDATE job SET state = 'cancelled', updated_at = ? WHERE job_id = ?",
          [now(), jobId]);
    } else if (j.state == JobState.running) {
      adb.db.execute(
          'UPDATE job SET cancel_requested = 1, updated_at = ? WHERE job_id = ?',
          [now(), jobId]);
    }
    return true;
  }

  /// 取消某旅行所有未执行任务;返回取消数量。
  /// 正在执行的任务仅标记取消,执行器提交前必须复核(架构总览 A14)。
  int cancelTripPending(String tripId) {    final pending = adb.rows(
        "SELECT job_id FROM job WHERE trip_id = ? AND state IN ('queued','waiting')",
        [tripId]);
    adb.db.execute(
        "UPDATE job SET state = 'cancelled', updated_at = ? WHERE trip_id = ? AND state IN ('queued','waiting')",
        [now(), tripId]);
    adb.db.execute(
        'UPDATE job SET cancel_requested = 1, updated_at = ? WHERE trip_id = ? AND state = \'running\'',
        [now(), tripId]);
    return pending.length;
  }

  /// 退役指定 kind:把这些 kind 的全部非终态(queued/running/waiting)任务
  /// 一次事务原子终结为 cancelled,设 cancel_requested=1、清除计划唤醒时间、
  /// 写入固定原因码。其他 kind 的任务不受影响;幂等——重复调用只终结
  /// 仍为非终态的行,已是终态的行保持原样。供已取消功能的升级兼容使用
  /// (如 M6 备份/整体恢复退役),必须在 migrate() 之后、任务恢复之前调用。
  int cancelRetiredKinds(Set<String> kinds, {String reason = 'feature_retired'}) {
    if (kinds.isEmpty) return 0;
    final ts = now();
    final placeholders = List.filled(kinds.length, '?').join(',');
    var count = 0;
    adb.transaction(() {
      adb.db.execute(
          "UPDATE job SET state = 'cancelled', cancel_requested = 1, "
          "next_run_at = NULL, last_error = ?, updated_at = ? "
          "WHERE kind IN ($placeholders) AND state IN ('queued','running','waiting')",
          [reason, ts, ...kinds]);
      count = adb.db.updatedRows;
    });
    return count;
  }

  void checkpoint(String jobId, String checkpointJson) {
    adb.db.execute(
        'UPDATE job SET checkpoint = ?, updated_at = ? WHERE job_id = ?',
        [checkpointJson, now(), jobId]);
  }

  /// 完成:仅对 running 任务生效。已失败/取消/排队的任务不被覆盖为
  /// succeeded(修复:防止迟到的提交或并发恢复路径把任务状态改写)。
  void complete(String jobId, {String? resultJson}) {
    adb.db.execute(
        "UPDATE job SET state = 'succeeded', result = ?, updated_at = ? "
        "WHERE job_id = ? AND state = 'running'",
        [resultJson, now(), jobId]);
  }

  /// 标记任务为运行中。供入队后在同一调用内直接执行、不经队列认领的
  /// 任务使用(如 GPX 导入:任务行只作记录与查询),使
  /// queued → running → succeeded 的生命周期与 complete 的守卫一致。
  void markRunning(String jobId) {
    adb.db.execute(
        "UPDATE job SET state = 'running', attempts = attempts + 1, updated_at = ? "
        "WHERE job_id = ? AND state = 'queued'",
        [now(), jobId]);
  }

  /// 执行器在运行中发现取消请求时终结任务:running → cancelled。
  /// 只对 running 任务生效;修复:此前执行器取消路径只置位标志不终结,
  /// 任务会永久停留在 running(占用 dedupeKey 直到重启恢复)。
  void terminateCancelled(String jobId) {
    adb.db.execute(
        "UPDATE job SET state = 'cancelled', cancel_requested = 1, updated_at = ? "
        "WHERE job_id = ? AND state = 'running'",
        [now(), jobId]);
  }

  /// 失败:未超次数转 waiting 重试;超次数或被要求取消则 failed。
  void fail(String jobId, String error,
      {int retryDelayMs = 2000, int maxAttempts = 5}) {
    final j = byId(jobId);
    if (j == null) return;
    final ts = now();
    if (j.cancelRequested || j.attempts >= maxAttempts) {
      adb.db.execute(
          "UPDATE job SET state = 'failed', last_error = ?, updated_at = ? WHERE job_id = ?",
          [error, ts, jobId]);
    } else {
      adb.db.execute(
          "UPDATE job SET state = 'waiting', last_error = ?, next_run_at = ?, updated_at = ? WHERE job_id = ?",
          [error, ts + retryDelayMs, ts, jobId]);
    }
  }

  /// 运行中任务改为等待外部条件(如网络恢复)。
  /// 已被请求取消的运行任务不得进入 waiting——claimNext 要求
  /// cancel_requested = 0,会形成永远无法领取也无法失败的僵尸;
  /// 此时直接终结为 failed。
  void waitFor(String jobId, int untilMs) {
    final j = byId(jobId);
    if (j == null) return;
    if (j.cancelRequested) {
      adb.db.execute(
          "UPDATE job SET state = 'failed', last_error = 'cancelled while waiting', updated_at = ? WHERE job_id = ?",
          [now(), jobId]);
      return;
    }
    adb.db.execute(
        "UPDATE job SET state = 'waiting', next_run_at = ?, updated_at = ? WHERE job_id = ?",
        [untilMs, now(), jobId]);
  }

  /// 用户明确要求重试时，将尚未到期的 waiting 任务立即重新排队。
  /// running/terminal 任务不改变，避免重复执行或复活已完成任务。
  bool retryNow(String jobId) {
    final j = byId(jobId);
    if (j == null) return false;
    if (j.state == JobState.queued) return true;
    if (j.state != JobState.waiting) return false;
    adb.db.execute(
        "UPDATE job SET state = 'queued', next_run_at = NULL, last_error = NULL, updated_at = ? "
        "WHERE job_id = ? AND state = 'waiting'",
        [now(), jobId]);
    return adb.db.updatedRows == 1;
  }

  /// 启动恢复:核对 running 任务实际执行权。无法确认执行器存活时
  /// 将超龄 running 任务复位为 queued(架构总览 §5.2)。
  /// 单进程应用重启时执行器已不存在，可传 maxAge: null 恢复全部。
  List<Job> recoverStaleRunning(
      {Duration? maxAge = const Duration(minutes: 10)}) {
    final stale = maxAge == null
        ? adb.rows("SELECT * FROM job WHERE state = 'running'")
        : adb.rows(
            "SELECT * FROM job WHERE state = 'running' AND updated_at < ?",
            [now() - maxAge.inMilliseconds]);
    for (final row in stale) {
      final cancelled = row['cancel_requested'] == 1;
      adb.db.execute(
          'UPDATE job SET state = ?, updated_at = ? WHERE job_id = ?',
          [cancelled ? 'cancelled' : 'queued', now(), row['job_id']]);
    }
    return stale.map((r) => _fromRow(r)).toList();
  }

  /// 活动任务会与新的写入冲突时,使指定输入版本的旧任务失效:
  /// 防止旧结果覆盖新数据(A14:删除旅行时分析任务不能再提交旧结果)。
  int invalidateActive(String tripId) {
    adb.db.execute(
        "UPDATE job SET state = 'cancelled', cancel_requested = 1, updated_at = ? WHERE trip_id = ? AND state IN ('queued','running','waiting')",
        [now(), tripId]);
    return adb.db.updatedRows;
  }

  Job? byId(String jobId) {
    final rows = adb.rows('SELECT * FROM job WHERE job_id = ?', [jobId]);
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  List<Job> listByTrip(String tripId, {bool activeOnly = false}) {
    final sql = activeOnly
        ? "SELECT * FROM job WHERE trip_id = ? AND state IN ('queued','running','waiting') ORDER BY created_at"
        : 'SELECT * FROM job WHERE trip_id = ? ORDER BY created_at';
    return adb.rows(sql, [tripId]).map(_fromRow).toList();
  }

  Job _fromRow(Map<String, Object?> r) {
    return Job(
      jobId: r['job_id'] as String,
      kind: r['kind'] as String,
      tripId: r['trip_id'] as String?,
      dedupeKey: r['dedupe_key'] as String,
      inputRevision: r['input_revision'] as int?,
      state: JobState.parse(r['state'] as String),
      checkpoint: r['checkpoint'] as String?,
      payload: r['payload'] as String?,
      result: r['result'] as String?,
      attempts: r['attempts'] as int,
      nextRunAtMs: r['next_run_at'] as int?,
      lastError: r['last_error'] as String?,
      cancelRequested: (r['cancel_requested'] as int) == 1,
      createdAtMs: r['created_at'] as int,
      updatedAtMs: r['updated_at'] as int,
    );
  }
}
