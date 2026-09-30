library;

import 'dart:convert';
import 'dart:io';

import 'package:td_core/td_core.dart';
import 'package:td_m1_recording/td_m1_recording.dart';

import 'db_util.dart';
import 'models.dart';

class TripDeletionFlow {
  static const jobKind = 'm6_purge';

  final AppDatabase adb;
  final JobQueue jobs;
  final EventBus bus;
  final TripCommands trips;
  final Directory managedRoot;
  final NowMs now;

  TripDeletionFlow(
      {required this.adb,
      required this.jobs,
      required this.bus,
      required this.trips,
      required this.managedRoot,
      NowMs? clock})
      : now = clock ?? systemNowMs;

  Future<void> trash(String tripId, CommandContext ctx) async {
    await trips.trash(tripId, ctx);
    jobs.invalidateActive(tripId);
    bus.emit(AppEvent.tripTrashed, tripId: tripId);
  }

  Future<void> restore(String tripId, CommandContext ctx) async {
    await trips.restore(tripId, ctx);
  }

  JobRef purge(String tripId, CommandContext ctx) {
    final rows = adb.rows('SELECT deleted_at FROM trip WHERE id = ?', [tripId]);
    if (rows.isEmpty) throw InvalidInput('旅行不存在: $tripId');
    if (rows.first['deleted_at'] == null) {
      throw const InvalidStateError('只能永久删除回收站中的旅行');
    }
    // 修复:未关闭会话的旅行不得永久删除——会话行被删后原生采集器将无法
    // 经 M1 协议停止。trash 已在入口拒绝,入队前再核一次,给出明确错误。
    final openSession = adb.rows(
      "SELECT id FROM recording_session WHERE trip_id = ? AND state != 'stopped' LIMIT 1",
      [tripId],
    );
    if (openSession.isNotEmpty) {
      throw const InvalidStateError('旅行仍有未关闭的记录会话,不能永久删除');
    }
    final job = jobs.enqueue(
        kind: jobKind,
        dedupeKey: 'm6_purge:$tripId',
        tripId: tripId,
        payload: jsonEncode({'tripId': tripId, 'requestId': ctx.requestId}));
    return JobRef(jobId: job.jobId, state: job.state.name);
  }

  PurgeResult execute(Job job) {
    final tripId = jsonMap(job.payload!)['tripId'] as String;
    final tripRows =
        adb.rows('SELECT deleted_at FROM trip WHERE id = ?', [tripId]);
    if (tripRows.isEmpty) {
      final result = PurgeResult(tripId, 0, const []);
      jobs.complete(job.jobId, resultJson: jsonEncode(result.toJson()));
      return result;
    }
    if (tripRows.first['deleted_at'] == null) {
      jobs.fail(job.jobId, '旅行不在回收站', maxAttempts: 1);
      throw const InvalidStateError('旅行不在回收站');
    }

    final stepIds = adb
        .rows('SELECT id FROM step WHERE trip_id = ?', [tripId])
        .map((r) => r['id'] as String)
        .toList();
    final mediaIds = <String>{
      ...adb.rows('SELECT id FROM media_asset WHERE trip_id = ?', [tripId]).map(
          (r) => r['id'] as String),
    };
    for (final stepId in stepIds) {
      mediaIds.addAll(adb.rows(
          'SELECT media_id FROM step_media WHERE step_id = ?',
          [stepId]).map((r) => r['media_id'] as String));
    }

    final retained = <String>[];
    final removable = <String>[];
    for (final mediaId in mediaIds) {
      final refs = dbInt(adb.rows('''
        SELECT COUNT(*) AS c FROM step_media sm
        JOIN step s ON s.id = sm.step_id
        WHERE sm.media_id = ? AND s.trip_id != ?
      ''', [mediaId, tripId]).first['c'])!;
      if (refs > 0) {
        retained.add(mediaId);
      } else {
        removable.add(mediaId);
      }
    }

    final files = <File>[];
    for (final mediaId in removable) {
      final rows = adb.rows(
          'SELECT relative_path FROM managed_media WHERE media_id = ?',
          [mediaId]);
      if (rows.isNotEmpty) {
        files.add(
            _managedFile(managedRoot, rows.first['relative_path'] as String));
      }
    }

    try {
      adb.transaction(() {
        // 修复:事务内再核一次未关闭会话,防止入队到执行之间状态变化;
        // 删除录制中的会话行会让原生采集器无法经 M1 协议停止。
        final openSession = adb.rows(
          "SELECT id FROM recording_session WHERE trip_id = ? AND state != 'stopped' LIMIT 1",
          [tripId],
        );
        if (openSession.isNotEmpty) {
          throw const InvalidStateError('旅行仍有未关闭的记录会话,已中止永久删除');
        }
        for (final stepId in stepIds) {
          adb.db.execute('DELETE FROM step_tag WHERE step_id = ?', [stepId]);
          adb.db.execute('DELETE FROM step_media WHERE step_id = ?', [stepId]);
          adb.db.execute(
              'DELETE FROM step_source_link WHERE step_id = ?', [stepId]);
        }
        adb.db.execute(
            'DELETE FROM suggestion_decision WHERE trip_id = ?', [tripId]);
        adb.db
            .execute('DELETE FROM step_suggestion WHERE trip_id = ?', [tripId]);
        adb.db.execute('DELETE FROM step WHERE trip_id = ?', [tripId]);
        adb.db.execute(
            'DELETE FROM recap_definition WHERE trip_id = ?', [tripId]);
        adb.db.execute('DELETE FROM export_record WHERE trip_id = ?', [tripId]);

        for (final mediaId in removable) {
          adb.db.execute(
              'DELETE FROM match_decision WHERE media_id = ?', [mediaId]);
          adb.db.execute(
              'DELETE FROM match_candidate WHERE media_id = ?', [mediaId]);
          adb.db.execute(
              'DELETE FROM managed_media WHERE media_id = ?', [mediaId]);
          adb.db.execute('DELETE FROM media_asset WHERE id = ?', [mediaId]);
        }
        for (final mediaId in retained) {
          adb.db.execute(
              'UPDATE media_asset SET trip_id = NULL, updated_at = ? WHERE id = ? AND trip_id = ?',
              [now(), mediaId, tripId]);
          adb.db.execute(
              'DELETE FROM match_candidate WHERE media_id = ?', [mediaId]);
          adb.db.execute(
              'DELETE FROM match_decision WHERE media_id = ?', [mediaId]);
        }

        final runIds = adb
            .rows('SELECT id FROM analysis_run WHERE trip_id = ?', [tripId])
            .map((r) => r['id'] as String)
            .toList();
        for (final runId in runIds) {
          adb.db.execute('DELETE FROM stay WHERE analysis_run_id = ?', [runId]);
          adb.db.execute(
              'DELETE FROM segment WHERE analysis_run_id = ?', [runId]);
          adb.db.execute(
              'DELETE FROM track_issue WHERE analysis_run_id = ?', [runId]);
        }
        adb.db.execute(
            'DELETE FROM current_analysis WHERE trip_id = ?', [tripId]);
        adb.db.execute('DELETE FROM analysis_run WHERE trip_id = ?', [tripId]);
        adb.db.execute(
            'DELETE FROM track_correction WHERE trip_id = ?', [tripId]);
        adb.db.execute('DELETE FROM pending_range WHERE trip_id = ?', [tripId]);

        adb.db.execute('DELETE FROM recording_gap WHERE trip_id = ?', [tripId]);
        adb.db
            .execute('DELETE FROM raw_track_point WHERE trip_id = ?', [tripId]);
        adb.db.execute(
            'DELETE FROM recording_session WHERE trip_id = ?', [tripId]);
        adb.db.execute('DELETE FROM import_source WHERE trip_id = ?', [tripId]);
        adb.db.execute(
            'DELETE FROM track_ingest_watermark WHERE trip_id = ?', [tripId]);
        adb.db.execute('DELETE FROM job WHERE trip_id = ? AND job_id != ?',
            [tripId, job.jobId]);
        adb.db.execute('DELETE FROM trip WHERE id = ?', [tripId]);
      });

      var removedFiles = 0;
      for (final file in files) {
        if (file.existsSync()) {
          file.deleteSync();
          removedFiles++;
        }
      }
      for (final mediaId in removable) {
        final thumbs =
            Directory('${managedRoot.path}${Platform.pathSeparator}thumbs');
        if (thumbs.existsSync()) {
          for (final file in thumbs
              .listSync()
              .whereType<File>()
              .where((f) => _baseName(f.path).startsWith('$mediaId.'))) {
            file.deleteSync();
          }
        }
      }
      final result = PurgeResult(
          tripId, removedFiles, List.unmodifiable(retained..sort()));
      jobs.complete(job.jobId, resultJson: jsonEncode(result.toJson()));
      return result;
    } catch (e) {
      jobs.fail(job.jobId, e.toString(), maxAttempts: 1);
      rethrow;
    }
  }
}

File _managedFile(Directory root, String relativePath) {
  final normalized = relativePath.replaceAll('\\', '/');
  final parts = normalized.split('/');
  if (normalized.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(normalized) ||
      parts.any((p) => p.isEmpty || p == '.' || p == '..')) {
    throw InvalidInput('非法媒体路径: $relativePath');
  }
  final file = File([root.absolute.path, ...parts].join(Platform.pathSeparator))
      .absolute;
  final prefix = '${root.absolute.path}${Platform.pathSeparator}'.toLowerCase();
  if (!file.path.toLowerCase().startsWith(prefix)) {
    throw InvalidInput('媒体路径越界: $relativePath');
  }
  return file;
}

String _baseName(String path) =>
    path.split(RegExp(r'[/\\]')).where((e) => e.isNotEmpty).last;
