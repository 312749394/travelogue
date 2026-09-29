/// 恢复检查(M1 文档 §2、§5):对照用户意图(desired_state)、原生采集适配器
/// 实际状态与数据库最后落盘状态,给出核对结果,供启动时调用。
/// 修复仅限状态一致、无数据风险的收敛方向;拿不准的只报告不修改。
library;

import 'package:td_core/td_core.dart';

import 'adapters.dart';
import 'models.dart';

class RecordingRecovery {
  final AppDatabase adb;
  final NativeCollector collector;
  final EventBus bus;
  final NowMs now;

  RecordingRecovery({
    required this.adb,
    required this.collector,
    required this.bus,
    required this.now,
  });

  /// recoverIntegrity:核对全部未关闭会话。
  /// [applyRepair] 为 true 时对明确项做修复;false 时只报告。
  Future<IntegrityReport> recoverIntegrity({bool applyRepair = false}) async {
    final rows = adb.rows(
      "SELECT * FROM recording_session WHERE state != 'stopped' ORDER BY created_at, id",
    );
    final findings = <IntegrityFinding>[];
    for (final row in rows) {
      final sessionId = row['id'] as String;
      final tripId = row['trip_id'] as String;
      final dbState = row['state'] as String;
      final desired = row['desired_state'] as String;
      final native = collector.statusOf(row['operation_id'] as String);
      final collectorState = native == null
          ? 'missing'
          : (native.running ? 'running' : 'paused');

      String? repairTo;
      String? repairToken;
      var kind = '';
      var detail = '';

      switch (dbState) {
        case 'starting':
          if (native != null) {
            kind = 'startConfirmedDuringRecovery';
            detail = '原生会话已存在,补记启动确认';
            repairTo = 'recording';
            repairToken = native.nativeSessionToken;
          } else {
            kind = 'startUnconfirmedAfterRestart';
            detail = '重启后原生无该操作会话,启动从未确认;转 blocked 可重试';
            repairTo = 'blocked';
          }
        case 'recording':
          if (native == null) {
            kind = 'nativeMissingWhileRecording';
            detail = '数据库 recording 但原生无会话;转 blocked 保留已落盘数据';
            repairTo = 'blocked';
          } else if (native.paused) {
            kind = 'collectorPausedWhileDbRecording';
            detail = '原生已暂停而数据库仍 recording;对齐为 paused 并打开缺口';
            repairTo = 'paused';
          }
        case 'pausing':
          if (native == null || native.paused) {
            kind = 'pauseConfirmedDuringRecovery';
            detail = '暂停已确认(或原生会话已消失);对齐为 paused 并打开缺口';
            repairTo = 'paused';
          } else {
            kind = 'pausePendingCollectorStillRunning';
            detail = '暂停意图未确认,原生仍在采集;保持 pausing 等待重试';
          }
        case 'paused':
          if (native != null && native.running) {
            kind = 'collectorRunningWhileDbPaused';
            detail = '原生仍在采集而数据库 paused;对齐为 recording 并关闭暂停缺口';
            repairTo = 'recording';
          } else if (native == null) {
            kind = 'nativeMissingWhilePaused';
            detail = '暂停中进程被杀/重启,原生采集会话已消失;转 blocked,'
                '用户点"重试记录"可复用会话重开采集'
                '(直接 resume 会因子会话不存在而静默失败)';
            repairTo = 'blocked';
          }
        case 'blocked':
          if (native != null) {
            kind = 'nativeRunningWhileDbBlocked';
            detail = '原生会话实际在运行;对齐为 recording';
            repairTo = 'recording';
            repairToken = native.nativeSessionToken;
          }
        case 'stopping':
          if (native == null) {
            kind = 'stopConfirmedDuringRecovery';
            detail = '原生会话已停止消失;补记 stopped 并释放所有权';
            repairTo = 'stopped';
          } else {
            kind = 'stopPendingCollectorStillRunning';
            detail = '停止意图未确认,原生仍在运行;保持 stopping 等待重试';
          }
      }

      var repaired = false;
      if (applyRepair && repairTo != null) {
        repaired = adb.transaction(() {
          final sets = <String>['state = ?', 'updated_at = ?'];
          final params = <Object?>[repairTo, now()];
          if (repairTo == 'blocked') {
            sets.add('blocked_reason = ?');
            params.add('recovery:$kind');
          }
          if (repairToken != null) {
            sets.add('native_session_token = ?');
            params.add(repairToken);
          }
          if (repairTo == 'stopped') {
            sets.add('stopped_at_utc = ?');
            params.add(now());
            sets.add('last_persisted_seq = COALESCE((SELECT MAX(ingest_seq) FROM raw_track_point WHERE session_id = ?), last_persisted_seq)');
            params.add(sessionId);
          }
          params..add(sessionId)..add(dbState);
          adb.db.execute(
            'UPDATE recording_session SET ${sets.join(', ')} WHERE id = ? AND state = ?',
            params,
          );
          final changed = adb.db.updatedRows > 0;
          if (changed) {
            if (repairTo == 'paused') {
              final openGap = adb.rows(
                "SELECT id FROM recording_gap WHERE session_id = ? AND reason = 'user_pause' AND end_utc IS NULL",
                [sessionId],
              );
              if (openGap.isEmpty) {
                adb.db.execute('''
                  INSERT INTO recording_gap (id, trip_id, session_id, start_utc, end_utc,
                                             reason, confirmed_by_user, created_at, updated_at)
                  VALUES (?, ?, ?, ?, NULL, 'user_pause', 0, ?, ?)
                ''', [newId('gap'), tripId, sessionId, now(), now(), now()]);
              }
            }
            if (repairTo == 'recording') {
              adb.db.execute(
                "UPDATE recording_gap SET end_utc = ?, updated_at = ? WHERE session_id = ? AND reason = 'user_pause' AND end_utc IS NULL",
                [now(), now(), sessionId],
              );
              adb.db.execute(
                "UPDATE recording_session SET desired_state = 'recording', updated_at = ? WHERE id = ? AND desired_state != 'recording'",
                [now(), sessionId],
              );
            }
          }
          return changed;
        });
        if (repaired) {
          bus.emit(AppEvent.recordingStateChanged,
              tripId: tripId,
              entityId: sessionId,
              revision: _tripRevision(tripId),
              payload: {'sessionId': sessionId, 'from': dbState, 'to': repairTo});
        }
      }

      // 意图与实际的漂移(只报告,不由恢复检查代为执行)。
      if (repairTo == null) {
        if (dbState == 'recording' && desired == 'paused') {
          kind = 'desiredStateDrift';
          detail = '意图为 paused 而实际 recording;应重试暂停';
        } else if (dbState == 'paused' && desired == 'recording') {
          kind = 'desiredStateDrift';
          detail = '意图为 recording 而实际 paused;应重试继续';
        }
      }

      if (kind.isNotEmpty) {
        findings.add(IntegrityFinding(
          sessionId: sessionId,
          tripId: tripId,
          dbState: dbState,
          desiredState: desired,
          collectorState: collectorState,
          kind: kind,
          detail: detail,
          repaired: repaired,
        ));
      }
    }
    return IntegrityReport(checkedSessions: rows.length, findings: findings);
  }

  int _tripRevision(String tripId) =>
      (adb.rows('SELECT revision FROM trip WHERE id = ?', [tripId])
                  .firstOrNull?['revision'] as int?) ??
      0;
}
