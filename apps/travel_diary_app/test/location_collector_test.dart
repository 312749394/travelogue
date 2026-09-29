import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:travel_diary_app/src/runtime/platform_adapters.dart';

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
  test('临时流错误自动重连，会话不中断并继续接收位置', () async {
    final first = StreamController<Position>();
    final second = StreamController<Position>();
    var opens = 0;
    final points = <Position>[];
    final collector = FlutterNativeCollector(
      positionStream: (_) => ++opens == 1 ? first.stream : second.stream,
      retryDelay: (_) => const Duration(milliseconds: 1),
    )..onPosition = (_, position) async => points.add(position);
    var temporaryErrors = 0;
    var fatalErrors = 0;
    collector.onTemporaryError = (_) => temporaryErrors++;
    collector.onError = (_) => fatalErrors++;

    try {
      final outcome = await collector.start(
        'test-op',
        const CollectorConfig(intervalMs: 300000, distanceFilterM: 30),
      );
      expect(outcome, isA<CollectorStarted>());
      final token = (outcome as CollectorStarted).nativeSessionToken;

      first.add(fix(0));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      first.addError(StateError('temporary provider failure'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(opens, 2);
      expect(temporaryErrors, 1);
      expect(fatalErrors, 0);
      expect(collector.statusOf('test-op')?.running, isTrue);

      second.add(fix(5, longitude: 0.001));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(points.length, 2);
      expect(
          await collector.stop(token, 'test-op'), isA<CollectorOpConfirmed>());
    } finally {
      await collector.dispose();
      await first.close();
      await second.close();
    }
  });

  test('临时错误观察者抛异常也继续重订阅', () async {
    final sources = <StreamController<Position>>[];
    final collector = FlutterNativeCollector(
      positionStream: (_) {
        final source = StreamController<Position>();
        sources.add(source);
        return source.stream;
      },
      retryDelay: (_) => const Duration(milliseconds: 1),
    )..onTemporaryError = (_) => throw StateError('UI refresh failed');

    try {
      expect(
        await collector.start('observer-op', const CollectorConfig()),
        isA<CollectorStarted>(),
      );
      sources.first.addError(StateError('provider temporarily unavailable'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(sources.length, 2);
      expect(collector.statusOf('observer-op')?.running, isTrue);
    } finally {
      await collector.dispose();
      for (final source in sources) {
        await source.close();
      }
    }
  });

  test('重连等待期间仍可暂停，暂停不会自行重新开启', () async {
    final source = StreamController<Position>();
    var opens = 0;
    final collector = FlutterNativeCollector(
      positionStream: (_) {
        opens++;
        return source.stream;
      },
      retryDelay: (_) => const Duration(milliseconds: 50),
    );
    try {
      final outcome =
          await collector.start('pause-op', const CollectorConfig());
      final token = (outcome as CollectorStarted).nativeSessionToken;
      source.addError(StateError('temporary'));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(await collector.pause(token), isA<CollectorOpConfirmed>());
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(opens, 1);
      expect(collector.statusOf('pause-op')?.paused, isTrue);
    } finally {
      await collector.dispose();
      await source.close();
    }
  });

  test('旧定位流取消尚未完成时暂停，不会在取消后重新开启', () async {
    final cancelGate = Completer<void>();
    final source =
        StreamController<Position>(onCancel: () => cancelGate.future);
    var opens = 0;
    final collector = FlutterNativeCollector(
      positionStream: (_) {
        opens++;
        return source.stream;
      },
      retryDelay: (_) => const Duration(milliseconds: 1),
    );
    try {
      final outcome = await collector.start('race-op', const CollectorConfig());
      final token = (outcome as CollectorStarted).nativeSessionToken;
      source.addError(StateError('temporary'));
      await Future<void>.delayed(const Duration(milliseconds: 5));

      expect(await collector.pause(token), isA<CollectorOpConfirmed>());
      cancelGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(opens, 1);
      expect(collector.statusOf('race-op')?.paused, isTrue);
    } finally {
      if (!cancelGate.isCompleted) cancelGate.complete();
      await collector.dispose();
      await source.close();
    }
  });

  test('权限被撤销时停止重连并报告需要处理的错误', () async {
    final source = StreamController<Position>();
    final collector =
        FlutterNativeCollector(positionStream: (_) => source.stream);
    Object? reported;
    collector.onError = (error) => reported = error;
    try {
      await collector.start('permission-op', const CollectorConfig());
      source.addError(const PermissionDeniedException('denied'));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(reported, isA<PermissionDeniedException>());
      expect(collector.statusOf('permission-op'), isNull);
    } finally {
      await collector.dispose();
      await source.close();
    }
  });
}
