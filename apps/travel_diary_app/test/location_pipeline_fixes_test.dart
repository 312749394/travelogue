import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:travel_diary_app/src/runtime/platform_adapters.dart';

/// 定位管线防御性修复(2026-09-29)的回归测试:
/// 投递链自愈、看门狗超时通道、停止/暂停后的投递语义。
Position fix(int minute, {double longitude = 0}) => Position(
      longitude: longitude,
      latitude: 0,
      timestamp: DateTime.utc(2026, 1, 1).add(Duration(minutes: minute)),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );

void main() {
  test('会话提交后主动首点可入库，随后相同流回调不重复存储', () async {
    final source = StreamController<Position>();
    final collector = FlutterNativeCollector(
      positionStream: (_) => source.stream,
      currentPosition: (_) async => fix(0),
    );
    var committed = false;
    final delivered = <Position>[];
    collector.onPosition = (_, position) async {
      if (!committed) throw StateError('unknown_session');
      delivered.add(position);
    };
    try {
      final result = await collector.start('first-fix-op',
          const CollectorConfig(intervalMs: 300000, distanceFilterM: 30));
      final token = (result as CollectorStarted).nativeSessionToken;
      source.add(fix(0));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(delivered, isEmpty);

      committed = true;
      await collector.primeFirstFix(token);
      expect(delivered, hasLength(1));
      source.add(fix(0));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(delivered, hasLength(1));
    } finally {
      await collector.dispose();
      await source.close();
    }
  });

  test('主动首点超时提示临时错误，定位流后来仍能入库', () async {
    final source = StreamController<Position>();
    final collector = FlutterNativeCollector(
      positionStream: (_) => source.stream,
      currentPosition: (_) async => throw TimeoutException('first fix'),
    );
    final delivered = <Position>[];
    var warnings = 0;
    collector.onPosition = (_, position) async => delivered.add(position);
    collector.onTemporaryError = (_) => warnings++;
    try {
      final result = await collector.start('timeout-op', const CollectorConfig());
      await collector.primeFirstFix((result as CollectorStarted).nativeSessionToken);
      expect(warnings, 1);
      source.add(fix(0));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(delivered, hasLength(1));
    } finally {
      await collector.dispose();
      await source.close();
    }
  });

  test('入库抛错且错误观察者自身抛错时,投递链自愈,后续定位点照常投递', () async {
    final source = StreamController<Position>();
    final collector = FlutterNativeCollector(
      positionStream: (_) => source.stream,
      retryDelay: (_) => const Duration(milliseconds: 1),
    );
    final delivered = <int>[];
    var sinkCalls = 0;
    collector.onPosition = (_, position) async {
      sinkCalls++;
      // 第一个点模拟入库抛错(对应旧 _ingestPosition 忽略 batchError 的场景)。
      if (sinkCalls == 1) throw StateError('ingest boom');
      delivered.add(position.timestamp.millisecondsSinceEpoch);
    };
    // 旧代码的毒化路径:onError 回调自身抛错会污染整条 _pendingDelivery 链,
    // 此后所有定位点被静默丢弃,而 UI 仍显示"正在记录"。
    collector.onError = (_) => throw StateError('observer boom');
    try {
      final outcome = await collector.start(
        'chain-op',
        const CollectorConfig(intervalMs: 1, distanceFilterM: 0),
      );
      final token = (outcome as CollectorStarted).nativeSessionToken;

      source.add(fix(0));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      source.add(fix(1, longitude: 0.001));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(sinkCalls, 2, reason: '链条中毒时第二次投递不会执行');
      expect(delivered, hasLength(1));
      expect(await collector.stop(token, 'chain-op'),
          isA<CollectorOpConfirmed>());
    } finally {
      await collector.dispose();
      await source.close();
    }
  });

  test('看门狗超时走临时错误通道并触发重订阅,不进权限致命通道', () async {
    final source = StreamController<Position>.broadcast();
    var opens = 0;
    final collector = FlutterNativeCollector(
      positionStream: (_) {
        opens++;
        return source.stream;
      },
      retryDelay: (_) => const Duration(milliseconds: 1),
    );
    var temporaryErrors = 0;
    Object? fatal;
    collector.onTemporaryError = (_) => temporaryErrors++;
    collector.onError = (error) => fatal = error;
    try {
      await collector.start('watchdog-op', const CollectorConfig());
      // 模拟看门狗合成的超时错误(10 分钟无回调无错误)。
      source.addError(WatchdogTimeoutError());
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(temporaryErrors, 1);
      expect(fatal, isNull);
      expect(opens, 2, reason: '看门狗超时后应自动重订阅');
    } finally {
      await collector.dispose();
      await source.close();
    }
  });

  test('stop 后定位回调不再投递,看门狗定时器已取消', () async {
    final source = StreamController<Position>.broadcast();
    final collector = FlutterNativeCollector(
      positionStream: (_) => source.stream,
      retryDelay: (_) => const Duration(milliseconds: 1),
    );
    final delivered = <Position>[];
    collector.onPosition = (_, position) async => delivered.add(position);
    try {
      final outcome =
          await collector.start('stop-op', const CollectorConfig());
      final token = (outcome as CollectorStarted).nativeSessionToken;
      expect(await collector.stop(token, 'stop-op'),
          isA<CollectorOpConfirmed>());

      source.add(fix(0));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(delivered, isEmpty);
    } finally {
      await collector.dispose();
      await source.close();
    }
  });

  test('pause 后不再接收新的定位点', () async {
    final source = StreamController<Position>();
    final collector = FlutterNativeCollector(
      positionStream: (_) => source.stream,
      retryDelay: (_) => const Duration(milliseconds: 1),
    );
    final delivered = <Position>[];
    collector.onPosition = (_, position) async => delivered.add(position);
    try {
      final outcome =
          await collector.start('pause-op', const CollectorConfig());
      final token = (outcome as CollectorStarted).nativeSessionToken;
      source.add(fix(0));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(delivered, hasLength(1));

      expect(await collector.pause(token), isA<CollectorOpConfirmed>());
      // pause 取消旧订阅并推进 generation,之后不再投递。
      source.add(fix(5, longitude: 0.001));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(delivered, hasLength(1));
    } finally {
      await collector.dispose();
      await source.close();
    }
  });
}
