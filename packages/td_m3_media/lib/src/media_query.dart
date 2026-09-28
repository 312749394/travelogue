/// MediaQuery(M3 §4):媒体列表查询,keyset 分页(CursorCodec 游标),无重无漏。
library;

import 'package:td_core/td_core.dart';

import 'db_util.dart';
import 'models.dart';

class MediaQuery {
  final AppDatabase adb;

  const MediaQuery(this.adb);

  static const _sortKeyExpr =
      'COALESCE(a.normalized_time_utc, a.original_time_utc, a.created_at)';

  Page<MediaSummary> list(MediaFilter filter, {String? cursor, int limit = 50}) {
    if (limit <= 0) throw InvalidInput('limit 必须为正整数');

    Map<String, Object?>? cur;
    if (cursor != null) {
      try {
        cur = CursorCodec.decode(cursor);
      } on FormatException {
        throw const InvalidInput('游标不合法');
      } on ArgumentError {
        throw const InvalidInput('游标不合法');
      }
      if (dbInt(cur['k']) == null || cur['id'] is! String) {
        throw const InvalidInput('游标不合法');
      }
    }

    final where = <String>['1=1'];
    final params = <Object?>[];
    if (filter.tripId != null) {
      where.add('a.trip_id = ?');
      params.add(filter.tripId);
    }
    if (filter.availability != null) {
      where.add('a.availability = ?');
      params.add(filter.availability!.name);
    }
    if (filter.type != null) {
      where.add('a.type = ?');
      params.add(filter.type!.name);
    }
    if (filter.timeFromUtc != null) {
      where.add('$_sortKeyExpr >= ?');
      params.add(filter.timeFromUtc);
    }
    if (filter.timeToUtc != null) {
      where.add('$_sortKeyExpr <= ?');
      params.add(filter.timeToUtc);
    }
    if (cur != null) {
      final k = dbInt(cur['k'])!;
      final id = cur['id'] as String;
      where.add('($_sortKeyExpr > ? OR ($_sortKeyExpr = ? AND a.id > ?))');
      params.addAll([k, k, id]);
    }

    final sql = 'SELECT a.*, $_sortKeyExpr AS sort_key, '
        'm.copy_state AS copy_state, m.relative_path AS managed_rel_path '
        'FROM media_asset a LEFT JOIN managed_media m ON m.media_id = a.id '
        'WHERE ${where.join(' AND ')} '
        'ORDER BY $_sortKeyExpr ASC, a.id ASC LIMIT ?';
    final rows = adb.rows(sql, [...params, limit + 1]);

    final hasMore = rows.length > limit;
    final items = rows.take(limit).map(MediaSummary.fromRow).toList();
    String? nextCursor;
    if (hasMore) {
      final last = rows[limit - 1];
      nextCursor = CursorCodec
          .encode({'k': dbInt(last['sort_key']), 'id': last['id']});
    }
    final revisionRows =
        adb.rows('SELECT COALESCE(MAX(updated_at), 0) AS v FROM media_asset');
    return Page<MediaSummary>(
      items,
      nextCursor: nextCursor,
      revision: dbInt(revisionRows.first['v'])!,
    );
  }
}
