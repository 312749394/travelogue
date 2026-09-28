/// JournalCommands(M4 §4):手动足迹与草稿的直接命令。
///
/// - createManualStep:无 GPS 也能建;只有日期时 time_quality=date_only、
///   local_date 必填、start/end 可空;结束不早于开始(M4 §5)。
/// - saveDraft:草稿自动保存;合并短延迟写入语义由调用方处理,本层每次调用即存。
/// - confirmStep:draft → confirmed;带建议来源的草稿必须经 Organizer 确认,
///   不能绕过建议去重(M4 §4)。
/// - updateStep:乐观并发;修改坐标仅改变故事锚点,不动 GPS 路线(M4 §5)。
/// - setVisibility / reorderMedia / trashStep / restoreStep。
library;

import 'dart:convert';

import 'package:td_core/td_core.dart';

import 'dedupe.dart';
import 'journal_store.dart';
import 'models.dart';

class JournalCommands {
  final AppDatabase adb;
  final JournalStore store;
  final DedupeStore dedupe;
  final EventBus bus;
  final NowMs now;

  JournalCommands({
    required this.adb,
    required this.store,
    required this.dedupe,
    required this.bus,
    required this.now,
  });

  void _emit(String action, Step step) {
    bus.emit(AppEvent.journalChanged,
        tripId: step.tripId,
        entityId: step.id,
        revision: step.revision,
        payload: {'action': action, 'stepId': step.id});
  }

  // -------------------------------------------------------------------------
  // createManualStep
  // -------------------------------------------------------------------------

  /// createManualStep(input, ctx) -> Step。手动足迹(可无 GPS、可只有日期)。
  Step createManualStep(String tripId, StepContent input, CommandContext ctx) {
    store.requireLiveTrip(tripId);
    var localDate = input.localDate;
    if (localDate == null && input.startUtc != null) {
      localDate = store.deriveLocalDate(tripId, input.startUtc!);
    }
    final err = validateStepFields(
      timeQuality: input.timeQuality,
      localDate: localDate,
      startUtc: input.startUtc,
      endUtc: input.endUtc,
      lat: input.lat,
      lng: input.lng,
    );
    if (err != null) throw InvalidInput(err);
    if (input.status != StepStatus.draft &&
        input.status != StepStatus.confirmed) {
      throw InvalidInput('status 必须为 draft 或 confirmed');
    }

    final inputHash = stableHash(jsonEncode({
      'op': 'm4.commands.createManualStep',
      'tripId': tripId,
      'input': input.toJson(),
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return Step.fromRowJson(jsonDecode(done) as Map<String, Object?>);
    }

    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      final ts = now();
      final step = Step(
        id: newId('step'),
        tripId: tripId,
        title: input.title,
        body: input.body,
        startUtc: input.startUtc,
        endUtc: input.endUtc,
        timeQuality: input.timeQuality,
        localDate: localDate!,
        timeZone: input.timeZone,
        lat: input.lat,
        lng: input.lng,
        placeNameSnapshot: input.placeName,
        placeId: input.placeId,
        status: input.status,
        revision: 1,
        createdAt: ts,
        updatedAt: ts,
      );
      store.insertStep(step);
      if (input.media != null) store.replaceMedia(step.id, input.media!);
      if (input.tags != null) store.replaceTags(step.id, input.tags!);
      dedupe.complete(ctx.requestId, jsonEncode(step.toRowJson()));
      return step;
    });
    _emit('step_created', result);
    return result;
  }

  // -------------------------------------------------------------------------
  // saveDraft
  // -------------------------------------------------------------------------

  /// saveDraft(stepId, patch, ctx) -> Step:草稿每次调用即存。
  Step saveDraft(String stepId, StepPatch patch, CommandContext ctx) {
    final step = store.requireLiveStep(stepId);
    if (step.status != StepStatus.draft) {
      throw InvalidStateError('只有草稿可以自动保存', {'stepId': stepId});
    }
    final err = validatePatch(patch);
    if (err != null) throw InvalidInput(err);

    final inputHash = stableHash(jsonEncode({
      'op': 'm4.commands.saveDraft',
      'stepId': stepId,
      'patch': patch.toJson(),
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return Step.fromRowJson(jsonDecode(done) as Map<String, Object?>);
    }

    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      store.checkRevision(step, ctx);
      final next = _applyPatchOrValidate(step, patch, step.revision + 1);
      store.writeStepUpdate(next);
      dedupe.complete(ctx.requestId, jsonEncode(next.toRowJson()));
      return next;
    });
    _emit('draft_saved', result);
    return result;
  }

  Step _applyPatchOrValidate(Step base, StepPatch patch, int nextRevision) {
    final candidate = applyPatch(base, patch);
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
      revision: nextRevision,
      suggestionId: candidate.suggestionId,
      deletedAt: candidate.deletedAt,
      createdAt: candidate.createdAt,
      updatedAt: now(),
    );
  }

  // -------------------------------------------------------------------------
  // confirmStep
  // -------------------------------------------------------------------------

  /// confirmStep(stepId, ctx) -> Step:draft → confirmed。
  /// 带建议来源的草稿必须经 Organizer.confirmSuggestion 确认(M4 §4)。
  Step confirmStep(String stepId, CommandContext ctx) {
    final step = store.requireLiveStep(stepId);
    if (step.suggestionId != null) {
      throw InvalidStateError('带建议来源的草稿必须经 Organizer.confirmSuggestion 确认',
          {'stepId': stepId, 'suggestionId': step.suggestionId});
    }
    final inputHash = stableHash(jsonEncode({
      'op': 'm4.commands.confirmStep',
      'stepId': stepId,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return Step.fromRowJson(jsonDecode(done) as Map<String, Object?>);
    }

    final Step result;
    if (step.status == StepStatus.confirmed) {
      result = step; // 幂等:已确认直接返回
    } else {
      store.checkRevision(step, ctx);
      result = adb.transaction(() {
        dedupe.begin(ctx.requestId, inputHash);
        final next = store.bumpStep(step, status: StepStatus.confirmed);
        dedupe.complete(ctx.requestId, jsonEncode(next.toRowJson()));
        return next;
      });
      _emit('step_confirmed', result);
    }
    return result;
  }

  // -------------------------------------------------------------------------
  // updateStep
  // -------------------------------------------------------------------------

  /// updateStep(stepId, patch, ctx) -> Step:乐观并发(expectedRevision)。
  /// 修改坐标仅改变故事锚点,不自动改动 GPS 路线(M4 §5)。
  Step updateStep(String stepId, StepPatch patch, CommandContext ctx) {
    final step = store.requireLiveStep(stepId);
    final err = validatePatch(patch);
    if (err != null) throw InvalidInput(err);

    final inputHash = stableHash(jsonEncode({
      'op': 'm4.commands.updateStep',
      'stepId': stepId,
      'patch': patch.toJson(),
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return Step.fromRowJson(jsonDecode(done) as Map<String, Object?>);
    }

    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      store.checkRevision(step, ctx);
      final next = _applyPatchOrValidate(step, patch, step.revision + 1);
      store.writeStepUpdate(next);
      dedupe.complete(ctx.requestId, jsonEncode(next.toRowJson()));
      return next;
    });
    _emit('step_updated', result);
    return result;
  }

  // -------------------------------------------------------------------------
  // setVisibility
  // -------------------------------------------------------------------------

  /// setVisibility(stepId, visibility, ctx) -> Step。
  /// 隐藏只影响默认游记展示;不删除 GPS、不改观测距离;
  /// 其余字段原样保留(架构总览 A15)。
  Step setVisibility(String stepId, String visibility, CommandContext ctx) {
    if (!StepVisibility.all.contains(visibility)) {
      throw InvalidInput(
          'visibility 必须为 visible/hidden', {'visibility': visibility});
    }
    final step = store.requireLiveStep(stepId);
    final inputHash = stableHash(jsonEncode({
      'op': 'm4.commands.setVisibility',
      'stepId': stepId,
      'visibility': visibility,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return Step.fromRowJson(jsonDecode(done) as Map<String, Object?>);
    }

    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      store.checkRevision(step, ctx);
      final next = store.bumpStep(step, visibility: visibility);
      dedupe.complete(ctx.requestId, jsonEncode(next.toRowJson()));
      return next;
    });
    _emit('step_visibility_changed', result);
    return result;
  }

  // -------------------------------------------------------------------------
  // setMedia
  // -------------------------------------------------------------------------

  /// Replace a step's photo selection in one revisioned user command.
  Step setMedia(String stepId, List<StepMediaInput> media, CommandContext ctx) {
    final step = store.requireLiveStep(stepId);
    final ids = media.map((item) => item.mediaId).toList();
    if (ids.toSet().length != ids.length) {
      throw const InvalidInput('同一张照片不能重复关联足迹');
    }
    for (final id in ids) {
      final rows = adb.rows('SELECT id FROM media_asset WHERE id = ?', [id]);
      if (rows.isEmpty) throw InvalidInput('照片不存在', {'mediaId': id});
    }
    final inputHash = stableHash(jsonEncode({
      'op': 'm4.commands.setMedia',
      'stepId': stepId,
      'media': [for (final item in media) item.toJson()],
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return Step.fromRowJson(jsonDecode(done) as Map<String, Object?>);
    }
    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      store.checkRevision(step, ctx);
      store.replaceMedia(stepId, media);
      final next = store.bumpStep(step);
      dedupe.complete(ctx.requestId, jsonEncode(next.toRowJson()));
      return next;
    });
    _emit('step_media_changed', result);
    return result;
  }

  // -------------------------------------------------------------------------
  // reorderMedia
  // -------------------------------------------------------------------------

  /// reorderMedia(stepId, mediaIds, ctx) -> Step:重排该足迹的媒体顺序。
  /// mediaIds 必须是当前关联的精确排列(增删走编辑/确认路径)。
  Step reorderMedia(String stepId, List<String> mediaIds, CommandContext ctx) {
    final step = store.requireLiveStep(stepId);
    final inputHash = stableHash(jsonEncode({
      'op': 'm4.commands.reorderMedia',
      'stepId': stepId,
      'mediaIds': mediaIds,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return Step.fromRowJson(jsonDecode(done) as Map<String, Object?>);
    }

    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      store.checkRevision(step, ctx);
      final current = store.mediaForStep(stepId);
      final currentIds = [for (final m in current) m.mediaId];
      if (mediaIds.length != currentIds.length ||
          !mediaIds.toSet().containsAll(currentIds) ||
          mediaIds.toSet().length != mediaIds.length) {
        throw InvalidInput(
            'mediaIds 必须是当前媒体关联的排列', {'expected': currentIds, 'got': mediaIds});
      }
      for (var i = 0; i < mediaIds.length; i++) {
        adb.db.execute(
            'UPDATE step_media SET sort_order = ? WHERE step_id = ? AND media_id = ?',
            [i, stepId, mediaIds[i]]);
      }
      final next = store.bumpStep(step);
      dedupe.complete(ctx.requestId, jsonEncode(next.toRowJson()));
      return next;
    });
    _emit('step_media_reordered', result);
    return result;
  }

  // -------------------------------------------------------------------------
  // trash / restore
  // -------------------------------------------------------------------------

  /// trashStep(stepId, ctx) -> Step:软删除(deleted_at),与业务状态独立。
  Step trashStep(String stepId, CommandContext ctx) {
    final step = store.requireLiveStep(stepId);
    if (step.isDeleted) {
      throw InvalidStateError('足迹已在回收站', {'stepId': stepId});
    }
    final inputHash = stableHash(jsonEncode({
      'op': 'm4.commands.trashStep',
      'stepId': stepId,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return Step.fromRowJson(jsonDecode(done) as Map<String, Object?>);
    }

    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      store.checkRevision(step, ctx);
      final next = store.bumpStep(step, deletedAt: now());
      dedupe.complete(ctx.requestId, jsonEncode(next.toRowJson()));
      return next;
    });
    _emit('step_trashed', result);
    return result;
  }

  /// restoreStep(stepId, ctx) -> Step:从回收站恢复(deleted_at 置空)。
  Step restoreStep(String stepId, CommandContext ctx) {
    final step = store.requireStep(stepId);
    if (!step.isDeleted) {
      throw InvalidStateError('足迹不在回收站', {'stepId': stepId});
    }
    final inputHash = stableHash(jsonEncode({
      'op': 'm4.commands.restoreStep',
      'stepId': stepId,
    }));
    final done = dedupe.completedResult(ctx.requestId, inputHash);
    if (done != null) {
      return Step.fromRowJson(jsonDecode(done) as Map<String, Object?>);
    }

    final result = adb.transaction(() {
      dedupe.begin(ctx.requestId, inputHash);
      store.checkRevision(step, ctx);
      final ts = now();
      final next = Step(
        id: step.id,
        tripId: step.tripId,
        title: step.title,
        body: step.body,
        startUtc: step.startUtc,
        endUtc: step.endUtc,
        timeQuality: step.timeQuality,
        localDate: step.localDate,
        timeZone: step.timeZone,
        lat: step.lat,
        lng: step.lng,
        placeNameSnapshot: step.placeNameSnapshot,
        placeId: step.placeId,
        status: step.status,
        visibility: step.visibility,
        revision: step.revision + 1,
        suggestionId: step.suggestionId,
        deletedAt: null,
        createdAt: step.createdAt,
        updatedAt: ts,
      );
      store.writeStepUpdate(next);
      dedupe.complete(ctx.requestId, jsonEncode(next.toRowJson()));
      return next;
    });
    _emit('step_restored', result);
    return result;
  }
}
