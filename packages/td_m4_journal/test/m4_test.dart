/// M4 游记模块测试:建议生成、A06 确认幂等、source_revision 冲突、
/// A05 用户内容不被覆盖、A12 时间线分页与分组、手动足迹、媒体多引用、
/// 整理队列聚合、幂等与乐观并发。
library;

import 'package:td_core/td_core.dart';
import 'package:td_m4_journal/td_m4_journal.dart';
import 'package:test/test.dart';

import 'test_helper.dart';

void main() {
  // 常用时间锚点(UTC 毫秒;测试时区固定 +8)。
  const d21 = day0 - 86400000; // 2024-09-21T00:00Z
  const d23 = day0 + 86400000; // 2024-09-23T00:00Z
  const t1000 = day0 + 10 * 3600000; // 2024-09-22T10:00Z
  const t1030 = day0 + 10 * 3600000 + 30 * 60000;
  const t1015 = day0 + 10 * 3600000 + 15 * 60000;
  const t1020 = day0 + 10 * 3600000 + 20 * 60000;
  const t1010 = day0 + 10 * 3600000 + 10 * 60000;
  const t1200 = day0 + 12 * 3600000;
  const t1400 = day0 + 14 * 3600000;
  const t1425 = day0 + 14 * 3600000 + 25 * 60000;

  group('建议生成', () {
    test('从达到阈值的停留生成;短停留与开放停留跳过', () {
      final h = Harness();
      final trip = h.newTrip('北京');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.addStay(run, trip, arrivalUtc: t1200,
          departureUtc: t1200 + 5 * 60000); // 5 分钟,低于阈值
      h.addStay(run, trip, arrivalUtc: t1400, departureUtc: null); // 开放停留
      h.addStay(run, trip, arrivalUtc: t1400, departureUtc: t1425); // 25 分钟

      final exec = h.scheduleAndDrain(trip);
      expect(exec.outcome, 'completed');
      expect(exec.considered, 4);
      expect(exec.created, 2);
      expect(exec.skipped, 2);

      final rows = h.suggestionRows(trip);
      expect(rows, hasLength(2));
      for (final s in rows) {
        expect(s.status, SuggestionStatus.pending);
        expect(s.sourceRevision, 1);
      }
      final first =
          rows.firstWhere((s) => s.suggestedStartUtc == t1000);
      expect(first.suggestedEndUtc, t1030);
      expect(first.suggestedLat, 39.9);
      expect(first.reasons['stayDurationMs'], 30 * 60000);
      expect(first.reasons['analysisRunId'], run);
      expect(first.mediaCandidates, isEmpty);
    });

    test('无当前分析版本时不产生建议,任务正常完成', () {
      final h = Harness();
      final trip = h.newTrip('空旅行');
      final exec = h.scheduleAndDrain(trip);
      expect(exec.created, 0);
      expect(h.suggestionRows(trip), isEmpty);
    });

    test('同 anchor 幂等:重复执行不重复生成、不误更新', () {
      final h = Harness();
      final trip = h.newTrip('幂等');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);

      h.scheduleAndDrain(trip);
      final exec2 = h.scheduleAndDrain(trip);
      expect(exec2.created, 0);
      expect(exec2.updated, 0);
      expect(h.suggestionRows(trip), hasLength(1));
    });

    test('已忽略的决定不再生成新建议(即使建议行丢失)', () {
      final h = Harness();
      final trip = h.newTrip('忽略记忆');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.scheduleAndDrain(trip);
      final sg = h.suggestionRows(trip).single;

      h.m4.organizer.dismissSuggestion(sg.id, h.ctx());
      // 行仍在:重算后保持 dismissed,不更新。
      var exec = h.scheduleAndDrain(trip);
      expect(exec.updated, 0);
      expect(h.suggestionRows(trip).single.status, SuggestionStatus.dismissed);

      // 模拟建议行意外缺失:忽略决定仍然阻止再生成。
      h.adb.db.execute('DELETE FROM step_suggestion WHERE id = ?', [sg.id]);
      exec = h.scheduleAndDrain(trip);
      expect(exec.created, 0);
      expect(h.suggestionRows(trip), isEmpty);
      expect(h.countRows('suggestion_decision'), 1);
    });

    test('restore 后建议回到 pending,可继续确认', () {
      final h = Harness();
      final trip = h.newTrip('恢复');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.scheduleAndDrain(trip);
      final sg = h.suggestionRows(trip).single;

      h.m4.organizer.dismissSuggestion(sg.id, h.ctx());
      final restored = h.m4.organizer.restoreSuggestion(sg.id, h.ctx());
      expect(restored.decision, SuggestionDecisionKind.restored);
      expect(h.suggestionRows(trip).single.status, SuggestionStatus.pending);
      // 决定历史保留:dismissed + restored 两行。
      expect(h.countRows('suggestion_decision'), 2);

      final conf = h.m4.organizer.confirmSuggestion(
        sg.id,
        StepContent(
            title: '恢复后确认',
            startUtc: t1000,
            endUtc: t1030,
            status: StepStatus.confirmed),
        h.ctx(),
        expectedSourceRevision: 1,
      );
      expect(conf.changed, isFalse);
      expect(conf.step!.status, StepStatus.confirmed);
    });

    test('media_candidates 关联窗口内达标候选', () {
      final h = Harness();
      final trip = h.newTrip('照片候选');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      final m1 = h.addMedia(trip, normalizedTimeUtc: t1015); // 窗口内,0.8,可匹配
      final m2 = h.addMedia(trip, normalizedTimeUtc: t1020); // 窗口内,低置信
      final m3 = h.addMedia(trip, normalizedTimeUtc: t1010); // 窗口内,被拒
      final m4 = h.addMedia(trip, normalizedTimeUtc: t1200); // 窗口外
      h.addCandidate(trip, m1, run, confidence: 0.8);
      h.addCandidate(trip, m2, run, confidence: 0.3);
      h.addCandidate(trip, m3, run,
          confidence: 0.9, rejectReason: 'time_conflict');
      h.addCandidate(trip, m4, run, confidence: 0.9);

      h.scheduleAndDrain(trip);
      final sg = h.suggestionRows(trip).single;
      expect(sg.mediaCandidates, [m1]);
      expect(sg.reasons['photoCount'], 1);
    });

    test('重算内容变化更新 pending 建议并递增 source_revision', () {
      final h = Harness();
      final trip = h.newTrip('重算更新');
      final run = h.publishRun(trip);
      final stayId = h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.scheduleAndDrain(trip);
      final sg1 = h.suggestionRows(trip).single;
      expect(sg1.suggestedLat, 39.9);

      // 同 anchor、中心坐标变化(模拟重算修正)。
      h.adb.db
          .execute('UPDATE stay SET center_lat = ? WHERE id = ?', [39.95, stayId]);
      final exec = h.scheduleAndDrain(trip);
      expect(exec.updated, 1);
      final sg2 = h.suggestionRows(trip).single;
      expect(sg2.sourceRevision, 2);
      expect(sg2.suggestedLat, 39.95);
      expect(sg2.status, SuggestionStatus.pending);
      final previous = sg2.reasons['previous'] as Map<String, Object?>;
      expect(previous['lat'], 39.9);
      expect(previous['sourceRevision'], 1);

      // 内容未再变化:不更新。
      final exec2 = h.scheduleAndDrain(trip);
      expect(exec2.updated, 0);
      expect(h.suggestionRows(trip).single.sourceRevision, 2);
    });

    test('changedRange 只处理与其搭界的停留', () {
      final h = Harness();
      final trip = h.newTrip('增量区间');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.addStay(run, trip, arrivalUtc: t1400, departureUtc: t1425);

      final exec = h.scheduleAndDrain(trip,
          changedRange: UtcRange(day0 + 14 * 3600000 + 5 * 60000,
              day0 + 15 * 3600000));
      expect(exec.created, 1);
      final sg = h.suggestionRows(trip).single;
      expect(sg.suggestedStartUtc, t1400);
    });

    test('生成完成后发布 JournalChanged 事件', () {
      final h = Harness();
      final trip = h.newTrip('事件');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.scheduleAndDrain(trip);
      final ev = h.events
          .where((e) => e.kind == AppEvent.journalChanged)
          .toList();
      expect(ev, isNotEmpty);
      expect(ev.last.payload['action'], 'suggestions_generated');
      expect(ev.last.tripId, trip);
    });

    test('listPending 分页返回待处理建议', () {
      final h = Harness();
      final trip = h.newTrip('分页');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.addStay(run, trip, arrivalUtc: t1400, departureUtc: t1425);
      h.scheduleAndDrain(trip);

      final p1 = h.m4.suggestionsQuery.listPending(trip, limit: 1);
      expect(p1.items, hasLength(1));
      expect(p1.hasMore, isTrue);
      expect(p1.items.first.suggestion.status, SuggestionStatus.pending);
      expect(p1.items.first.draftStep, isNull);
      final p2 = h.m4.suggestionsQuery.listPending(trip,
          cursor: p1.nextCursor, limit: 1);
      expect(p2.items, hasLength(1));
      expect(p2.items.first.suggestion.id, isNot(p1.items.first.suggestion.id));
      expect(p2.hasMore, isFalse);
    });

    test('模块任务循环 runOnePendingJob 领取并执行建议生成', () {
      final h = Harness();
      final trip = h.newTrip('任务循环');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.m4.suggestions.schedule(trip, ctx: h.ctx());
      expect(h.m4.runOnePendingJob(), isTrue);
      expect(h.m4.runOnePendingJob(), isFalse); // 无剩余任务
      expect(h.suggestionRows(trip), hasLength(1));
    });

    test('schedule 对不存在或已删除的旅行拒绝', () {
      final h = Harness();
      expect(() => h.m4.suggestions.schedule('trip_x', ctx: h.ctx()),
          throwsA(isA<InvalidInput>()));
      final trip = h.newTrip('待删');
      h.adb.db
          .execute('UPDATE trip SET deleted_at = ? WHERE id = ?', [1, trip]);
      expect(() => h.m4.suggestions.schedule(trip, ctx: h.ctx()),
          throwsA(isA<InvalidStateError>()));
    });
  });

  group('A06 确认幂等', () {
    (Harness, String, StepSuggestion, StepContent) setup() {
      final h = Harness();
      final trip = h.newTrip('确认');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      final m1 = h.addMedia(trip, normalizedTimeUtc: t1015);
      final m2 = h.addMedia(trip, normalizedTimeUtc: t1020);
      h.addCandidate(trip, m1, run, confidence: 0.8);
      h.addCandidate(trip, m2, run, confidence: 0.8);
      h.scheduleAndDrain(trip);
      final sg = h.suggestionRows(trip).single;
      final edits = StepContent(
        title: '胡同漫步',
        body: '下午的胡同',
        startUtc: t1000,
        endUtc: t1030,
        status: StepStatus.confirmed,
        media: [
          StepMediaInput(mediaId: m1, isCover: true),
          StepMediaInput(mediaId: m2, caption: '巷口'),
        ],
        tags: ['北京'],
      );
      return (h, trip, sg, edits);
    }

    test('确认创建 Step/媒体/来源关联/决定并置建议 accepted', () {
      final (h, trip, sg, edits) = setup();
      final conf = h.m4.organizer.confirmSuggestion(
          sg.id, edits, h.ctx(), expectedSourceRevision: 1);
      expect(conf.changed, isFalse);
      final step = conf.step!;
      expect(step.status, StepStatus.confirmed);
      expect(step.suggestionId, sg.id);
      expect(step.startUtc, t1000);
      expect(step.endUtc, t1030);
      expect(step.localDate, '2024-09-22');
      expect(step.timeZone, '+08:00');

      final detail = h.m4.query.getStep(step.id);
      expect(detail.media, hasLength(2));
      expect(detail.media[0].mediaId, edits.media![0].mediaId);
      expect(detail.media[0].isCover, isTrue);
      expect(detail.media[1].isCover, isFalse);
      expect(detail.media[1].caption, '巷口');
      expect(detail.links, hasLength(1));
      expect(detail.links.first.sourceType, StepSourceType.stay);
      expect(detail.links.first.sourceAnchor, sg.sourceAnchor);
      expect(detail.links.first.linkState, StepLinkState.linked);
      expect(detail.tags.map((t) => t.name), ['北京']);

      final decisions =
          h.adb.rows('SELECT * FROM suggestion_decision');
      expect(decisions, hasLength(1));
      expect(decisions.first['decision'], 'accepted');
      expect(decisions.first['result_step_id'], step.id);
      expect(h.suggestionRows(trip).single.status, SuggestionStatus.accepted);
    });

    test('双击确认(同一 requestId 重试)只创建一个足迹和一组媒体关联', () {
      final (h, _, sg, edits) = setup();
      final ctx = h.ctx();
      final c1 = h.m4.organizer.confirmSuggestion(
          sg.id, edits, ctx, expectedSourceRevision: 1);
      final c2 = h.m4.organizer.confirmSuggestion(
          sg.id, edits, ctx, expectedSourceRevision: 1);
      expect(c2.step!.id, c1.step!.id);
      expect(h.countRows('step'), 1);
      expect(h.countRows('step_media'), 2);
      expect(h.countRows('suggestion_decision'), 1);
    });

    test('并发确认(不同 requestId、相同编辑)返回原 Step', () {
      final (h, _, sg, edits) = setup();
      final c1 = h.m4.organizer.confirmSuggestion(
          sg.id, edits, h.ctx(), expectedSourceRevision: 1);
      final c2 = h.m4.organizer.confirmSuggestion(
          sg.id, edits, h.ctx(), expectedSourceRevision: 1);
      expect(c2.alreadyConfirmed, isTrue);
      expect(c2.step!.id, c1.step!.id);
      expect(c2.changed, isFalse);
      expect(h.countRows('step'), 1);
    });

    test('并发确认(不同编辑)抛 ConflictError 要求显式修改', () {
      final (h, _, sg, edits) = setup();
      h.m4.organizer.confirmSuggestion(
          sg.id, edits, h.ctx(), expectedSourceRevision: 1);
      final other = StepContent(
        title: '不同的标题',
        startUtc: t1000,
        endUtc: t1030,
        status: StepStatus.confirmed,
      );
      expect(
          () => h.m4.organizer.confirmSuggestion(
              sg.id, other, h.ctx(), expectedSourceRevision: 1),
          throwsA(isA<ConflictError>()));
      expect(h.countRows('step'), 1);
    });

    test('草稿反复进出复用同一份;确认提升草稿而非新建', () {
      final (h, trip, sg, edits) = setup();
      final d1 = h.m4.organizer.saveSuggestionDraft(sg.id, ctx: h.ctx());
      expect(d1.status, StepStatus.draft);
      expect(d1.suggestionId, sg.id);
      expect(d1.startUtc, t1000);
      expect(d1.localDate, '2024-09-22');

      final d2 = h.m4.organizer.saveSuggestionDraft(sg.id,
          patch: const StepPatch(title: '编辑中', body: '写了一点'),
          ctx: h.ctx());
      expect(d2.id, d1.id);
      expect(d2.revision, d1.revision + 1);
      expect(d2.title, '编辑中');
      expect(d2.body, '写了一点');

      // 建议保持 pending:草稿不消耗建议。
      expect(h.suggestionRows(trip).single.status, SuggestionStatus.pending);
      expect(h.countRows('step'), 1);

      final conf = h.m4.organizer.confirmSuggestion(
          sg.id, edits, h.ctx(), expectedSourceRevision: 1);
      expect(conf.step!.id, d1.id); // 提升草稿,同一足迹
      expect(conf.step!.status, StepStatus.confirmed);
      expect(h.countRows('step'), 1);
      expect(h.countRows('step_media'), 2);
    });

    test('draftId 校验:指向他建议或非草稿被拒绝', () {
      final (h, trip, sg, _) = setup();
      final d1 = h.m4.organizer.saveSuggestionDraft(sg.id, ctx: h.ctx());
      expect(
          () => h.m4.organizer.saveSuggestionDraft(sg.id,
              draftId: 'step_none', ctx: h.ctx()),
          throwsA(isA<InvalidInput>()));

      final manual = h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: '手动草稿',
              timeQuality: TimeQuality.dateOnly,
              localDate: '2024-09-22'),
          h.ctx());
      expect(
          () => h.m4.organizer.saveSuggestionDraft(sg.id,
              draftId: manual.id, ctx: h.ctx()),
          throwsA(isA<InvalidInput>()));

      // 正确的 draftId 复用。
      final d2 = h.m4.organizer.saveSuggestionDraft(sg.id,
          draftId: d1.id, patch: const StepPatch(title: 'x'), ctx: h.ctx());
      expect(d2.id, d1.id);
    });

    test('忽略建议不丢已编辑的草稿', () {
      final (h, trip, sg, _) = setup();
      final draft = h.m4.organizer.saveSuggestionDraft(sg.id, ctx: h.ctx());
      h.m4.organizer.dismissSuggestion(sg.id, h.ctx());

      // 草稿仍可从草稿列表打开。
      final detail = h.m4.query.getStep(draft.id);
      expect(detail.step.status, StepStatus.draft);
      final tl = h.m4.query.timeline(trip, includeDrafts: true);
      expect(tl.items.map((i) => i.step.id), contains(draft.id));

      // 已忽略建议的既有草稿可继续编辑;无草稿则不能再新建。
      final d2 = h.m4.organizer.saveSuggestionDraft(sg.id,
          patch: const StepPatch(title: '继续写'), ctx: h.ctx());
      expect(d2.id, draft.id);
    });

    test('已忽略建议不能直接确认;已接受建议不能再编辑草稿', () {
      final (h, _, sg, edits) = setup();
      h.m4.organizer.dismissSuggestion(sg.id, h.ctx());
      expect(
          () => h.m4.organizer.confirmSuggestion(
              sg.id, edits, h.ctx(), expectedSourceRevision: 1),
          throwsA(isA<InvalidStateError>()));

      final (h2, _, sg2, edits2) = setup();
      h2.m4.organizer.confirmSuggestion(
          sg2.id, edits2, h2.ctx(), expectedSourceRevision: 1);
      expect(
          () => h2.m4.organizer.saveSuggestionDraft(sg2.id, ctx: h2.ctx()),
          throwsA(isA<InvalidStateError>()));
      expect(
          () => h2.m4.organizer.dismissSuggestion(sg2.id, h2.ctx()),
          throwsA(isA<InvalidStateError>()));
    });

    test('带建议来源的草稿必须经 Organizer 确认', () {
      final (h, _, sg, _) = setup();
      final draft = h.m4.organizer.saveSuggestionDraft(sg.id, ctx: h.ctx());
      expect(() => h.m4.commands.confirmStep(draft.id, h.ctx()),
          throwsA(isA<InvalidStateError>()));
    });
  });

  group('source_revision 变化(编辑期间被重算)', () {
    test('冲突可见:返回差异预览,不写入、不消耗草稿;可另存独立足迹', () {
      final h = Harness();
      final trip = h.newTrip('冲突');
      final run = h.publishRun(trip);
      final stayId = h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.scheduleAndDrain(trip);
      final sg = h.suggestionRows(trip).single;

      final draft = h.m4.organizer.saveSuggestionDraft(sg.id,
          patch: const StepPatch(title: '写了很多', body: '正文'),
          ctx: h.ctx());

      // 编辑期间重算改变了建议(同 anchor,中心移动)。
      h.adb.db
          .execute('UPDATE stay SET center_lat = ? WHERE id = ?', [39.95, stayId]);
      h.scheduleAndDrain(trip);

      final edits = StepContent(
        title: '写了很多',
        body: '正文',
        startUtc: t1000,
        endUtc: t1030,
        status: StepStatus.confirmed,
      );
      final conf = h.m4.organizer.confirmSuggestion(
          sg.id, edits, h.ctx(), expectedSourceRevision: 1);
      expect(conf.changed, isTrue);
      expect(conf.step, isNull);
      expect(conf.sourceRevision, 2);
      expect(conf.previousSuggested!['lat'], 39.9);
      expect(conf.latestSuggested!['lat'], 39.95);

      // 未写入:建议仍 pending,草稿仍在。
      expect(h.suggestionRows(trip).single.status, SuggestionStatus.pending);
      expect(h.m4.query.getStep(draft.id).step.status, StepStatus.draft);
      expect(h.countRows('step'), 1);

      // 允许把编辑另存为独立足迹(普通创建路径),不丢草稿。
      final independent = h.m4.commands.createManualStep(
        trip,
        StepContent(
            title: '写了很多',
            body: '正文',
            startUtc: t1000,
            endUtc: t1030,
            status: StepStatus.confirmed),
        h.ctx(),
      );
      expect(independent.suggestionId, isNull);
      expect(h.countRows('step'), 2);
      expect(h.m4.query.getStep(draft.id).step.status, StepStatus.draft);

      // 用当前修订确认:提升草稿成功。
      final conf2 = h.m4.organizer.confirmSuggestion(
          sg.id, edits, h.ctx(), expectedSourceRevision: 2);
      expect(conf2.changed, isFalse);
      expect(conf2.step!.id, draft.id);
      expect(conf2.step!.status, StepStatus.confirmed);
    });
  });

  group('A05 用户内容不被覆盖', () {
    test('确认后的用户编辑在建议重算后保持不变', () {
      final h = Harness();
      final trip = h.newTrip('保护');
      final run = h.publishRun(trip);
      final stayId = h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.scheduleAndDrain(trip);
      final sg = h.suggestionRows(trip).single;
      final edits = StepContent(
          title: '原题',
          startUtc: t1000,
          endUtc: t1030,
          status: StepStatus.confirmed);
      final conf = h.m4.organizer.confirmSuggestion(
          sg.id, edits, h.ctx(), expectedSourceRevision: 1);
      final stepId = conf.step!.id;

      // 用户编辑正文、时间与人工坐标。
      final edited = h.m4.commands.updateStep(
          stepId,
          StepPatch(
              title: '我的标题',
              body: '我的正文',
              startUtc: t1000 + 60000,
              lat: 40.0,
              lng: 116.5),
          h.ctx(expectedRevision: 1));
      expect(edited.revision, 2);

      // 同 anchor 重算(中心移动):建议不再改写(已接受),足迹更不受影响。
      h.adb.db
          .execute('UPDATE stay SET center_lat = ? WHERE id = ?', [39.95, stayId]);
      final exec = h.scheduleAndDrain(trip);
      expect(exec.updated, 0);

      // anchor 变化(重算改变停留时间):产生新建议,不触碰既有足迹。
      final run2 = h.publishRun(trip);
      h.addStay(run2, trip,
          arrivalUtc: t1000, departureUtc: t1030 + 60000);
      final exec2 = h.scheduleAndDrain(trip);
      expect(exec2.created, 1);

      final detail = h.m4.query.getStep(stepId);
      expect(detail.step.title, '我的标题');
      expect(detail.step.body, '我的正文');
      expect(detail.step.startUtc, t1000 + 60000);
      expect(detail.step.lat, 40.0);
      expect(detail.step.lng, 116.5);
      expect(h.suggestionRows(trip), hasLength(2));
    });

    test('删除建议生成的足迹不自动再生同一个建议', () {
      final h = Harness();
      final trip = h.newTrip('不复活');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.scheduleAndDrain(trip);
      final sg = h.suggestionRows(trip).single;
      final conf = h.m4.organizer.confirmSuggestion(
          sg.id,
          StepContent(
              startUtc: t1000,
              endUtc: t1030,
              status: StepStatus.confirmed),
          h.ctx(),
          expectedSourceRevision: sg.sourceRevision);

      h.m4.commands.trashStep(conf.step!.id, h.ctx());
      final exec = h.scheduleAndDrain(trip);
      expect(exec.created, 0);
      expect(h.suggestionRows(trip), hasLength(1));
      expect(h.suggestionRows(trip).single.status, SuggestionStatus.accepted);
    });
  });

  group('A12 时间线', () {
    test('按日期分组、时间排序;无时间足迹进入时间未定分组', () {
      final h = Harness();
      final trip = h.newTrip('时间线');
      Step mk(String title, int start) => h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: title,
              startUtc: start,
              status: StepStatus.confirmed),
          h.ctx());
      final s2 = mk('早', day0 + 4 * 3600000); // 09-22 12:00 当地
      final s1 = mk('晚', t1000); // 09-22 18:00 当地
      final u1 = h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: '只有日期',
              timeQuality: TimeQuality.dateOnly,
              localDate: '2024-09-22',
              status: StepStatus.confirmed),
          h.ctx());
      final s3 = mk('次日', d23 + 3600000); // 09-23

      final tl = h.m4.query.timeline(trip);
      expect(tl.items.map((i) => i.step.id), [s2.id, s1.id, u1.id, s3.id]);
      expect(tl.items.map((i) => i.hasTime), [true, true, false, true]);
      expect(tl.items.map((i) => i.step.localDate),
          ['2024-09-22', '2024-09-22', '2024-09-22', '2024-09-23']);
    });

    test('草稿默认不进正式时间线;隐藏足迹默认不出现但保留', () {
      final h = Harness();
      final trip = h.newTrip('过滤');
      Step mk(String title, {String status = StepStatus.confirmed}) =>
          h.m4.commands.createManualStep(
              trip,
              StepContent(
                  title: title,
                  startUtc: t1000,
                  status: status),
              h.ctx());
      final confirmed = mk('正式');
      final draft = mk('草稿', status: StepStatus.draft);
      final hidden = mk('隐藏');
      h.m4.commands.setVisibility(hidden.id, StepVisibility.hidden, h.ctx());

      final tl = h.m4.query.timeline(trip);
      expect(tl.items.map((i) => i.step.id), [confirmed.id]);

      final tlDrafts = h.m4.query.timeline(trip, includeDrafts: true);
      expect(tlDrafts.items.map((i) => i.step.id),
          containsAll([confirmed.id, draft.id]));

      final tlHidden = h.m4.query.timeline(trip, includeHidden: true);
      expect(tlHidden.items.map((i) => i.step.id),
          containsAll([confirmed.id, hidden.id]));

      // 隐藏不删数据:详情可读,字段保留。
      final detail = h.m4.query.getStep(hidden.id);
      expect(detail.step.visibility, StepVisibility.hidden);
      expect(detail.step.title, '隐藏');
    });

    test('分页无重无漏', () {
      final h = Harness();
      final trip = h.newTrip('分页');
      final ids = <String>[];
      for (var i = 0; i < 12; i++) {
        final day = i ~/ 4; // 09-21 / 09-22 / 09-23
        final base = day == 0 ? d21 : (day == 1 ? day0 : d23);
        final step = h.m4.commands.createManualStep(
            trip,
            StepContent(
                title: '步 $i',
                startUtc: base + 10 * 3600000 + (i % 4) * 3600000,
                status: StepStatus.confirmed),
            h.ctx());
        ids.add(step.id);
      }

      final collected = <String>[];
      String? cursor;
      while (true) {
        final page = h.m4.query.timeline(trip, cursor: cursor, limit: 5);
        collected.addAll(page.items.map((i) => i.step.id));
        cursor = page.nextCursor;
        if (cursor == null) break;
      }
      expect(collected, hasLength(12));
      expect(collected.toSet(), ids.toSet());
      expect(collected.toSet().length, 12);

      // 全量单页与分页结果一致。
      final full = h.m4.query.timeline(trip, limit: 100);
      expect(full.items.map((i) => i.step.id).toSet(), ids.toSet());
    });

    test('软删除后不在时间线;restore 恢复且内容不变', () {
      final h = Harness();
      final trip = h.newTrip('回收站');
      final step = h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: '要删的',
              body: '内容',
              startUtc: t1000,
              status: StepStatus.confirmed),
          h.ctx());
      final trashed = h.m4.commands.trashStep(step.id, h.ctx());
      expect(trashed.isDeleted, isTrue);
      expect(h.m4.query.timeline(trip).items, isEmpty);

      final restored = h.m4.commands.restoreStep(step.id, h.ctx());
      expect(restored.isDeleted, isFalse);
      final tl = h.m4.query.timeline(trip);
      expect(tl.items, hasLength(1));
      expect(tl.items.first.step.body, '内容');
      expect(tl.items.first.step.title, '要删的');
    });

    test('dateRange 过滤', () {
      final h = Harness();
      final trip = h.newTrip('日期过滤');
      final s1 = h.m4.commands.createManualStep(
          trip,
          StepContent(
              startUtc: day0 + 4 * 3600000, status: StepStatus.confirmed),
          h.ctx());
      h.m4.commands.createManualStep(
          trip,
          StepContent(startUtc: d23 + 3600000, status: StepStatus.confirmed),
          h.ctx());
      final tl = h.m4.query.timeline(trip,
          dateRange: const LocalDateRange('2024-09-22', '2024-09-22'));
      expect(tl.items.map((i) => i.step.id), [s1.id]);
    });
  });

  group('手动足迹', () {
    test('只有日期没有时间可保存,进入时间未定分组', () {
      final h = Harness();
      final trip = h.newTrip('历史旅行');
      final step = h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: '多年前的游记',
              timeQuality: TimeQuality.dateOnly,
              localDate: '2019-07-01',
              status: StepStatus.confirmed),
          h.ctx());
      expect(step.startUtc, isNull);
      expect(step.endUtc, isNull);
      expect(step.timeQuality, TimeQuality.dateOnly);
      expect(step.lat, isNull); // 无 GPS
      final tl = h.m4.query.timeline(trip);
      expect(tl.items.first.step.id, step.id);
      expect(tl.items.first.hasTime, isFalse);
      expect(tl.items.first.step.localDate, '2019-07-01');
    });

    test('结束早于开始被拒绝', () {
      final h = Harness();
      final trip = h.newTrip('校验');
      expect(
          () => h.m4.commands.createManualStep(
              trip,
              StepContent(
                  startUtc: 1000,
                  endUtc: 999,
                  status: StepStatus.confirmed),
              h.ctx()),
          throwsA(isA<InvalidInput>()));
    });

    test('known 缺 startUtc、date_only 带时间均被拒绝', () {
      final h = Harness();
      final trip = h.newTrip('校验2');
      expect(
          () => h.m4.commands.createManualStep(
              trip,
              StepContent(
                  timeQuality: TimeQuality.known,
                  localDate: '2024-09-22',
                  status: StepStatus.confirmed),
              h.ctx()),
          throwsA(isA<InvalidInput>()));
      expect(
          () => h.m4.commands.createManualStep(
              trip,
              StepContent(
                  timeQuality: TimeQuality.dateOnly,
                  localDate: '2024-09-22',
                  startUtc: t1000,
                  status: StepStatus.confirmed),
              h.ctx()),
          throwsA(isA<InvalidInput>()));
    });

    test('无 GPS 可保存;unknown 时间质量 + 日期也可保存', () {
      final h = Harness();
      final trip = h.newTrip('无GPS');
      final step = h.m4.commands.createManualStep(
          trip,
          StepContent(
              timeQuality: TimeQuality.unknown,
              localDate: '2024-09-22',
              status: StepStatus.confirmed),
          h.ctx());
      expect(step.lat, isNull);
      expect(step.lng, isNull);
      expect(step.timeQuality, TimeQuality.unknown);
    });

    test('更新时间不静默重排 local_date;显式修改才变', () {
      final h = Harness();
      final trip = h.newTrip('不重排');
      final step = h.m4.commands.createManualStep(
          trip,
          StepContent(
              startUtc: t1000, status: StepStatus.confirmed),
          h.ctx());
      expect(step.localDate, '2024-09-22');
      final moved = h.m4.commands.updateStep(
          step.id,
          StepPatch(startUtc: d23 + 3600000),
          h.ctx(expectedRevision: 1));
      expect(moved.localDate, '2024-09-22'); // 不自动重排
      final moved2 = h.m4.commands.updateStep(
          step.id,
          StepPatch(startUtc: d23 + 3600000, localDate: '2024-09-23'),
          h.ctx(expectedRevision: 2));
      expect(moved2.localDate, '2024-09-23');
    });
  });

  group('媒体多引用(A16)', () {
    test('一张媒体被多个足迹引用;trash 一个不影响另一个', () {
      final h = Harness();
      final trip = h.newTrip('多引用');
      final mx = h.addMedia(trip, normalizedTimeUtc: t1015);
      final s1 = h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: '足迹一',
              startUtc: t1000,
              status: StepStatus.confirmed,
              media: [StepMediaInput(mediaId: mx, isCover: true)]),
          h.ctx());
      final s2 = h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: '足迹二',
              startUtc: t1200,
              status: StepStatus.confirmed,
              media: [StepMediaInput(mediaId: mx)]),
          h.ctx());
      expect(h.countRows('step_media', 'media_id = ?', [mx]), 2);

      h.m4.commands.trashStep(s1.id, h.ctx());
      // 另一足迹的关联不受影响。
      final detail2 = h.m4.query.getStep(s2.id);
      expect(detail2.media, hasLength(1));
      expect(detail2.media.first.mediaId, mx);
      expect(h.countRows('step_media', 'media_id = ?', [mx]), 2);
      // 回收站中的足迹仍能读出自己的关联。
      expect(h.m4.query.getStep(s1.id).media, hasLength(1));
    });
  });

  group('回收站旅行写防护', () {
    test('旅行进入回收站后,其足迹不可再编辑/换图/删除', () {
      final h = Harness();
      final trip = h.newTrip('被回收的旅行');
      final mx = h.addMedia(trip, normalizedTimeUtc: t1015);
      final step = h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: '足迹',
              startUtc: t1000,
              status: StepStatus.confirmed,
              media: [StepMediaInput(mediaId: mx)]),
          h.ctx());

      // 旅行软删除(模拟 M1 trash / 删除流程)。
      h.adb.db.execute(
          'UPDATE trip SET deleted_at = ? WHERE id = ?', [h.nowMs, trip]);

      expect(
          () => h.m4.commands.updateStep(step.id, StepPatch(title: '改名'),
              h.ctx(expectedRevision: step.revision)),
          throwsA(isA<InvalidStateError>()),
          reason: '回收站旅行的足迹不可编辑');
      expect(
          () => h.m4.commands.setMedia(
              step.id,
              [StepMediaInput(mediaId: mx)],
              h.ctx(expectedRevision: step.revision)),
          throwsA(isA<InvalidStateError>()),
          reason: '回收站旅行的足迹不可改关联');
      expect(
          () => h.m4.commands.trashStep(step.id, h.ctx()),
          throwsA(isA<InvalidStateError>()),
          reason: '回收站旅行的足迹不可再单独删除');
      expect(h.m4.query.getStep(step.id).step.title, '足迹',
          reason: '拒绝路径不得改动内容');
    });
  });

  group('创建入口媒体校验', () {
    test('createManualStep:不存在或重复的媒体关联被拒绝', () {
      final h = Harness();
      final trip = h.newTrip('校验媒体');
      final mx = h.addMedia(trip, normalizedTimeUtc: t1015);
      expect(
          () => h.m4.commands.createManualStep(
              trip,
              StepContent(
                  title: '不存在',
                  startUtc: t1000,
                  status: StepStatus.confirmed,
                  media: [StepMediaInput(mediaId: 'media_none')]),
              h.ctx()),
          throwsA(isA<InvalidInput>()));
      expect(
          () => h.m4.commands.createManualStep(
              trip,
              StepContent(
                  title: '重复',
                  startUtc: t1000,
                  status: StepStatus.confirmed,
                  media: [
                    StepMediaInput(mediaId: mx),
                    StepMediaInput(mediaId: mx)
                  ]),
              h.ctx()),
          throwsA(isA<InvalidInput>()));
      expect(h.countRows('step', '1=1'), 0, reason: '校验失败不产生足迹');
      expect(h.countRows('step_media', '1=1'), 0, reason: '不产生半截关联');
    });
  });

  group('整理队列 reviewQueue', () {
    test('聚合三类来源且不重复计数', () {
      final h = Harness();
      final trip = h.newTrip('整理');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.scheduleAndDrain(trip);

      // M3:一个媒体有两条被拒候选(应只出现一次);
      // 另一个媒体有决定(不出现)。
      final m5 = h.addMedia(trip, normalizedTimeUtc: t1015);
      h.addCandidate(trip, m5, run,
          confidence: 0.2, rejectReason: 'time_conflict');
      h.addCandidate(trip, m5, run,
          confidence: 0.3, rejectReason: 'low_confidence');
      final m6 = h.addMedia(trip, normalizedTimeUtc: t1020);
      final cand6 = h.addCandidate(trip, m6, run, confidence: 0.9);
      h.addDecision(trip, m6, cand6);

      // M2:一个 open 异常 + 一个已解决异常。
      h.addIssue(run, trip, 'teleport');
      h.addIssue(run, trip, 'duplicate', resolutionState: 'resolved');

      final page = h.m4.organizerQuery.reviewQueue(trip);
      expect(page.items, hasLength(3));
      final types = page.items.map((i) => i.type).toSet();
      expect(types, {'suggestion', 'media_match', 'track_issue'});

      final mediaItems =
          page.items.where((i) => i.type == 'media_match').toList();
      expect(mediaItems, hasLength(1));
      expect(mediaItems.first.id, 'md:$m5');
      expect(mediaItems.first.payload['mediaId'], m5);
      expect(mediaItems.first.allowedActions, isNotEmpty);

      final issueItems =
          page.items.where((i) => i.type == 'track_issue').toList();
      expect(issueItems, hasLength(1));
      expect(issueItems.first.reason, contains('teleport'));

      final sgItems =
          page.items.where((i) => i.type == 'suggestion').toList();
      expect(sgItems, hasLength(1));
      expect(sgItems.first.payload['stayDurationMs'], 30 * 60000);

      // 类型过滤。
      final onlyIssues = h.m4.organizerQuery.reviewQueue(trip,
          types: {'track_issue'});
      expect(onlyIssues.items.map((i) => i.type), everyElement('track_issue'));
    });

    test('跨三类来源分页无重无漏', () {
      final h = Harness();
      final trip = h.newTrip('队列分页');
      final run = h.publishRun(trip);
      for (var i = 0; i < 3; i++) {
        h.addStay(run, trip,
            arrivalUtc: t1000 + i * 3600000,
            departureUtc: t1000 + i * 3600000 + 30 * 60000);
      }
      h.scheduleAndDrain(trip); // 3 suggestions
      for (var i = 0; i < 3; i++) {
        final m = h.addMedia(trip, normalizedTimeUtc: t1015);
        h.addCandidate(trip, m, run,
            confidence: 0.2, rejectReason: 'time_conflict');
      }
      h.addIssue(run, trip, 'teleport');
      h.addIssue(run, trip, 'gap_suspect');

      final collected = <String>[];
      String? cursor;
      while (true) {
        final page = h.m4.organizerQuery.reviewQueue(trip,
            cursor: cursor, limit: 3);
        collected.addAll(page.items.map((i) => i.id));
        cursor = page.nextCursor;
        if (cursor == null) break;
      }
      expect(collected, hasLength(8));
      expect(collected.toSet().length, 8);
      final full = h.m4.organizerQuery.reviewQueue(trip, limit: 100);
      expect(full.items.map((i) => i.id).toSet(), collected.toSet());
    });
  });

  group('幂等与乐观并发', () {
    test('updateStep expectedRevision 不符抛 ConflictError', () {
      final h = Harness();
      final trip = h.newTrip('并发');
      final step = h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: 't', startUtc: t1000, status: StepStatus.confirmed),
          h.ctx());
      expect(
          () => h.m4.commands.updateStep(step.id,
              const StepPatch(title: 'x'), h.ctx(expectedRevision: 99)),
          throwsA(isA<ConflictError>()));
      // 修订对上后可更新。
      final ok = h.m4.commands.updateStep(step.id,
          const StepPatch(title: 'x'), h.ctx(expectedRevision: 1));
      expect(ok.title, 'x');
      expect(ok.revision, 2);
    });

    test('同一 requestId 复用于不同输入被拒绝', () {
      final h = Harness();
      final trip = h.newTrip('请求ID');
      final ctx = h.ctx();
      h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: 'A',
              timeQuality: TimeQuality.dateOnly,
              localDate: '2024-09-22',
              status: StepStatus.confirmed),
          ctx);
      expect(
          () => h.m4.commands.createManualStep(
              trip,
              StepContent(
                  title: 'B',
                  timeQuality: TimeQuality.dateOnly,
                  localDate: '2024-09-22',
                  status: StepStatus.confirmed),
              ctx),
          throwsA(isA<InvalidInput>()));
    });

    test('dismiss 重试幂等:同一决定,不追加决定行', () {
      final h = Harness();
      final trip = h.newTrip('忽略幂等');
      final run = h.publishRun(trip);
      h.addStay(run, trip, arrivalUtc: t1000, departureUtc: t1030);
      h.scheduleAndDrain(trip);
      final sg = h.suggestionRows(trip).single;

      final ctx = h.ctx();
      final d1 = h.m4.organizer.dismissSuggestion(sg.id, ctx);
      final d2 = h.m4.organizer.dismissSuggestion(sg.id, ctx);
      expect(d2.id, d1.id);
      // 新 requestId 的重复忽略也幂等:返回既有决定,不追加。
      final d3 = h.m4.organizer.dismissSuggestion(sg.id, h.ctx());
      expect(d3.id, d1.id);
      expect(h.countRows('suggestion_decision'), 1);
    });

    test('草稿自动保存:每次调用即存,修订递增', () {
      final h = Harness();
      final trip = h.newTrip('自动保存');
      final step = h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: '草稿',
              timeQuality: TimeQuality.dateOnly,
              localDate: '2024-09-22'),
          h.ctx());
      final s1 = h.m4.commands.saveDraft(
          step.id, const StepPatch(body: '第一段'), h.ctx());
      expect(s1.body, '第一段');
      final s2 = h.m4.commands.saveDraft(
          step.id, const StepPatch(body: '第一段第二段'), h.ctx());
      expect(s2.body, '第一段第二段');
      expect(s2.revision, s1.revision + 1);
      expect(h.m4.query.getStep(step.id).step.status, StepStatus.draft);
    });

    test('saveDraft 只适用于草稿;手动草稿 confirmStep 幂等', () {
      final h = Harness();
      final trip = h.newTrip('确认幂等');
      final step = h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: '草稿',
              timeQuality: TimeQuality.dateOnly,
              localDate: '2024-09-22'),
          h.ctx());
      final confirmed = h.m4.commands.confirmStep(step.id, h.ctx());
      expect(confirmed.status, StepStatus.confirmed);
      final again = h.m4.commands.confirmStep(step.id, h.ctx());
      expect(again.revision, confirmed.revision); // 已确认不重复提升
      expect(
          () => h.m4.commands.saveDraft(
              step.id, const StepPatch(body: 'x'), h.ctx()),
          throwsA(isA<InvalidStateError>()));
    });
  });

  group('媒体重排与可见性', () {
    test('setMedia 替换关联并检查修订与重复照片', () {
      final h = Harness();
      final trip = h.newTrip('选照片');
      final a = h.addMedia(trip, normalizedTimeUtc: t1010);
      final b = h.addMedia(trip, normalizedTimeUtc: t1015);
      final step = h.m4.commands.createManualStep(
        trip,
        StepContent(
            title: '足迹', startUtc: t1000, status: StepStatus.confirmed),
        h.ctx(),
      );

      final updated = h.m4.commands.setMedia(
        step.id,
        [StepMediaInput(mediaId: a, isCover: true), StepMediaInput(mediaId: b)],
        h.ctx(expectedRevision: step.revision),
      );
      expect(updated.revision, step.revision + 1);
      expect(h.m4.query.getStep(step.id).media.map((m) => m.mediaId), [a, b]);
      expect(h.m4.query.getStep(step.id).media.first.isCover, isTrue);
      expect(
        () => h.m4.commands.setMedia(
            step.id, [StepMediaInput(mediaId: a)],
            h.ctx(expectedRevision: step.revision)),
        throwsA(isA<ConflictError>()),
      );
      expect(
        () => h.m4.commands.setMedia(
            step.id,
            [StepMediaInput(mediaId: a), StepMediaInput(mediaId: a)],
            h.ctx()),
        throwsA(isA<InvalidInput>()),
      );
    });

    test('reorderMedia 重排并保留封面;非排列输入被拒绝', () {
      final h = Harness();
      final trip = h.newTrip('重排');
      final a = h.addMedia(trip, normalizedTimeUtc: t1010);
      final b = h.addMedia(trip, normalizedTimeUtc: t1015);
      final c = h.addMedia(trip, normalizedTimeUtc: t1020);
      final step = h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: '带照片',
              startUtc: t1000,
              status: StepStatus.confirmed,
              media: [
                StepMediaInput(mediaId: a),
                StepMediaInput(mediaId: b, isCover: true),
                StepMediaInput(mediaId: c),
              ]),
          h.ctx());

      h.m4.commands.reorderMedia(step.id, [c, a, b], h.ctx());
      final detail = h.m4.query.getStep(step.id);
      expect(detail.media.map((m) => m.mediaId), [c, a, b]);
      expect(
          detail.media.firstWhere((m) => m.mediaId == b).isCover, isTrue);

      expect(
          () => h.m4.commands.reorderMedia(step.id, [a], h.ctx()),
          throwsA(isA<InvalidInput>()));
      expect(
          () => h.m4.commands.reorderMedia(step.id, [a, b, c, c], h.ctx()),
          throwsA(isA<InvalidInput>()));
      expect(
          () => h.m4.commands.reorderMedia(step.id, [a, b, 'md_unknown'], h.ctx()),
          throwsA(isA<InvalidInput>()));
    });

    test('visibility 参数校验与乐观并发', () {
      final h = Harness();
      final trip = h.newTrip('可见性');
      final step = h.m4.commands.createManualStep(
          trip,
          StepContent(
              title: 'v', startUtc: t1000, status: StepStatus.confirmed),
          h.ctx());
      expect(
          () => h.m4.commands.setVisibility(step.id, 'ghost', h.ctx()),
          throwsA(isA<InvalidInput>()));
      expect(
          () => h.m4.commands.setVisibility(
              step.id, StepVisibility.hidden, h.ctx(expectedRevision: 9)),
          throwsA(isA<ConflictError>()));
      final hidden =
          h.m4.commands.setVisibility(step.id, StepVisibility.hidden, h.ctx());
      expect(hidden.revision, 2);
      expect(
          h.m4.commands
              .setVisibility(step.id, StepVisibility.visible, h.ctx())
              .visibility,
          StepVisibility.visible);
    });
  });
}
