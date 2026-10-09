/// M1 录制会话状态迁移测试(STT-01~15,NS-07,DATA-02)。
///
/// 状态机: starting / recording / pausing / paused / stopping / stopped / blocked。
/// 来源: packages/td_m1_recording/lib/src/recording_service.dart、
/// recording_recovery.dart。测试计划见 docs/06-测试用例计划.md。
library;

import 'package:td_core/td_core.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:test/test.dart';

class MutableLocation implements LocationAdapter {
  LocationPermissionStatus status = LocationPermissionStatus.granted;

  @override
  Future<LocationPermissionStatus> permissionStatus() async => status;

  /// 测试假实现不支持后台权限,前台记录照常进行。
  @override
  Future<bool> requestBackgroundPermission() async => false;
}

class FakeCollector implements NativeCollector {
  final tokens = <String, String>{};
  bool failPause = false;

  @override
  Future<CollectorStartOutcome> start(
      String operationId, CollectorConfig config) async {
    final token = 'native-$operationId';
    tokens[operationId] = token;
    return CollectorStarted(token);
  }

  @override
  Future<CollectorOpOutcome> pause(String nativeSessionToken) async =>
      failPause
          ? const CollectorOpFailed('test-pause-fail')
          : const CollectorOpConfirmed();

  @override
  Future<CollectorOpOutcome> resume(String nativeSessionToken) async =>
      const CollectorOpConfirmed();

  @override
  Future<CollectorOpOutcome> stop(
          String nativeSessionToken, String operationId) async =>
      const CollectorOpConfirmed();

  @override
  CollectorNativeStatus? statusOf(String operationId) => null;
}

class MemoryFiles implements FileAdapter {
  @override
  Future<List<int>> readAsBytes(String fileRef) async => [];
}

void main() {
  late AppDatabase adb;
  late MutableLocation location;
  late FakeCollector collector;
  late M1RecordingModule m1;
  var nowMs = 1726960000000;

  setUp(() {
    adb = AppDatabase.memory();
    location = MutableLocation();
    collector = FakeCollector();
    m1 = M1RecordingModule(
      adb: adb,
      bus: EventBus(clock: () => nowMs),
      location: location,
      collector: collector,
      files: MemoryFiles(),
      clock: () => nowMs,
    );
    m1.migrate();
  });

  tearDown(() {
    adb.close();
  });

  Future<String> createTrip() async => (await m1.tripCommands.create(
        const TripCreateInput(title: 'stt-test'),
        CommandContext(requestId: newRequestId()),
      ))
          .value
          .id;

  Future<RecordingCommandResult> startFlow(String tripId,
      {String? requestId}) async {
    final r = await m1.flow.start(
      tripId,
      const CollectorConfig(),
      CommandContext(requestId: requestId ?? newRequestId()),
    );
    return r.value;
  }

  String dbState(String sessionId) => (adb.rows(
          'SELECT state FROM recording_session WHERE id = ?',
          [sessionId]).first['state'] as String);

  int openSessionCount(String tripId) => (adb.rows(
          "SELECT COUNT(*) AS c FROM recording_session WHERE trip_id = ? AND state NOT IN ('stopped')",
          [tripId]).first['c'] as int);

  group('合法迁移', () {
    test('STT-01 开始记录:无会话→recording,token 落盘', () async {
      final tripId = await createTrip();
      final r = await startFlow(tripId);
      expect(r.state, 'recording');
      expect(r.sessionId, isNotNull);
      final token = adb.rows(
          'SELECT native_session_token FROM recording_session WHERE id = ?',
          [r.sessionId]).first['native_session_token'];
      expect(token, isNotNull);
    });

    test('STT-02 暂停:recording→pausing→paused,并打开缺口', () async {
      final tripId = await createTrip();
      final sid = (await startFlow(tripId)).sessionId!;
      final r = await m1.flow.pause(
          sid, CommandContext(requestId: newRequestId()));
      expect(r.value.state, 'paused');
      expect(dbState(sid), 'paused');
      final gaps = adb.rows(
          "SELECT * FROM recording_gap WHERE session_id = ? AND reason = 'user_pause' AND end_utc IS NULL",
          [sid]);
      expect(gaps, hasLength(1));
    });

    test('STT-03 paused 再暂停:幂等 already_paused', () async {
      final tripId = await createTrip();
      final sid = (await startFlow(tripId)).sessionId!;
      await m1.flow.pause(sid, CommandContext(requestId: newRequestId()));
      final r = await m1.flow.pause(
          sid, CommandContext(requestId: newRequestId()));
      expect(r.value.state, 'paused');
      expect(r.warnings, contains('already_paused'));
    });

    test('STT-04 继续:paused→recording,关闭暂停缺口', () async {
      final tripId = await createTrip();
      final sid = (await startFlow(tripId)).sessionId!;
      await m1.flow.pause(sid, CommandContext(requestId: newRequestId()));
      final r = await m1.flow.resume(
          sid, CommandContext(requestId: newRequestId()));
      expect(r.value.state, 'recording');
      expect(dbState(sid), 'recording');
      final openGaps = adb.rows(
          "SELECT * FROM recording_gap WHERE session_id = ? AND reason = 'user_pause' AND end_utc IS NULL",
          [sid]);
      expect(openGaps, isEmpty);
    });

    test('STT-05 recording 再继续:幂等 already_recording', () async {
      final tripId = await createTrip();
      final sid = (await startFlow(tripId)).sessionId!;
      final r = await m1.flow.resume(
          sid, CommandContext(requestId: newRequestId()));
      expect(r.value.state, 'recording');
      expect(r.warnings, contains('already_recording'));
    });

    test('STT-09 关闭会话:recording→stopping→stopped', () async {
      final tripId = await createTrip();
      final sid = (await startFlow(tripId)).sessionId!;
      final r = await m1.flow.closeSession(
          sid, CommandContext(requestId: newRequestId()));
      expect(r.value.state, 'stopped');
      expect(dbState(sid), 'stopped');
    });

    test('STT-10 stopped 再关闭:幂等 already_stopped', () async {
      final tripId = await createTrip();
      final sid = (await startFlow(tripId)).sessionId!;
      await m1.flow.closeSession(
          sid, CommandContext(requestId: newRequestId()));
      final r = await m1.flow.closeSession(
          sid, CommandContext(requestId: newRequestId()));
      expect(r.value.state, 'stopped');
      expect(r.warnings, contains('already_stopped'));
    });
  });

  group('非法迁移', () {
    test('STT-06 stopped 会话暂停:抛 InvalidStateError', () async {
      final tripId = await createTrip();
      final sid = (await startFlow(tripId)).sessionId!;
      await m1.flow.closeSession(
          sid, CommandContext(requestId: newRequestId()));
      expect(
          () => m1.flow.pause(
              sid, CommandContext(requestId: newRequestId())),
          throwsA(isA<InvalidStateError>()));
      expect(dbState(sid), 'stopped');
    });

    test('STT-07 stopped 会话继续:抛 InvalidStateError', () async {
      final tripId = await createTrip();
      final sid = (await startFlow(tripId)).sessionId!;
      await m1.flow.closeSession(
          sid, CommandContext(requestId: newRequestId()));
      expect(
          () => m1.flow.resume(
              sid, CommandContext(requestId: newRequestId())),
          throwsA(isA<InvalidStateError>()));
    });

    test('STT-08 blocked 会话暂停:抛 InvalidStateError', () async {
      final tripId = await createTrip();
      location.status = LocationPermissionStatus.denied;
      final sid = (await startFlow(tripId)).sessionId!;
      expect(dbState(sid), 'blocked');
      expect(
          () => m1.flow.pause(
              sid, CommandContext(requestId: newRequestId())),
          throwsA(isA<InvalidStateError>()));
    });
  });

  group('异常与恢复', () {
    test('STT-11 暂停时原生失败:保持 pausing + pause_failed_retryable', () async {
      final tripId = await createTrip();
      final sid = (await startFlow(tripId)).sessionId!;
      collector.failPause = true;
      final r = await m1.flow.pause(
          sid, CommandContext(requestId: newRequestId()));
      expect(dbState(sid), 'pausing');
      expect(r.warnings, contains('pause_failed_retryable'));
      // 重试:原生恢复后可继续完成暂停。
      collector.failPause = false;
      final r2 = await m1.flow.pause(
          sid, CommandContext(requestId: newRequestId()));
      expect(r2.value.state, 'paused');
    });

    test('STT-13 blocked 会话重试:权限恢复后复用同一会话→recording',
        () async {
      final tripId = await createTrip();
      location.status = LocationPermissionStatus.denied;
      final first = await startFlow(tripId);
      expect(first.state, 'blocked');
      expect(first.blockedReason, contains('permission'));
      location.status = LocationPermissionStatus.granted;
      final second = await startFlow(tripId);
      expect(second.state, 'recording');
      expect(second.sessionId, first.sessionId);
      expect(openSessionCount(tripId), 1);
    });

    test('STT-15 同一旅行重复开始:不产生第二个 open 会话', () async {
      final tripId = await createTrip();
      final first = await startFlow(tripId);
      final second = await startFlow(tripId);
      expect(second.sessionId, first.sessionId);
      expect(openSessionCount(tripId), 1);
    });

    test('NS-07 同一 requestId 重复 start:幂等返回同一会话', () async {
      final tripId = await createTrip();
      final requestId = newRequestId();
      final first = await startFlow(tripId, requestId: requestId);
      final second = await startFlow(tripId, requestId: requestId);
      expect(second.sessionId, first.sessionId);
      expect(second.state, 'recording');
      expect(openSessionCount(tripId), 1);
    });

    test('DATA-02 pause/resume 留下完整的缺口记录', () async {
      final tripId = await createTrip();
      final sid = (await startFlow(tripId)).sessionId!;
      await m1.flow.pause(sid, CommandContext(requestId: newRequestId()));
      await m1.flow.resume(sid, CommandContext(requestId: newRequestId()));
      final gaps = adb.rows(
          "SELECT * FROM recording_gap WHERE session_id = ? AND reason = 'user_pause'",
          [sid]);
      expect(gaps, hasLength(1));
      expect(gaps.first['start_utc'], isNotNull);
      expect(gaps.first['end_utc'], isNotNull);
    });
  });
}
