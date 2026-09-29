/// TrackIngest / TrackQuery(M1 文档 §4):批量接收原始位置与分页读取。
///
/// appendBatch:先去重入库(session_id+source_key 唯一)、按 ingest_seq 全局
/// 递增(事务内取 MAX+1)、更新 track_ingest_watermark,事务提交成功后才
/// 返回确认(ack),随后发布 TrackBatchCommitted。重复批次幂等返回相同 ack。
library;

import 'dart:convert';

import 'package:td_core/td_core.dart';

import 'dedupe.dart';
import 'models.dart';

/// 一个原始观测:采集时间、来源坐标(未知用 NULL)、精度/速度/海拔、
/// 定位来源与原生点标识(去重键)。
class TrackObservation {
  final int capturedAtUtc;
  final double? lat;
  final double? lng;

  /// 来源坐标系,默认 'WGS84';非 WGS84 仅保留来源坐标,不做擅自转换。
  final String sourceCrs;
  final double? accuracy;
  final double? speed;
  final double? altitude;
  final String? provider;
  final String sourceKey;

  const TrackObservation({
    required this.capturedAtUtc,
    this.lat,
    this.lng,
    this.sourceCrs = 'WGS84',
    this.accuracy,
    this.speed,
    this.altitude,
    this.provider,
    required this.sourceKey,
  });

  Map<String, Object?> toJson() {
    // 非有限 double(NaN/±Infinity)无法 JSON 编码:编码为哨兵字符串。
    // 注意不能转 null——null 与 NaN 必须可区分,否则同 batchId 下 NaN 批次
    // 与 null 批次算出同一幂等哈希,会错误复用对方的缓存结果
    // (completedResult 的"同一 requestId 复用于不同输入"守卫被绕过)。
    // 本方法仅用于幂等哈希计算;校验仍看对象上的原始 double 值。
    Object? finiteOrSentinel(double? v) {
      if (v == null) return null;
      if (v.isNaN) return 'NaN';
      if (v == double.infinity) return 'Infinity';
      if (v == double.negativeInfinity) return '-Infinity';
      return v;
    }
    return {
      'capturedAtUtc': capturedAtUtc,
      'lat': finiteOrSentinel(lat),
      'lng': finiteOrSentinel(lng),
      'sourceCrs': sourceCrs,
      'accuracy': finiteOrSentinel(accuracy),
      'speed': finiteOrSentinel(speed),
      'altitude': finiteOrSentinel(altitude),
      'provider': provider,
      'sourceKey': sourceKey,
    };
  }
}

class TrackIngest {
  final AppDatabase adb;
  final EventBus bus;
  final NowMs now;
  final DedupeStore dedupe;

  TrackIngest({
    required this.adb,
    required this.bus,
    required this.now,
    required this.dedupe,
  });

  /// appendBatch(sessionToken, observations, sourceBatchId) -> IngestAck。
  /// 以 sourceBatchId 为幂等键:重复提交相同批次返回相同 ack,不重复插入。
  Future<IngestAck> appendBatch(
      String sessionToken, List<TrackObservation> observations, String sourceBatchId) async {
    if (sourceBatchId.trim().isEmpty) {
      throw const InvalidInput('sourceBatchId 不能为空');
    }
    final dedupeKey = 'batch|$sessionToken|$sourceBatchId';
    final inputHash = stableHash(jsonEncode({
      'op': 'track.appendBatch',
      'sessionToken': sessionToken,
      'sourceBatchId': sourceBatchId,
      'observations': [for (final o in observations) o.toJson()],
    }));
    final done = dedupe.completedResult(dedupeKey, inputHash);
    if (done != null) {
      return IngestAck.fromJson(jsonDecode(done) as Map<String, Object?>);
    }

    final sessionRows = adb.rows(
      'SELECT * FROM recording_session WHERE native_session_token = ?',
      [sessionToken],
    );
    if (sessionRows.isEmpty) {
      return IngestAck(
        sourceBatchId: sourceBatchId,
        batchError: 'unknown_session',
        accepted: 0,
        duplicates: 0,
        rejected: const [],
        tripWatermark: 0,
      );
    }
    final session = sessionRows.first;
    final sessionId = session['id'] as String;
    final tripId = session['trip_id'] as String;
    if (session['state'] as String == 'stopped') {
      return IngestAck(
        sourceBatchId: sourceBatchId,
        sessionId: sessionId,
        tripId: tripId,
        batchError: 'session_closed',
        accepted: 0,
        duplicates: 0,
        rejected: const [],
        tripWatermark: _watermark(tripId),
      );
    }

    // 单点校验:非法点拒收并说明原因,不拖垮整批。
    final valid = <TrackObservation>[];
    final rejected = <IngestRejection>[];
    final seenKeys = <String>{};
    for (final o in observations) {
      final reason = _validate(o);
      if (reason != null) {
        rejected.add(IngestRejection(o.sourceKey, reason));
      } else if (!seenKeys.add(o.sourceKey)) {
        rejected.add(IngestRejection(o.sourceKey, 'duplicate_in_batch'));
      } else {
        valid.add(o);
      }
    }

    final ack = adb.transaction(() {
      dedupe.begin(dedupeKey, inputHash);
      // 批内去重:已有 (session_id, source_key) 视为重复点。
      final existingKeys = <String>{};
      const chunkSize = 400;
      for (var i = 0; i < valid.length; i += chunkSize) {
        final chunk = valid.sublist(i, i + chunkSize > valid.length ? valid.length : i + chunkSize);
        if (chunk.isEmpty) continue;
        final marks = List.filled(chunk.length, '?').join(',');
        for (final r in adb.rows(
          'SELECT source_key FROM raw_track_point WHERE session_id = ? AND source_key IN ($marks)',
          [sessionId, ...chunk.map((o) => o.sourceKey)],
        )) {
          existingKeys.add(r['source_key'] as String);
        }
      }

      var seq = adb.rows(
        'SELECT COALESCE(MAX(ingest_seq), 0) AS m FROM raw_track_point',
      ).first['m'] as int;
      final receivedAt = now();
      final sorted = [...valid]..sort((a, b) {
          final byTime = a.capturedAtUtc.compareTo(b.capturedAtUtc);
          return byTime != 0 ? byTime : a.sourceKey.compareTo(b.sourceKey);
        });
      var accepted = 0;
      var duplicates = 0;
      int? persistedThrough;
      for (final o in sorted) {
        if (existingKeys.contains(o.sourceKey)) {
          duplicates++;
          continue;
        }
        seq++;
        accepted++;
        persistedThrough = seq;
        final isWgs84 = o.sourceCrs == 'WGS84';
        adb.db.execute('''
          INSERT INTO raw_track_point (id, trip_id, session_id, ingest_seq,
              captured_at_utc, received_at_utc, source_lat, source_lng, source_crs,
              lat, lng, normalization_version, accuracy, speed, altitude,
              provider, source_key, created_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ''', [
          newId('pt'), tripId, sessionId, seq, o.capturedAtUtc, receivedAt,
          o.lat, o.lng, o.sourceCrs,
          isWgs84 ? o.lat : null, isWgs84 ? o.lng : null,
          isWgs84 ? 'wgs84:identity' : null,
          o.accuracy, o.speed, o.altitude, o.provider, o.sourceKey, receivedAt,
        ]);
      }
      if (accepted > 0) {
        adb.db.execute('''
          INSERT INTO track_ingest_watermark (trip_id, last_ingest_seq, updated_at)
          VALUES (?, ?, ?)
          ON CONFLICT(trip_id) DO UPDATE SET
            last_ingest_seq = MAX(track_ingest_watermark.last_ingest_seq, excluded.last_ingest_seq),
            updated_at = excluded.updated_at
        ''', [tripId, seq, receivedAt]);
      }
      final ack = IngestAck(
        sourceBatchId: sourceBatchId,
        sessionId: sessionId,
        tripId: tripId,
        accepted: accepted,
        duplicates: duplicates,
        rejected: rejected,
        persistedThroughIngestSeq: persistedThrough,
        tripWatermark: _watermark(tripId),
      );
      dedupe.complete(dedupeKey, jsonEncode(ack.toJson()));
      return ack;
    });

    if (ack.accepted > 0) {
      bus.emit(AppEvent.trackBatchCommitted,
          tripId: tripId,
          entityId: sessionId,
          revision: _tripRevision(tripId),
          payload: {
            'sessionId': sessionId,
            'sourceBatchId': sourceBatchId,
            'accepted': ack.accepted,
            'duplicates': ack.duplicates,
            'watermarkIngestSeq': ack.tripWatermark,
          });
    }
    return ack;
  }

  String? _validate(TrackObservation o) {
    if (o.sourceKey.trim().isEmpty) return 'missing_source_key';
    if (o.capturedAtUtc <= 0) return 'invalid_captured_at';
    // NaN 与 ±Infinity 不满足任何区间比较,必须显式判 isFinite,
    // 否则会穿过范围检查被当成合法点入库。
    if (o.lat != null && (!o.lat!.isFinite || o.lat! < -90 || o.lat! > 90)) {
      return 'invalid_lat';
    }
    if (o.lng != null &&
        (!o.lng!.isFinite || o.lng! < -180 || o.lng! > 180)) {
      return 'invalid_lng';
    }
    if (o.accuracy != null && (!o.accuracy!.isFinite || o.accuracy! < 0)) {
      return 'invalid_accuracy';
    }
    if (o.speed != null && (!o.speed!.isFinite || o.speed! < 0)) {
      return 'invalid_speed';
    }
    return null;
  }

  int _watermark(String tripId) {
    final rows = adb.rows(
      'SELECT last_ingest_seq FROM track_ingest_watermark WHERE trip_id = ?',
      [tripId],
    );
    return rows.isEmpty ? 0 : rows.first['last_ingest_seq'] as int;
  }

  int _tripRevision(String tripId) =>
      (adb.rows('SELECT revision FROM trip WHERE id = ?', [tripId])
                  .firstOrNull?['revision'] as int?) ??
      0;
}

class TrackQuery {
  final AppDatabase adb;

  TrackQuery(this.adb);

  /// readRange(tripId, range, cursor, limit) -> `Page<RawTrackPoint>`。
  /// 时间范围按 captured_at 过滤;支持按 captured_at 或 ingest_seq 的
  /// 稳定 keyset 分页(CursorCodec 编码游标),翻页无重无漏。
  Page<RawTrackPoint> readRange(String tripId, TrackRange range, String? cursor,
      {int limit = 200}) {
    final tripRows = adb.rows('SELECT revision FROM trip WHERE id = ?', [tripId]);
    if (tripRows.isEmpty) throw InvalidInput('旅行不存在', {'tripId': tripId});
    final tripRevision = tripRows.first['revision'] as int;
    final effLimit = limit < 1 ? 1 : (limit > 1000 ? 1000 : limit);
    Map<String, Object?>? cur;
    if (cursor != null) {
      try {
        cur = CursorCodec.decode(cursor);
      } on FormatException {
        throw const InvalidInput('游标不合法');
      }
    }

    final where = <String>['trip_id = ?'];
    final params = <Object?>[tripId];
    if (range.startUtc != null) {
      where.add('captured_at_utc >= ?');
      params.add(range.startUtc);
    }
    if (range.endUtc != null) {
      where.add('captured_at_utc <= ?');
      params.add(range.endUtc);
    }
    String sql;
    if (range.orderBy == TrackRangeOrder.ingestSeq) {
      if (cur != null) {
        if (cur['o'] != 's') throw const InvalidInput('游标与排序方式不匹配');
        where.add('ingest_seq > ?');
        params.add(cur['s'] as int);
      }
      sql = 'SELECT * FROM raw_track_point WHERE ${where.join(' AND ')} '
          'ORDER BY ingest_seq ASC LIMIT ${effLimit + 1}';
    } else {
      if (cur != null) {
        if (cur['o'] != 'c') throw const InvalidInput('游标与排序方式不匹配');
        where.add('(captured_at_utc > ? OR (captured_at_utc = ? AND id > ?))');
        params
          ..add(cur['t'] as int)
          ..add(cur['t'] as int)
          ..add(cur['i'] as String);
      }
      sql = 'SELECT * FROM raw_track_point WHERE ${where.join(' AND ')} '
          'ORDER BY captured_at_utc ASC, id ASC LIMIT ${effLimit + 1}';
    }
    final rows = adb.rows(sql, params);
    final hasMore = rows.length > effLimit;
    final pageRows = hasMore ? rows.sublist(0, effLimit) : rows;
    final items = pageRows.map(RawTrackPoint.fromRow).toList();
    String? nextCursor;
    if (hasMore && items.isNotEmpty) {
      final last = items.last;
      nextCursor = range.orderBy == TrackRangeOrder.ingestSeq
          ? CursorCodec.encode({'o': 's', 's': last.ingestSeq})
          : CursorCodec.encode({'o': 'c', 't': last.capturedAtUtc, 'i': last.id});
    }
    return Page(items, nextCursor: nextCursor, revision: tripRevision);
  }

  /// readNew(afterIngestSeq, limit) -> PointBatch:全局增量喂给下游(如 M2)。
  PointBatch readNew(int afterIngestSeq, {int limit = 500}) {
    final effLimit = limit < 1 ? 1 : (limit > 1000 ? 1000 : limit);
    final rows = adb.rows(
      'SELECT * FROM raw_track_point WHERE ingest_seq > ? ORDER BY ingest_seq ASC LIMIT ${effLimit + 1}',
      [afterIngestSeq],
    );
    final hasMore = rows.length > effLimit;
    final pageRows = hasMore ? rows.sublist(0, effLimit) : rows;
    final items = pageRows.map(RawTrackPoint.fromRow).toList();
    return PointBatch(
      points: items,
      hasMore: hasMore,
      maxIngestSeq:
          items.isEmpty ? afterIngestSeq : items.last.ingestSeq,
    );
  }
}
