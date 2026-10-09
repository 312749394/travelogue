/// M1 TrackIngest.appendBatch 入库确认契约测试。
///
/// 背景:2026-09-29 核查确认 `_ingestPosition` 曾忽略 `IngestAck`,
/// `unknown_session`/`session_closed` 只返回 `batchError` 而不抛异常,
/// 导致定位点被静默丢弃。本测试锁定 M1 侧的契约:
/// 批次级失败必须以 `batchError` 如实返回、绝不抛异常、绝不记 accepted。
library;

import 'package:td_core/td_core.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:test/test.dart';

class FakeLocation implements LocationAdapter {
  @override
  Future<LocationPermissionStatus> permissionStatus() async =>
      LocationPermissionStatus.granted;

  /// 测试假实现不支持后台权限,前台记录照常进行。
  @override
  Future<bool> requestBackgroundPermission() async => false;
}

class FakeCollector implements NativeCollector {
  final tokens = <String, String>{};

  @override
  Future<CollectorStartOutcome> start(
      String operationId, CollectorConfig config) async {
    final token = 'native-$operationId';
    tokens[operationId] = token;
    return CollectorStarted(token);
  }

  @override
  Future<CollectorOpOutcome> pause(String nativeSessionToken) async =>
      const CollectorOpConfirmed();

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

TrackObservation obs(int ms, String key) => TrackObservation(
      capturedAtUtc: ms,
      lat: 31.0,
      lng: 121.0,
      accuracy: 10,
      provider: 'geolocator',
      sourceKey: key,
    );

void main() {
  late AppDatabase adb;
  late M1RecordingModule m1;
  var nowMs = 1726960000000;

  setUp(() {
    adb = AppDatabase.memory();
    m1 = M1RecordingModule(
      adb: adb,
      bus: EventBus(clock: () => nowMs),
      location: FakeLocation(),
      collector: FakeCollector(),
      files: MemoryFiles(),
      clock: () => nowMs,
    );
    m1.migrate();
  });

  tearDown(() {
    adb.close();
  });

  Future<String> startSessionToken() async {
    final trip = (await m1.tripCommands.create(
      const TripCreateInput(title: 'ack-test'),
      CommandContext(requestId: newRequestId()),
    ))
        .value;
    final result = await m1.flow.start(
      trip.id,
      const CollectorConfig(),
      CommandContext(requestId: newRequestId()),
    );
    expect(result.value.state, 'recording');
    final row = adb.rows(
        'SELECT native_session_token FROM recording_session WHERE id = ?',
        [result.value.sessionId]).first;
    final token = row['native_session_token'] as String?;
    expect(token, isNotNull);
    return token!;
  }

  test('未知会话 token:不抛异常,batchError=unknown_session,accepted=0', () async {
    final ack = await m1.trackIngest
        .appendBatch('no-such-token', [obs(nowMs, 'k1')], 'batch-1');
    expect(ack.batchError, 'unknown_session');
    expect(ack.accepted, 0);
    expect(ack.duplicates, 0);
    expect(ack.rejected, isEmpty);
    expect(
        adb.rows('SELECT COUNT(*) AS c FROM raw_track_point').first['c'], 0);
  });

  test('正常会话:accepted=1,水位推进,点真实落盘', () async {
    final token = await startSessionToken();
    final ack =
        await m1.trackIngest.appendBatch(token, [obs(nowMs, 'k1')], 'batch-1');
    expect(ack.batchError, isNull);
    expect(ack.accepted, 1);
    expect(ack.sessionId, isNotNull);
    expect(ack.tripId, isNotNull);
    expect(ack.tripWatermark, greaterThan(0));
    expect(
        adb.rows('SELECT COUNT(*) AS c FROM raw_track_point').first['c'], 1);
  });

  test('重复 sourceBatchId:幂等返回相同 ack,不重复插入', () async {
    final token = await startSessionToken();
    final first =
        await m1.trackIngest.appendBatch(token, [obs(nowMs, 'k1')], 'batch-1');
    final second =
        await m1.trackIngest.appendBatch(token, [obs(nowMs, 'k1')], 'batch-1');
    expect(first.accepted, 1);
    // 契约:重复批次返回与首次相同的内容,而非 duplicates=1。
    expect(second.accepted, 1);
    expect(second.duplicates, 0);
    expect(
        adb.rows('SELECT COUNT(*) AS c FROM raw_track_point').first['c'], 1);
  });

  test('不同批次相同 sourceKey:按重复点计 duplicates=1', () async {
    final token = await startSessionToken();
    final first =
        await m1.trackIngest.appendBatch(token, [obs(nowMs, 'k1')], 'batch-1');
    final second =
        await m1.trackIngest.appendBatch(token, [obs(nowMs, 'k1')], 'batch-2');
    expect(first.accepted, 1);
    expect(second.accepted, 0);
    expect(second.duplicates, 1);
    expect(
        adb.rows('SELECT COUNT(*) AS c FROM raw_track_point').first['c'], 1);
  });

  test('已关闭会话:batchError=session_closed,点不落盘', () async {
    final token = await startSessionToken();
    final sessionId = (adb.rows(
            'SELECT id FROM recording_session WHERE native_session_token = ?',
            [token]).first)['id'] as String;
    final tripId = (adb.rows('SELECT trip_id FROM recording_session WHERE id = ?',
        [sessionId]).first)['trip_id'] as String;
    final closeResult = await m1.flow.closeSession(
      sessionId,
      CommandContext(requestId: newRequestId()),
    );
    expect(closeResult.value.ok, isTrue);

    final ack =
        await m1.trackIngest.appendBatch(token, [obs(nowMs, 'k1')], 'batch-9');
    expect(ack.batchError, 'session_closed');
    expect(ack.accepted, 0);
    expect(
        adb
            .rows(
                'SELECT COUNT(*) AS c FROM raw_track_point WHERE trip_id = ?',
                [tripId])
            .first['c'],
        0);
  });
}
