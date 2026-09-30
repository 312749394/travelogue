import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'src/app.dart';
import 'src/runtime/app_runtime.dart';
import 'src/runtime/app_scope.dart';
import 'src/runtime/diagnostic_log.dart';
import 'src/runtime/platform_adapters.dart';
import 'src/theme/app_theme.dart';
import 'src/widgets/launch_status.dart';
import 'src/widgets/map_startup_gate.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _initializeDiagnostics();
  final dark = WidgetsBinding.instance.platformDispatcher.platformBrightness ==
      Brightness.dark;
  SystemChrome.setSystemUIOverlayStyle(
    SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: dark ? AppColors.darkCanvas : AppColors.canvas,
      systemNavigationBarIconBrightness:
          dark ? Brightness.light : Brightness.dark,
    ),
  );
  runApp(const MapStartupGate(child: _BootstrapApp()));
}

Future<void> _initializeDiagnostics() async {
  final log = DiagnosticLog.instance;
  // B04 修复:observer 注册必须先于诊断开关判断。release 下日志关闭,
  // 但 ForegroundSignal.notifyResumed() 是后台挂起重试回前台恢复的唯一
  // 触发点,不能随诊断一起失效;record/flush 在 enabled=false 时为空操作。
  WidgetsBinding.instance.addObserver(AppDiagnosticLifecycleObserver(log));
  if (!log.enabled) return;
  try {
    final root = Platform.isAndroid
        ? await getExternalStorageDirectory()
        : await getApplicationSupportDirectory();
    if (root == null) throw StateError('Diagnostic storage unavailable');
    await log.initialize(Directory('${root.path}/diagnostics'));
    log.record(
      DiagnosticEvent.appStarted,
      reason: const bool.fromEnvironment('dart.vm.profile')
          ? DiagnosticReason.profile
          : DiagnosticReason.debug,
    );
    await log.flush();
  } catch (_) {
    // Diagnostics must not stop startup. Do not print raw platform errors.
    debugPrint('测试日志目录不可用');
  }
  final previousFlutterHandler = FlutterError.onError;
  FlutterError.onError = (details) {
    log.record(DiagnosticEvent.frameworkError,
        error: details.exception, stack: details.stack);
    previousFlutterHandler?.call(details);
  };
  final dispatcher = WidgetsBinding.instance.platformDispatcher;
  final previousPlatformHandler = dispatcher.onError;
  dispatcher.onError = (error, stack) {
    log.record(DiagnosticEvent.unhandledError, error: error, stack: stack);
    return previousPlatformHandler?.call(error, stack) ?? false;
  };
}

@visibleForTesting
class AppDiagnosticLifecycleObserver extends WidgetsBindingObserver {
  AppDiagnosticLifecycleObserver(this._log);

  final DiagnosticLog _log;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _log.record(
      DiagnosticEvent.appLifecycle,
      reason: switch (state) {
        AppLifecycleState.resumed => DiagnosticReason.resumed,
        AppLifecycleState.inactive => DiagnosticReason.inactive,
        AppLifecycleState.paused => DiagnosticReason.paused,
        AppLifecycleState.detached => DiagnosticReason.detached,
        AppLifecycleState.hidden => DiagnosticReason.hidden,
      },
    );
    unawaited(_log.flush());
    // B04 修复:回到前台时通知 collector,立即恢复被后台挂起的定位重试,
    // 而不是等看门狗(后台可能被冻结,恢复后首次 tick 也可能晚几十分钟)。
    if (state == AppLifecycleState.resumed) {
      ForegroundSignal.notifyResumed();
    }
  }
}

class _BootstrapApp extends StatefulWidget {
  const _BootstrapApp();

  @override
  State<_BootstrapApp> createState() => _BootstrapAppState();
}

class _BootstrapAppState extends State<_BootstrapApp> {
  late final Future<AppRuntime> _runtime = _bootstrap();

  Future<AppRuntime> _bootstrap() async {
    try {
      return await AppRuntime.bootstrap();
    } catch (error, stack) {
      DiagnosticLog.instance.record(
        DiagnosticEvent.bootstrapFailed,
        error: error,
        stack: stack,
      );
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<AppRuntime>(
      future: _runtime,
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          return AppScope(
            runtime: snapshot.data!,
            child: const TravelDiaryApp(),
          );
        }
        if (snapshot.hasError) {
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light,
            darkTheme: AppTheme.dark,
            themeMode: ThemeMode.system,
            home: Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text('应用启动失败\n${snapshot.error}'),
                ),
              ),
            ),
          );
        }
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: ThemeMode.system,
          home: const LaunchStatus(message: '正在准备旅行记录'),
        );
      },
    );
  }
}
