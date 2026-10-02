/// TrackImport.importGpx(M1 文档 §2、§4):解析 GPX(trkpt lat/lon/ele/time),
/// 坐标默认 WGS84。有时间的点生成真实轨迹点(timeQuality=known);无时间的
/// 点只记入 import_source(timeQuality=none/partial),不冒充真实时间线记录。
/// 文件读取经 FileAdapter 注入;文件哈希去重(同旅行同哈希幂等返回)。
///
/// pending_range 表归 M2,本包不写:待分析区间放进任务结果 JSON 返回,
/// 由应用流程转交 M2。
library;

import 'dart:convert';

import 'package:td_core/td_core.dart';
import 'package:xml/xml.dart';

import 'adapters.dart';
import 'dedupe.dart';
import 'models.dart';

class TrackImport {
  final AppDatabase adb;
  final FileAdapter files;
  final JobQueue jobs;
  final NowMs now;
  final DedupeStore dedupe;

  TrackImport({
    required this.adb,
    required this.files,
    required this.jobs,
    required this.now,
    required this.dedupe,
  });

  /// importGpx(fileRef, options, ctx) -> JobRef。
  /// 校验与解析在事务外完成(文件 I/O 不进事务);格式错误抛 InvalidInput,
  /// 文件不可读抛 SourceUnavailable,均不产生副作用。通过校验后入队任务并
  /// 内联执行入库(纯 Dart 环境无独立 worker;大文件场景由应用壳异步驱动)。
  Future<JobRef> importGpx(
      String fileRef, GpxImportOptions options, CommandContext ctx) async {
    final inputHash = stableHash(jsonEncode({
      'op': 'track.importGpx',
      'fileRef': fileRef,
      'tripId': options.tripId,
      'coordinateSystem': options.coordinateSystem,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      final j = jsonDecode(done) as Map<String, Object?>;
      return JobRef(
        jobId: j['jobId'] as String,
        state: j['state'] as String,
        inputRevision: j['inputRevision'] as int?,
      );
    }

    final tripRows = adb.rows('SELECT * FROM trip WHERE id = ?', [options.tripId]);
    if (tripRows.isEmpty) {
      throw InvalidInput('旅行不存在', {'tripId': options.tripId});
    }
    final trip = tripRows.first;
    if (trip['deleted_at'] != null) {
      throw const InvalidStateError('旅行已删除,不能导入轨迹');
    }
    final expected = ctx.expectedRevision;
    final currentRevision = trip['revision'] as int;
    if (expected != null && expected != currentRevision) {
      throw ConflictError(currentRevision);
    }

    // 文件 I/O 在事务外。
    List<int> bytes;
    try {
      bytes = await files.readAsBytes(fileRef);
    } on AppException {
      rethrow;
    } catch (e) {
      throw SourceUnavailable('导入文件不可读', {'fileRef': fileRef});
    }
    final text = utf8.decode(bytes, allowMalformed: true);

    List<_GpxPoint> points;
    try {
      points = _parseGpx(text);
    } on XmlException catch (e) {
      throw InvalidInput('GPX 解析失败', {'detail': e.message});
    }

    final fileHash = stableHashBytes(bytes).toRadixString(16);
    final existing = adb.rows(
      'SELECT id FROM import_source WHERE trip_id = ? AND file_hash = ?',
      [options.tripId, fileHash],
    );
    if (existing.isNotEmpty) {
      // 同一文件重复导入:幂等返回已完成的导入,不产生第二份数据。
      // JobRef 指回首次导入的任务 ID(供 observeJob 查询)。
      final jobRow = adb.rows(
        'SELECT job_id FROM job WHERE dedupe_key = ? ORDER BY created_at DESC LIMIT 1',
        ['gpx_import|${options.tripId}|$fileHash'],
      );
      final ref = JobRef(
        jobId: jobRow.isEmpty
            ? existing.first['id'] as String
            : jobRow.first['job_id'] as String,
        state: 'succeeded',
        inputRevision: currentRevision,
      );
      // 修复:先打开幂等窗口再写结果;此前未 begin 直接 complete 是空操作,
      // 同 requestId 的重试会绕过已完成结果缓存。
      dedupe.begin(ctx.requestId, inputHash);
      dedupe.complete(ctx.requestId, jsonEncode({
        'jobId': ref.jobId,
        'state': ref.state,
        'inputRevision': ref.inputRevision,
      }));
      return ref;
    }

    final importId = newId('imp');
    final timed = points
        .where((p) => p.timeUtc != null && p.lat != null && p.lon != null)
        .toList()
      ..sort((a, b) {
        final byTime = a.timeUtc!.compareTo(b.timeUtc!);
        return byTime != 0 ? byTime : a.index.compareTo(b.index);
      });
    final untimedCount = points.length - timed.length;
    final timeQuality = timed.isEmpty
        ? 'none'
        : (untimedCount == 0 ? 'known' : 'partial');

    final job = jobs.enqueue(
      kind: 'gpx_import',
      dedupeKey: 'gpx_import|${options.tripId}|$fileHash',
      tripId: options.tripId,
      inputRevision: currentRevision,
      payload: jsonEncode({
        'fileRef': fileRef,
        'fileHash': fileHash,
        'coordinateSystem': options.coordinateSystem,
      }),
    );
    // 导入在本调用内同步执行,不经队列认领;先把任务转为 running,
    // 使 complete 的 running 守卫与 observeJob 的状态语义保持诚实。
    jobs.markRunning(job.jobId);

    final ts = now();
    final pendingRanges = <Map<String, Object?>>[];
    var watermark = 0;
    adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      // 导入批次以一条已结束的合成会话承载(raw_track_point.session_id 非空;
      // state=stopped 不占用"未关闭会话"所有权)。
      final sessionId = newId('sess');
      adb.db.execute('''
        INSERT INTO recording_session (id, trip_id, state, desired_state,
            native_session_token, operation_id, mode, started_at_utc,
            stopped_at_utc, last_persisted_seq, blocked_reason, created_at, updated_at)
        VALUES (?, ?, 'stopped', 'stopped', NULL, ?, 'gpx_import', ?, ?, NULL, NULL, ?, ?)
      ''', [sessionId, options.tripId, 'import|$importId', ts, ts, ts, ts]);

      var seq = adb.rows(
        'SELECT COALESCE(MAX(ingest_seq), 0) AS m FROM raw_track_point',
      ).first['m'] as int;
      final isWgs84 = options.coordinateSystem == 'WGS84';
      for (final p in timed) {
        seq++;
        adb.db.execute('''
          INSERT INTO raw_track_point (id, trip_id, session_id, ingest_seq,
              captured_at_utc, received_at_utc, source_lat, source_lng, source_crs,
              lat, lng, normalization_version, accuracy, speed, altitude,
              provider, source_key, created_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, NULL, ?, NULL, ?, ?)
        ''', [
          newId('pt'), options.tripId, sessionId, seq, p.timeUtc, ts,
          p.lat, p.lon, options.coordinateSystem,
          isWgs84 ? p.lat : null, isWgs84 ? p.lon : null,
          isWgs84 ? 'wgs84:identity' : null,
          p.ele, 'gpx|$importId|${p.index}', ts,
        ]);
      }
      if (timed.isNotEmpty) {
        watermark = seq;
        adb.db.execute('''
          INSERT INTO track_ingest_watermark (trip_id, last_ingest_seq, updated_at)
          VALUES (?, ?, ?)
          ON CONFLICT(trip_id) DO UPDATE SET
            last_ingest_seq = MAX(track_ingest_watermark.last_ingest_seq, excluded.last_ingest_seq),
            updated_at = excluded.updated_at
        ''', [options.tripId, seq, ts]);
        pendingRanges.add({
          'startUtc': timed.first.timeUtc,
          'endUtc': timed.last.timeUtc,
          'reason': 'import',
        });
      }

      adb.db.execute('''
        INSERT INTO import_source (id, trip_id, file_hash, format, imported_at_utc,
                                   time_quality, coordinate_system, point_count, created_at)
        VALUES (?, ?, ?, 'gpx', ?, ?, ?, ?, ?)
      ''', [
        importId, options.tripId, fileHash, ts, timeQuality,
        options.coordinateSystem, points.length, ts,
      ]);
    });

    final resultJson = jsonEncode({
      'importId': importId,
      'tripId': options.tripId,
      'timeQuality': timeQuality,
      'rawPointCount': timed.length,
      'untimedPointCount': untimedCount,
      'pointCount': points.length,
      'watermarkIngestSeq': watermark,
      // pending_range 归 M2:此处只返回信息,由应用流程转交 M2 建区间。
      'pendingRanges': pendingRanges,
    });
    jobs.complete(job.jobId, resultJson: resultJson);

    final ref = JobRef(
        jobId: job.jobId, state: 'succeeded', inputRevision: currentRevision);
    dedupe.complete(ctx.requestId, jsonEncode({
      'jobId': ref.jobId,
      'state': ref.state,
      'inputRevision': ref.inputRevision,
    }));
    return ref;
  }

  ImportSource? importById(String importId) {
    final rows = adb.rows('SELECT * FROM import_source WHERE id = ?', [importId]);
    return rows.isEmpty ? null : ImportSource.fromRow(rows.first);
  }
}

class _GpxPoint {
  final int index;
  final double? lat;
  final double? lon;
  final double? ele;
  final int? timeUtc;

  const _GpxPoint(this.index, this.lat, this.lon, this.ele, this.timeUtc);
}

List<_GpxPoint> _parseGpx(String text) {
  final doc = XmlDocument.parse(text);
  final result = <_GpxPoint>[];
  var i = 0;
  for (final el in doc.findAllElements('trkpt')) {
    final lat = double.tryParse(el.getAttribute('lat') ?? '');
    final lon = double.tryParse(el.getAttribute('lon') ?? '');
    final eleText = _childText(el, 'ele');
    final timeText = _childText(el, 'time');
    // 修复:海拔做有限性校验——Infinity 原样入库会污染 altitude,
    // 非有限值一律按缺失处理。
    final ele = eleText == null ? null : double.tryParse(eleText);
    result.add(_GpxPoint(
      i,
      (lat != null && lat >= -90 && lat <= 90) ? lat : null,
      (lon != null && lon >= -180 && lon <= 180) ? lon : null,
      (ele != null && ele.isFinite) ? ele : null,
      timeText == null ? null : _parseIsoUtc(timeText),
    ));
    i++;
  }
  return result;
}

String? _childText(XmlElement parent, String name) {
  final children = parent.findElements(name);
  if (children.isEmpty) return null;
  final text = children.first.innerText.trim();
  return text.isEmpty ? null : text;
}

/// ISO 8601 → UTC 毫秒。无时区标记的时间按 UTC 解释,不采用设备本地时区
/// (架构总览 §3.1:不擅自采用手机当前时区)。
int? _parseIsoUtc(String s) {
  final direct = DateTime.tryParse(s);
  if (direct == null) return null;
  if (direct.isUtc) return direct.millisecondsSinceEpoch;
  final hasOffset = RegExp(r'(?:Z|z|[+-]\d{2}:?\d{2})\s*$').hasMatch(s);
  if (hasOffset) return direct.toUtc().millisecondsSinceEpoch;
  final asUtc = DateTime.tryParse('${s}Z') ?? DateTime.tryParse('$s+00:00');
  return asUtc?.toUtc().millisecondsSinceEpoch;
}
