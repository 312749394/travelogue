/// M1 测试:覆盖架构总览验收场景 A01—A04 中归属 M1 的部分、
/// 结束协议、GPX 导入、分页、幂等与恢复检查。
library;

import 'package:td_core/td_core.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:test/test.dart';

// ---------------------------------------------------------------------------
// 假实现
// ---------------------------------------------------------------------------

class FakeLocation implements LocationAdapter {
  LocationPermissionStatus status = LocationPermissionStatus.granted;

  @override
  Future<LocationPermissionStatus> permissionStatus() async => status;

  /// 测试假实现不支持后台权限,前台记录照常进行。
  @override
  Future<bool> requestBackgroundPermission() async => false;
}

enum StartBehavior { confirm, reject, unconfirmed }

class FakeCollector implements NativeCollector {
  StartBehavior startBehavior = StartBehavior.confirm;
  String? failPauseReason;
  String? failResumeReason;
  String? failStopReason;

  final tokens = <String, String>{}; // operationId → nativeSessionToken
  final running = <String>{};
  final paused = <String>{};

  @override
  Future<CollectorStartOutcome> start(
      String operationId, CollectorConfig config) async {
    switch (startBehavior) {
      case StartBehavior.confirm:
        final token = 'native-$operationId';
        tokens[operationId] = token;
        running.add(token);
        return CollectorStarted(token);
      case StartBehavior.reject:
        return const CollectorStartRejected('bg_start_restricted');
      case StartBehavior.unconfirmed:
        return const CollectorStartUnconfirmed();
    }
  }

  @override
  Future<CollectorOpOutcome> pause(String nativeSessionToken) async {
    if (failPauseReason != null) return CollectorOpFailed(failPauseReason!);
    running.remove(nativeSessionToken);
    paused.add(nativeSessionToken);
    return const CollectorOpConfirmed();
  }

  @override
  Future<CollectorOpOutcome> resume(String nativeSessionToken) async {
    if (failResumeReason != null) return CollectorOpFailed(failResumeReason!);
    paused.remove(nativeSessionToken);
    running.add(nativeSessionToken);
    return const CollectorOpConfirmed();
  }

  @override
  Future<CollectorOpOutcome> stop(
      String nativeSessionToken, String operationId) async {
    if (failStopReason != null) return CollectorOpFailed(failStopReason!);
    running.remove(nativeSessionToken);
    paused.remove(nativeSessionToken);
    return const CollectorOpConfirmed();
  }

  @override
  CollectorNativeStatus? statusOf(String operationId) {
    final token = tokens[operationId];
    if (token == null) return null;
    return CollectorNativeStatus(
      operationId: operationId,
      nativeSessionToken: token,
      running: running.contains(token),
      paused: paused.contains(token),
    );
  }
}

class MemoryFiles implements FileAdapter {
  final files = <String, List<int>>{};

  @override
  Future<List<int>> readAsBytes(String fileRef) async {
    final bytes = files[fileRef];
    if (bytes == null) throw Exception('file not found: $fileRef');
    return bytes;
  }
}

// ---------------------------------------------------------------------------
// 测试装配
// ---------------------------------------------------------------------------

class Harness {
  final AppDatabase adb = AppDatabase.memory();
  late final EventBus bus;
  final FakeLocation location = FakeLocation();
  final FakeCollector collector = FakeCollector();
  final MemoryFiles files = MemoryFiles();
  late final M1RecordingModule m1;
  final events = <AppEvent>[];
  var nowMs = 1726960000000; // 2024-09-22 00:00:00 UTC 附近

  Harness() {
    bus = EventBus(clock: () => nowMs);
    m1 = M1RecordingModule(
      adb: adb,
      bus: bus,
      location: location,
      collector: collector,
      files: files,
      clock: () => nowMs,
    );
    m1.migrate();
    bus.subscribe(events.add);
  }

  CommandContext ctx({int? expectedRevision}) => CommandContext(
      requestId: newRequestId(), expectedRevision: expectedRevision);

  void advanceMs(int ms) => nowMs += ms;

  Future<Trip> createTrip(String title,
      {int? plannedStartUtc, int? plannedEndUtc}) async {
    final r = await m1.tripCommands.create(
      TripCreateInput(
          title: title,
          plannedStartUtc: plannedStartUtc,
          plannedEndUtc: plannedEndUtc),
      ctx(),
    );
    return r.value;
  }

  /// 开始记录并等待原生确认,返回会话 ID。
  Future<String> startRecording(String tripId) async {
    final r = await m1.flow.start(tripId, const CollectorConfig(), ctx());
    expect(r.value.ok, isTrue, reason: '启动应成功:${r.value.toJson()}');
    return r.value.sessionId!;
  }

  TrackObservation obs(int capturedAt, String key, {double? lat, double? lng}) {
    return TrackObservation(
      capturedAtUtc: capturedAt,
      lat: lat ?? 30.25 + capturedAt % 7 * 0.0001,
      lng: lng ?? 120.15,
      sourceKey: key,
    );
  }
}

void main() {
  group('Trip 命令与查询', () {
    test('创建:未来日期为草稿,当前为进行中', () async {
      final h = Harness();
      final future = h.createTrip('明年计划', plannedStartUtc: h.nowMs + 86400000);
      final now = h.createTrip('杭州慢游');
      expect((await future).phase, 'draft');
      expect((await now).phase, 'active');
    });

    test('标题为空被拒', () async {
      final h = Harness();
      expect(
        () => h.m1.tripCommands
            .create(const TripCreateInput(title: '  '), h.ctx()),
        throwsA(isA<InvalidInput>()),
      );
    });

    test('更新:revision 冲突抛 ConflictError', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final ok = await h.m1.tripCommands.update(
          trip.id, const TripPatch(notes: '第一次'), h.ctx(expectedRevision: 1));
      expect(ok.value.notes, '第一次');
      expect(ok.value.revision, 2);
      expect(
        () => h.m1.tripCommands.update(
            trip.id, const TripPatch(notes: 'x'), h.ctx(expectedRevision: 1)),
        throwsA(isA<ConflictError>()),
      );
    });

    test('reopen 仅限 finished,且不自动开始记录', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      // active 不能 reopen。
      expect(
        () => h.m1.tripCommands.reopen(trip.id, h.ctx()),
        throwsA(isA<InvalidStateError>()),
      );
      await h.m1.flow.finish(trip.id, h.ctx());
      final reopened = await h.m1.tripCommands.reopen(trip.id, h.ctx());
      expect(reopened.value.phase, 'active');
      expect(reopened.value.actualEndUtc, isNull);
      // 重开后没有任何会话被创建。
      expect(h.m1.recordingQuery.currentOpenSession(), isNull);
    });

    test('trash 触发回调一次,restore 恢复;列表默认过滤软删除', () async {
      final h = Harness();
      var trashed = 0;
      final adb = h.adb;
      final bus = h.bus;
      final m1 = M1RecordingModule(
        adb: adb,
        bus: bus,
        location: h.location,
        collector: h.collector,
        files: h.files,
        clock: () => h.nowMs,
        onTripTrashed: (_) => trashed++,
      );
      m1.migrate();
      final trip = await h.createTrip('杭州慢游');
      await m1.tripCommands.trash(trip.id, h.ctx());
      await m1.tripCommands.trash(trip.id, h.ctx()); // 重复 trash 幂等
      expect(trashed, 1);
      expect(m1.tripQuery.list().items.where((t) => t.id == trip.id), isEmpty);
      final restored = await m1.tripCommands.restore(trip.id, h.ctx());
      expect(restored.value.deletedAt, isNull);
      expect(m1.tripQuery.list().items.map((t) => t.id), contains(trip.id));
    });

    test('回收站:未关闭会话的旅行拒绝删除,结束后可删除', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      await h.startRecording(trip.id);

      // 有未关闭会话:trash 拒绝,否则 purge 删掉会话行后原生采集器无法停止。
      expect(
        () => h.m1.tripCommands.trash(trip.id, h.ctx()),
        throwsA(isA<InvalidStateError>()),
      );
      expect(
        h.adb.rows('SELECT deleted_at FROM trip WHERE id = ?',
            [trip.id]).first['deleted_at'],
        isNull,
        reason: '拒绝路径不得产生软删除',
      );

      await h.m1.flow.finish(trip.id, h.ctx());
      final result = await h.m1.tripCommands.trash(trip.id, h.ctx());
      expect(result.warnings, const []);
      expect(
          h.m1.tripQuery.list().items.where((t) => t.id == trip.id), isEmpty);
    });

    test('pause/resume/closeSession 成功后写入 cmd_dedupe 结果', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final s = await h.startRecording(trip.id);

      String? dedupeResult(String requestId) {
        final rows = h.adb.rows(
            'SELECT result_json FROM cmd_dedupe WHERE request_id = ?',
            [requestId]);
        return rows.isEmpty ? null : rows.first['result_json'] as String?;
      }

      final pauseCtx = h.ctx();
      await h.m1.flow.pause(s, pauseCtx);
      expect(dedupeResult(pauseCtx.requestId), isNotNull,
          reason: 'pause 成功必须落 cmd_dedupe 结果,否则同 requestId 重试整条重跑');

      final resumeCtx = h.ctx();
      await h.m1.flow.resume(s, resumeCtx);
      expect(dedupeResult(resumeCtx.requestId), isNotNull);

      final closeCtx = h.ctx();
      await h.m1.flow.closeSession(s, closeCtx);
      expect(dedupeResult(closeCtx.requestId), isNotNull);
    });

    test('迁移 v2:raw_track_point.ingest_seq 全局索引存在', () {
      final h = Harness();
      final names = h.adb.rows(
          "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'idx_point_ingest_seq'");
      expect(names, hasLength(1),
          reason: '入库水位按全局 MAX(ingest_seq) 取值,无索引会随点数线性变慢');
    });

    test('pruneCommandDedupe 清理过期记录,保留窗口内记录', () {
      final h = Harness();
      final old = h.nowMs - 40 * 24 * 60 * 60 * 1000;
      h.adb.db.execute(
        "INSERT INTO cmd_dedupe (request_id, input_hash, result_json, created_at) "
        "VALUES ('old-req', 'hash-old', NULL, ?)",
        [old],
      );
      h.adb.db.execute(
        "INSERT INTO cmd_dedupe (request_id, input_hash, result_json, created_at) "
        "VALUES ('new-req', 'hash-new', NULL, ?)",
        [h.nowMs],
      );

      final deleted = h.m1.pruneCommandDedupe();
      expect(deleted, 1);
      expect(
          h.adb.rows(
              "SELECT request_id FROM cmd_dedupe WHERE request_id = 'old-req'"),
          isEmpty,
          reason: '过期幂等记录被清理,表不再无界增长');
      expect(
          h.adb.rows(
              "SELECT request_id FROM cmd_dedupe WHERE request_id = 'new-req'"),
          hasLength(1),
          reason: '保留窗口内的记录不受影响');
    });

    test('列表分页无重无漏', () async {
      final h = Harness();
      for (var i = 0; i < 5; i++) {
        await h.createTrip('旅行$i');
        h.advanceMs(10);
      }
      final seen = <String>[];
      var cursor = await _page(h);
      seen.addAll(cursor.$1);
      while (cursor.$2 != null) {
        cursor = await _page(h, cursor.$2);
        seen.addAll(cursor.$1);
      }
      expect(seen.length, 5);
      expect(seen.toSet().length, 5);
    });

    test('命令幂等:同 requestId 同输入返回相同结果;不同输入拒绝', () async {
      final h = Harness();
      final c = h.ctx();
      final input = const TripCreateInput(title: '杭州慢游');
      final r1 = await h.m1.tripCommands.create(input, c);
      final r2 = await h.m1.tripCommands.create(input, c);
      expect(r2.value.id, r1.value.id);
      expect(
        () => h.m1.tripCommands.create(const TripCreateInput(title: '另一个'), c),
        throwsA(isA<InvalidInput>()),
      );
    });
  });

  group('A01 会话唯一性与启动协议', () {
    test('双击开始只有一个会话;换旅行被拒;关闭后释放所有权', () async {
      final h = Harness();
      final t1 = await h.createTrip('杭州慢游');
      final t2 = await h.createTrip('大理的风');
      final s1 = await h.startRecording(t1.id);
      // 同旅行重复开始:同一会话,不产生第二个。
      final again =
          await h.m1.flow.start(t1.id, const CollectorConfig(), h.ctx());
      expect(again.value.sessionId, s1);
      expect(again.warnings, contains('session_already_active'));
      expect(
        h.adb.rows('SELECT * FROM recording_session').length,
        1,
        reason: '全应用仍只有一个会话',
      );
      // 其他旅行开始被拒并指明占用者。
      expect(
        () => h.m1.flow.start(t2.id, const CollectorConfig(), h.ctx()),
        throwsA(isA<InvalidStateError>()),
      );
      // 关闭会话释放所有权;旅行保持进行中。
      await h.m1.flow.closeSession(s1, h.ctx());
      final detail = h.m1.tripQuery.get(t1.id);
      expect(detail.trip.phase, 'active');
      expect(detail.openSession, isNull);
      final s2 = await h.startRecording(t2.id);
      expect(s2, isNot(equals(s1)));
    });

    test('启动被原生拒绝:转 blocked,如实上报,不显示正常记录', () async {
      final h = Harness();
      h.collector.startBehavior = StartBehavior.reject;
      final trip = await h.createTrip('杭州慢游');
      final r =
          await h.m1.flow.start(trip.id, const CollectorConfig(), h.ctx());
      expect(r.value.ok, isFalse);
      expect(r.value.state, 'blocked');
      expect(r.value.blockedReason, 'native:bg_start_restricted');
      final status = await h.m1.recordingQuery.observe(r.value.sessionId!);
      expect(status.state, 'blocked');
      expect(status.allowedActions, contains('start'));
      // 旅行本身创建成功且未被删除。
      expect(h.m1.tripQuery.get(trip.id).trip.phase, 'active');
    });

    test('权限被拒:转 blocked 并携带原因', () async {
      final h = Harness();
      h.location.status = LocationPermissionStatus.denied;
      final trip = await h.createTrip('杭州慢游');
      final r =
          await h.m1.flow.start(trip.id, const CollectorConfig(), h.ctx());
      expect(r.value.ok, isFalse);
      expect(r.value.state, 'blocked');
      expect(r.value.blockedReason, 'permission:denied');
      expect(h.collector.tokens, isEmpty, reason: '被拒时不得调用原生采集器');
    });

    test('确认丢失保持 starting 可重试', () async {
      final h = Harness();
      h.collector.startBehavior = StartBehavior.unconfirmed;
      final trip = await h.createTrip('杭州慢游');
      final r =
          await h.m1.flow.start(trip.id, const CollectorConfig(), h.ctx());
      expect(r.value.state, 'starting');
      expect(r.value.ok, isFalse);
      // 原生稍后恢复:同一会话重试成功。
      h.collector.startBehavior = StartBehavior.confirm;
      final r2 =
          await h.m1.flow.start(trip.id, const CollectorConfig(), h.ctx());
      expect(r2.value.sessionId, r.value.sessionId);
      expect(r2.value.state, 'recording');
    });

    test('已结束旅行开始记录被拒', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      await h.m1.flow.finish(trip.id, h.ctx());
      expect(
        () => h.m1.flow.start(trip.id, const CollectorConfig(), h.ctx()),
        throwsA(isA<InvalidStateError>()),
      );
    });
  });

  group('A02 入库协议', () {
    test('appendBatch 落盘成功才确认;重复批次幂等', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final s = await h.startRecording(trip.id);
      final token = h.collector.tokens.values.first;
      final ack = await h.m1.trackIngest.appendBatch(
          token,
          [
            h.obs(h.nowMs, 'k1'),
            h.obs(h.nowMs + 1000, 'k2'),
            h.obs(h.nowMs + 2000, 'k3'),
          ],
          'batch-1');
      expect(ack.batchError, isNull);
      expect(ack.accepted, 3);
      // ack 与库内状态一致:确认返回时点已可查。
      expect(
        h.adb.rows(
            'SELECT * FROM raw_track_point WHERE session_id = ?', [s]).length,
        3,
      );
      expect(ack.tripWatermark, 3);
      // 相同批次重发:相同 ack,不重复插入。
      final ack2 = await h.m1.trackIngest.appendBatch(
          token,
          [
            h.obs(h.nowMs, 'k1'),
            h.obs(h.nowMs + 1000, 'k2'),
            h.obs(h.nowMs + 2000, 'k3'),
          ],
          'batch-1');
      expect(ack2.accepted, ack.accepted);
      expect(ack2.persistedThroughIngestSeq, ack.persistedThroughIngestSeq);
      expect(
        h.adb.rows('SELECT * FROM raw_track_point').length,
        3,
      );
    });

    test('非法点拒收并说明原因,合法点照常入库', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      await h.startRecording(trip.id);
      final token = h.collector.tokens.values.first;
      final ack = await h.m1.trackIngest.appendBatch(
          token,
          [
            h.obs(h.nowMs, 'ok1'),
            TrackObservation(capturedAtUtc: 0, sourceKey: 'bad-time'),
            TrackObservation(
                capturedAtUtc: h.nowMs,
                lat: 123,
                lng: 120,
                sourceKey: 'bad-lat'),
            h.obs(h.nowMs, 'ok1'), // 批内重复
          ],
          'batch-2');
      expect(ack.accepted, 1);
      expect(ack.rejected.length, 3);
      expect(
          ack.rejected.map((r) => r.reason),
          containsAll(
              ['invalid_captured_at', 'invalid_lat', 'duplicate_in_batch']));
    });

    test('未知 token 与已关闭会话如实区分', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final s = await h.startRecording(trip.id);
      final token = h.collector.tokens.values.first;
      await h.m1.flow.closeSession(s, h.ctx());
      final closed = await h.m1.trackIngest
          .appendBatch(token, [h.obs(h.nowMs, 'x')], 'batch-3');
      expect(closed.batchError, 'session_closed');
      final unknown = await h.m1.trackIngest
          .appendBatch('no-such-token', [h.obs(h.nowMs, 'x')], 'batch-4');
      expect(unknown.batchError, 'unknown_session');
    });
  });

  group('A03 暂停与缺口', () {
    test('暂停打开缺口;迟到点按采集时间入库且落在缺口内;恢复关闭缺口', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final s = await h.startRecording(trip.id);
      final token = h.collector.tokens.values.first;
      await h.m1.trackIngest.appendBatch(
          token, [h.obs(h.nowMs, 'k1'), h.obs(h.nowMs + 5000, 'k2')], 'b1');

      h.advanceMs(60 * 1000);
      final pauseAt = h.nowMs;
      final paused = await h.m1.flow.pause(s, h.ctx());
      expect(paused.value.state, 'paused');
      expect(paused.value.ok, isTrue);

      // 暂停期间原生补交"暂停确认前一刻采集"的迟到点:必须入库。
      h.advanceMs(30 * 1000);
      final lateAt = pauseAt + 5000;
      final late = await h.m1.trackIngest
          .appendBatch(token, [h.obs(lateAt, 'late1')], 'b-late');
      expect(late.accepted, 1, reason: '暂停期间的迟到数据按采集时间处理');

      final gaps = h.m1.recordingQuery.gapsForSession(s);
      expect(gaps.length, 1);
      expect(gaps.first.reason, 'user_pause');
      expect(gaps.first.isOpen, isTrue);
      // 迟到点的采集时间被缺口覆盖(M2 据此不跨缺口补线)。
      expect(gaps.first.startUtc, lessThanOrEqualTo(lateAt));

      h.advanceMs(60 * 1000);
      final resumed = await h.m1.flow.resume(s, h.ctx());
      expect(resumed.value.state, 'recording');
      final closed = h.m1.recordingQuery.gapsForSession(s);
      expect(closed.first.isOpen, isFalse);
      expect(closed.first.endUtc, greaterThanOrEqualTo(closed.first.startUtc));
    });

    test('原生暂停失败:保持 pausing 可重试;恢复后成功', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final s = await h.startRecording(trip.id);
      h.collector.failPauseReason = 'collector_busy';
      final failed = await h.m1.flow.pause(s, h.ctx());
      expect(failed.value.state, 'pausing');
      expect(failed.value.ok, isFalse);
      expect(failed.warnings, contains('pause_failed_retryable'));
      expect(h.m1.recordingQuery.gapsForSession(s), isEmpty,
          reason: '未确认不打开缺口');
      h.collector.failPauseReason = null;
      final ok = await h.m1.flow.pause(s, h.ctx());
      expect(ok.value.state, 'paused');
      expect(ok.value.ok, isTrue);
    });

    test('恢复的幂等与状态约束', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final s = await h.startRecording(trip.id);
      // recording 状态重复恢复:幂等成功并提示。
      final again = await h.m1.flow.resume(s, h.ctx());
      expect(again.value.ok, isTrue);
      expect(again.warnings, contains('already_recording'));
      // 已停止的会话不能恢复。
      await h.m1.flow.closeSession(s, h.ctx());
      expect(
        () => h.m1.flow.resume(s, h.ctx()),
        throwsA(isA<InvalidStateError>()),
      );
    });
  });

  group('A04 晚到位置与水位', () {
    test('采集时间早于已入库点仍正常入库,水位按 ingest_seq 前进', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      await h.startRecording(trip.id);
      final token = h.collector.tokens.values.first;
      await h.m1.trackIngest.appendBatch(token,
          [h.obs(h.nowMs + 10000, 'k1'), h.obs(h.nowMs + 20000, 'k2')], 'b1');
      final lateAck = await h.m1.trackIngest
          .appendBatch(token, [h.obs(h.nowMs, 'k0')], 'b2');
      expect(lateAck.accepted, 1);
      expect(lateAck.tripWatermark, 3);
      // readNew 按 ingest_seq 递增:k0 虽然采集时间最早,但入库序最大。
      final batch = h.m1.trackQuery.readNew(0);
      expect(batch.points.map((p) => p.sourceKey).toList(), ['k1', 'k2', 'k0']);
      // 原始采集时间未被改写。
      expect(batch.points.last.capturedAtUtc, h.nowMs);
    });
  });

  group('结束旅行', () {
    test('无会话直接完成;TripFinished 只发一次', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final r = await h.m1.flow.finish(trip.id, h.ctx());
      expect(r.value.ok, isTrue);
      expect(r.value.tripPhase, 'finished');
      expect(
        h.events.where((e) => e.kind == AppEvent.tripFinished).length,
        1,
      );
      final again = await h.m1.flow.finish(trip.id, h.ctx());
      expect(again.warnings, contains('already_finished'));
      expect(h.events.where((e) => e.kind == AppEvent.tripFinished).length, 1);
      final detail = h.m1.tripQuery.get(trip.id);
      expect(detail.trip.phase, 'finished');
      expect(detail.trip.actualEndUtc, isNotNull);
    });

    test('有会话走关闭协议:会话 stopped 与旅行 finished 同批完成', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final s = await h.startRecording(trip.id);
      final token = h.collector.tokens.values.first;
      await h.m1.trackIngest.appendBatch(token, [h.obs(h.nowMs, 'k1')], 'b1');
      final r = await h.m1.flow.finish(trip.id, h.ctx());
      expect(r.value.ok, isTrue);
      expect(r.value.state, 'stopped');
      expect(h.m1.recordingQuery.byId(s)!.state, 'stopped');
      expect(h.m1.tripQuery.get(trip.id).trip.phase, 'finished');
      expect(h.events.where((e) => e.kind == AppEvent.tripFinished).length, 1);
      // 结束不等待照片/地图:无其他副作用即返回。
      expect(h.collector.running, isEmpty);
    });

    test('原生停止失败:保持 stopping、旅行未结束;重试后成功', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final s = await h.startRecording(trip.id);
      h.collector.failStopReason = 'system_busy';
      final failed = await h.m1.flow.finish(trip.id, h.ctx());
      expect(failed.value.ok, isFalse);
      expect(failed.value.state, 'stopping');
      expect(h.m1.tripQuery.get(trip.id).trip.phase, 'active',
          reason: '停止未确认不得提前显示已结束');
      expect(h.events.where((e) => e.kind == AppEvent.tripFinished), isEmpty);
      h.collector.failStopReason = null;
      final ok = await h.m1.flow.finish(trip.id, h.ctx());
      expect(ok.value.ok, isTrue);
      expect(h.m1.recordingQuery.byId(s)!.state, 'stopped');
      expect(h.events.where((e) => e.kind == AppEvent.tripFinished).length, 1);
    });

    test('blocked 会话(未拿到原生 token)也能结束', () async {
      final h = Harness();
      h.collector.startBehavior = StartBehavior.reject;
      final trip = await h.createTrip('杭州慢游');
      final r =
          await h.m1.flow.start(trip.id, const CollectorConfig(), h.ctx());
      expect(r.value.state, 'blocked');
      final finished = await h.m1.flow.finish(trip.id, h.ctx());
      expect(finished.value.ok, isTrue);
      expect(h.m1.recordingQuery.byId(r.value.sessionId!)!.state, 'stopped');
    });
  });

  group('GPX 导入', () {
    Future<String> gpxOf(List<String> points) async {
      final body = points.map((p) => '  $p').join('\n');
      return '<?xml version="1.0" encoding="UTF-8"?>\n'
          '<gpx version="1.1" creator="test">\n<trk><trkseg>\n$body\n</trkseg></trk>\n</gpx>';
    }

    test('有时间的点入库并更新水位;任务结果带待分析区间', () async {
      final h = Harness();
      final trip = await h.createTrip('历史轨迹');
      final gpx = await gpxOf([
        '<trkpt lat="30.25" lon="120.15"><ele>12.5</ele><time>2024-09-21T02:00:00Z</time></trkpt>',
        '<trkpt lat="30.26" lon="120.16"><time>2024-09-21T02:10:00Z</time></trkpt>',
        '<trkpt lat="30.27" lon="120.17"><time>2024-09-21T02:20:00+08:00</time></trkpt>',
      ]);
      h.files.files['a.gpx'] = gpx.codeUnits;
      final ref = await h.m1.trackImport
          .importGpx('a.gpx', GpxImportOptions(tripId: trip.id), h.ctx());
      expect(ref.state, 'succeeded');
      final detail = h.m1.tripQuery.get(trip.id);
      expect(detail.rawPointCount, 3);
      expect(detail.trip.phase, 'active', reason: '导入历史不自动开始记录');
      final job = h.m1.jobs.byId(ref.jobId)!;
      final result = job.result!;
      expect(result, contains('"pendingRanges"'));
      // 无时间冒充:没有点被拒,时区偏移正确换算。
      final rows =
          h.adb.rows('SELECT * FROM raw_track_point ORDER BY ingest_seq');
      expect(rows.length, 3);
      // 2024-09-21T02:20:00+08:00 → 2024-09-20T18:20:00Z,换算后早于其余点。
      expect(rows.first['captured_at_utc'],
          DateTime.parse('2024-09-20T18:20:00Z').millisecondsSinceEpoch,
          reason: '带时区偏移的时间换算为 UTC 后按时间升序最先入库');
      final imports = h.adb.rows('SELECT * FROM import_source');
      expect(imports.single['time_quality'], 'known');
    });

    test('GPX 海拔做有限性校验:非有限值按缺失处理', () async {
      final h = Harness();
      final trip = await h.createTrip('海拔校验');
      final gpx = await gpxOf([
        '<trkpt lat="30.25" lon="120.15"><ele>12.5</ele><time>2024-09-21T02:00:00Z</time></trkpt>',
        '<trkpt lat="30.26" lon="120.16"><ele>Infinity</ele><time>2024-09-21T02:10:00Z</time></trkpt>',
        '<trkpt lat="30.27" lon="120.17"><ele>NaN</ele><time>2024-09-21T02:20:00Z</time></trkpt>',
      ]);
      h.files.files['ele.gpx'] = gpx.codeUnits;
      await h.m1.trackImport
          .importGpx('ele.gpx', GpxImportOptions(tripId: trip.id), h.ctx());
      final rows =
          h.adb.rows('SELECT altitude FROM raw_track_point ORDER BY ingest_seq');
      expect(rows.length, 3);
      expect(rows[0]['altitude'], 12.5);
      expect(rows[1]['altitude'], isNull, reason: 'Infinity 不得原样入库');
      expect(rows[2]['altitude'], isNull, reason: 'NaN 不得原样入库');
    });

    test('无时间的点不进入时间线,只记 import_source', () async {
      final h = Harness();
      final trip = await h.createTrip('无时间轨迹');
      final gpx = await gpxOf([
        '<trkpt lat="30.25" lon="120.15"></trkpt>',
        '<trkpt lat="30.26" lon="120.16"></trkpt>',
      ]);
      h.files.files['b.gpx'] = gpx.codeUnits;
      await h.m1.trackImport
          .importGpx('b.gpx', GpxImportOptions(tripId: trip.id), h.ctx());
      expect(h.m1.tripQuery.get(trip.id).rawPointCount, 0);
      final imports = h.adb.rows('SELECT * FROM import_source');
      expect(imports.single['time_quality'], 'none');
      expect(imports.single['point_count'], 2);
    });

    test('混合时间质量为 partial', () async {
      final h = Harness();
      final trip = await h.createTrip('混合');
      final gpx = await gpxOf([
        '<trkpt lat="30.25" lon="120.15"><time>2024-09-21T02:00:00Z</time></trkpt>',
        '<trkpt lat="30.26" lon="120.16"></trkpt>',
      ]);
      h.files.files['c.gpx'] = gpx.codeUnits;
      await h.m1.trackImport
          .importGpx('c.gpx', GpxImportOptions(tripId: trip.id), h.ctx());
      expect(h.adb.rows('SELECT * FROM import_source').single['time_quality'],
          'partial');
    });

    test('同一文件重复导入幂等', () async {
      final h = Harness();
      final trip = await h.createTrip('重复导入');
      final gpx = await gpxOf([
        '<trkpt lat="30.25" lon="120.15"><time>2024-09-21T02:00:00Z</time></trkpt>',
      ]);
      h.files.files['d.gpx'] = gpx.codeUnits;
      final r1 = await h.m1.trackImport
          .importGpx('d.gpx', GpxImportOptions(tripId: trip.id), h.ctx());
      final r2 = await h.m1.trackImport
          .importGpx('d.gpx', GpxImportOptions(tripId: trip.id), h.ctx());
      expect(r2.jobId, r1.jobId);
      expect(h.m1.tripQuery.get(trip.id).rawPointCount, 1);
      expect(h.adb.rows('SELECT * FROM import_source').length, 1);
    });

    test('坏文件如实报错,不产生副作用', () async {
      final h = Harness();
      final trip = await h.createTrip('坏文件');
      expect(
        () => h.m1.trackImport.importGpx(
            'missing.gpx', GpxImportOptions(tripId: trip.id), h.ctx()),
        throwsA(isA<SourceUnavailable>()),
      );
      h.files.files['bad.gpx'] = 'not xml at all'.codeUnits;
      expect(
        () => h.m1.trackImport
            .importGpx('bad.gpx', GpxImportOptions(tripId: trip.id), h.ctx()),
        throwsA(isA<InvalidInput>()),
      );
      expect(h.m1.tripQuery.get(trip.id).rawPointCount, 0);
    });
  });

  group('轨迹分页', () {
    test('readRange 按采集时间翻页无重无漏;范围过滤', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      await h.startRecording(trip.id);
      final token = h.collector.tokens.values.first;
      final obs = <TrackObservation>[];
      for (var i = 0; i < 25; i++) {
        obs.add(h.obs(h.nowMs + i * 1000, 'k$i'));
      }
      await h.m1.trackIngest.appendBatch(token, obs, 'big');

      final collected = <String>[];
      var page = h.m1.trackQuery
          .readRange(trip.id, const TrackRange(), null, limit: 10);
      collected.addAll(page.items.map((p) => p.sourceKey!));
      while (page.hasMore) {
        page = h.m1.trackQuery
            .readRange(trip.id, const TrackRange(), page.nextCursor, limit: 10);
        collected.addAll(page.items.map((p) => p.sourceKey!));
      }
      expect(collected.length, 25);
      expect(collected.toSet().length, 25);

      final filtered = h.m1.trackQuery.readRange(trip.id,
          TrackRange(startUtc: h.nowMs + 5000, endUtc: h.nowMs + 9000), null);
      expect(filtered.items.length, 5);
    });

    test('readRange 游标与排序方式不匹配时报错', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      await h.startRecording(trip.id);
      final token = h.collector.tokens.values.first;
      await h.m1.trackIngest.appendBatch(
          token, [h.obs(h.nowMs, 'k0'), h.obs(h.nowMs + 1000, 'k1')], 'b');
      final page = h.m1.trackQuery
          .readRange(trip.id, const TrackRange(), null, limit: 1);
      expect(page.hasMore, isTrue);
      expect(
        () => h.m1.trackQuery.readRange(
            trip.id,
            const TrackRange(orderBy: TrackRangeOrder.ingestSeq),
            page.nextCursor),
        throwsA(isA<InvalidInput>()),
      );
    });
  });

  group('恢复检查', () {
    test('starting 无原生会话 → 修复为 blocked', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      h.collector.startBehavior = StartBehavior.unconfirmed;
      final r =
          await h.m1.flow.start(trip.id, const CollectorConfig(), h.ctx());
      expect(r.value.state, 'starting');
      // 模拟重启:原生侧没有任何记录。
      h.collector.tokens.clear();
      final report = await h.m1.recovery.recoverIntegrity(applyRepair: true);
      expect(report.findings, isNotEmpty);
      expect(h.m1.recordingQuery.byId(r.value.sessionId!)!.state, 'blocked');
    });

    test('recording 而原生已暂停 → 对齐 paused 并打开缺口', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final s = await h.startRecording(trip.id);
      // 模拟:数据库仍 recording,原生已实际暂停。
      h.collector.running.clear();
      h.collector.paused.addAll(h.collector.tokens.values);
      await h.m1.recovery.recoverIntegrity(applyRepair: true);
      expect(h.m1.recordingQuery.byId(s)!.state, 'paused');
      expect(h.m1.recordingQuery.gapsForSession(s), isNotEmpty);
    });

    test('stopping 且原生已消失 → 补记 stopped', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final s = await h.startRecording(trip.id);
      h.collector.failStopReason = 'busy';
      await h.m1.flow.finish(trip.id, h.ctx());
      expect(h.m1.recordingQuery.byId(s)!.state, 'stopping');
      h.collector.tokens.clear(); // 原生侧已停。
      await h.m1.recovery.recoverIntegrity(applyRepair: true);
      expect(h.m1.recordingQuery.byId(s)!.state, 'stopped');
      expect(h.m1.tripQuery.get(trip.id).trip.phase, 'active',
          reason: '恢复检查只收敛会话状态,不代为结束旅行');
    });

    test('applyRepair=false 只报告不修改', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      h.collector.startBehavior = StartBehavior.unconfirmed;
      final r =
          await h.m1.flow.start(trip.id, const CollectorConfig(), h.ctx());
      h.collector.tokens.clear();
      final report = await h.m1.recovery.recoverIntegrity(applyRepair: false);
      expect(report.findings.first.repaired, isFalse);
      expect(h.m1.recordingQuery.byId(r.value.sessionId!)!.state, 'starting');
    });
  });

  group('RecorderStatus', () {
    test('等待定位:成功启动但无首点;首点后 hasFirstFix', () async {
      final h = Harness();
      final trip = await h.createTrip('杭州慢游');
      final s = await h.startRecording(trip.id);
      var status = await h.m1.recordingQuery.observe(s);
      expect(status.state, 'recording');
      expect(status.hasFirstFix, isFalse, reason: '成功启动但没有首点 = 等待定位');
      expect(status.allowedActions, contains('pause'));

      final token = h.collector.tokens.values.first;
      await h.m1.trackIngest.appendBatch(
          token, [h.obs(h.nowMs, 'k1'), h.obs(h.nowMs, 'k2')], 'b');
      status = await h.m1.recordingQuery.observe(s);
      expect(status.hasFirstFix, isTrue);
      expect(status.persistedPointCount, 2);
      expect(status.isLocationFresh, isTrue);
      expect(status.lastObservedAtUtc, h.nowMs);

      h.advanceMs(10 * 60 * 1000);
      status = await h.m1.recordingQuery.observe(s);
      expect(status.isLocationFresh, isFalse, reason: '位置长期未更新必须能被识别');
    });

    test('稀疏采样允许近点合并窗口，超时仍标记不新鲜', () async {
      final h = Harness();
      final trip = await h.createTrip('低频旅行');
      final result = await h.m1.flow.start(
        trip.id,
        const CollectorConfig(mode: 'sparse', intervalMs: 300000),
        h.ctx(),
      );
      final sessionId = result.value.sessionId!;
      final token = h.collector.tokens.values.first;
      await h.m1.trackIngest
          .appendBatch(token, [h.obs(h.nowMs, 'sparse-1')], 'sparse-batch');

      h.advanceMs(20 * 60 * 1000);
      expect((await h.m1.recordingQuery.observe(sessionId)).isLocationFresh,
          isTrue);
      h.advanceMs(6 * 60 * 1000);
      expect((await h.m1.recordingQuery.observe(sessionId)).isLocationFresh,
          isFalse);
    });

    test('受阻会话按新采样配置重试时更新模式', () async {
      final h = Harness();
      final trip = await h.createTrip('重试旅行');
      h.collector.startBehavior = StartBehavior.reject;
      final blocked =
          await h.m1.flow.start(trip.id, const CollectorConfig(), h.ctx());
      expect(blocked.value.state, 'blocked');

      h.collector.startBehavior = StartBehavior.confirm;
      final restarted = await h.m1.flow.start(
        trip.id,
        const CollectorConfig(mode: 'sparse', intervalMs: 300000),
        h.ctx(),
      );
      expect(restarted.value.state, 'recording');
      expect(h.m1.recordingQuery.byId(restarted.value.sessionId!)?.mode,
          'sparse');
    });
  });
}

Future<(List<String>, String?)> _page(Harness h, [String? cursor]) async {
  final page = h.m1.tripQuery.list(cursor: cursor, limit: 2);
  return (page.items.map((t) => t.id).toList(), page.nextCursor);
}
