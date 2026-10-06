/// Organizer(M4 §4「唯一确认入口」):建议 → 足迹的应用流程协调。
///
/// - saveSuggestionDraft:为建议创建/复用唯一编辑草稿(status=draft 的 Step,
///   suggestion_id 回链);草稿保留来源与用户编辑快照,不消耗建议。
/// - confirmSuggestion:校验建议修订(source_revision);一个事务内创建或
///   提升草稿、保存 StepMedia / StepSourceLink / 接受决定并置建议 accepted。
///   已接受建议再次确认幂等返回原 Step;不同编辑抛 ConflictError。
///   编辑期间建议被重算改变 → 返回差异预览(changed=true),不产生写入,
///   草稿不丢,可改走独立足迹保存。
/// - dismissSuggestion / restoreSuggestion:决定只追加(长期保留);
///   忽略不删除已编辑草稿;恢复写 restored 新行。
///
/// 带建议来源的草稿必须经 Organizer 确认(见 JournalCommands.confirmStep
/// 的守卫),不能绕过建议去重(M4 §4)。
library;

import 'dart:convert';

import 'package:td_core/td_core.dart';

import 'dedupe.dart';
import 'journal_store.dart';
import 'models.dart';

class Organizer {
  final AppDatabase adb;
  final JournalStore store;
  final DedupeStore dedupe;
  final EventBus bus;
  final NowMs now;

  Organizer({
    required this.adb,
    required this.store,
    required this.dedupe,
    required this.bus,
    required this.now,
  });

  StepSuggestion _requireSuggestion(String suggestionId) {
    final rows =
        adb.rows('SELECT * FROM step_suggestion WHERE id = ?', [suggestionId]);
    if (rows.isEmpty) {
      throw InvalidInput('建议不存在', {'suggestionId': suggestionId});
    }
    return StepSuggestion.fromRow(rows.first);
  }

  /// 该建议当前有效编辑草稿(最多一个;重复进入复用同一份)。
  Step? _activeDraft(String suggestionId) {
    final rows = adb.rows('''
      SELECT * FROM step WHERE suggestion_id = ? AND status = 'draft'
        AND deleted_at IS NULL
      ORDER BY created_at DESC, id DESC LIMIT 1
    ''', [suggestionId]);
    return rows.isEmpty ? null : Step.fromRow(rows.first);
  }

  // -------------------------------------------------------------------------
  // saveSuggestionDraft
  // -------------------------------------------------------------------------

  /// saveSuggestionDraft(suggestionId, draftId?, patch?, ctx) -> Step。
  /// 同一建议最多一个有效草稿;重复调用更新草稿(revision + 1);
  /// 建议保持 pending(草稿不消耗建议)。
  Step saveSuggestionDraft(
    String suggestionId, {
    String? draftId,
    StepPatch? patch,
    required CommandContext ctx,
  }) {
    final suggestion = _requireSuggestion(suggestionId);
    store.requireLiveTrip(suggestion.tripId);
    if (suggestion.status == SuggestionStatus.accepted) {
      throw InvalidStateError('建议已确认,无需编辑草稿', {'suggestionId': suggestionId});
    }
    if (suggestion.status == SuggestionStatus.dismissed &&
        _activeDraft(suggestionId) == null) {
      throw InvalidStateError('建议已忽略;既有草稿可从草稿列表继续编辑',
          {'suggestionId': suggestionId});
    }
    if (patch != null) {
      final err = validatePatch(patch);
      if (err != null) throw InvalidInput(err);
    }
    final inputHash = stableHash(jsonEncode({
      'op': 'm4.organizer.saveSuggestionDraft',
      'suggestionId': suggestionId,
      'draftId': draftId,
      'patch': patch?.toJson(),
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) return Step.fromRowJson(jsonDecode(done) as Map<String, Object?>);

    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      var target = _activeDraft(suggestionId);
      if (draftId != null) {
        final provided = store.stepById(draftId);
        if (provided == null || provided.suggestionId != suggestionId ||
            provided.status != StepStatus.draft) {
          throw InvalidInput('draftId 不是该建议的有效草稿', {'draftId': draftId});
        }
        if (target != null && target.id != draftId) {
          throw const InvalidStateError('该建议已另有有效编辑草稿');
        }
        target = provided;
      }

      final Step next;
      if (target == null) {
        next = _applyPatchOrValidate(
            _draftFromSuggestion(suggestion), patch, null);
        store.insertStep(next);
      } else {
        store.checkRevision(target, ctx);
        next = _applyPatchOrValidate(
            target, patch, target.revision + 1);
      }
      dedupe.complete(ctx.requestId, jsonEncode(next.toRowJson()));
      return next;
    });
    bus.emit(AppEvent.journalChanged,
        tripId: suggestion.tripId,
        entityId: result.id,
        revision: result.revision,
        payload: {'action': 'suggestion_draft_saved', 'suggestionId': suggestionId});
    return result;
  }

  /// 应用补丁并整体校验;返回待写入的完整目标状态。
  Step _applyPatchOrValidate(Step base, StepPatch? patch, int? nextRevision) {
    final candidate = patch == null ? base : applyPatch(base, patch);
    final err = validateStepFields(
      timeQuality: candidate.timeQuality,
      localDate: candidate.localDate,
      startUtc: candidate.startUtc,
      endUtc: candidate.endUtc,
      lat: candidate.lat,
      lng: candidate.lng,
    );
    if (err != null) throw InvalidInput(err);
    return Step(
      id: candidate.id,
      tripId: candidate.tripId,
      title: candidate.title,
      body: candidate.body,
      startUtc: candidate.startUtc,
      endUtc: candidate.endUtc,
      timeQuality: candidate.timeQuality,
      localDate: candidate.localDate,
      timeZone: candidate.timeZone,
      lat: candidate.lat,
      lng: candidate.lng,
      placeNameSnapshot: candidate.placeNameSnapshot,
      placeId: candidate.placeId,
      status: candidate.status,
      visibility: candidate.visibility,
      revision: nextRevision ?? candidate.revision,
      suggestionId: candidate.suggestionId,
      deletedAt: candidate.deletedAt,
      createdAt: candidate.createdAt,
      updatedAt: now(),
    );
  }

  /// 从建议快照生成草稿初值(来源与建议值保留在草稿上)。
  Step _draftFromSuggestion(StepSuggestion s) {
    final start = s.suggestedStartUtc;
    final ts = now();
    return Step(
      id: newId('step'),
      tripId: s.tripId,
      startUtc: start,
      endUtc: s.suggestedEndUtc,
      timeQuality: start == null ? TimeQuality.unknown : TimeQuality.known,
      localDate: start == null
          ? _fallbackDate(s.tripId)
          : store.deriveLocalDate(s.tripId, start),
      timeZone: store.tripTimeZone(s.tripId),
      lat: s.suggestedLat,
      lng: s.suggestedLng,
      placeNameSnapshot: s.suggestedPlace,
      status: StepStatus.draft,
      revision: 1,
      suggestionId: s.id,
      createdAt: ts,
      updatedAt: ts,
    );
  }

  String _fallbackDate(String tripId) {
    final row = store.tripRow(tripId);
    final start = row?['actual_start_utc'] as int? ??
        row?['planned_start_utc'] as int?;
    return start == null
        ? utcDateTime(now()).toIso8601String().substring(0, 10)
        : store.deriveLocalDate(tripId, start);
  }

  // -------------------------------------------------------------------------
  // confirmSuggestion
  // -------------------------------------------------------------------------

  /// confirmSuggestion(suggestionId, edits, ctx, {required expectedSourceRevision})
  ///   -> StepConfirmation。
  /// [expectedSourceRevision] 必填(M4 文档 §4:确认时由调用方声明其看到的
  /// 建议修订,Organizer 核对不一致即返回差异预览):省略即静默跳过校验,
  /// 会把编辑期间被重算的建议按旧内容确认。建议无修订(历史数据)时传 null。
  StepConfirmation confirmSuggestion(
    String suggestionId,
    StepContent edits,
    CommandContext ctx, {
    required int? expectedSourceRevision,
  }) {
    final suggestion = _requireSuggestion(suggestionId);
    store.requireLiveTrip(suggestion.tripId);
    final inputHash = stableHash(jsonEncode({
      'op': 'm4.organizer.confirmSuggestion',
      'suggestionId': suggestionId,
      'edits': edits.toJson(),
      'expectedSourceRevision': expectedSourceRevision,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return StepConfirmation.fromJson(jsonDecode(done) as Map<String, Object?>);
    }

    // 已接受的建议再次确认:幂等返回原 Step;不同编辑显式要求修改原足迹。
    if (suggestion.status == SuggestionStatus.accepted) {
      final step = _acceptedStepOf(suggestion);
      if (step == null) {
        throw InvalidStateError('建议已确认但足迹缺失', {'suggestionId': suggestionId});
      }
      if (!_matchesApplied(step, edits, suggestion.tripId)) {
        throw ConflictError(step.revision,
            '建议已确认;不同编辑请直接修改原足迹(updateStep)');
      }
      return StepConfirmation(
        step: step,
        media: store.mediaForStep(step.id),
        alreadyConfirmed: true,
        sourceRevision: suggestion.sourceRevision ?? 1,
        latestSuggested: suggestion.snapshot(),
      );
    }
    if (suggestion.status == SuggestionStatus.dismissed) {
      throw InvalidStateError('建议已忽略,请先 restoreSuggestion');
    }

    // 编辑期间建议被重算改变:返回差异预览,不写入、不消耗草稿。
    final currentRev = suggestion.sourceRevision ?? 1;
    if (expectedSourceRevision != null && expectedSourceRevision != currentRev) {
      final previous =
          suggestion.reasons['previous'] as Map<String, Object?>?;
      return StepConfirmation(
        changed: true,
        sourceRevision: currentRev,
        previousSuggested: previous,
        latestSuggested: suggestion.snapshot(),
      );
    }

    // 校验用户提交值。
    final startUtc = edits.startUtc;
    var localDate = edits.localDate;
    if (localDate == null && startUtc != null) {
      localDate = store.deriveLocalDate(suggestion.tripId, startUtc);
    }
    final draft = _activeDraft(suggestionId);
    if (localDate == null && draft != null) localDate = draft.localDate;
    final err = validateStepFields(
      timeQuality: edits.timeQuality,
      localDate: localDate,
      startUtc: startUtc,
      endUtc: edits.endUtc,
      lat: edits.lat,
      lng: edits.lng,
    );
    if (err != null) throw InvalidInput(err);
    if (edits.status != StepStatus.confirmed) {
      throw InvalidInput('确认提交的 status 必须为 confirmed');
    }

    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      final ts = now();
      final Step step;
      if (draft != null) {
        // 有草稿则提升草稿,不新建第二条足迹。
        step = Step(
          id: draft.id,
          tripId: draft.tripId,
          title: edits.title,
          body: edits.body,
          startUtc: startUtc,
          endUtc: edits.endUtc,
          timeQuality: edits.timeQuality,
          localDate: localDate ?? draft.localDate,
          timeZone: edits.timeZone ?? draft.timeZone,
          lat: edits.lat,
          lng: edits.lng,
          placeNameSnapshot: edits.placeName,
          placeId: edits.placeId,
          status: StepStatus.confirmed,
          visibility: draft.visibility,
          revision: draft.revision + 1,
          suggestionId: draft.suggestionId,
          deletedAt: null,
          createdAt: draft.createdAt,
          updatedAt: ts,
        );
        store.writeStepUpdate(step);
      } else {
        step = Step(
          id: newId('step'),
          tripId: suggestion.tripId,
          title: edits.title,
          body: edits.body,
          startUtc: startUtc,
          endUtc: edits.endUtc,
          timeQuality: edits.timeQuality,
          localDate: localDate!,
          timeZone: edits.timeZone ?? store.tripTimeZone(suggestion.tripId),
          lat: edits.lat,
          lng: edits.lng,
          placeNameSnapshot: edits.placeName,
          placeId: edits.placeId,
          status: StepStatus.confirmed,
          revision: 1,
          suggestionId: suggestion.id,
          createdAt: ts,
          updatedAt: ts,
        );
        store.insertStep(step);
      }
      // 修复:确认入口同样校验媒体存在性与去重,防止写入指向不存在
      // media_asset 的关联或同图重复关联。
      if (edits.media != null) store.validateMediaInputs(edits.media!);
      if (edits.media != null) store.replaceMedia(step.id, edits.media!);
      if (edits.tags != null) store.replaceTags(step.id, edits.tags!);
      store.upsertLink(StepSourceLink(
        stepId: step.id,
        sourceType: StepSourceType.stay,
        sourceAnchor: suggestion.sourceAnchor,
        analysisRunId: suggestion.reasons['analysisRunId'] as String?,
        linkState: StepLinkState.linked,
      ));
      final decision = SuggestionDecision(
        id: newId('dec'),
        tripId: suggestion.tripId,
        sourceAnchor: suggestion.sourceAnchor,
        decision: SuggestionDecisionKind.accepted,
        resultStepId: step.id,
        decidedAtUtc: ts,
        createdAt: ts,
      );
      _insertDecision(decision);
      adb.db.execute(
          "UPDATE step_suggestion SET status = 'accepted', updated_at = ? WHERE id = ?",
          [ts, suggestion.id]);
      final confirmation = StepConfirmation(
        step: step,
        media: store.mediaForStep(step.id),
        sourceRevision: currentRev,
        latestSuggested: suggestion.snapshot(),
      );
      dedupe.complete(ctx.requestId, jsonEncode(confirmation.toJson()));
      return confirmation;
    });
    bus.emit(AppEvent.journalChanged,
        tripId: suggestion.tripId,
        entityId: result.step?.id,
        revision: result.step?.revision,
        payload: {
          'action': 'suggestion_confirmed',
          'suggestionId': suggestionId,
        });
    return result;
  }

  Step? _acceptedStepOf(StepSuggestion s) {
    final rows = adb.rows('''
      SELECT d.result_step_id FROM suggestion_decision d
      WHERE d.trip_id = ? AND d.source_anchor = ?
        AND d.decision = 'accepted' AND d.result_step_id IS NOT NULL
      ORDER BY d.decided_at_utc DESC, d.created_at DESC LIMIT 1
    ''', [s.tripId, s.sourceAnchor]);
    if (rows.isEmpty) return null;
    return store.stepById(rows.first['result_step_id'] as String);
  }

  /// 已提交编辑与已确认足迹的当前内容是否一致(幂等重确认的判定)。
  bool _matchesApplied(Step step, StepContent edits, String tripId) {
    bool eq(Object? a, Object? b) => a.toString() == b.toString();
    if (!eq(edits.title, step.title)) return false;
    if (!eq(edits.body, step.body)) return false;
    if (!eq(edits.startUtc, step.startUtc)) return false;
    if (!eq(edits.endUtc, step.endUtc)) return false;
    if (!eq(edits.lat, step.lat)) return false;
    if (!eq(edits.lng, step.lng)) return false;
    if (!eq(edits.placeName, step.placeNameSnapshot)) return false;
    if (!eq(edits.placeId, step.placeId)) return false;
    if (edits.timeQuality != step.timeQuality) return false;
    final localDate = edits.localDate ??
        (edits.startUtc != null
            ? store.deriveLocalDate(tripId, edits.startUtc!)
            : step.localDate);
    if (localDate != step.localDate) return false;
    if (edits.media != null) {
      final current = [for (final m in store.mediaForStep(step.id)) m.mediaId];
      if (current.length != edits.media!.length) return false;
      for (var i = 0; i < current.length; i++) {
        if (current[i] != edits.media![i].mediaId) return false;
      }
    }
    return true;
  }

  // -------------------------------------------------------------------------
  // dismiss / restore
  // -------------------------------------------------------------------------

  /// dismissSuggestion(suggestionId, ctx) -> Decision。
  /// 记录忽略决定;不删除已编辑的草稿(草稿仍可从草稿列表打开)。
  SuggestionDecision dismissSuggestion(String suggestionId, CommandContext ctx) {
    final suggestion = _requireSuggestion(suggestionId);
    store.requireLiveTrip(suggestion.tripId);
    final inputHash = stableHash(jsonEncode({
      'op': 'm4.organizer.dismissSuggestion',
      'suggestionId': suggestionId,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return SuggestionDecision.fromRowJson(
          jsonDecode(done) as Map<String, Object?>);
    }
    if (suggestion.status == SuggestionStatus.accepted) {
      throw InvalidStateError('建议已确认,不能忽略', {'suggestionId': suggestionId});
    }

    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      late final SuggestionDecision decision;
      if (suggestion.status == SuggestionStatus.dismissed) {
        // 幂等:已忽略的建议重复忽略返回既有决定,不追加新行。
        decision = _lastDecision(suggestion.tripId, suggestion.sourceAnchor) ??
            (throw StateError('忽略决定缺失'));
      } else {
        decision =
            _recordDecision(suggestion, SuggestionDecisionKind.dismissed, null);
      }
      dedupe.complete(ctx.requestId, jsonEncode(decision.toRowJson()));
      return decision;
    });
    bus.emit(AppEvent.journalChanged,
        tripId: suggestion.tripId,
        entityId: suggestionId,
        payload: {'action': 'suggestion_dismissed'});
    return result;
  }

  /// restoreSuggestion(suggestionId, ctx) -> Decision。
  /// 撤销忽略:写 restored 新决定行(保留历史),建议回到 pending;
  /// 草稿与已确认足迹不受影响。
  SuggestionDecision restoreSuggestion(String suggestionId, CommandContext ctx) {
    final suggestion = _requireSuggestion(suggestionId);
    store.requireLiveTrip(suggestion.tripId);
    final inputHash = stableHash(jsonEncode({
      'op': 'm4.organizer.restoreSuggestion',
      'suggestionId': suggestionId,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return SuggestionDecision.fromRowJson(
          jsonDecode(done) as Map<String, Object?>);
    }
    if (suggestion.status != SuggestionStatus.dismissed) {
      throw InvalidStateError('建议未被忽略,无需恢复',
          {'suggestionId': suggestionId});
    }

    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      final decision =
          _recordDecision(suggestion, SuggestionDecisionKind.restored, null);
      dedupe.complete(ctx.requestId, jsonEncode(decision.toRowJson()));
      return decision;
    });
    bus.emit(AppEvent.journalChanged,
        tripId: suggestion.tripId,
        entityId: suggestionId,
        payload: {'action': 'suggestion_restored'});
    return result;
  }

  SuggestionDecision _recordDecision(
      StepSuggestion s, String kind, String? resultStepId) {
    final ts = now();
    final decision = SuggestionDecision(
      id: newId('dec'),
      tripId: s.tripId,
      sourceAnchor: s.sourceAnchor,
      decision: kind,
      resultStepId: resultStepId,
      decidedAtUtc: ts,
      createdAt: ts,
    );
    _insertDecision(decision);
    adb.db.execute(
        'UPDATE step_suggestion SET status = ?, updated_at = ? WHERE id = ?',
        [kind == SuggestionDecisionKind.restored
            ? SuggestionStatus.pending
            : kind,
         ts, s.id]);
    return decision;
  }

  void _insertDecision(SuggestionDecision d) {
    adb.db.execute('''
      INSERT INTO suggestion_decision (id, trip_id, source_anchor, decision,
          result_step_id, decided_at_utc, created_at)
      VALUES (?, ?, ?, ?, ?, ?, ?)
    ''', [
      d.id, d.tripId, d.sourceAnchor, d.decision, d.resultStepId,
      d.decidedAtUtc, d.createdAt,
    ]);
  }

  SuggestionDecision? _lastDecision(String tripId, String anchor) {
    final rows = adb.rows('''
      SELECT * FROM suggestion_decision WHERE trip_id = ? AND source_anchor = ?
      ORDER BY decided_at_utc DESC, created_at DESC LIMIT 1
    ''', [tripId, anchor]);
    return rows.isEmpty ? null : SuggestionDecision.fromRow(rows.first);
  }
}

/// OrganizerQuery.reviewQueue(tripId, filter?, cursor, limit):
/// 只读聚合 M4 待处理建议 + M3 无决定且候选被拒的媒体 +
/// M2 当前版本未解决异常。每项含稳定 ID、类型、原因与可执行命令提示;
/// 不另建业务状态;统一 (createdAt, type, id) keyset 分页,不重复计数。
class OrganizerQuery {
  final AppDatabase adb;

  const OrganizerQuery(this.adb);

  static const _typeCodes = {
    'suggestion': 'sg',
    'media_match': 'md',
    'track_issue': 'ti',
  };

  Page<ReviewQueueItem> reviewQueue(String tripId,
      {Set<String>? types, String? cursor, int limit = 50}) {
    if (types != null) {
      for (final t in types) {
        if (!_typeCodes.containsKey(t)) {
          throw InvalidInput('未知的整理队列类型: $t');
        }
      }
    }
    final effLimit = limit < 1 ? 1 : (limit > 200 ? 200 : limit);
    Map<String, Object?>? cur;
    if (cursor != null) {
      try {
        cur = CursorCodec.decode(cursor);
      } on FormatException {
        throw const InvalidInput('游标不合法');
      }
    }

    final branches = <String>[];
    final params = <Object?>[];
    if (types == null || types.contains('suggestion')) {
      branches.add('''
        SELECT 'sg' AS t, id AS eid, created_at AS ca, reasons AS d1,
               NULL AS d2, NULL AS d3
        FROM step_suggestion WHERE trip_id = ? AND status = 'pending'
      ''');
      params.add(tripId);
    }
    if (types == null || types.contains('media_match')) {
      branches.add('''
        SELECT 'md' AS t, a.id AS eid, a.created_at AS ca, a.time_status AS d1,
               a.availability AS d2, a.normalized_time_utc AS d3
        FROM media_asset a
        WHERE a.trip_id = ?
          AND NOT EXISTS (SELECT 1 FROM match_decision d WHERE d.media_id = a.id)
          AND EXISTS (
            SELECT 1 FROM match_candidate c
            WHERE c.media_id = a.id AND c.trip_id = ? AND c.reject_reason IS NOT NULL
          )
      ''');
      params..add(tripId)..add(tripId);
    }
    if (types == null || types.contains('track_issue')) {
      branches.add('''
        SELECT 'ti' AS t, i.id AS eid, i.created_at AS ca, i.kind AS d1,
               i.range_start_utc AS d2, i.range_end_utc AS d3
        FROM track_issue i
        JOIN current_analysis c ON c.trip_id = i.trip_id
        JOIN analysis_run r ON r.id = c.run_id
        WHERE i.trip_id = ? AND i.analysis_run_id = r.id
          AND i.resolution_state = 'open'
      ''');
      params.add(tripId);
    }
    if (branches.isEmpty) {
      return Page(const [], nextCursor: null, revision: 0);
    }

    final where = <String>[];
    if (cur != null) {
      if (cur['o'] != 'rq') throw const InvalidInput('游标与查询不匹配');
      where.add('''
        (v.ca > ? OR (v.ca = ? AND v.t > ?) OR (v.ca = ? AND v.t = ? AND v.eid > ?))
      ''');
      params
        ..add(cur['c'] as int)
        ..add(cur['c'] as int)
        ..add(cur['t'] as String)
        ..add(cur['c'] as int)
        ..add(cur['t'] as String)
        ..add(cur['i'] as String);
    }
    final sql = '''
      SELECT * FROM (${branches.join(' UNION ALL ')}) v
      ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'}
      ORDER BY v.ca, v.t, v.eid
      LIMIT ${effLimit + 1}
    ''';
    final rows = adb.rows(sql, params);
    final hasMore = rows.length > effLimit;
    final pageRows = hasMore ? rows.sublist(0, effLimit) : rows;
    final items = [for (final r in pageRows) _itemOf(r)];
    String? nextCursor;
    if (hasMore && pageRows.isNotEmpty) {
      final last = pageRows.last;
      nextCursor = CursorCodec.encode({
        'o': 'rq',
        'c': last['ca'] as int,
        't': last['t'] as String,
        'i': last['eid'] as String,
      });
    }
    return Page(items, nextCursor: nextCursor, revision: items.length);
  }

  /// 路线问题的原因说明：用户语言，不用代码术语。
  String _trackIssueReason(String? kind) => switch (kind) {
        'duplicate' => '这段路线有重复的定位点',
        'teleport' => '这段位置跳得太远，不像是走过去的',
        'low_accuracy' => '这段定位不太准',
        'gap_suspect' => '这段中间缺了一块记录',
        _ => '这段路线有点问题',
      };

  ReviewQueueItem _itemOf(Map<String, Object?> r) {
    final code = r['t'] as String;
    final eid = r['eid'] as String;
    switch (code) {
      case 'sg':
        return ReviewQueueItem(
          id: 'sg:$eid',
          type: 'suggestion',
          reason: '在这里停了一阵子，要记成一条足迹吗？',
          payload: r['d1'] == null
              ? const {}
              : (jsonDecode(r['d1'] as String) as Map).cast<String, Object?>(),
          allowedActions: const [
            'Organizer.saveSuggestionDraft',
            'Organizer.confirmSuggestion',
            'Organizer.dismissSuggestion',
          ],
          createdAt: r['ca'] as int,
        );
      case 'md':
        return ReviewQueueItem(
          id: 'md:$eid',
          type: 'media_match',
          reason: '这几张照片的时间或地点对不上，你来确认一下',
          payload: {
            'mediaId': eid,
            'timeStatus': r['d1'],
            'availability': r['d2'],
            'normalizedTimeUtc': r['d3'],
          },
          allowedActions: const ['M3.mediaMatching.recordDecision'],
          createdAt: r['ca'] as int,
        );
      case 'ti':
      default:
        return ReviewQueueItem(
          id: 'ti:$eid',
          type: 'track_issue',
          reason: _trackIssueReason(r['d1'] as String?),
          payload: {
            'issueId': eid,
            'kind': r['d1'],
            'rangeStartUtc': r['d2'],
            'rangeEndUtc': r['d3'],
          },
          allowedActions: const ['M2.trackCorrections.apply'],
          createdAt: r['ca'] as int,
        );
    }
  }
}
