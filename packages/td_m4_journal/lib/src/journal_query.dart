/// JournalQuery(M4 §4):timeline 与 getStep。
///
/// timeline:按 local_date 分组、start_utc 排序;无精确时间的足迹进入
/// 当天「时间未定」分组(排在同日有时间的足迹之后);草稿默认不进正式
/// 时间线(includeDrafts 参数);隐藏足迹默认不出现(includeHidden 参数)。
/// keyset 游标分页无重无漏。
library;

import 'package:td_core/td_core.dart';

import 'journal_store.dart';
import 'models.dart';

class JournalQuery {
  final AppDatabase adb;
  final JournalStore store;

  JournalQuery({required this.adb, required this.store});

  /// timeline(tripId, dateRange?, cursor, limit,
  /// includeDrafts=false, includeHidden=false) -> `Page<TimelineItem>`。
  Page<TimelineItem> timeline(
    String tripId, {
    LocalDateRange? dateRange,
    String? cursor,
    int limit = 50,
    bool includeDrafts = false,
    bool includeHidden = false,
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

    final where = <String>[
      's.trip_id = ?',
      's.deleted_at IS NULL',
      includeDrafts ? '1 = 1' : "s.status != 'draft'",
      includeHidden ? '1 = 1' : "s.visibility = 'visible'",
    ];
    final params = <Object?>[tripId];
    if (dateRange != null) {
      if (!isValidLocalDate(dateRange.start) ||
          !isValidLocalDate(dateRange.end) ||
          dateRange.end.compareTo(dateRange.start) < 0) {
        throw const InvalidInput('日期范围不合法');
      }
      where
        ..add('s.local_date >= ?')
        ..add('s.local_date <= ?');
      params
        ..add(dateRange.start)
        ..add(dateRange.end);
    }
    if (cur != null) {
      if (cur['o'] != 'tl') throw const InvalidInput('游标与查询不匹配');
      // 排序键 (local_date, 是否无时间, COALESCE(start_utc,0), id) 的
      // keyset 展开:同日有时间的在前,「时间未定」在后。
      final c = cur['c'] as String;
      final n = cur['n'] as int;
      final s = cur['s'] as int;
      final i = cur['i'] as String;
      where.add('''
        (s.local_date > ? OR
         (s.local_date = ? AND (s.start_utc IS NULL) > ?) OR
         (s.local_date = ? AND (s.start_utc IS NULL) = ? AND COALESCE(s.start_utc, 0) > ?) OR
         (s.local_date = ? AND (s.start_utc IS NULL) = ? AND COALESCE(s.start_utc, 0) = ? AND s.id > ?))
      ''');
      params..add(c)..add(c)..add(n)..add(c)..add(n)..add(s)..add(c)..add(n)..add(s)..add(i);
    }

    final rows = adb.rows('''
      SELECT s.*,
        (SELECT COUNT(*) FROM step_media m WHERE m.step_id = s.id) AS media_count,
        (SELECT media_id FROM step_media m WHERE m.step_id = s.id AND m.is_cover = 1
          ORDER BY m.sort_order, m.id LIMIT 1) AS cover_media_id
      FROM step s
      WHERE ${where.join(' AND ')}
      ORDER BY s.local_date, (s.start_utc IS NULL), COALESCE(s.start_utc, 0), s.id
      LIMIT ${effLimit + 1}
    ''', params);

    final hasMore = rows.length > effLimit;
    final pageRows = hasMore ? rows.sublist(0, effLimit) : rows;
    final items = [
      for (final r in pageRows)
        TimelineItem(
          step: Step.fromRow(r),
          mediaCount: r['media_count'] as int,
          coverMediaId: r['cover_media_id'] as String?,
        ),
    ];
    String? nextCursor;
    if (hasMore && pageRows.isNotEmpty) {
      final last = pageRows.last;
      nextCursor = CursorCodec.encode({
        'o': 'tl',
        'c': last['local_date'] as String,
        'n': (last['start_utc'] == null) ? 1 : 0,
        's': (last['start_utc'] as int?) ?? 0,
        'i': last['id'] as String,
      });
    }
    return Page(items,
        nextCursor: nextCursor, revision: store.tripStepRevision(tripId));
  }

  /// getStep(stepId) -> StepDetail:内容 + 媒体 + 来源关联 + 标签 + revision。
  /// 草稿与回收站中的足迹都可读(编辑器与回收站需要)。
  StepDetail getStep(String stepId) {
    final step = store.requireStep(stepId);
    return StepDetail(
      step: step,
      media: store.mediaForStep(stepId),
      links: store.linksForStep(stepId),
      tags: store.tagsForStep(stepId),
    );
  }
}
