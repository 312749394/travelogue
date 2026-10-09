/// M1 暂停中被杀恢复回归测试。
///
/// 背景:2026-09-29 用户场景测试 S4 发现——暂停中进程被杀→重启→用户点
/// "继续记录",`toggleRecording` 调 `flow.resume` 因子会话不存在软失败
/// (ok:false + warning),但调用方不检查结果,界面无报错、会话仍 paused、
/// 定位没在记:静默失败。
///
/// 修复:重启恢复(`recording_recovery.dart`)发现 paused 会话的原生会话
/// 已消失时转 blocked(而非保持 paused);用户点"重试记录"走
/// `flow.start` 复用原会话重开原生采集,真正回到 recording;
/// start 成功时关闭未结束的 user_pause 缺口(此前只有 resume 关)。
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

/// 可控原生采集器:kill() 后 statusOf 返回 null,模拟进程被杀后原生会话消失。
class KillableCollector implements NativeCollector {
  final tokens = <String, String>{};
  var alive = true;

  @override
  Future<CollectorStartOutcome> start(
      String operationId, CollectorConfig config) async {
    final token = 'native-$operationId-${tokens.length}';
    tokens[operationId] = token;
    return CollectorStarted(token);
  }

  @override
  Future<CollectorOpOutcome> pause(String nativeSessionToken) async =>
      const CollectorOpConfirmed();

  @override
  Future<CollectorOpOutcome> resume(String nativeSessionToken) async =>
      tokens.containsValue(nativeSessionToken)
          ? const CollectorOpConfirmed()
          : const CollectorOpFailed('session_not_found');

  @override
  Future<CollectorOpOutcome> stop(
          String nativeSessionToken, String operationId) async =>
      const CollectorOpConfirmed();

  @override
  CollectorNativeStatus? statusOf(String operationId) {
    final token = tokens[operationId];
    if (!alive || token == null) return null;
    return CollectorNativeStatus(
        operationId: operationId,
        nativeSessionToken: token,
        running: false,
        paused: true);
  }

  void kill() => alive = false;
}

class MemoryFiles implements FileAdapter {
  @override
  Future<List<int>> readAsBytes(String fileRef) async => [];
}

void main() {
  late AppDatabase adb;
  late KillableCollector collector;
  late M1RecordingModule m1;
  var nowMs = 1726960000000;

  setUp(() {
    adb = AppDatabase.memory();
    collector = KillableCollector();
    m1 = M1RecordingModule(
      adb: adb,
      bus: EventBus(clock: () => nowMs),
      location: FakeLocation(),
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
        const TripCreateInput(title: 'pause-kill-test'),
        CommandContext(requestId: newRequestId()),
      ))
          .value
          .id;

  String dbState(String sessionId) => (adb.rows(
          'SELECT state FROM recording_session WHERE id = ?',
          [sessionId]).first['state'] as String);

  test('暂停中被杀→重启恢复转 blocked→重试复用原会话回到 recording', () async {
    final tripId = await createTrip();
    final started = (await m1.flow.start(
      tripId,
      const CollectorConfig(),
      CommandContext(requestId: newRequestId()),
    ))
        .value;
    final sessionId = started.sessionId!;
    expect(dbState(sessionId), 'recording');
    final token1 = adb.rows(
        'SELECT native_session_token FROM recording_session WHERE id = ?',
        [sessionId]).first['native_session_token'];

    // 用户暂停:缺口打开。
    await m1.flow.pause(sessionId, CommandContext(requestId: newRequestId()));
    expect(dbState(sessionId), 'paused');
    expect(
        adb.rows(
            "SELECT COUNT(*) AS c FROM recording_gap WHERE session_id = ? AND reason = 'user_pause' AND end_utc IS NULL",
            [sessionId]).first['c'],
        1);

    // 进程被杀:原生会话消失。重启后恢复检查应用修复。
    collector.kill();
    await m1.recovery.recoverIntegrity(applyRepair: true);

    // 修复后转 blocked(之前是保持 paused,导致 resume 静默失败)。
    expect(dbState(sessionId), 'blocked');
    final reason = adb.rows(
        'SELECT blocked_reason FROM recording_session WHERE id = ?',
        [sessionId]).first['blocked_reason'] as String?;
    expect(reason, contains('nativeMissingWhilePaused'));

    // 用户点"重试记录":复用原会话,新开原生采集,回到 recording。
    final retried = (await m1.flow.start(
      tripId,
      const CollectorConfig(),
      CommandContext(requestId: newRequestId()),
    ))
        .value;
    expect(retried.ok, isTrue);
    expect(retried.sessionId, sessionId);
    expect(dbState(sessionId), 'recording');

    // token 已更新为新会话;暂停缺口已关闭。
    final token2 = adb.rows(
        'SELECT native_session_token FROM recording_session WHERE id = ?',
        [sessionId]).first['native_session_token'];
    expect(token2, isNot(equals(token1)));
    expect(
        adb.rows(
            "SELECT COUNT(*) AS c FROM recording_gap WHERE session_id = ? AND reason = 'user_pause' AND end_utc IS NULL",
            [sessionId]).first['c'],
        0);
  });

  test('未被杀的暂停:恢复检查不转 blocked,保持 paused', () async {
    final tripId = await createTrip();
    final started = (await m1.flow.start(
      tripId,
      const CollectorConfig(),
      CommandContext(requestId: newRequestId()),
    ))
        .value;
    final sessionId = started.sessionId!;
    await m1.flow.pause(sessionId, CommandContext(requestId: newRequestId()));
    expect(dbState(sessionId), 'paused');

    // 原生会话仍在(仅暂停):恢复检查不应动它。
    await m1.recovery.recoverIntegrity(applyRepair: true);
    expect(dbState(sessionId), 'paused');
  });

  test('blocked 重试回到 recording 后,持久化意图同步为 recording', () async {
    String desired(String sessionId) => (adb.rows(
            'SELECT desired_state FROM recording_session WHERE id = ?',
            [sessionId]).first['desired_state'] as String);

    final tripId = await createTrip();
    final started = (await m1.flow.start(
      tripId,
      const CollectorConfig(),
      CommandContext(requestId: newRequestId()),
    ))
        .value;
    final sessionId = started.sessionId!;
    await m1.flow.pause(sessionId, CommandContext(requestId: newRequestId()));
    expect(desired(sessionId), 'paused');

    // 进程被杀:恢复检查转 blocked,持久化意图不改写。
    collector.kill();
    await m1.recovery.recoverIntegrity(applyRepair: true);
    expect(dbState(sessionId), 'blocked');
    expect(desired(sessionId), 'paused');

    // 用户点重试:start 复用会话回 recording 时,desired_state 同步回到
    // recording,否则每次启动核对都误报 desiredStateDrift。
    final retried = (await m1.flow.start(
      tripId,
      const CollectorConfig(),
      CommandContext(requestId: newRequestId()),
    ))
        .value;
    expect(retried.ok, isTrue);
    expect(retried.sessionId, sessionId);
    expect(dbState(sessionId), 'recording');
    expect(desired(sessionId), 'recording',
        reason: '重试是用户的明确新意图,desired_state 不得残留 paused');
  });
}
