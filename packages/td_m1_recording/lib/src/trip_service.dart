/// TripCommands / TripQuery(M1 文档 §4):旅行创建、编辑、重开、回收站,
/// 以及详情与分页列表(软删除过滤;进行中置顶由调用方处理)。
library;

import 'dart:convert';

import 'package:td_core/td_core.dart';

import 'dedupe.dart';
import 'models.dart';

class TripCommands {
  final AppDatabase adb;
  final NowMs now;
  final DedupeStore dedupe;

  /// trash 后发布 TripTrashed(删除流程经本公开接口提交;架构总览 §5.3)。
  final void Function(String tripId)? onTripTrashed;

  TripCommands({
    required this.adb,
    required this.now,
    required this.dedupe,
    this.onTripTrashed,
  });

  /// create(input, ctx) -> Trip。
  /// 必填 title;计划开始时间在未来 → phase=draft,否则 active。
  Future<CommandResult<Trip>> create(TripCreateInput input, CommandContext ctx) async {
    final title = input.title.trim();
    if (title.isEmpty) {
      throw const InvalidInput('旅行标题不能为空');
    }
    if (input.plannedStartUtc != null &&
        input.plannedEndUtc != null &&
        input.plannedEndUtc! < input.plannedStartUtc!) {
      throw const InvalidInput('计划结束时间不能早于开始时间');
    }
    final inputHash = stableHash(jsonEncode({
      'op': 'trip.create',
      'title': title,
      'plannedStartUtc': input.plannedStartUtc,
      'plannedEndUtc': input.plannedEndUtc,
      'notes': input.notes,
      'coverMediaId': input.coverMediaId,
      'fallbackTimeZone': input.fallbackTimeZone,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      final trip = Trip.fromJson(jsonDecode(done) as Map<String, Object?>);
      return CommandResult(trip, revision: trip.revision);
    }

    final ts = now();
    final phase =
        (input.plannedStartUtc != null && input.plannedStartUtc! > ts)
            ? 'draft'
            : 'active';
    final trip = Trip(
      id: newId('trip'),
      title: title,
      phase: phase,
      plannedStartUtc: input.plannedStartUtc,
      plannedEndUtc: input.plannedEndUtc,
      fallbackTimeZone: input.fallbackTimeZone,
      coverMediaId: input.coverMediaId,
      notes: input.notes,
      revision: 1,
      createdAt: ts,
      updatedAt: ts,
    );
    final stored = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      adb.db.execute('''
        INSERT INTO trip (id, title, phase, planned_start_utc, planned_end_utc,
                          actual_start_utc, actual_end_utc, fallback_time_zone,
                          cover_media_id, notes, revision, deleted_at, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, NULL, NULL, ?, ?, ?, 1, NULL, ?, ?)
      ''', [
        trip.id, trip.title, trip.phase, trip.plannedStartUtc, trip.plannedEndUtc,
        trip.fallbackTimeZone, trip.coverMediaId, trip.notes, trip.createdAt, trip.updatedAt,
      ]);
      final row = _tripRow(trip.id)!;
      dedupe.complete(ctx.requestId, jsonEncode(Trip.fromRow(row).toJson()));
      return Trip.fromRow(row);
    });
    return CommandResult(stored, revision: stored.revision);
  }

  /// update(tripId, patch, ctx) -> Trip。携带 expectedRevision 时乐观并发校验。
  Future<CommandResult<Trip>> update(
      String tripId, TripPatch patch, CommandContext ctx) async {
    final inputHash = stableHash(jsonEncode({
      'op': 'trip.update',
      'tripId': tripId,
      'title': patch.title?.trim(),
      'plannedStartUtc': patch.plannedStartUtc,
      'plannedEndUtc': patch.plannedEndUtc,
      'notes': patch.notes,
      'coverMediaId': patch.coverMediaId,
      'fallbackTimeZone': patch.fallbackTimeZone,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      final trip = Trip.fromJson(jsonDecode(done) as Map<String, Object?>);
      return CommandResult(trip, revision: trip.revision);
    }
    final current = _requireTrip(tripId);
    _checkRevision(current, ctx);
    final title = patch.title?.trim();
    if (title != null && title.isEmpty) {
      throw const InvalidInput('旅行标题不能为空');
    }
    final plannedStart = patch.plannedStartUtc ?? current['planned_start_utc'] as int?;
    final plannedEnd = patch.plannedEndUtc ?? current['planned_end_utc'] as int?;
    if (plannedStart != null && plannedEnd != null && plannedEnd < plannedStart) {
      throw const InvalidInput('计划结束时间不能早于开始时间');
    }
    final trip = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      adb.db.execute('''
        UPDATE trip SET
          title = COALESCE(?, title),
          planned_start_utc = COALESCE(?, planned_start_utc),
          planned_end_utc = COALESCE(?, planned_end_utc),
          notes = COALESCE(?, notes),
          cover_media_id = COALESCE(?, cover_media_id),
          fallback_time_zone = COALESCE(?, fallback_time_zone),
          revision = revision + 1,
          updated_at = ?
        WHERE id = ?
      ''', [
        title, patch.plannedStartUtc, patch.plannedEndUtc, patch.notes,
        patch.coverMediaId, patch.fallbackTimeZone, now(), tripId,
      ]);
      final row = _tripRow(tripId)!;
      final t = Trip.fromRow(row);
      dedupe.complete(ctx.requestId, jsonEncode(t.toJson()));
      return t;
    });
    return CommandResult(trip, revision: trip.revision);
  }

  /// reopen(tripId, ctx) -> Trip:仅 finished → active,不隐式启动定位。
  Future<CommandResult<Trip>> reopen(String tripId, CommandContext ctx) async {
    final inputHash = stableHash(jsonEncode({'op': 'trip.reopen', 'tripId': tripId}));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      final trip = Trip.fromJson(jsonDecode(done) as Map<String, Object?>);
      return CommandResult(trip, revision: trip.revision);
    }
    final current = _requireTrip(tripId);
    _checkRevision(current, ctx);
    if (current['phase'] as String != 'finished') {
      throw InvalidStateError('只有已结束的旅行可以重新打开',
          {'tripId': tripId, 'phase': current['phase']});
    }
    final trip = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      adb.db.execute('''
        UPDATE trip SET phase = 'active', actual_end_utc = NULL,
                        revision = revision + 1, updated_at = ?
        WHERE id = ? AND phase = 'finished'
      ''', [now(), tripId]);
      final t = Trip.fromRow(_tripRow(tripId)!);
      dedupe.complete(ctx.requestId, jsonEncode(t.toJson()));
      return t;
    });
    return CommandResult(trip, revision: trip.revision);
  }

  /// 回收站:软删除(deleted_at)。purge 由删除流程结合 M6 协调,不在本接口。
  Future<CommandResult<void>> trash(String tripId, CommandContext ctx) async {
    final inputHash = stableHash(jsonEncode({'op': 'trip.trash', 'tripId': tripId}));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    final current = _requireTrip(tripId);
    _checkRevision(current, ctx);
    // 修复:未关闭会话的旅行不得进回收站——purge 会直接删除会话行,原生
    // 采集器将再也无法经 M1 协议停止(appendBatch 只会得到 unknown_session),
    // "全应用最多一个未关闭会话"的不变量也随之被破坏。
    final openSession = adb.rows(
      "SELECT id FROM recording_session WHERE trip_id = ? AND state != 'stopped' LIMIT 1",
      [tripId],
    );
    if (openSession.isNotEmpty) {
      throw const InvalidStateError('旅行仍在记录位置,请先结束记录再删除');
    }
    var changed = false;
    if (done == null) {
      changed = adb.transaction(() {
        dedupe.begin(ctx.requestId, inputHash);
        adb.db.execute(
          'UPDATE trip SET deleted_at = ?, revision = revision + 1, updated_at = ? WHERE id = ? AND deleted_at IS NULL',
          [now(), now(), tripId],
        );
        final rowChanged = adb.db.updatedRows > 0;
        dedupe.complete(ctx.requestId, jsonEncode({'trashed': true}));
        return rowChanged;
      });
    }
    if (done == null && changed) {
      onTripTrashed?.call(tripId);
    }
    return CommandResult(
      null,
      revision: _tripRow(tripId)!['revision'] as int,
      warnings: changed ? const [] : const ['already_trashed'],
    );
  }

  Future<CommandResult<Trip>> restore(String tripId, CommandContext ctx) async {
    final inputHash = stableHash(jsonEncode({'op': 'trip.restore', 'tripId': tripId}));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      final trip = Trip.fromJson(jsonDecode(done) as Map<String, Object?>);
      return CommandResult(trip, revision: trip.revision);
    }
    final current = _requireTrip(tripId);
    _checkRevision(current, ctx);
    final trip = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      adb.db.execute(
        'UPDATE trip SET deleted_at = NULL, revision = revision + 1, updated_at = ? WHERE id = ? AND deleted_at IS NOT NULL',
        [now(), tripId],
      );
      final t = Trip.fromRow(_tripRow(tripId)!);
      dedupe.complete(ctx.requestId, jsonEncode(t.toJson()));
      return t;
    });
    return CommandResult(trip, revision: trip.revision);
  }

  // ---- 内部工具 ----

  Map<String, Object?>? _tripRow(String tripId) {
    final rows = adb.rows('SELECT * FROM trip WHERE id = ?', [tripId]);
    return rows.isEmpty ? null : rows.first;
  }

  Map<String, Object?> _requireTrip(String tripId) {
    final row = _tripRow(tripId);
    if (row == null) throw InvalidInput('旅行不存在', {'tripId': tripId});
    return row;
  }

  void _checkRevision(Map<String, Object?> trip, CommandContext ctx) {
    final expected = ctx.expectedRevision;
    final current = trip['revision'] as int;
    if (expected != null && expected != current) {
      throw ConflictError(current);
    }
  }
}

class TripQuery {
  final AppDatabase adb;

  TripQuery(this.adb);

  /// get(tripId) -> TripDetail。软删除的旅行仍可按 ID 读取(回收站展示/恢复)。
  TripDetail get(String tripId) {
    final rows = adb.rows('SELECT * FROM trip WHERE id = ?', [tripId]);
    if (rows.isEmpty) throw InvalidInput('旅行不存在', {'tripId': tripId});
    final trip = Trip.fromRow(rows.first);
    final open = adb.rows(
      "SELECT * FROM recording_session WHERE trip_id = ? AND state != 'stopped' ORDER BY created_at DESC, id DESC LIMIT 1",
      [tripId],
    );
    final stats = adb.rows(
      'SELECT COUNT(*) AS c, MIN(captured_at_utc) AS first_t, MAX(captured_at_utc) AS last_t FROM raw_track_point WHERE trip_id = ?',
      [tripId],
    ).first;
    final openGaps = adb
        .rows(
            'SELECT * FROM recording_gap WHERE trip_id = ? AND end_utc IS NULL ORDER BY start_utc',
            [tripId])
        .map(RecordingGap.fromRow)
        .toList();
    return TripDetail(
      trip: trip,
      openSession: open.isEmpty ? null : RecordingSession.fromRow(open.first),
      rawPointCount: stats['c'] as int,
      firstPointAtUtc: stats['first_t'] as int?,
      lastPointAtUtc: stats['last_t'] as int?,
      openGaps: openGaps,
    );
  }

  /// list(filter, cursor, limit) -> `Page<TripSummary>`。
  /// 按 updated_at 倒序稳定分页;进行中置顶由调用方处理。
  Page<TripSummary> list({
    TripListFilter filter = const TripListFilter(),
    String? cursor,
    int limit = 50,
  }) {
    final effLimit = limit < 1 ? 1 : (limit > 200 ? 200 : limit);
    Map<String, Object?>? cur;
    if (cursor != null) {
      try {
        cur = CursorCodec.decode(cursor);
      } on FormatException {
        throw const InvalidInput('游标不合法');
      }
    }
    final where = <String>[];
    final params = <Object?>[];
    if (!filter.includeDeleted) where.add('deleted_at IS NULL');
    if (filter.phase != null) {
      where.add('phase = ?');
      params.add(filter.phase);
    }
    if (cur != null) {
      where.add('(updated_at < ? OR (updated_at = ? AND id < ?))');
      params..add(cur['u'])..add(cur['u'])..add(cur['i']);
    }
    final rows = adb.rows(
      'SELECT * FROM trip ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'} '
      'ORDER BY updated_at DESC, id DESC LIMIT ${effLimit + 1}',
      params,
    );
    final hasMore = rows.length > effLimit;
    final pageRows = hasMore ? rows.sublist(0, effLimit) : rows;
    final items = pageRows.map(Trip.fromRow).toList();

    // 未关闭会话状态投影(实际记录状态)。
    final recordingStates = <String, String>{};
    if (items.isNotEmpty) {
      final ids = items.map((t) => t.id).toList();
      final marks = List.filled(ids.length, '?').join(',');
      final openRows = adb.rows(
        "SELECT trip_id, state FROM recording_session WHERE state != 'stopped' AND trip_id IN ($marks) ORDER BY created_at DESC",
        ids,
      );
      for (final r in openRows) {
        recordingStates.putIfAbsent(r['trip_id'] as String, () => r['state'] as String);
      }
    }

    String? nextCursor;
    if (hasMore && items.isNotEmpty) {
      final last = items.last;
      nextCursor = CursorCodec.encode({'u': last.updatedAt, 'i': last.id});
    }
    return Page(
      [
        for (final t in items)
          TripSummary(
            id: t.id,
            title: t.title,
            phase: t.phase,
            plannedStartUtc: t.plannedStartUtc,
            plannedEndUtc: t.plannedEndUtc,
            actualStartUtc: t.actualStartUtc,
            actualEndUtc: t.actualEndUtc,
            coverMediaId: t.coverMediaId,
            fallbackTimeZone: t.fallbackTimeZone,
            revision: t.revision,
            deletedAt: t.deletedAt,
            updatedAt: t.updatedAt,
            recordingState: recordingStates[t.id],
          ),
      ],
      nextCursor: nextCursor,
      revision: items.isEmpty ? 0 : items.first.revision,
    );
  }
}
