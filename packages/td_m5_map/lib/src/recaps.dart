library;

import 'dart:convert';

import 'package:td_core/td_core.dart';

import 'db_util.dart';
import 'models.dart';

class Recaps {
  final AppDatabase adb;
  final NowMs now;
  Recaps(this.adb, {NowMs? clock}) : now = clock ?? systemNowMs;

  RecapDefinition create(
      String tripId, RecapOptions options, CommandContext ctx,
      {String? title, List<String>? stepOrder}) {
    _requireTrip(tripId);
    final order =
        stepOrder ?? _defaultOrder(tripId, options.includeHiddenSteps);
    _validateOrder(tripId, order);
    final inputHash = _hash(jsonEncode({
      'op': 'recap.create',
      'tripId': tripId,
      'title': title,
      'options': options.toJson(),
      'order': order
    }));
    final done = _completed(ctx.requestId, inputHash);
    if (done != null) return RecapDefinition.fromRow(jsonMap(done));
    final id = newId('recap');
    final ts = now();
    adb.transaction(() {
      _begin(ctx.requestId, inputHash);
      adb.db.execute('''
        INSERT INTO recap_definition (id, trip_id, title, options, step_order,
          revision, created_at, updated_at) VALUES (?, ?, ?, ?, ?, 1, ?, ?)
      ''', [
        id,
        tripId,
        title,
        jsonEncode(options.toJson()),
        jsonEncode(order),
        ts,
        ts
      ]);
      _finish(
          ctx.requestId,
          jsonEncode(adb.rows(
              'SELECT * FROM recap_definition WHERE id = ?', [id]).first));
    });
    return get(id);
  }

  RecapDefinition update(String recapId, RecapPatch patch, CommandContext ctx) {
    final current = get(recapId);
    final title = patch.title ?? current.title;
    final options = patch.options ?? current.options;
    final order = patch.stepOrder ?? current.stepOrder;
    _validateOrder(current.tripId, order);
    final inputHash = _hash(jsonEncode({
      'op': 'recap.update',
      'recapId': recapId,
      'title': title,
      'options': options.toJson(),
      'order': order
    }));
    final done = _completed(ctx.requestId, inputHash);
    if (done != null) return RecapDefinition.fromRow(jsonMap(done));
    if (ctx.expectedRevision != null &&
        ctx.expectedRevision != current.revision) {
      throw ConflictError(current.revision);
    }
    adb.transaction(() {
      _begin(ctx.requestId, inputHash);
      adb.db.execute('''
        UPDATE recap_definition SET title = ?, options = ?, step_order = ?,
          revision = revision + 1, updated_at = ? WHERE id = ?
      ''', [
        title,
        jsonEncode(options.toJson()),
        jsonEncode(order),
        now(),
        recapId
      ]);
      _finish(
          ctx.requestId,
          jsonEncode(adb.rows(
              'SELECT * FROM recap_definition WHERE id = ?', [recapId]).first));
    });
    return get(recapId);
  }

  RecapDefinition get(String id) {
    final rows = adb.rows('SELECT * FROM recap_definition WHERE id = ?', [id]);
    if (rows.isEmpty) throw InvalidInput('回顾定义不存在: $id');
    return RecapDefinition.fromRow(rows.first);
  }

  List<String> _defaultOrder(String tripId, bool includeHidden) => [
        for (final r in adb.rows(
            "SELECT id FROM step WHERE trip_id = ? AND status = 'confirmed' "
            "AND deleted_at IS NULL ${includeHidden ? '' : "AND visibility = 'visible'"} "
            'ORDER BY local_date, start_utc, id',
            [tripId]))
          r['id'] as String
      ];

  void _validateOrder(String tripId, List<String> order) {
    if (order.toSet().length != order.length) {
      throw const InvalidInput('stepOrder 不能包含重复足迹');
    }
    for (final id in order) {
      final rows = adb.rows(
          "SELECT id FROM step WHERE id = ? AND trip_id = ? AND status = 'confirmed' AND deleted_at IS NULL",
          [id, tripId]);
      if (rows.isEmpty) throw InvalidInput('stepOrder 包含无效足迹: $id');
    }
  }

  void _requireTrip(String tripId) {
    final rows = adb.rows('SELECT deleted_at FROM trip WHERE id = ?', [tripId]);
    if (rows.isEmpty || rows.first['deleted_at'] != null) {
      throw InvalidInput('旅行不存在或已删除: $tripId');
    }
  }

  String? _completed(String requestId, String hash) {
    final rows = adb.rows(
        'SELECT input_hash, result_json FROM m5_cmd_dedupe WHERE request_id = ?',
        [requestId]);
    if (rows.isEmpty) return null;
    if (rows.first['input_hash'] != hash) {
      throw InvalidInput('同一 requestId 被复用于不同输入');
    }
    return dbText(rows.first['result_json']);
  }

  void _begin(String requestId, String hash) => adb.db.execute(
      'INSERT OR IGNORE INTO m5_cmd_dedupe (request_id, input_hash, created_at) VALUES (?, ?, ?)',
      [requestId, hash, now()]);
  void _finish(String requestId, String result) => adb.db.execute(
      'UPDATE m5_cmd_dedupe SET result_json = ? WHERE request_id = ?',
      [result, requestId]);
}

String _hash(String value) {
  var h = 0xcbf29ce484222325;
  for (final b in utf8.encode(value)) {
    h ^= b;
    h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return h.toRadixString(16);
}
