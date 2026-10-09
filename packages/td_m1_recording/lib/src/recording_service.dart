/// RecordingFlow / RecordingQuery / GapCommands(M1 文档 §4、§5)。
///
/// 开始/暂停/结束协议:原生调用与数据库无法形成物理事务,因此依靠
/// 操作 ID、持久化意图(desired_state、starting/pausing/stopping)、
/// 幂等命令(cmd_dedupe + operationId)和恢复核对完成。
/// 所有状态变化先持久化,事务提交后再经 EventBus 发布 RecordingStateChanged。
library;

import 'dart:convert';

import 'package:td_core/td_core.dart';

import 'adapters.dart';
import 'dedupe.dart';
import 'models.dart';

/// 状态机合法迁移(非法跳转一律 InvalidStateError):
/// starting → recording|blocked ; recording → pausing|stopping ;
/// pausing → paused ; paused → recording ; blocked → recording(重试)|stopping ;
/// starting/paused/blocked → stopping ; 任意非 stopped → stopping → stopped。
class RecordingFlow {
  final AppDatabase adb;
  final EventBus bus;
  final NowMs now;
  final LocationAdapter location;
  final NativeCollector collector;
  final DedupeStore dedupe;

  RecordingFlow({
    required this.adb,
    required this.bus,
    required this.now,
    required this.location,
    required this.collector,
    required this.dedupe,
  });

  // ------------------------------------------------------------------
  // start
  // ------------------------------------------------------------------

  /// start(tripId, config, ctx):校验权限与采集所有权 → 落盘 starting +
  /// 操作 ID → 调用原生采集器 → 确认后转 recording。被拒转 blocked 并写
  /// blocked_reason,不报成功;成功但无首点 = 等待定位(见 RecorderStatus)。
  Future<CommandResult<RecordingCommandResult>> start(
      String tripId, CollectorConfig config, CommandContext ctx) async {
    final inputHash = stableHash(jsonEncode({
      'op': 'session.start',
      'tripId': tripId,
      'config': config.toJson(),
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) return _resultFromJson(done);

    final trip = _requireTrip(tripId);
    if (trip['deleted_at'] != null) {
      throw const InvalidStateError('旅行已删除,不能开始记录');
    }
    _checkRevision(trip, ctx);
    if (trip['phase'] as String == 'finished') {
      throw InvalidStateError('旅行已结束,需先重新打开再开始记录', {'tripId': tripId});
    }

    // 全应用最多一个未关闭会话。
    final open = _globalOpenSession();
    String sessionId;
    String operationId;
    String? priorState;
    if (open != null && open['trip_id'] as String != tripId) {
      throw InvalidStateError('已存在未关闭的记录会话,请先关闭会话或结束对应旅行', {
        'sessionId': open['id'],
        'ownerTripId': open['trip_id'],
        'requestedTripId': tripId
      });
    }
    if (open != null) {
      final st = open['state'] as String;
      if (st == 'stopping') {
        throw InvalidStateError('上一会话正在停止,请稍候重试', {'sessionId': open['id']});
      }
      if (st == 'recording' || st == 'paused' || st == 'pausing') {
        // 已有活动会话:重复开始不产生第二个会话。
        final current = _sessionRow(open['id'] as String)!;
        return _resultFromRow(current,
            ok: true, warnings: const ['session_already_active']);
      }
      // starting(确认未到,幂等续跑)或 blocked(权限恢复后重试)。
      sessionId = open['id'] as String;
      operationId = open['operation_id'] as String;
      priorState = st;
    } else {
      sessionId = newId('sess');
      operationId = newId('op');
      priorState = null;
    }

    // 权限校验(经 LocationAdapter)。被拒:落盘 blocked + 原因,不调原生。
    final perm = await location.permissionStatus();
    final granted = perm == LocationPermissionStatus.granted;
    if (granted) {
      // 后台权限分步申请(Android 11+/iOS 要求先拿前台权限,第二次请求
      // 才出现"始终允许")。用户拒绝也不阻断前台记录,仅影响息屏/后台取点。
      await location.requestBackgroundPermission();
    }
    final blockedReason = granted ? null : 'permission:${perm.name}';
    final ts = now();

    String? emittedFrom;
    String? emittedTo;
    if (priorState == null) {
      adb.transaction(() {
        dedupe.begin(ctx.requestId, inputHash);
        adb.db.execute('''
          INSERT INTO recording_session (id, trip_id, state, desired_state,
              native_session_token, operation_id, mode, started_at_utc,
              stopped_at_utc, last_persisted_seq, blocked_reason, created_at, updated_at)
          VALUES (?, ?, ?, 'recording', NULL, ?, ?, ?, NULL, NULL, ?, ?, ?)
        ''', [
          sessionId,
          tripId,
          granted ? 'starting' : 'blocked',
          operationId,
          config.mode,
          ts,
          blockedReason,
          ts,
          ts,
        ]);
        // 草稿旅行开始记录即进入进行中;首次记录落实际开始时间。
        adb.db.execute(
          "UPDATE trip SET phase = 'active', revision = revision + 1, updated_at = ? WHERE id = ? AND phase = 'draft'",
          [ts, tripId],
        );
        adb.db.execute(
          'UPDATE trip SET actual_start_utc = ?, updated_at = ? WHERE id = ? AND actual_start_utc IS NULL',
          [ts, ts, tripId],
        );
      });
      emittedFrom = 'none';
      emittedTo = granted ? 'starting' : 'blocked';
    } else {
      // 修复:复用路径同样打开幂等窗口(begin 为 INSERT OR IGNORE,
      // 失败重试路径安全),与新建会话路径一致。
      dedupe.begin(ctx.requestId, inputHash);
      final next = granted ? 'starting' : 'blocked';
      // 修复:blocked 重试是用户的明确新意图,持久化意图同步回到 recording,
      // 否则"暂停中被杀→恢复转 blocked→重试"后 desired_state 残留 paused,
      // 每次启动核对都会误报 desiredStateDrift。
      final changed = _transition(sessionId, priorState, next,
          blockedReason: blockedReason,
          mode: granted ? config.mode : null,
          desiredState: granted ? 'recording' : null);
      if (changed) {
        emittedFrom = priorState;
        emittedTo = next;
      }
    }
    if (emittedFrom != null) {
      _emitStateChanged(sessionId, tripId, emittedFrom, emittedTo!);
    }

    if (!granted) {
      final result = CommandResult(
        RecordingCommandResult(
          sessionId: sessionId,
          tripId: tripId,
          state: 'blocked',
          ok: false,
          blockedReason: blockedReason,
          tripPhase: _tripPhase(tripId),
        ),
        revision: _tripRevision(tripId),
        warnings: const ['start_blocked'],
      );
      dedupe.complete(ctx.requestId, jsonEncode(_resultJson(result)));
      return result;
    }

    // 调用原生采集器(同 operationId 幂等)。
    final outcome = await collector.start(operationId, config);
    if (outcome is CollectorStarted) {
      final changed = _transition(sessionId, 'starting', 'recording',
          token: outcome.nativeSessionToken);
      if (changed) {
        _emitStateChanged(sessionId, tripId, 'starting', 'recording');
        // blocked/starting 恢复为 recording 时,同 resume 一样关闭未结束的用户暂停缺口
        // (暂停中被杀→重启→blocked→重试复用会话的路径)。
        adb.db.execute(
          "UPDATE recording_gap SET end_utc = ?, updated_at = ? WHERE session_id = ? AND reason = 'user_pause' AND end_utc IS NULL",
          [now(), now(), sessionId],
        );
      }
      return _completeOk(
          ctx.requestId, inputHash, sessionId, tripId, 'recording');
    }
    if (outcome is CollectorStartRejected) {
      final reason = outcome.permissionRelated
          ? 'permission:${outcome.reason}'
          : 'native:${outcome.reason}';
      final changed =
          _transition(sessionId, 'starting', 'blocked', blockedReason: reason);
      if (changed) _emitStateChanged(sessionId, tripId, 'starting', 'blocked');
      final result = CommandResult(
        RecordingCommandResult(
          sessionId: sessionId,
          tripId: tripId,
          state: 'blocked',
          ok: false,
          blockedReason: reason,
          tripPhase: _tripPhase(tripId),
        ),
        revision: _tripRevision(tripId),
        warnings: const ['start_rejected'],
      );
      dedupe.complete(ctx.requestId, jsonEncode(_resultJson(result)));
      return result;
    }
    // CollectorStartUnconfirmed:保持 starting,如实上报,可重试(不落完成结果)。
    return CommandResult(
      RecordingCommandResult(
        sessionId: sessionId,
        tripId: tripId,
        state: 'starting',
        ok: false,
        tripPhase: _tripPhase(tripId),
      ),
      revision: _tripRevision(tripId),
      warnings: const ['start_unconfirmed_retryable'],
    );
  }

  // ------------------------------------------------------------------
  // pause
  // ------------------------------------------------------------------

  /// pause:落盘暂停意图(pausing + desired=paused)→ 原生确认暂停并提交
  /// 已收点 → paused,打开用户暂停缺口(缺口起始 = 确认暂停时刻)。
  Future<CommandResult<RecordingCommandResult>> pause(
      String sessionId, CommandContext ctx) async {
    final inputHash =
        stableHash(jsonEncode({'op': 'session.pause', 'sessionId': sessionId}));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) return _resultFromJson(done);

    final s = _requireSession(sessionId);
    final tripId = s['trip_id'] as String;
    _checkRevision(_requireTrip(tripId), ctx);
    final st = s['state'] as String;
    if (st == 'paused') {
      return _resultFromRow(_sessionRow(sessionId)!,
          ok: true, warnings: const ['already_paused']);
    }
    if (st != 'recording' && st != 'pausing') {
      throw InvalidStateError(
          '只能在 recording 状态暂停', {'sessionId': sessionId, 'state': st});
    }
    // 修复:幂等窗口自此打开(begin 为 INSERT OR IGNORE,重试安全);
    // 此前 pause 成功后从未写 cmd_dedupe 结果,同 requestId 重试会整条重跑。
    dedupe.begin(ctx.requestId, inputHash);
    if (st == 'recording') {
      final changed = _transition(sessionId, 'recording', 'pausing',
          desiredState: 'paused');
      if (changed) _emitStateChanged(sessionId, tripId, 'recording', 'pausing');
    }

    final token = _sessionRow(sessionId)!['native_session_token'] as String?;
    if (token == null) {
      return _failureResult(
          sessionId, tripId, 'pausing', 'native:missing_token',
          warnings: const ['pause_failed']);
    }
    final outcome = await collector.pause(token);
    if (outcome is CollectorOpFailed) {
      return _failureResult(
          sessionId, tripId, 'pausing', 'native:${outcome.reason}',
          warnings: const ['pause_failed_retryable']);
    }
    final gapStart = now();
    var pausedNow = false;
    adb.transaction(() {
      pausedNow = _transition(sessionId, 'pausing', 'paused');
      if (pausedNow) {
        // 幂等:同一会话最多一个开放的用户暂停缺口。
        final openGap = adb.rows(
          "SELECT id FROM recording_gap WHERE session_id = ? AND reason = 'user_pause' AND end_utc IS NULL",
          [sessionId],
        );
        if (openGap.isEmpty) {
          adb.db.execute('''
            INSERT INTO recording_gap (id, trip_id, session_id, start_utc, end_utc,
                                       reason, confirmed_by_user, created_at, updated_at)
            VALUES (?, ?, ?, ?, NULL, 'user_pause', 0, ?, ?)
          ''', [newId('gap'), tripId, sessionId, gapStart, gapStart, gapStart]);
        }
      }
    });
    if (pausedNow) _emitStateChanged(sessionId, tripId, 'pausing', 'paused');
    return _completeOk(ctx.requestId, inputHash, sessionId, tripId, 'paused');
  }

  // ------------------------------------------------------------------
  // resume
  // ------------------------------------------------------------------

  /// resume:确认后关闭用户暂停缺口、回 recording。
  /// 暂停期间无独立 resuming 状态,恢复意图以 desired_state='recording' 落盘。
  Future<CommandResult<RecordingCommandResult>> resume(
      String sessionId, CommandContext ctx) async {
    final inputHash = stableHash(
        jsonEncode({'op': 'session.resume', 'sessionId': sessionId}));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) return _resultFromJson(done);

    final s = _requireSession(sessionId);
    final tripId = s['trip_id'] as String;
    _checkRevision(_requireTrip(tripId), ctx);
    final st = s['state'] as String;
    if (st == 'recording') {
      return _resultFromRow(_sessionRow(sessionId)!,
          ok: true, warnings: const ['already_recording']);
    }
    if (st != 'paused') {
      throw InvalidStateError(
          '只能在 paused 状态继续记录', {'sessionId': sessionId, 'state': st});
    }
    // 修复:幂等窗口自此打开,与 pause/closeSession 对齐。
    dedupe.begin(ctx.requestId, inputHash);
    adb.transaction(() {
      adb.db.execute(
        "UPDATE recording_session SET desired_state = 'recording', updated_at = ? WHERE id = ?",
        [now(), sessionId],
      );
    });
    final token = s['native_session_token'] as String?;
    if (token == null) {
      return _failureResult(sessionId, tripId, 'paused', 'native:missing_token',
          warnings: const ['resume_failed']);
    }
    final outcome = await collector.resume(token);
    if (outcome is CollectorOpFailed) {
      return _failureResult(
          sessionId, tripId, 'paused', 'native:${outcome.reason}',
          warnings: const ['resume_failed_retryable']);
    }
    var resumedNow = false;
    adb.transaction(() {
      resumedNow = _transition(sessionId, 'paused', 'recording');
      if (resumedNow) {
        adb.db.execute(
          "UPDATE recording_gap SET end_utc = ?, updated_at = ? WHERE session_id = ? AND reason = 'user_pause' AND end_utc IS NULL",
          [now(), now(), sessionId],
        );
      }
    });
    if (resumedNow) _emitStateChanged(sessionId, tripId, 'paused', 'recording');
    return _completeOk(
        ctx.requestId, inputHash, sessionId, tripId, 'recording');
  }

  // ------------------------------------------------------------------
  // closeSession
  // ------------------------------------------------------------------

  /// closeSession:落盘停止意图 → 原生停止并确认最后已收数据 → stopped、
  /// 释放采集所有权;旅行保持 active。
  Future<CommandResult<RecordingCommandResult>> closeSession(
      String sessionId, CommandContext ctx) async {
    final inputHash =
        stableHash(jsonEncode({'op': 'session.close', 'sessionId': sessionId}));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) return _resultFromJson(done);

    var s = _requireSession(sessionId);
    final tripId = s['trip_id'] as String;
    _checkRevision(_requireTrip(tripId), ctx);
    final st = s['state'] as String;
    if (st == 'stopped') {
      return _resultFromRow(s, ok: true, warnings: const ['already_stopped']);
    }
    // 修复:幂等窗口自此打开,与 pause/resume 对齐。
    dedupe.begin(ctx.requestId, inputHash);
    if (st != 'stopping') {
      const allowed = {'starting', 'recording', 'pausing', 'paused', 'blocked'};
      if (!allowed.contains(st)) {
        throw InvalidStateError(
            '当前状态不能关闭会话', {'sessionId': sessionId, 'state': st});
      }
      final changed =
          _transition(sessionId, st, 'stopping', desiredState: 'stopped');
      if (changed) _emitStateChanged(sessionId, tripId, st, 'stopping');
    }
    s = _sessionRow(sessionId)!;
    final outcome = await collector.stop(
        (s['native_session_token'] as String?) ?? 'none',
        s['operation_id'] as String);
    if (outcome is CollectorOpFailed) {
      return _failureResult(
          sessionId, tripId, 'stopping', 'native:${outcome.reason}',
          warnings: const ['stop_failed_retryable']);
    }
    var stoppedNow = false;
    adb.transaction(() {
      stoppedNow = _transition(sessionId, 'stopping', 'stopped',
          stoppedAt: now(), setLastPersistedSeq: true);
    });
    if (stoppedNow) _emitStateChanged(sessionId, tripId, 'stopping', 'stopped');
    return _completeOk(ctx.requestId, inputHash, sessionId, tripId, 'stopped');
  }

  // ------------------------------------------------------------------
  // finish
  // ------------------------------------------------------------------

  /// finish:执行关闭协议,并在同一完成事务中把旅行置 finished + actual_end。
  /// 无未关闭会话时直接完成旅行;停止未确认前保持 stopping,失败如实上报可重试。
  /// TripFinished 仅在旅行状态实际翻转(原生停止确认后)发布一次。
  Future<CommandResult<RecordingCommandResult>> finish(
      String tripId, CommandContext ctx) async {
    final inputHash =
        stableHash(jsonEncode({'op': 'trip.finish', 'tripId': tripId}));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) return _resultFromJson(done);

    final trip = _requireTrip(tripId);
    if (trip['deleted_at'] != null) {
      throw const InvalidStateError('旅行已删除,不能结束');
    }
    _checkRevision(trip, ctx);
    if (trip['phase'] as String == 'finished') {
      return CommandResult(
        const RecordingCommandResult(
            sessionId: null,
            state: 'finished',
            ok: true,
            tripPhase: 'finished'),
        revision: trip['revision'] as int,
        warnings: const ['already_finished'],
      );
    }

    final open = _openSessionForTrip(tripId);
    if (open == null) {
      var tripChanged = false;
      adb.transaction(() {
        dedupe.begin(ctx.requestId, inputHash);
        adb.db.execute(
          "UPDATE trip SET phase = 'finished', actual_end_utc = ?, revision = revision + 1, updated_at = ? WHERE id = ? AND phase != 'finished'",
          [now(), now(), tripId],
        );
        tripChanged = adb.db.updatedRows > 0;
        if (tripChanged) {
          dedupe.complete(
              ctx.requestId,
              jsonEncode(_resultJson(CommandResult(
                const RecordingCommandResult(
                    sessionId: null,
                    state: 'finished',
                    ok: true,
                    tripPhase: 'finished'),
                revision: _tripRevision(tripId),
              ))));
        }
      });
      if (tripChanged) {
        bus.emit(AppEvent.tripFinished,
            tripId: tripId,
            entityId: tripId,
            revision: _tripRevision(tripId),
            payload: {'tripId': tripId, 'actualEndUtc': now()});
      }
      return CommandResult(
        RecordingCommandResult(
            sessionId: null,
            state: 'finished',
            ok: true,
            tripPhase: _tripPhase(tripId)),
        revision: _tripRevision(tripId),
      );
    }

    // 关闭协议:停止意图 → 原生停止确认 → 同一事务:会话 stopped + 旅行 finished。
    final sessionId = open['id'] as String;
    final st = open['state'] as String;
    if (st != 'stopping') {
      final changed =
          _transition(sessionId, st, 'stopping', desiredState: 'stopped');
      if (changed) _emitStateChanged(sessionId, tripId, st, 'stopping');
    }
    final row = _sessionRow(sessionId)!;
    final outcome = await collector.stop(
        (row['native_session_token'] as String?) ?? 'none',
        row['operation_id'] as String);
    if (outcome is CollectorOpFailed) {
      return _failureResult(
          sessionId, tripId, 'stopping', 'native:${outcome.reason}',
          warnings: const ['stop_failed_retryable']);
    }
    var sessionChanged = false;
    var tripChanged = false;
    adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      sessionChanged = _transition(sessionId, 'stopping', 'stopped',
          stoppedAt: now(), setLastPersistedSeq: true);
      adb.db.execute(
        "UPDATE trip SET phase = 'finished', actual_end_utc = ?, revision = revision + 1, updated_at = ? WHERE id = ? AND phase != 'finished'",
        [now(), now(), tripId],
      );
      tripChanged = adb.db.updatedRows > 0;
      if (sessionChanged || tripChanged) {
        dedupe.complete(
            ctx.requestId,
            jsonEncode(_resultJson(CommandResult(
              RecordingCommandResult(
                  sessionId: sessionId,
                  tripId: tripId,
                  state: 'stopped',
                  ok: true,
                  tripPhase: 'finished'),
              revision: _tripRevision(tripId),
            ))));
      }
    });
    if (sessionChanged) {
      _emitStateChanged(sessionId, tripId, 'stopping', 'stopped');
    }
    if (tripChanged) {
      bus.emit(AppEvent.tripFinished,
          tripId: tripId,
          entityId: tripId,
          revision: _tripRevision(tripId),
          payload: {'tripId': tripId, 'actualEndUtc': now()});
    }
    return CommandResult(
      RecordingCommandResult(
          sessionId: sessionId,
          tripId: tripId,
          state: 'stopped',
          ok: true,
          tripPhase: _tripPhase(tripId)),
      revision: _tripRevision(tripId),
    );
  }

  // ------------------------------------------------------------------
  // 内部工具
  // ------------------------------------------------------------------

  Map<String, Object?>? _sessionRow(String sessionId) {
    final rows =
        adb.rows('SELECT * FROM recording_session WHERE id = ?', [sessionId]);
    return rows.isEmpty ? null : rows.first;
  }

  Map<String, Object?>? _tripRow(String tripId) {
    final rows = adb.rows('SELECT * FROM trip WHERE id = ?', [tripId]);
    return rows.isEmpty ? null : rows.first;
  }

  Map<String, Object?> _requireSession(String sessionId) {
    final row = _sessionRow(sessionId);
    if (row == null) throw InvalidInput('记录会话不存在', {'sessionId': sessionId});
    return row;
  }

  Map<String, Object?> _requireTrip(String tripId) {
    final row = _tripRow(tripId);
    if (row == null) throw InvalidInput('旅行不存在', {'tripId': tripId});
    return row;
  }

  Map<String, Object?>? _globalOpenSession() {
    final rows = adb.rows(
      "SELECT * FROM recording_session WHERE state != 'stopped' ORDER BY created_at DESC, id DESC LIMIT 1",
    );
    return rows.isEmpty ? null : rows.first;
  }

  Map<String, Object?>? _openSessionForTrip(String tripId) {
    final rows = adb.rows(
      "SELECT * FROM recording_session WHERE trip_id = ? AND state != 'stopped' ORDER BY created_at DESC, id DESC LIMIT 1",
      [tripId],
    );
    return rows.isEmpty ? null : rows.first;
  }

  void _checkRevision(Map<String, Object?> trip, CommandContext ctx) {
    final expected = ctx.expectedRevision;
    final current = trip['revision'] as int;
    if (expected != null && expected != current) {
      throw ConflictError(current);
    }
  }

  /// 条件更新:仅当当前状态为 [fromState] 时迁到 [toState]。
  /// 返回是否真的发生了迁移(用于事件去重与幂等)。
  bool _transition(String sessionId, String fromState, String toState,
      {String? desiredState,
      String? blockedReason,
      String? token,
      String? mode,
      int? stoppedAt,
      bool setLastPersistedSeq = false}) {
    final sets = <String>['state = ?', 'updated_at = ?'];
    final params = <Object?>[toState, now()];
    if (desiredState != null) {
      sets.add('desired_state = ?');
      params.add(desiredState);
    }
    if (blockedReason != null) {
      sets.add('blocked_reason = ?');
      params.add(blockedReason);
    }
    if (token != null) {
      sets.add('native_session_token = ?');
      params.add(token);
    }
    if (mode != null) {
      sets.add('mode = ?');
      params.add(mode);
    }
    if (stoppedAt != null) {
      sets.add('stopped_at_utc = ?');
      params.add(stoppedAt);
    }
    if (setLastPersistedSeq) {
      sets.add(
          'last_persisted_seq = COALESCE((SELECT MAX(ingest_seq) FROM raw_track_point WHERE session_id = ?), last_persisted_seq)');
      params.add(sessionId);
    }
    params
      ..add(sessionId)
      ..add(fromState);
    adb.db.execute(
      'UPDATE recording_session SET ${sets.join(', ')} WHERE id = ? AND state = ?',
      params,
    );
    return adb.db.updatedRows > 0;
  }

  void _emitStateChanged(
      String sessionId, String tripId, String from, String to) {
    bus.emit(AppEvent.recordingStateChanged,
        tripId: tripId,
        entityId: sessionId,
        revision: _tripRevision(tripId),
        payload: {'sessionId': sessionId, 'from': from, 'to': to});
  }

  String _tripPhase(String tripId) =>
      (_tripRow(tripId)?['phase'] as String?) ?? 'active';

  int _tripRevision(String tripId) =>
      (_tripRow(tripId)?['revision'] as int?) ?? 0;

  CommandResult<RecordingCommandResult> _resultFromRow(Map<String, Object?> row,
      {required bool ok, List<String> warnings = const []}) {
    final tripId = row['trip_id'] as String;
    return CommandResult(
      RecordingCommandResult(
        sessionId: row['id'] as String,
        tripId: tripId,
        state: row['state'] as String,
        ok: ok,
        blockedReason: row['blocked_reason'] as String?,
        tripPhase: _tripPhase(tripId),
      ),
      revision: _tripRevision(tripId),
      warnings: warnings,
    );
  }

  /// 未完成(可重试)的失败:保持当前意图状态,不落完成结果。
  CommandResult<RecordingCommandResult> _failureResult(
      String sessionId, String tripId, String state, String blockedReason,
      {List<String> warnings = const []}) {
    return CommandResult(
      RecordingCommandResult(
        sessionId: sessionId,
        tripId: tripId,
        state: state,
        ok: false,
        blockedReason: blockedReason,
        tripPhase: _tripPhase(tripId),
      ),
      revision: _tripRevision(tripId),
      warnings: warnings,
    );
  }

  CommandResult<RecordingCommandResult> _completeOk(String ctxRequestId,
      String inputHash, String sessionId, String tripId, String state) {
    final result = CommandResult(
      RecordingCommandResult(
        sessionId: sessionId,
        tripId: tripId,
        state: state,
        ok: true,
        tripPhase: _tripPhase(tripId),
      ),
      revision: _tripRevision(tripId),
    );
    dedupe.complete(ctxRequestId, jsonEncode(_resultJson(result)));
    return result;
  }

  Map<String, Object?> _resultJson(CommandResult<RecordingCommandResult> r) => {
        'value': r.value.toJson(),
        'revision': r.revision,
        'warnings': r.warnings,
      };

  CommandResult<RecordingCommandResult> _resultFromJson(String json) {
    final j = jsonDecode(json) as Map<String, Object?>;
    return CommandResult(
      RecordingCommandResult.fromJson(j['value'] as Map<String, Object?>),
      revision: j['revision'] as int,
      warnings: [for (final w in j['warnings'] as List) w as String],
    );
  }
}

// ---------------------------------------------------------------------------
// RecordingQuery
// ---------------------------------------------------------------------------

class RecordingQuery {
  final AppDatabase adb;
  final NowMs now;
  final LocationAdapter location;

  RecordingQuery({
    required this.adb,
    required this.now,
    required this.location,
  });

  RecordingSession? byId(String sessionId) {
    final rows =
        adb.rows('SELECT * FROM recording_session WHERE id = ?', [sessionId]);
    return rows.isEmpty ? null : RecordingSession.fromRow(rows.first);
  }

  RecordingSession? openSessionForTrip(String tripId) {
    final rows = adb.rows(
      "SELECT * FROM recording_session WHERE trip_id = ? AND state != 'stopped' ORDER BY created_at DESC, id DESC LIMIT 1",
      [tripId],
    );
    return rows.isEmpty ? null : RecordingSession.fromRow(rows.first);
  }

  /// 全应用当前未关闭会话(最多一个);null 表示没有进行中的记录。
  RecordingSession? currentOpenSession() {
    final rows = adb.rows(
      "SELECT * FROM recording_session WHERE state != 'stopped' ORDER BY created_at DESC, id DESC LIMIT 1",
    );
    return rows.isEmpty ? null : RecordingSession.fromRow(rows.first);
  }

  List<RecordingSession> sessionsForTrip(String tripId) => adb
      .rows(
          'SELECT * FROM recording_session WHERE trip_id = ? ORDER BY created_at, id',
          [tripId])
      .map(RecordingSession.fromRow)
      .toList();

  List<RecordingGap> gapsForSession(String sessionId) => adb
      .rows(
          'SELECT * FROM recording_gap WHERE session_id = ? ORDER BY start_utc, id',
          [sessionId])
      .map(RecordingGap.fromRow)
      .toList();

  List<RecordingGap> gapsForTrip(String tripId) => adb
      .rows(
          'SELECT * FROM recording_gap WHERE trip_id = ? ORDER BY start_utc, id',
          [tripId])
      .map(RecordingGap.fromRow)
      .toList();

  /// observe(sessionId) -> RecorderStatus:实际运行状态、最后观测/落盘时间、
  /// 定位是否新鲜、权限与阻断原因,以及按状态机允许的操作。
  Future<RecorderStatus> observe(String sessionId,
      {Duration? locationFreshness}) async {
    final s = byId(sessionId);
    if (s == null) throw InvalidInput('记录会话不存在', {'sessionId': sessionId});
    final stats = adb.rows(
      'SELECT COUNT(*) AS c, MAX(captured_at_utc) AS last_obs, MAX(received_at_utc) AS last_recv FROM raw_track_point WHERE session_id = ?',
      [sessionId],
    ).first;
    final fixCount = adb.rows(
      'SELECT COUNT(*) AS c FROM raw_track_point WHERE session_id = ? AND lat IS NOT NULL',
      [sessionId],
    ).first['c'] as int;
    final perm = await location.permissionStatus();
    final lastObserved = stats['last_obs'] as int?;
    // Sparse sessions intentionally merge nearby fixes for up to 20 minutes.
    // Do not report them as stale while this expected window is still open.
    final freshness = locationFreshness ??
        (s.mode == 'sparse'
            ? const Duration(minutes: 25)
            : const Duration(minutes: 2));
    final fresh = lastObserved != null &&
        now() - lastObserved <= freshness.inMilliseconds;
    return RecorderStatus(
      sessionId: s.id,
      tripId: s.tripId,
      state: s.state,
      desiredState: s.desiredState,
      blockedReason: s.blockedReason,
      mode: s.mode,
      startedAtUtc: s.startedAtUtc,
      stoppedAtUtc: s.stoppedAtUtc,
      lastObservedAtUtc: lastObserved,
      lastPersistedAtUtc: stats['last_recv'] as int?,
      lastPersistedSeq: s.lastPersistedSeq,
      persistedPointCount: stats['c'] as int,
      hasFirstFix: fixCount > 0,
      isLocationFresh: fresh,
      permission: perm.name,
      allowedActions: _allowedActions(s.state),
    );
  }

  static List<String> _allowedActions(String state) => switch (state) {
        'starting' => const [],
        'recording' => const ['pause', 'closeSession', 'finish'],
        'pausing' => const [],
        'paused' => const ['resume', 'closeSession', 'finish'],
        'blocked' => const ['start', 'closeSession', 'finish'],
        'stopping' => const [],
        'stopped' => const [],
        _ => const [],
      };
}

// ---------------------------------------------------------------------------
// GapCommands:用户暂停之外的显式缺口(定位丢失/应用中断/手动)。
// ---------------------------------------------------------------------------

const Set<String> gapReasons = {
  'user_pause',
  'location_lost',
  'app_interrupted',
  'power',
  'manual',
};

class GapCommands {
  final AppDatabase adb;
  final NowMs now;
  final DedupeStore dedupe;

  GapCommands({required this.adb, required this.now, required this.dedupe});

  /// markGap:显式打开缺口(原因与时间范围保留)。
  Future<CommandResult<RecordingGap>> markGap(
      String sessionId, GapMarkInput input, CommandContext ctx) async {
    if (!gapReasons.contains(input.reason)) {
      throw InvalidInput(
          '缺口原因不合法', {'reason': input.reason, 'allowed': gapReasons.toList()});
    }
    final start = input.startUtc ?? now();
    if (input.endUtc != null && input.endUtc! <= start) {
      throw const InvalidInput('缺口结束时间必须晚于开始时间');
    }
    final inputHash = stableHash(jsonEncode({
      'op': 'gap.mark',
      'sessionId': sessionId,
      'startUtc': start,
      'endUtc': input.endUtc,
      'reason': input.reason,
      'confirmedByUser': input.confirmedByUser,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return CommandResult(
        RecordingGap.fromJson(jsonDecode(done) as Map<String, Object?>),
        revision: _sessionRevision(sessionId),
      );
    }
    final session = adb.rows(
      'SELECT trip_id FROM recording_session WHERE id = ?',
      [sessionId],
    );
    if (session.isEmpty) {
      throw InvalidInput('记录会话不存在', {'sessionId': sessionId});
    }
    final tripId = session.first['trip_id'] as String;
    final ts = now();
    final gap = RecordingGap(
      id: newId('gap'),
      tripId: tripId,
      sessionId: sessionId,
      startUtc: start,
      endUtc: input.endUtc,
      reason: input.reason,
      confirmedByUser: input.confirmedByUser,
      createdAt: ts,
      updatedAt: ts,
    );
    final stored = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      adb.db.execute('''
        INSERT INTO recording_gap (id, trip_id, session_id, start_utc, end_utc,
                                   reason, confirmed_by_user, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''', [
        gap.id,
        gap.tripId,
        gap.sessionId,
        gap.startUtc,
        gap.endUtc,
        gap.reason,
        gap.confirmedByUser ? 1 : 0,
        gap.createdAt,
        gap.updatedAt,
      ]);
      final row =
          adb.rows('SELECT * FROM recording_gap WHERE id = ?', [gap.id]).first;
      dedupe.complete(
          ctx.requestId, jsonEncode(RecordingGap.fromRow(row).toJson()));
      return RecordingGap.fromRow(row);
    });
    return CommandResult(stored, revision: _sessionRevision(sessionId));
  }

  /// confirmGap:用户确认缺口;开放缺口同时以当前时间闭合。
  Future<CommandResult<RecordingGap>> confirmGap(
      String gapId, CommandContext ctx) async {
    final inputHash =
        stableHash(jsonEncode({'op': 'gap.confirm', 'gapId': gapId}));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      final rev = _gapTripRevision(gapId);
      return CommandResult(
        RecordingGap.fromJson(jsonDecode(done) as Map<String, Object?>),
        revision: rev,
      );
    }
    final existing =
        adb.rows('SELECT * FROM recording_gap WHERE id = ?', [gapId]);
    if (existing.isEmpty) throw InvalidInput('缺口不存在', {'gapId': gapId});
    final gap = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      adb.db.execute(
        'UPDATE recording_gap SET confirmed_by_user = 1, end_utc = COALESCE(end_utc, ?), updated_at = ? WHERE id = ?',
        [now(), now(), gapId],
      );
      final row =
          adb.rows('SELECT * FROM recording_gap WHERE id = ?', [gapId]).first;
      final g = RecordingGap.fromRow(row);
      dedupe.complete(ctx.requestId, jsonEncode(g.toJson()));
      return g;
    });
    return CommandResult(gap, revision: _gapTripRevision(gapId));
  }

  /// 会话所属旅行的修订(会话表无 revision 列,命令结果以旅行修订为准)。
  int _sessionRevision(String sessionId) {
    final rows = adb.rows(
      'SELECT t.revision AS rev FROM recording_session s '
      'JOIN trip t ON t.id = s.trip_id WHERE s.id = ?',
      [sessionId],
    );
    return rows.isEmpty ? 0 : rows.first['rev'] as int;
  }

  int _gapTripRevision(String gapId) {
    final rows = adb.rows(
      'SELECT t.revision AS rev FROM recording_gap g '
      'JOIN trip t ON t.id = g.trip_id WHERE g.id = ?',
      [gapId],
    );
    return rows.isEmpty ? 0 : rows.first['rev'] as int;
  }
}
