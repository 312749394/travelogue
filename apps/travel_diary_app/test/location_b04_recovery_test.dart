import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:travel_diary_app/src/runtime/platform_adapters.dart';

/// B04 回归:息屏/后台场景下定位流中断的恢复链路。
///
/// 真机复测(PR #16)确认:后台重试时 Android 抛
/// ForegroundServiceStartNotAllowedException,但该异常走 FlutterError
/// 而非 stream onError,重试链误以为"重订阅成功"形成僵尸订阅;
/// 回到前台后没有任何恢复钩子,只能手动"暂停→继续"。
Position fix(int minute) => Position(
      longitude: 0,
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

Future<void> eventually(bool Function() condition) async {
  final limit = DateTime.now().add(const Duration(seconds: 2));
  while (!condition()) {
    if (DateTime.now().isAfter(limit)) throw StateError('Timed out');
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

/// PR #16 真机日志中的实际异常文本(Android 15,息屏后台重试时)。
PlatformException foregroundServiceRejected() => PlatformException(
      code: 'PERMISSION_DENIED',
      message:
          'ForegroundServiceStartNotAllowedException: Service.startForeground() '
          'not allowed due to mAllowStartForeground false: '
          'service com.localfirst.traveldiary/.GeolocatorLocationService',
    );

void main() {
  test('后台重试被挂起、不再订阅;回到前台立即恢复', () async {
    final sources = <StreamController<Position>>[];
    var foreground = false;
    final temporaryErrors = <Object>[];
    var recovered = 0;
    final collector = FlutterNativeCollector(
      positionStream: (_) {
        final source = StreamController<Position>();
        sources.add(source);
        return source.stream;
      },
      retryDelay: (_) => const Duration(milliseconds: 1),
      isForeground: () => foreground,
    );
    collector.onTemporaryError = temporaryErrors.add;
    collector.onRecovered = () => recovered++;
    try {
      await collector.start('synthetic-b04', const CollectorConfig());
      expect(sources.length, 1);

      // 流出错 → 重试定时器在后台触发 → 挂起,不再订阅。
      sources.single.addError(StateError('boom'));
      await eventually(() => temporaryErrors.length == 2);
      expect(sources.length, 1,
          reason: '后台直接订阅必抛 FGS 异常,必须挂起而不是订阅');
      expect(
        temporaryErrors.last,
        isA<BackgroundLocationInterruptedError>(),
        reason: 'UI 应显示明确的后台中断提示,而不是永远的"正在自动恢复"',
      );

      // 回到前台 → 立即重建订阅,不等看门狗。
      foreground = true;
      collector.notifyForegroundResumed();
      await eventually(() => sources.length == 2);
      sources.last.add(fix(0));
      await eventually(() => recovered == 1);
    } finally {
      await collector.dispose();
      for (final source in sources) {
        await source.close();
      }
    }
  });

  test('前台重试保持原有行为:正常重订阅', () async {
    final sources = <StreamController<Position>>[];
    final temporaryErrors = <Object>[];
    final collector = FlutterNativeCollector(
      positionStream: (_) {
        final source = StreamController<Position>();
        sources.add(source);
        return source.stream;
      },
      retryDelay: (_) => const Duration(milliseconds: 1),
      isForeground: () => true,
    );
    collector.onTemporaryError = temporaryErrors.add;
    try {
      await collector.start('synthetic-b04-fg', const CollectorConfig());
      sources.single.addError(StateError('boom'));
      await eventually(() => sources.length == 2);
      expect(
        temporaryErrors.any((e) => e is BackgroundLocationInterruptedError),
        false,
      );
    } finally {
      await collector.dispose();
      for (final source in sources) {
        await source.close();
      }
    }
  });

  test('平台 listen 抛错(走 FlutterError)被钩子接进失败链路', () async {
    final sources = <StreamController<Position>>[];
    final temporaryErrors = <Object>[];
    final collector = FlutterNativeCollector(
      positionStream: (_) {
        final source = StreamController<Position>();
        sources.add(source);
        return source.stream;
      },
      retryDelay: (_) => const Duration(milliseconds: 1),
      isForeground: () => true,
    );
    collector.onTemporaryError = temporaryErrors.add;
    try {
      await collector.start('synthetic-b04-hook', const CollectorConfig());
      expect(sources.length, 1);

      // 模拟 EventChannel 平台 listen 抛错:它不会进入 stream onError,
      // 而是走 FlutterError.reportError(真机上记为 frameworkError)。
      FlutterError.reportError(
        FlutterErrorDetails(exception: foregroundServiceRejected()),
      );

      // 钩子识别后走标准失败链路:前台 → 退避重试 → 重建订阅。
      await eventually(() => sources.length == 2);
      expect(temporaryErrors.isNotEmpty, true);
    } finally {
      await collector.dispose();
      for (final source in sources) {
        await source.close();
      }
    }
  });

  test('回到前台时流健康不重建订阅', () async {
    final sources = <StreamController<Position>>[];
    final collector = FlutterNativeCollector(
      positionStream: (_) {
        final source = StreamController<Position>();
        sources.add(source);
        return source.stream;
      },
      retryDelay: (_) => const Duration(milliseconds: 1),
      isForeground: () => true,
    );
    try {
      await collector.start('synthetic-b04-healthy', const CollectorConfig());
      sources.single.add(fix(0));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      collector.notifyForegroundResumed();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(sources.length, 1, reason: '健康流回前台时不得重复订阅');
    } finally {
      await collector.dispose();
      for (final source in sources) {
        await source.close();
      }
    }
  });

  test('暂停后回到前台不重建已暂停的流', () async {
    final sources = <StreamController<Position>>[];
    var foreground = false;
    final temporaryErrors = <Object>[];
    final collector = FlutterNativeCollector(
      positionStream: (_) {
        final source = StreamController<Position>();
        sources.add(source);
        return source.stream;
      },
      retryDelay: (_) => const Duration(milliseconds: 1),
      isForeground: () => foreground,
    );
    collector.onTemporaryError = temporaryErrors.add;
    try {
      await collector.start('synthetic-b04-pause', const CollectorConfig());
      sources.single.addError(StateError('boom'));
      await eventually(() => temporaryErrors.length == 2);
      expect(sources.length, 1);

      // 用户手动暂停 → 清掉后台挂起态。
      final outcome = await collector.pause('geo-synthetic-b04-pause');
      expect(outcome, isA<CollectorOpConfirmed>());

      foreground = true;
      collector.notifyForegroundResumed();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(sources.length, 1, reason: '已暂停的流回前台时不得重建');
    } finally {
      await collector.dispose();
      for (final source in sources) {
        await source.close();
      }
    }
  });

  test('结束后回到前台不恢复', () async {
    final sources = <StreamController<Position>>[];
    var foreground = false;
    final temporaryErrors = <Object>[];
    final collector = FlutterNativeCollector(
      positionStream: (_) {
        final source = StreamController<Position>();
        sources.add(source);
        return source.stream;
      },
      retryDelay: (_) => const Duration(milliseconds: 1),
      isForeground: () => foreground,
    );
    collector.onTemporaryError = temporaryErrors.add;
    try {
      await collector.start('synthetic-b04-stop', const CollectorConfig());
      sources.single.addError(StateError('boom'));
      await eventually(() => temporaryErrors.length == 2);

      await collector.stop('geo-synthetic-b04-stop', 'synthetic-b04-stop');

      foreground = true;
      collector.notifyForegroundResumed();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(sources.length, 1, reason: '已结束的会话回前台时不得重建订阅');
    } finally {
      await collector.dispose();
      for (final source in sources) {
        await source.close();
      }
    }
  });
}
