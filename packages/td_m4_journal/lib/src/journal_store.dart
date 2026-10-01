/// 足迹仓储与内容规则(M4 §5):step / step_media / step_source_link /
/// tag / step_tag 的读写辅助,以及统一的输入校验与当地日期推定。
/// JournalCommands 与 Organizer 共用,保证两处写入走同一套规则。
library;

import 'package:td_core/td_core.dart';

import 'models.dart';

/// 校验足迹内容字段;返回 null 表示合法,否则为错误说明。
/// 规则(M4 §5):结束不早于开始;精确时间未知可留空;
/// date_only/unknown 自动视为无精确时间;坐标经纬成对且在值域内。
String? validateStepFields({
  required String timeQuality,
  String? localDate,
  int? startUtc,
  int? endUtc,
  double? lat,
  double? lng,
}) {
  if (!TimeQuality.all.contains(timeQuality)) {
    return '未知的时间可信度: $timeQuality';
  }
  if (localDate == null || !isValidLocalDate(localDate)) {
    return 'localDate 必填且格式为 yyyy-MM-dd';
  }
  if (timeQuality == TimeQuality.known && startUtc == null) {
    return 'timeQuality=known 需要 startUtc';
  }
  if (timeQuality != TimeQuality.known && (startUtc != null || endUtc != null)) {
    return 'date_only/unknown 不携带精确起止时间';
  }
  if (startUtc != null && endUtc != null && endUtc < startUtc) {
    return '结束时间不能早于开始时间';
  }
  if ((lat == null) != (lng == null)) {
    return '坐标需经纬成对提供';
  }
  if (lat != null && (lat < -90 || lat > 90)) return 'lat 超出范围';
  if (lng != null && (lng < -180 || lng > 180)) return 'lng 超出范围';
  return null;
}

/// 把 [patch] 应用到 [step],返回新 Step(不改库)。
/// timeQuality 变为 date_only/unknown 时自动清空起止时间;
/// localDate 不随坐标/时间修改自动重排(更正需预览,不静默改历史,§3.1)。
Step applyPatch(Step step, StepPatch patch) {
  final quality = patch.timeQuality ?? step.timeQuality;
  var start = patch.clears('startUtc') ? null : (patch.startUtc ?? step.startUtc);
  var end = patch.clears('endUtc') ? null : (patch.endUtc ?? step.endUtc);
  if (quality != TimeQuality.known) {
    start = null;
    end = null;
  }
  final localDate =
      patch.clears('localDate') ? null : (patch.localDate ?? step.localDate);
  return Step(
    id: step.id,
    tripId: step.tripId,
    title: patch.clears('title') ? null : (patch.title ?? step.title),
    body: patch.clears('body') ? null : (patch.body ?? step.body),
    startUtc: start,
    endUtc: end,
    timeQuality: quality,
    localDate: localDate ?? step.localDate,
    timeZone: patch.clears('timeZone') ? null : (patch.timeZone ?? step.timeZone),
    lat: patch.clears('lat') ? null : (patch.lat ?? step.lat),
    lng: patch.clears('lng') ? null : (patch.lng ?? step.lng),
    placeNameSnapshot:
        patch.clears('placeName') ? null : (patch.placeName ?? step.placeNameSnapshot),
    placeId: patch.clears('placeId') ? null : (patch.placeId ?? step.placeId),
    status: step.status,
    visibility: step.visibility,
    revision: step.revision,
    suggestionId: step.suggestionId,
    deletedAt: step.deletedAt,
    createdAt: step.createdAt,
    updatedAt: step.updatedAt,
  );
}

/// 校验 patch 声明本身(未知的 nullFields 字段名拒绝)。
String? validatePatch(StepPatch patch) {
  for (final f in patch.nullFields) {
    if (!StepPatch.knownNullFields.contains(f)) {
      return '未知的待清空字段: $f';
    }
  }
  if (patch.timeQuality != null &&
      !TimeQuality.all.contains(patch.timeQuality)) {
    return '未知的时间可信度: ${patch.timeQuality}';
  }
  final pLocal = patch.localDate;
  if (pLocal != null && !isValidLocalDate(pLocal)) {
    return 'localDate 格式为 yyyy-MM-dd';
  }
  if ((patch.lat == null) != (patch.lng == null) &&
      !(patch.clears('lat') && patch.clears('lng'))) {
    return '坐标需经纬成对提供';
  }
  if (patch.lat != null && (patch.lat! < -90 || patch.lat! > 90)) {
    return 'lat 超出范围';
  }
  if (patch.lng != null && (patch.lng! < -180 || patch.lng! > 180)) {
    return 'lng 超出范围';
  }
  return null;
}

class JournalStore {
  final AppDatabase adb;
  final NowMs now;
  final LocalDateResolver localDateOf;

  JournalStore(this.adb, {required this.now, LocalDateResolver? resolver})
      : localDateOf = resolver ?? utcLocalDate;

  // ---- 旅行(M1 表只读) ----

  Map<String, Object?>? tripRow(String tripId) {
    final rows = adb.rows('SELECT * FROM trip WHERE id = ?', [tripId]);
    return rows.isEmpty ? null : rows.first;
  }

  String? tripTimeZone(String tripId) =>
      tripRow(tripId)?['fallback_time_zone'] as String?;

  /// 写入前的旅行校验:存在且未删除。
  Map<String, Object?> requireLiveTrip(String tripId) {
    final row = tripRow(tripId);
    if (row == null) throw InvalidInput('旅行不存在', {'tripId': tripId});
    if (row['deleted_at'] != null) {
      throw InvalidStateError('旅行已删除', {'tripId': tripId});
    }
    return row;
  }

  /// 按旅行固定时区推定当地日期(架构总览 §3.1)。
  String deriveLocalDate(String tripId, int startUtc) =>
      localDateOf(startUtc, tripTimeZone(tripId));

  // ---- 足迹 ----

  Step? stepById(String stepId) {
    final rows = adb.rows('SELECT * FROM step WHERE id = ?', [stepId]);
    return rows.isEmpty ? null : Step.fromRow(rows.first);
  }

  Step requireStep(String stepId) {
    final s = stepById(stepId);
    if (s == null) throw InvalidInput('足迹不存在', {'stepId': stepId});
    return s;
  }

  Step requireLiveStep(String stepId) {
    final s = requireStep(stepId);
    if (s.isDeleted) throw InvalidStateError('足迹已在回收站', {'stepId': stepId});
    // 修复:回收站旅行的足迹同样不可写(软删除旅行时同步标记不可写)——
    // saveDraft/confirmStep/updateStep/setMedia/reorderMedia/setVisibility/
    // trashStep 均经此处校验。
    requireLiveTrip(s.tripId);
    return s;
  }

  /// 媒体关联输入校验:不重复、且每张照片必须已存在。
  /// createManualStep / confirmSuggestion / setMedia 共用,防止经创建或
  /// 确认入口写入指向不存在 media_asset 的关联或同图重复关联。
  void validateMediaInputs(List<StepMediaInput> media) {
    final ids = [for (final m in media) m.mediaId];
    if (ids.toSet().length != ids.length) {
      throw const InvalidInput('同一张照片不能重复关联足迹');
    }
    for (final id in ids) {
      final rows = adb.rows('SELECT id FROM media_asset WHERE id = ?', [id]);
      if (rows.isEmpty) throw InvalidInput('照片不存在', {'mediaId': id});
    }
  }

  /// 乐观并发校验:expectedRevision 与当前修订不符抛 ConflictError。
  void checkRevision(Step step, CommandContext ctx) {
    final expected = ctx.expectedRevision;
    if (expected != null && expected != step.revision) {
      throw ConflictError(step.revision, '足迹已被修改,请刷新后重试');
    }
  }

  void insertStep(Step s) {
    adb.db.execute('''
      INSERT INTO step (id, trip_id, title, body, start_utc, end_utc,
          time_quality, local_date, time_zone, lat, lng, place_name_snapshot,
          place_id, status, visibility, revision, suggestion_id, deleted_at,
          created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ''', [
      s.id, s.tripId, s.title, s.body, s.startUtc, s.endUtc,
      s.timeQuality, s.localDate, s.timeZone, s.lat, s.lng,
      s.placeNameSnapshot, s.placeId, s.status, s.visibility, s.revision,
      s.suggestionId, s.deletedAt, s.createdAt, s.updatedAt,
    ]);
  }

  /// 按最终字段整体覆写一行,并把 revision + 1。
  /// [next] 是已应用修改的完整目标状态。
  Step writeStepUpdate(Step next) {
    final revision = next.revision; // 调用方已 +1
    adb.db.execute('''
      UPDATE step SET title = ?, body = ?, start_utc = ?, end_utc = ?,
          time_quality = ?, local_date = ?, time_zone = ?, lat = ?, lng = ?,
          place_name_snapshot = ?, place_id = ?, status = ?, visibility = ?,
          revision = ?, deleted_at = ?, updated_at = ?
      WHERE id = ?
    ''', [
      next.title, next.body, next.startUtc, next.endUtc, next.timeQuality,
      next.localDate, next.timeZone, next.lat, next.lng,
      next.placeNameSnapshot, next.placeId, next.status, next.visibility,
      revision, next.deletedAt, next.updatedAt, next.id,
    ]);
    return next;
  }

  Step bumpStep(Step base, {String? status, String? visibility, int? deletedAt}) {
    final ts = now();
    final next = Step(
      id: base.id,
      tripId: base.tripId,
      title: base.title,
      body: base.body,
      startUtc: base.startUtc,
      endUtc: base.endUtc,
      timeQuality: base.timeQuality,
      localDate: base.localDate,
      timeZone: base.timeZone,
      lat: base.lat,
      lng: base.lng,
      placeNameSnapshot: base.placeNameSnapshot,
      placeId: base.placeId,
      status: status ?? base.status,
      visibility: visibility ?? base.visibility,
      revision: base.revision + 1,
      suggestionId: base.suggestionId,
      deletedAt: deletedAt ?? base.deletedAt,
      createdAt: base.createdAt,
      updatedAt: ts,
    );
    return writeStepUpdate(next);
  }

  // ---- 媒体关联 ----

  List<StepMedia> mediaForStep(String stepId) => adb
      .rows('''
        SELECT * FROM step_media WHERE step_id = ?
        ORDER BY sort_order, id
      ''', [stepId])
      .map(StepMedia.fromRow)
      .toList();

  /// 整体替换某足迹的媒体关联(用户所选照片,含排序/说明/封面)。
  /// 封面至多一张:多个 isCover 取首个;无则无封面(封面是可选字段)。
  void replaceMedia(String stepId, List<StepMediaInput> media) {
    adb.db.execute('DELETE FROM step_media WHERE step_id = ?', [stepId]);
    var coverAssigned = false;
    for (var i = 0; i < media.length; i++) {
      final m = media[i];
      final isCover = m.isCover && !coverAssigned;
      if (m.isCover) coverAssigned = true;
      adb.db.execute('''
        INSERT INTO step_media (id, step_id, media_id, sort_order, caption,
            is_cover, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?)
      ''', [
        newId('smed'), stepId, m.mediaId, m.sortOrder ?? i, m.caption,
        isCover ? 1 : 0, now(),
      ]);
    }
  }

  // ---- 来源关联 ----

  List<StepSourceLink> linksForStep(String stepId) => adb
      .rows(
          'SELECT * FROM step_source_link WHERE step_id = ?', [stepId])
      .map(StepSourceLink.fromRow)
      .toList();

  /// 幂等写入来源关联(重复确认同一建议不产生第二行)。
  void upsertLink(StepSourceLink link) {
    adb.db.execute('''
      INSERT OR IGNORE INTO step_source_link (step_id, source_type,
          source_anchor, analysis_run_id, link_state)
      VALUES (?, ?, ?, ?, ?)
    ''', [
      link.stepId, link.sourceType, link.sourceAnchor,
      link.analysisRunId, link.linkState,
    ]);
  }

  // ---- 标签 ----

  List<Tag> tagsForStep(String stepId) => adb
      .rows('''
        SELECT t.* FROM tag t JOIN step_tag st ON st.tag_id = t.id
        WHERE st.step_id = ? ORDER BY t.name
      ''', [stepId])
      .map(Tag.fromRow)
      .toList();

  /// 整体替换足迹标签;标签名不存在时新建(可选扩展,不阻止保存)。
  void replaceTags(String stepId, List<String> names) {
    adb.db.execute('DELETE FROM step_tag WHERE step_id = ?', [stepId]);
    for (final name in names.toSet().toList()) {
      final existing = adb.rows(
          'SELECT id FROM tag WHERE name = ?', [name]);
      final tagId = existing.isEmpty ? newId('tag') : existing.first['id'] as String;
      if (existing.isEmpty) {
        adb.db.execute(
            'INSERT INTO tag (id, name, created_at) VALUES (?, ?, ?)',
            [tagId, name, now()]);
      }
      adb.db.execute(
          'INSERT OR IGNORE INTO step_tag (tag_id, step_id) VALUES (?, ?)',
          [tagId, stepId]);
    }
  }

  /// 旅行内容修订(供 Page.revision):该旅行足迹的最大修订号。
  int tripStepRevision(String tripId) {
    final rows = adb.rows(
        'SELECT MAX(revision) AS m FROM step WHERE trip_id = ?', [tripId]);
    return (rows.first['m'] as int?) ?? 0;
  }
}
