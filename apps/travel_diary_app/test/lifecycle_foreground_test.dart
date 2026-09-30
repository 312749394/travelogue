import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travel_diary_app/main.dart';
import 'package:travel_diary_app/src/runtime/diagnostic_log.dart';
import 'package:travel_diary_app/src/runtime/platform_adapters.dart';

/// B04 回归:回前台恢复定位重试的信号不能随诊断开关失效。
///
/// 修复前 main.dart 的生命周期 observer 注册位于 `if (!log.enabled) return;`
/// 之后,release 构建里 ForegroundSignal 无人通知,后台挂起的定位重试
/// 只能等最长 10 分钟的看门狗。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('诊断关闭(release)时 resumed 仍通知 ForegroundSignal', () {
    var notified = 0;
    void listener() => notified++;
    ForegroundSignal.addListener(listener);
    final observer = AppDiagnosticLifecycleObserver(DiagnosticLog(enabled: false));
    WidgetsBinding.instance.addObserver(observer);
    addTearDown(() {
      WidgetsBinding.instance.removeObserver(observer);
      ForegroundSignal.removeListener(listener);
    });

    WidgetsBinding.instance
        .handleAppLifecycleStateChanged(AppLifecycleState.paused);
    WidgetsBinding.instance
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    expect(notified, 1, reason: '诊断关闭时回前台也必须触发定位恢复信号');
  });

  test('resumed 之外的转换不触发前台信号', () {
    var notified = 0;
    void listener() => notified++;
    ForegroundSignal.addListener(listener);
    final observer = AppDiagnosticLifecycleObserver(DiagnosticLog(enabled: false));
    WidgetsBinding.instance.addObserver(observer);
    addTearDown(() {
      WidgetsBinding.instance.removeObserver(observer);
      ForegroundSignal.removeListener(listener);
    });

    WidgetsBinding.instance
        .handleAppLifecycleStateChanged(AppLifecycleState.paused);
    WidgetsBinding.instance
        .handleAppLifecycleStateChanged(AppLifecycleState.inactive);

    expect(notified, 0);
  });

  test('observer 记录与通知互不干扰:监听者抛错不影响生命周期处理', () {
    void boom() => throw StateError('boom');
    ForegroundSignal.addListener(boom);
    final observer = AppDiagnosticLifecycleObserver(DiagnosticLog(enabled: false));
    WidgetsBinding.instance.addObserver(observer);
    addTearDown(() {
      WidgetsBinding.instance.removeObserver(observer);
      ForegroundSignal.removeListener(boom);
    });

    expect(
      () => WidgetsBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed),
      returnsNormally,
      reason: 'notifyResumed 必须吞掉单个监听者异常',
    );
  });
}
