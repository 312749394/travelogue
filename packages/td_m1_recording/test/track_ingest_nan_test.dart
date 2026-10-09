/// M1 入库 NaN/±Infinity 回归测试。
///
/// 背景:2026-09-29 用户流程测试(NS-09)发现 `TrackIngest.appendBatch`
/// 在单点校验前对整批做 `jsonEncode`,NaN 坐标直接抛异常拖垮整批;
/// 且 `_validate` 的区间比较对 NaN 恒为 false,NaN 会被当成合法点入库。
/// 修复:toJson 把非有限 double 编码为哨兵字符串('NaN'/'Infinity'/'-Infinity'),
/// null 仍为 null,三者在幂等哈希中可区分;_validate 显式判 isFinite。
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
  @override
  Future<CollectorStartOutcome> start(
      String operationId, CollectorConfig config) async {
    final token = 'native-$operationId';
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
      const TripCreateInput(title: 'nan-test'),
      CommandContext(requestId: newRequestId()),
    ))
        .value;
    final result = await m1.flow.start(
      trip.id,
      const CollectorConfig(),
      CommandContext(requestId: newRequestId()),
    );
    return (adb.rows(
        'SELECT native_session_token FROM recording_session WHERE id = ?',
        [result.value.sessionId]).first['native_session_token'] as String);
  }

  TrackObservation ob(String key,
      {double? lat = 31.0, double? lng = 121.0, double? accuracy = 10}) =>
      TrackObservation(
        capturedAtUtc: nowMs,
        lat: lat,
        lng: lng,
        accuracy: accuracy,
        provider: 'geolocator',
        sourceKey: key,
      );

  test('NaN/±Infinity:单点被拒收,不抛异常,不拖垮整批', () async {
    final token = await startSessionToken();
    final ack = await m1.trackIngest.appendBatch(token, [
      ob('good-1'),
      ob('nan-lat', lat: double.nan),
      ob('inf-lng', lng: double.infinity),
      ob('neg-inf-acc', accuracy: double.negativeInfinity),
      ob('good-2'),
    ], 'batch-nan-1');

    expect(ack.batchError, isNull);
    expect(ack.accepted, 2);
    expect(ack.rejected, hasLength(3));
    final byKey = {for (final r in ack.rejected) r.sourceKey: r.reason};
    expect(byKey['nan-lat'], 'invalid_lat');
    expect(byKey['inf-lng'], 'invalid_lng');
    expect(byKey['neg-inf-acc'], 'invalid_accuracy');
    expect(
        adb.rows('SELECT COUNT(*) AS c FROM raw_track_point').first['c'], 2);
  });

  test('NaN 批次可重复提交:幂等返回相同 ack', () async {
    final token = await startSessionToken();
    final first = await m1.trackIngest.appendBatch(
        token, [ob('good-1'), ob('nan-lat', lat: double.nan)], 'batch-nan-2');
    final second = await m1.trackIngest.appendBatch(
        token, [ob('good-1'), ob('nan-lat', lat: double.nan)], 'batch-nan-2');
    expect(second.accepted, first.accepted);
    expect(second.rejected, hasLength(first.rejected.length));
    expect(
        adb.rows('SELECT COUNT(*) AS c FROM raw_track_point').first['c'],
        first.accepted);
  });

  test('NaN 与 null 批次哈希可区分:同 batchId 不同输入抛 InvalidInput', () async {
    // 幂等审计:NaN 必须与 null 算出不同哈希,否则同 batchId 下
    // 会错误复用对方的缓存结果(接受/拒绝),绕过"同一 requestId 复用于不同输入"守卫。
    // 注意两次提交除 lat 外完全相同(含 sourceKey),单独检验 NaN/null 的哈希区别。
    final token = await startSessionToken();
    // null 坐标是合法输入(缺失坐标),被接受。
    final ackNull = await m1.trackIngest
        .appendBatch(token, [ob('k-same', lat: null)], 'batch-collide-1');
    expect(ackNull.batchError, isNull);
    expect(ackNull.accepted, 1);
    // 同 batchId、同 sourceKey,仅 lat 从 null 换成 NaN:输入不同,
    // 必须抛 InvalidInput,而不是复用 null 批次的"已接受"结果。
    expect(
      () => m1.trackIngest.appendBatch(
          token, [ob('k-same', lat: double.nan)], 'batch-collide-1'),
      throwsA(isA<InvalidInput>()),
    );

    // 反向:先 NaN(被拒),再用同 batchId、同 sourceKey 提交合法的 null 点:
    // 同样必须抛,而不是复用"已拒绝"结果把合法点误判为拒绝。
    final ackNan = await m1.trackIngest.appendBatch(
        token, [ob('k-same2', lat: double.nan)], 'batch-collide-2');
    expect(ackNan.rejected, hasLength(1));
    expect(ackNan.rejected.first.reason, 'invalid_lat');
    expect(
      () => m1.trackIngest.appendBatch(
          token, [ob('k-same2', lat: null)], 'batch-collide-2'),
      throwsA(isA<InvalidInput>()),
    );
  });
}
