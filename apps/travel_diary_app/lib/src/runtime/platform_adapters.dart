import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:td_core/td_core.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:td_m3_media/td_m3_media.dart';

import 'location_sampling.dart';
import 'diagnostic_log.dart';

/// 系统权限的轻量入口:经原生通道请求,失败静默(不影响主流程)。
class SystemPermissions {
  static const MethodChannel _channel =
      MethodChannel('travel_diary/permissions');

  /// Android 13+ 请求 POST_NOTIFICATIONS:保证记录中的前台服务通知
  /// 可见。不阻塞记录启动;请求失败只影响通知显示,不影响采集本身。
  static Future<void> requestNotificationPermission() async {
    try {
      await _channel.invokeMethod<void>('requestNotificationPermission');
    } on PlatformException {
      // 原生侧异常:仅影响通知可见性,不影响采集。
    } on MissingPluginException {
      // 测试/无原生实现环境:无操作。
    }
  }
}

class FlutterLocationAdapter implements LocationAdapter {
  @override
  Future<LocationPermissionStatus> permissionStatus() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      DiagnosticLog.instance.record(
        DiagnosticEvent.permissionChecked,
        reason: DiagnosticReason.locationServiceDisabled,
      );
      return LocationPermissionStatus.restricted;
    }
    var value = await Geolocator.checkPermission();
    if (value == LocationPermission.denied) {
      value = await Geolocator.requestPermission();
    }
    final result = switch (value) {
      LocationPermission.always ||
      LocationPermission.whileInUse =>
        LocationPermissionStatus.granted,
      LocationPermission.denied => LocationPermissionStatus.denied,
      LocationPermission.deniedForever ||
      LocationPermission.unableToDetermine =>
        LocationPermissionStatus.restricted,
    };
    DiagnosticLog.instance.record(
      DiagnosticEvent.permissionChecked,
      reason: switch (result) {
        LocationPermissionStatus.granted => DiagnosticReason.permissionGranted,
        LocationPermissionStatus.denied => DiagnosticReason.permissionDenied,
        _ => DiagnosticReason.permissionRestricted,
      },
    );
    return result;
  }

  /// 分步申请后台定位权限。Android 11 起系统禁止在一次请求里同时拿
  /// 前台和后台定位:必须先获得前台权限,第二次发起请求才会出现
  /// "始终允许"选项;iOS 同理。此方法只在前台权限已获批后调用。
  ///
  /// 用户拒绝(或系统不支持)时返回 false;调用方不得因此阻断前台记录,
  /// 仅影响息屏/后台期间的定位点采集。结果记入诊断日志。
  @override
  Future<bool> requestBackgroundPermission() async {
    if (await Geolocator.checkPermission() == LocationPermission.always) {
      return true;
    }
    final value = await Geolocator.requestPermission();
    final granted = value == LocationPermission.always;
    DiagnosticLog.instance.record(
      DiagnosticEvent.permissionChecked,
      reason: granted
          ? DiagnosticReason.permissionGranted
          : DiagnosticReason.permissionDenied,
    );
    return granted;
  }
}

typedef PositionSink = Future<void> Function(String token, Position position);
typedef PositionStreamFactory = Stream<Position> Function(
    LocationSettings settings);
typedef CurrentPositionFactory = Future<Position> Function(
    LocationSettings settings);

/// 看门狗超时错误:录制中,但定位流长时间无回调也无错误,疑似原生侧静默死亡。
/// 由 [FlutterNativeCollector] 的看门狗定时器合成,复用已有的退避重订阅链路。
class WatchdogTimeoutError extends StateError {
  WatchdogTimeoutError()
      : super('watchdog: recording with no position callback for 10 minutes');
}

/// B04 修复:应用在后台时无法(重)启动前台定位服务,直接订阅会触发
/// Android 的 ForegroundServiceStartNotAllowedException。重试被挂起,
/// 等回到前台再恢复,UI 显示该错误对应的"后台中断"提示,而不是
/// 永远的"正在自动恢复"。
class BackgroundLocationInterruptedError extends StateError {
  BackgroundLocationInterruptedError()
      : super('background retry deferred: foreground service start not allowed '
            'while the app is in background');
}

/// App 前后台切换的轻量中继:main.dart 的生命周期 observer 在 resumed 时
/// 调用 [notifyResumed];[AppRuntime] 在 bootstrap 时订阅、dispose 时退订。
///
/// 解决 B04:后台挂起的定位重试必须在回到前台时立即恢复,不能等看门狗
/// (看门狗在后台可能被冻结,恢复后首次 tick 也可能晚几十分钟)。
class ForegroundSignal {
  static final List<void Function()> _listeners = <void Function()>[];

  static void addListener(void Function() listener) => _listeners.add(listener);

  static void removeListener(void Function() listener) =>
      _listeners.remove(listener);

  static void notifyResumed() {
    for (final listener in List.of(_listeners)) {
      try {
        listener();
      } catch (_) {
        // 单个监听者异常不得影响其他监听者。
      }
    }
  }
}

/// Keeps Android's foreground location service, but requests sparse fixes and
/// stores only a representative point for nearby fixes. Transient stream
/// errors reconnect without changing the user's recording state.
class FlutterNativeCollector implements NativeCollector {
  static const _retrySeconds = [5, 10, 20, 40, 60];

  /// 看门狗:录制中超过该时长无定位回调且无错误时,判定流已静默死亡并重订阅。
  /// 取 2 倍采样间隔(默认 5 分钟),避免把正常的采样间隔误判为故障。
  static const _watchdogCheckInterval = Duration(minutes: 1);
  static const _watchdogSilenceLimit = Duration(minutes: 10);

  final PositionStreamFactory _positionStream;
  final CurrentPositionFactory _currentPosition;
  final Duration Function(int attempt) _retryDelay;
  final DiagnosticLog _log;

  /// B04 修复:应用是否在前台。后台(重)订阅会触发 Android 的
  /// ForegroundServiceStartNotAllowedException,因此重试定时器必须带前台门控。
  /// 默认读 WidgetsBinding 生命周期;测试可注入。
  final bool Function() _isForeground;
  static bool _defaultIsForeground() {
    try {
      final state = WidgetsBinding.instance.lifecycleState;
      // 测试环境或未知状态下保持旧行为(允许订阅),避免误判导致永不重试。
      if (state == null) return true;
      return state == AppLifecycleState.resumed;
    } catch (_) {
      return true;
    }
  }

  final Map<String, CollectorNativeStatus> _statuses = {};
  StreamSubscription<Position>? _subscription;
  Timer? _retryTimer;
  Timer? _watchdogTimer;
  DateTime? _lastPositionAt;
  bool _watchdogFired = false;

  /// B04 修复:平台 EventChannel listen 抛错(如后台启动 FGS 被拒)不会进入
  /// stream onError,而是走 FlutterError.reportError。记录每次 subscribe 的
  /// 时间,钩子在错误到达时若该值非空,说明这是"订阅已建立但平台 listen 失败"
  /// 的僵尸状态,走标准失败链路处理。
  DateTime? _pendingListenAt;

  /// B04 修复:重试因后台被挂起,等回到前台由 [notifyForegroundResumed] 恢复。
  bool _retryDeferredForForeground = false;

  /// 回到前台的恢复流程重入保护。
  bool _resumeRecovering = false;
  Future<void> _pendingDelivery = Future<void>.value();
  SparseLocationSampler _sampler = SparseLocationSampler();
  PositionSink? onPosition;
  void Function(Object error)? onTemporaryError;
  void Function()? onRecovered;
  void Function(Object error)? onError;
  String? _activeOperationId;
  String? _activeToken;
  CollectorConfig? _activeConfig;
  int _generation = 0;
  int _retryAttempt = 0;
  int _callbackCount = 0;

  FlutterNativeCollector({
    PositionStreamFactory? positionStream,
    CurrentPositionFactory? currentPosition,
    Duration Function(int attempt)? retryDelay,
    DiagnosticLog? diagnosticLog,
    bool Function()? isForeground,
  })  : _positionStream = positionStream ??
            ((settings) =>
                Geolocator.getPositionStream(locationSettings: settings)),
        _currentPosition = currentPosition ??
            ((settings) =>
                Geolocator.getCurrentPosition(locationSettings: settings)),
        _log = diagnosticLog ?? DiagnosticLog.instance,
        _isForeground = isForeground ?? _defaultIsForeground,
        _retryDelay = retryDelay ??
            ((attempt) => Duration(
                  seconds: _retrySeconds[attempt <= 1
                      ? 0
                      : (attempt >= _retrySeconds.length
                          ? _retrySeconds.length - 1
                          : attempt - 1)],
                )) {
    _installListenFailureHook();
  }

  /// B04 修复:EventChannel 的平台 listen 方法抛错时,Flutter 框架不会把异常
  /// 发给该 stream 的 onError,而是走 FlutterError.reportError(同时被
  /// main.dart 的 zone 守卫记为 frameworkError)。这里链式挂载一个钩子,
  /// 识别出定位流 listen 失败后走统一失败链路,避免"重试链以为重订阅成功"
  /// 的僵尸状态。钩子只处理 subscribe 后尚未确认成功的窗口,平时是惰性的。
  void _installListenFailureHook() {
    final previous = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      try {
        _notePlatformListenFailure(details.exception);
      } catch (_) {
        // 钩子自身绝不能抛异常,否则会污染框架的错误上报链。
      }
      previous?.call(details);
    };
  }

  void _notePlatformListenFailure(Object exception) {
    if (_pendingListenAt == null) return;
    if (!_isForegroundServiceStartRejected(exception)) return;
    _pendingListenAt = null;
    final token = _activeToken;
    if (token == null) return;
    _log.record(DiagnosticEvent.listenSetupFailed, error: exception);
    // 平台 onListen 在 native 侧先 listenerCount++ 再抛错;走标准失败链路
    // cancel 僵尸订阅,把计数平衡回来,再按前后台决定立即重试或挂起。
    unawaited(_handleStreamFailure(token, _generation, exception));
  }

  /// 只识别"后台(重)启动前台定位服务被系统拒绝"这一类错误,
  /// 其他 frameworkError(如渲染异常)一律放行给原来的 handler。
  bool _isForegroundServiceStartRejected(Object error) {
    if (error is! PlatformException) return false;
    final message = error.message ?? '';
    return message.contains('ForegroundServiceStartNotAllowedException') ||
        (message.contains('startForeground') && message.contains('not allowed'));
  }

  /// B04 修复:回到前台时的恢复入口。若定位流曾因后台挂起
  /// ([_retryDeferredForForeground])、看门狗触发或长时间静默,立即取消旧订阅
  /// 并重建,而不是等下一个看门狗/重试周期。流健康时是空操作,不重复订阅。
  void notifyForegroundResumed() {
    unawaited(_recoverOnForegroundResumed());
  }

  Future<void> _recoverOnForegroundResumed() async {
    if (_resumeRecovering) return;
    final token = _activeToken;
    final config = _activeConfig;
    if (token == null || config == null) return;
    if (!_retryDeferredForForeground &&
        !_watchdogFired &&
        !_silenceBeyondLimit()) {
      return;
    }
    _resumeRecovering = true;
    try {
      _retryDeferredForForeground = false;
      _retryTimer?.cancel();
      _retryTimer = null;
      _generation++;
      final old = _subscription;
      _subscription = null;
      try {
        await old?.cancel();
      } catch (cancelError, stack) {
        _log.record(DiagnosticEvent.streamCancelFailed,
            error: cancelError, stack: stack);
      }
      if (_activeToken != token || _activeConfig == null) return;
      // 置 1 让首个定位点触发 streamRecovered,从而清掉"后台中断"等提示。
      _retryAttempt = 1;
      _subscribe(_settings(config), token);
      _lastPositionAt = DateTime.now();
      _watchdogFired = false;
    } finally {
      _resumeRecovering = false;
    }
  }

  bool _silenceBeyondLimit() {
    final last = _lastPositionAt;
    if (last == null) return false;
    return DateTime.now().difference(last) >= _watchdogSilenceLimit;
  }

  @override
  Future<CollectorStartOutcome> start(
    String operationId,
    CollectorConfig config,
  ) async {
    _log.record(
      DiagnosticEvent.collectorStart,
      intervalMs: config.intervalMs ?? 300000,
    );
    final existing = _statuses[operationId];
    if (existing != null && existing.nativeSessionToken != null) {
      return CollectorStarted(existing.nativeSessionToken!);
    }
    try {
      final token = 'geo-$operationId';
      _retryTimer?.cancel();
      _retryTimer = null;
      _generation++;
      await _subscription?.cancel();
      await _pendingDelivery;
      _subscription = null;
      _activeOperationId = operationId;
      _activeToken = token;
      _activeConfig = config;
      _retryAttempt = 0;
      _callbackCount = 0;
      _sampler = SparseLocationSampler(
        minimumInterval: Duration(milliseconds: config.intervalMs ?? 300000),
        mergeRadiusM: config.distanceFilterM ?? 30,
      );
      _subscribe(_settings(config), token);
      _startWatchdog(token);
      _statuses[operationId] = CollectorNativeStatus(
        operationId: operationId,
        nativeSessionToken: token,
        running: true,
        paused: false,
      );
      _log.record(DiagnosticEvent.collectorStarted);
      return CollectorStarted(token);
    } catch (error, stack) {
      _log.record(DiagnosticEvent.collectorStartFailed,
          error: error, stack: stack);
      _activeOperationId = null;
      _activeToken = null;
      _activeConfig = null;
      return CollectorStartRejected(error.toString());
    }
  }

  @override
  Future<CollectorOpOutcome> pause(String nativeSessionToken) async {
    _log.record(DiagnosticEvent.collectorPause);
    if (_activeToken != nativeSessionToken || _activeConfig == null) {
      return const CollectorOpFailed('session_not_found');
    }
    _retryTimer?.cancel();
    _retryTimer = null;
    _stopWatchdog();
    _generation++;
    // 用户主动暂停:清掉后台挂起态,避免回前台时重建已暂停的流。
    _pendingListenAt = null;
    _retryDeferredForForeground = false;
    await _subscription?.cancel();
    _subscription = null;
    await _pendingDelivery;
    _sampler.reset();
    _updateStatus(running: false, paused: true);
    return const CollectorOpConfirmed();
  }

  @override
  Future<CollectorOpOutcome> resume(String nativeSessionToken) async {
    _log.record(DiagnosticEvent.collectorResume);
    if (_activeToken != nativeSessionToken || _activeConfig == null) {
      return const CollectorOpFailed('session_not_found');
    }
    try {
      _sampler.reset();
      _retryAttempt = 0;
      _subscribe(_settings(_activeConfig!), nativeSessionToken);
      _startWatchdog(nativeSessionToken);
      _updateStatus(running: true, paused: false);
      return const CollectorOpConfirmed();
    } catch (error) {
      return CollectorOpFailed(error.toString());
    }
  }

  @override
  Future<CollectorOpOutcome> stop(
    String nativeSessionToken,
    String operationId,
  ) async {
    _log.record(DiagnosticEvent.collectorStop);
    if (_activeToken == nativeSessionToken) {
      _retryTimer?.cancel();
      _retryTimer = null;
      _stopWatchdog();
      _generation++;
      // 结束录制:清掉后台挂起态,保证无残留订阅/定时器。
      _pendingListenAt = null;
      _retryDeferredForForeground = false;
      await _subscription?.cancel();
      _subscription = null;
      await _pendingDelivery;
      _activeToken = null;
      _activeOperationId = null;
      _activeConfig = null;
      _sampler.reset();
    }
    _statuses.remove(operationId);
    return const CollectorOpConfirmed();
  }

  @override
  CollectorNativeStatus? statusOf(String operationId) => _statuses[operationId];

  /// M1 写入会话 token 后再取首点，避免流的首次回调早于会话提交。
  /// 单次请求失败不停止持续定位流，后者仍可补上首点。
  Future<void> primeFirstFix(String token) async {
    if (_activeToken != token) return;
    _log.record(DiagnosticEvent.firstFixRequested);
    final generation = _generation;
    try {
      final position = await _currentPosition(
        const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 30),
        ),
      );
      if (_activeToken != token || generation != _generation) {
        _log.record(
          DiagnosticEvent.stalePositionIgnored,
          reason: DiagnosticReason.staleGeneration,
        );
        return;
      }
      _log.record(DiagnosticEvent.firstFixReceived);
      _lastPositionAt = DateTime.now();
      _watchdogFired = false;
      _pendingDelivery = _pendingDelivery.then(
        (_) => _deliver(token, generation, position),
        onError: (_) {},
      );
      await _pendingDelivery;
    } catch (error, stack) {
      _log.record(DiagnosticEvent.firstFixFailed, error: error, stack: stack);
      if (_activeToken == token && generation == _generation) {
        _safeNotify(() => onTemporaryError?.call(error));
      }
    }
  }

  LocationSettings _settings(CollectorConfig config) {
    final interval = Duration(milliseconds: config.intervalMs ?? 300000);
    if (defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        accuracy: LocationAccuracy.medium,
        // Keep stationary updates available; the sampler performs the merge.
        distanceFilter: 0,
        intervalDuration: interval,
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: '旅行记录中',
          notificationText: '约每五分钟记录一次位置',
          notificationChannelName: '旅行位置记录',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    }
    return const LocationSettings(
      accuracy: LocationAccuracy.medium,
      distanceFilter: 0,
    );
  }

  void _subscribe(LocationSettings settings, String token) {
    final generation = ++_generation;
    _log.record(DiagnosticEvent.streamSubscribed, attempt: _retryAttempt);
    // B04:平台 listen 抛错走 FlutterError 而非 stream onError,钩子靠该标记识别。
    _pendingListenAt = DateTime.now();
    _subscription = _positionStream(settings).listen(
      (position) {
        if (_activeToken != token || generation != _generation) {
          _log.record(
            DiagnosticEvent.stalePositionIgnored,
            reason: DiagnosticReason.staleGeneration,
          );
          return;
        }
        _log.record(
          DiagnosticEvent.positionReceived,
          callbackCount: ++_callbackCount,
        );
        // 首个回调到达说明平台 listen 成功,订阅已确认。
        _pendingListenAt = null;
        _lastPositionAt = DateTime.now();
        _watchdogFired = false;
        // 投递链自愈:单次投递失败不得污染整条链,否则后续所有定位点会被静默丢弃。
        _pendingDelivery = _pendingDelivery.then(
          (_) => _deliver(token, generation, position),
          onError: (_) {},
        );
      },
      onError: (Object error) {
        // 流错误即 listen 结果已知,不再需要钩子兜底。
        _pendingListenAt = null;
        unawaited(_handleStreamFailure(token, generation, error));
      },
      onDone: () {
        _pendingListenAt = null;
        unawaited(
          _handleStreamFailure(token, generation, StateError('定位流意外结束')),
        );
      },
    );
  }

  /// 启动看门狗:每分钟检查一次,录制中超过 [_watchdogSilenceLimit]
  /// 无定位回调且无错误时,判定定位流已静默死亡,走已有退避链路重订阅。
  ///
  /// B04 诊断:记录实际静默时长(silenceMs)。若 Dart isolate 曾被冻结,
  /// 恢复后首次 tick 的 silenceMs 会远大于 _watchdogSilenceLimit,
  /// 直接量化"冻结窗口",区分"流死了"与"Dart 被挂起"。
  void _startWatchdog(String token) {
    _stopWatchdog();
    _lastPositionAt = DateTime.now();
    _watchdogFired = false;
    _watchdogTimer = Timer.periodic(_watchdogCheckInterval, (_) {
      if (_activeToken != token || _activeConfig == null) return;
      if (_retryTimer != null) return; // 已在退避重试中,不重复触发
      if (_watchdogFired) return;
      final last = _lastPositionAt;
      if (last == null) return;
      final silence = DateTime.now().difference(last);
      if (silence >= _watchdogSilenceLimit) {
        _log.record(
          DiagnosticEvent.watchdogTimeout,
          callbackCount: _callbackCount,
          // B04:实际静默毫秒数,用于量化 Dart 冻结窗口。
          intervalMs: silence.inMilliseconds,
        );
        _watchdogFired = true;
        unawaited(
          _handleStreamFailure(token, _generation, WatchdogTimeoutError()),
        );
      }
    });
  }

  void _stopWatchdog() {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _lastPositionAt = null;
    _watchdogFired = false;
  }

  Future<void> _handleStreamFailure(
    String token,
    int generation,
    Object error,
  ) async {
    if (_activeToken != token || generation != _generation) return;
    // 流错误即 listen 结果已知,不再需要 FlutterError 钩子兜底。
    _pendingListenAt = null;
    _log.record(
      DiagnosticEvent.streamFailed,
      error: error,
      reason: error is LocationServiceDisabledException
          ? DiagnosticReason.locationServiceDisabled
          : (error is PermissionDeniedException ||
                  error is InvalidPermissionException ||
                  error is PermissionDefinitionsNotFoundException)
              ? DiagnosticReason.permissionDenied
              : DiagnosticReason.other,
    );
    final retryGeneration = ++_generation;
    final old = _subscription;
    _subscription = null;
    try {
      await old?.cancel();
    } catch (cancelError, stack) {
      _log.record(DiagnosticEvent.streamCancelFailed,
          error: cancelError, stack: stack);
      // The generation guard already invalidated the old subscription.
      // A failed cancellation must not block the replacement stream.
    }
    if (_activeToken != token || _generation != retryGeneration) return;
    if (error is PermissionDeniedException ||
        error is LocationServiceDisabledException ||
        error is InvalidPermissionException ||
        error is PermissionDefinitionsNotFoundException) {
      final operationId = _activeOperationId;
      if (operationId != null) _statuses.remove(operationId);
      _activeOperationId = null;
      _activeToken = null;
      _activeConfig = null;
      _safeNotify(() => onError?.call(error));
      return;
    }
    _safeNotify(() => onTemporaryError?.call(error));
    _retryAttempt++;
    final retryDelay = _retryDelay(_retryAttempt);
    _log.record(
      DiagnosticEvent.retryScheduled,
      attempt: _retryAttempt,
      delayMs: retryDelay.inMilliseconds,
    );
    // B04 诊断:记录计划触发时间,retryStarted 时对比实际延迟,
    // 量化 Timer 在后台被推迟了多久。
    final scheduledAt = DateTime.now();
    _retryTimer = Timer(retryDelay, () {
      _retryTimer = null;
      if (_activeToken != token || _activeConfig == null) return;
      // B04 修复:后台(重)订阅必抛 ForegroundServiceStartNotAllowedException,
      // 且抛错点在 native listenerCount++ 之后、Dart cancel 之前,
      // 会泄漏计数导致结束旅行时 native 拒绝停止服务。
      // 因此后台不再尝试订阅,直接挂起,等回到前台由 notifyForegroundResumed 恢复。
      if (!_isForeground()) {
        _retryDeferredForForeground = true;
        _log.record(DiagnosticEvent.retryDeferred, attempt: _retryAttempt);
        _safeNotify(() =>
            onTemporaryError?.call(BackgroundLocationInterruptedError()));
        return;
      }
      _log.record(
        DiagnosticEvent.retryStarted,
        attempt: _retryAttempt,
        // B04:计划延迟 vs 实际延迟的差值,量化后台 Timer 推迟。
        intervalMs: DateTime.now().difference(scheduledAt).inMilliseconds,
      );
      try {
        _subscribe(_settings(_activeConfig!), token);
        // 重订阅后看门狗重新计时,给新订阅一个完整的静默窗口。
        _lastPositionAt = DateTime.now();
        _watchdogFired = false;
      } catch (retryError) {
        unawaited(_handleStreamFailure(token, _generation, retryError));
      }
    });
  }

  Future<void> _deliver(String token, int generation, Position position) async {
    try {
      if (_activeToken != token || generation != _generation) return;
      if (_retryAttempt > 0) {
        _log.record(DiagnosticEvent.streamRecovered, attempt: _retryAttempt);
        _retryAttempt = 0;
        _safeNotify(() => onRecovered?.call());
      }
      final decision = _sampler.decide(
        position.timestamp,
        position.latitude,
        position.longitude,
      );
      if (decision != LocationSampleDecision.store) {
        _log.record(
          DiagnosticEvent.sampleSkipped,
          reason: switch (decision) {
            LocationSampleDecision.invalidCoordinates =>
              DiagnosticReason.invalidCoordinates,
            LocationSampleDecision.minimumInterval =>
              DiagnosticReason.minimumInterval,
            LocationSampleDecision.nearbyMerge => DiagnosticReason.nearbyMerge,
            LocationSampleDecision.store => DiagnosticReason.other,
          },
        );
        return;
      }
      _log.record(DiagnosticEvent.sampleSelected);
      final sink = onPosition;
      if (sink == null) {
        _log.record(
          DiagnosticEvent.sampleSkipped,
          reason: DiagnosticReason.noSink,
        );
        return;
      }
      try {
        await sink(token, position);
        _sampler.markStored(
          position.timestamp,
          position.latitude,
          position.longitude,
        );
        _log.record(DiagnosticEvent.deliverySucceeded);
      } catch (error, stack) {
        _log.record(DiagnosticEvent.deliveryFailed, error: error, stack: stack);
        _safeNotify(() => onError?.call(error));
      }
    } catch (error, stack) {
      _log.record(DiagnosticEvent.deliveryFailed, error: error, stack: stack);
      // _deliver 绝不向外抛异常,见 _safeNotify 说明。
    }
  }

  /// 观察者回调一律吞异常:任何逃逸都会污染 _pendingDelivery 整条链,
  /// 导致后续所有定位点被静默丢弃(2026-09-28 零定位点故障的疑似诱因之一)。
  void _safeNotify(void Function() notify) {
    try {
      notify();
    } catch (error, stack) {
      _log.record(DiagnosticEvent.observerFailed, error: error, stack: stack);
    }
  }

  void _updateStatus({required bool running, required bool paused}) {
    final operationId = _activeOperationId;
    if (operationId == null) return;
    _statuses[operationId] = CollectorNativeStatus(
      operationId: operationId,
      nativeSessionToken: _activeToken,
      running: running,
      paused: paused,
    );
  }

  Future<void> dispose() async {
    _log.record(DiagnosticEvent.collectorDisposed);
    _retryTimer?.cancel();
    _retryTimer = null;
    _stopWatchdog();
    _generation++;
    _pendingListenAt = null;
    _retryDeferredForForeground = false;
    await _subscription?.cancel();
    _subscription = null;
    await _pendingDelivery;
    _statuses.clear();
    _activeOperationId = null;
    _activeToken = null;
    _activeConfig = null;
  }
}

class FlutterFileAdapter implements FileAdapter {
  @override
  Future<List<int>> readAsBytes(String fileRef) => File(fileRef).readAsBytes();
}

/// Bridges photo_manager's asynchronous platform API to M3's synchronous
/// scan boundary one page at a time, without retaining all original photos.
class FlutterPhotoSource implements PhotoSourceAdapter, PhotoThumbnailSource {
  MediaCapabilities _capabilities = const MediaCapabilities(
    scope: AlbumScope.none,
    canReadLocation: false,
    canReselect: true,
  );
  final Map<String, PhotoAssetMeta> _metadata = {};
  final Map<String, PhotoAssetMeta> _knownMetadata = {};
  final Map<String, List<int>> _bytes = {};
  final Map<String, List<int>> _thumbnails = {};
  final Map<String, AssetEntity> _entities = {};

  Future<int> scanPages({
    required TimeRange range,
    required Future<void> Function(int count) onPage,
    int pageSize = 24,
  }) async {
    final permission = await PhotoManager.requestPermissionExtend();
    final scope = !permission.hasAccess
        ? AlbumScope.none
        : (permission.isLimited ? AlbumScope.selected : AlbumScope.all);
    _capabilities = MediaCapabilities(
      scope: scope,
      canReadLocation: permission.hasAccess,
      canReselect: true,
    );
    _metadata.clear();
    _knownMetadata.clear();
    _bytes.clear();
    _thumbnails.clear();
    // 修复:_entities 纳入扫描期缓存的生命周期——此前只增不减,跨多次
    // 扫描持有所有见过的 AssetEntity(含平台侧资源引用)。
    _entities.clear();
    if (!permission.hasAccess) {
      await onPage(0);
      return 0;
    }

    final albums = await PhotoManager.getAssetPathList(
      onlyAll: true,
      type: RequestType.image,
      filterOption: FilterOptionGroup(
        createTimeCond: DateTimeCond(
          min: DateTime.fromMillisecondsSinceEpoch(range.startUtc ?? 0),
          max: DateTime.fromMillisecondsSinceEpoch(
            range.endUtc ?? DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      ),
    );
    if (albums.isEmpty) {
      await onPage(0);
      return 0;
    }
    var total = 0;
    var visitedPage = false;
    for (var page = 0;; page++) {
      final assets =
          await albums.first.getAssetListPaged(page: page, size: pageSize);
      if (assets.isEmpty) break;
      visitedPage = true;
      _metadata.clear();
      _bytes.clear();
      _thumbnails.clear();
      for (final asset in assets) {
        final capturedAt = asset.createDateTime.toUtc().millisecondsSinceEpoch;
        if (!range.contains(capturedAt)) continue;
        _entities[asset.id] = asset;
        List<int>? data;
        try {
          data = await asset.originBytes;
        } catch (_) {
          // Keep the metadata and report the original as unavailable.
        }
        LatLng? latLng;
        try {
          latLng = await asset.latlngAsync();
        } catch (_) {
          latLng = asset.latLng;
        }
        String? title = asset.title;
        if (title == null) {
          try {
            title = await asset.titleAsync;
          } catch (_) {
            title = null;
          }
        }
        final extension = title?.contains('.') == true
            ? title!.split('.').last.toLowerCase()
            : 'jpg';
        if (data != null) _bytes[asset.id] = data;
        List<int>? thumbnail;
        try {
          thumbnail = await asset.thumbnailDataWithSize(
            const ThumbnailSize(512, 512),
            quality: 80,
          );
        } catch (_) {
          // A missing preview does not discard the original metadata.
        }
        if (thumbnail != null) _thumbnails[asset.id] = thumbnail;
        final meta = PhotoAssetMeta(
          assetId: asset.id,
          sourceRef: asset.id,
          capturedAtUtc: capturedAt,
          timeZoneKnown: false,
          lat: latLng?.latitude,
          lng: latLng?.longitude,
          type: MediaType.photo,
          sizeBytes: data?.length,
          fileExt: extension,
          availability: data == null
              ? MediaAvailability.missing
              : MediaAvailability.localAccessible,
        );
        _metadata[asset.id] = meta;
        _knownMetadata[asset.id] = meta;
      }
      total += _metadata.length;
      await onPage(_metadata.length);
      if (assets.length < pageSize) break;
    }
    if (!visitedPage) await onPage(0);
    _metadata.clear();
    _bytes.clear();
    _thumbnails.clear();
    // 扫描结束即释放实体句柄;后续按 ID 取用走 AssetEntity.fromId。
    _entities.clear();
    return total;
  }

  Future<void> preloadOriginals(Iterable<String> assetIds) async {
    _bytes.clear();
    for (final id in assetIds.toSet()) {
      final asset = _entities[id] ?? await AssetEntity.fromId(id);
      if (asset == null) continue;
      if (!_knownMetadata.containsKey(id)) {
        String? title = asset.title;
        if (title == null) {
          try {
            title = await asset.titleAsync;
          } catch (_) {
            title = null;
          }
        }
        _knownMetadata[id] = PhotoAssetMeta(
          assetId: id,
          sourceRef: id,
          type: MediaType.photo,
          availability: MediaAvailability.localAccessible,
          fileExt: title?.contains('.') == true
              ? title!.split('.').last.toLowerCase()
              : 'jpg',
        );
      }
      try {
        final bytes = await asset.originBytes;
        if (bytes != null) _bytes[id] = bytes;
      } catch (_) {
        // The copy job will mark this source unavailable without dropping
        // other selected photos from the batch.
      }
    }
  }

  @override
  MediaCapabilities getCapabilities() => _capabilities;

  @override
  List<PhotoAssetMeta> listAssets(PhotoListQuery query) => _metadata.values
      .where((item) =>
          item.capturedAtUtc == null ||
          query.range.contains(item.capturedAtUtc!))
      .toList(growable: false);

  @override
  List<PhotoAssetMeta> assetsByIds(Iterable<String> assetIds) => [
        for (final id in assetIds)
          if (_knownMetadata[id] case final value?) value,
      ];

  @override
  List<int> readLocal(PhotoAssetMeta asset) {
    final value = _bytes[asset.assetId];
    if (value == null) {
      throw const SourceUnavailable(
        '照片已不可读',
        {'reason': 'missing'},
      );
    }
    return value;
  }

  @override
  List<int> readThumbnail(PhotoAssetMeta asset) =>
      _thumbnails[asset.assetId] ?? readLocal(asset);

  @override
  List<int> fetchCloud(PhotoAssetMeta asset) {
    throw const NetworkUnavailable('未启用云端原图下载');
  }
}

