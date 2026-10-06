library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:td_core/td_core.dart';

import 'db_util.dart';
import 'models.dart';
import 'places.dart';
import 'recaps.dart';
import 'stats.dart';

class ExportFlow {
  static const jobKind = 'm5_export';

  final AppDatabase adb;
  final JobQueue jobs;
  final Recaps recaps;
  final TripStatsQuery stats;
  final Directory outputRoot;
  final NowMs now;

  ExportFlow(
      {required this.adb,
      required this.jobs,
      required this.recaps,
      required this.stats,
      required String outputRootPath,
      NowMs? clock})
      : outputRoot = Directory(outputRootPath),
        now = clock ?? systemNowMs {
    outputRoot.createSync(recursive: true);
  }

  ExportPreview preview(
      String recapId, ExportFormat format, ExportPrivacyPolicy privacyPolicy) {
    final recap = recaps.get(recapId);
    final includeEstimated = recap.options.includeEstimatedRoutes;
    return _makePreview(
        tripId: recap.tripId,
        recapId: recap.id,
        format: format,
        privacy: privacyPolicy,
        stepIds: recap.stepOrder,
        includeEstimated: includeEstimated,
        title: recap.title ?? _tripTitle(recap.tripId));
  }

  JobRef start(String previewId, CommandContext ctx) {
    // 修复:接受 previewed 与 generating——进程在 generating 阶段被杀时
    // 记录会停留 generating;活动任务由 dedupeKey 合并,终态任务重新入队,
    // 记录不再永久卡死。
    final rows = adb.rows(
        'SELECT * FROM export_record WHERE id = ? AND state IN (?, ?)',
        [previewId, 'previewed', 'generating']);
    if (rows.isEmpty) throw InvalidStateError('导出预览不存在或不能启动: $previewId');
    final tripId = rows.first['trip_id'] as String;
    adb.db.execute(
        "UPDATE export_record SET state = 'generating', revision = revision + 1, updated_at = ? WHERE id = ?",
        [now(), previewId]);
    final job = jobs.enqueue(
        kind: jobKind,
        dedupeKey: 'm5_export:$previewId',
        tripId: tripId,
        payload:
            jsonEncode({'previewId': previewId, 'requestId': ctx.requestId}));
    return JobRef(jobId: job.jobId, state: job.state.name);
  }

  ExportProgress execute(Job job) {
    final payload = jsonMap(job.payload!);
    final previewId = payload['previewId'] as String;
    final record =
        adb.rows('SELECT * FROM export_record WHERE id = ?', [previewId]);
    if (record.isEmpty) {
      jobs.fail(job.jobId, '导出记录缺失', maxAttempts: 1);
      return ExportProgress(
          previewId: previewId, state: 'failed', error: '导出记录缺失');
    }
    if (jobs.isCancelRequested(job.jobId)) {
      _cancelRecord(previewId);
      // 修复:执行器发现取消必须终结任务,否则永久停留在 running。
      jobs.terminateCancelled(job.jobId);
      return ExportProgress(previewId: previewId, state: 'cancelled');
    }
    final preview =
        ExportPreview.fromJson(jsonMap(record.first['preview_json'] as String));
    final ext = preview.format == ExportFormat.gpx ? 'gpx' : 'svg';
    final finalName = '${preview.tripId}_${preview.previewId}.$ext';
    final finalFile =
        File('${outputRoot.path}${Platform.pathSeparator}$finalName');
    final temp = File('${finalFile.path}.part');
    try {
      final content = preview.format == ExportFormat.gpx
          ? _renderGpx(preview)
          : _renderSvg(preview);
      temp.writeAsStringSync(content, flush: true);
      if (jobs.isCancelRequested(job.jobId)) {
        if (temp.existsSync()) temp.deleteSync();
        _cancelRecord(previewId);
        jobs.terminateCancelled(job.jobId);
        return ExportProgress(previewId: previewId, state: 'cancelled');
      }
      if (finalFile.existsSync()) finalFile.deleteSync();
      temp.renameSync(finalFile.path);
      adb.db.execute(
          "UPDATE export_record SET state = 'done', file_name = ?, revision = revision + 1, updated_at = ? WHERE id = ?",
          [finalFile.path, now(), previewId]);
      jobs.complete(job.jobId,
          resultJson: jsonEncode({'fileName': finalFile.path}));
      return ExportProgress(
          previewId: previewId, state: 'done', fileName: finalFile.path);
    } catch (e) {
      if (temp.existsSync()) temp.deleteSync();
      adb.db.execute(
          "UPDATE export_record SET state = 'failed', revision = revision + 1, updated_at = ? WHERE id = ?",
          [now(), previewId]);
      jobs.fail(job.jobId, e.toString(), maxAttempts: 1);
      return ExportProgress(
          previewId: previewId, state: 'failed', error: e.toString());
    }
  }

  void cancel(String jobId, CommandContext ctx) {
    final job = jobs.byId(jobId);
    if (job == null || job.kind != jobKind) {
      throw InvalidInput('导出任务不存在: $jobId');
    }
    jobs.requestCancel(jobId);
    final previewId = jsonMap(job.payload!)['previewId'] as String;
    if (jobs.byId(jobId)!.state == JobState.cancelled) _cancelRecord(previewId);
  }

  ExportPreview _makePreview(
      {required String tripId,
      required String? recapId,
      required ExportFormat format,
      required ExportPrivacyPolicy privacy,
      required List<String> stepIds,
      required bool includeEstimated,
      required String title,
      DateRange? dateRange}) {
    final current = adb.rows(
        'SELECT run_id FROM current_analysis WHERE trip_id = ?', [tripId]);
    final runId = current.isEmpty ? null : current.first['run_id'] as String;
    final routeParts = <List<Coordinate>>[];
    if (runId != null) {
      for (final row in adb.rows(
          'SELECT * FROM segment WHERE analysis_run_id = ? ORDER BY start_utc, id',
          [runId])) {
        if (!includeEstimated && dbInt(row['is_estimated']) == 1) continue;
        if (!(dateRange ?? const DateRange())
            .overlaps(dbInt(row['start_utc']), dbInt(row['end_utc']))) {
          continue;
        }
        final geometry = dbText(row['geometry']);
        if (geometry == null) continue;
        final points = [
          for (final p in jsonDecode(geometry) as List)
            Coordinate(
                ((p as List)[0] as num).toDouble(), (p[1] as num).toDouble())
        ];
        routeParts.addAll(_privacyParts(points, privacy.hiddenZones));
      }
    }
    final missing = <String>{};
    if (stepIds.isNotEmpty) {
      for (final id in stepIds) {
        for (final r in adb.rows('''
          SELECT sm.media_id, mm.copy_state FROM step_media sm
          LEFT JOIN managed_media mm ON mm.media_id = sm.media_id
          WHERE sm.step_id = ?
        ''', [id])) {
          if (r['copy_state'] != 'ready') missing.add(r['media_id'] as String);
        }
      }
    }
    final previewId = newId('exp');
    // 修复:预览时冻结足迹文本,生成期使用快照而非实时 step 内容,
    // 避免预览与生成之间的编辑混进成品却沿用旧内容版本号(M5 文档 §75)。
    final steps = <ExportStepSnapshot>[];
    for (final id in stepIds) {
      final rows = adb.rows(
          'SELECT title, body, place_name_snapshot FROM step WHERE id = ? AND deleted_at IS NULL',
          [id]);
      if (rows.isEmpty) continue;
      final r = rows.first;
      steps.add(ExportStepSnapshot(
          stepId: id,
          title: dbText(r['title']),
          body: dbText(r['body']),
          place: dbText(r['place_name_snapshot'])));
    }
    final value = ExportPreview(
        previewId: previewId,
        tripId: tripId,
        recapId: recapId,
        format: format,
        contentRevision: stats.get(tripId).revision,
        stepIds: List.unmodifiable(stepIds),
        steps: List.unmodifiable(steps),
        routeParts: routeParts,
        missingMediaIds: missing.toList()..sort(),
        privacy: privacy,
        title: title);
    final ts = now();
    adb.db.execute('''
      INSERT INTO export_record (id, trip_id, format, recap_id, preview_json,
        state, revision, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, 'previewed', 1, ?, ?)
    ''', [previewId, tripId, format.name, recapId, value.encode(), ts, ts]);
    return value;
  }

  List<List<Coordinate>> _privacyParts(
      List<Coordinate> points, List<PrivacyCircle> zones) {
    if (zones.isEmpty) return points.length >= 2 ? [points] : const [];
    final result = <List<Coordinate>>[];
    var current = <Coordinate>[];
    for (final point in points) {
      final hidden = zones
          .any((z) => geoDistanceMeters(point, z.center) <= z.radiusMeters);
      if (hidden) {
        if (current.length >= 2) result.add(current);
        current = <Coordinate>[];
      } else {
        current.add(point);
      }
    }
    if (current.length >= 2) result.add(current);
    return result;
  }

  String _renderGpx(ExportPreview p) {
    final b = StringBuffer('<?xml version="1.0" encoding="UTF-8"?>\n')
      ..writeln('<gpx version="1.1" creator="TravelDiary">')
      ..writeln('  <metadata><name>${_xml(p.title)}</name></metadata>')
      ..writeln('  <trk><name>${_xml(p.title)}</name>');
    for (final part in p.routeParts) {
      b.writeln('    <trkseg>');
      for (final point in part) {
        b.writeln('      <trkpt lat="${point.lat}" lon="${point.lng}"/>');
      }
      b.writeln('    </trkseg>');
    }
    b.writeln('  </trk>\n</gpx>');
    return b.toString();
  }

  String _renderSvg(ExportPreview p) {
    const width = 1080;
    final height = math.max(720, 280 + p.stepIds.length * 120);
    final b = StringBuffer()
      ..writeln(
          '<svg xmlns="http://www.w3.org/2000/svg" width="$width" height="$height">')
      ..writeln('<rect width="100%" height="100%" fill="#f7f4ed"/>')
      ..writeln(
          '<text x="64" y="100" font-size="48" fill="#17201b">${_xml(p.title)}</text>')
      ..writeln(
          '<text x="64" y="150" font-size="22" fill="#59635d">内容版本 ${_xml(p.contentRevision)}</text>');
    var y = 230;
    for (final s in p.steps) {
      // 修复:使用预览时冻结的足迹文本快照,不再读实时 step——生成期间
      // 的编辑不得混进成品却沿用旧内容版本号(M5 文档 §75)。
      final title = s.title ?? s.place ?? '未命名足迹';
      b.writeln(
          '<text x="64" y="$y" font-size="30" fill="#1f6b43">${_xml(title)}</text>');
      final body = (s.body ?? '').replaceAll(RegExp(r'\s+'), ' ');
      if (body.isNotEmpty) {
        b.writeln(
            '<text x="64" y="${y + 38}" font-size="20" fill="#333">${_xml(body.length > 70 ? '${body.substring(0, 70)}…' : body)}</text>');
      }
      y += 120;
    }
    if (p.missingMediaIds.isNotEmpty) {
      b.writeln(
          '<text x="64" y="${height - 50}" font-size="18" fill="#9a6415">缺失媒体 ${p.missingMediaIds.length} 项</text>');
    }
    b.writeln('</svg>');
    return b.toString();
  }

  void _cancelRecord(String previewId) => adb.db.execute(
      "UPDATE export_record SET state = 'cancelled', revision = revision + 1, updated_at = ? WHERE id = ?",
      [now(), previewId]);

  String _tripTitle(String tripId) =>
      adb.rows('SELECT title FROM trip WHERE id = ?', [tripId]).first['title']
          as String;
}

class TrackExport {
  final ExportFlow flow;
  TrackExport(this.flow);

  ExportPreview preview(String tripId, TrackExportScope scope,
          ExportPrivacyPolicy privacyPolicy) =>
      flow._makePreview(
          tripId: tripId,
          recapId: null,
          format: ExportFormat.gpx,
          privacy: privacyPolicy,
          stepIds: const [],
          includeEstimated: scope.includeEstimated,
          title: flow._tripTitle(tripId),
          dateRange: scope.dateRange);
}

class ExportQuery {
  final AppDatabase adb;
  final JobQueue jobs;
  const ExportQuery(this.adb, this.jobs);

  ExportProgress observe(String jobId) {
    final job = jobs.byId(jobId);
    if (job == null || job.kind != ExportFlow.jobKind) {
      throw InvalidInput('导出任务不存在: $jobId');
    }
    final previewId = jsonMap(job.payload!)['previewId'] as String;
    final record = adb.rows(
        'SELECT state, file_name FROM export_record WHERE id = ?', [previewId]);
    return ExportProgress(
        previewId: previewId,
        state:
            record.isEmpty ? job.state.name : record.first['state'] as String,
        fileName: record.isEmpty ? null : dbText(record.first['file_name']),
        error: job.lastError);
  }
}

String _xml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
