import 'dart:convert';
import 'dart:io';

enum DiagnosticEvent {
  appStarted,
  appLifecycle,
  frameworkError,
  unhandledError,
  bootstrapStarted,
  bootstrapCompleted,
  bootstrapFailed,
  permissionChecked,
  collectorStart,
  collectorStarted,
  collectorStartFailed,
  collectorPause,
  collectorResume,
  collectorStop,
  collectorDisposed,
  streamSubscribed,
  positionReceived,
  firstFixRequested,
  firstFixReceived,
  firstFixFailed,
  stalePositionIgnored,
  sampleSkipped,
  sampleSelected,
  deliverySucceeded,
  deliveryFailed,
  observerFailed,
  streamFailed,
  streamCancelFailed,
  retryScheduled,
  retryStarted,
  streamRecovered,
  watchdogTimeout,
  /// B04 修复:平台 EventChannel listen 抛错(如后台启动前台服务被系统拒绝)
  /// 不会进入 stream onError,而是走 FlutterError.reportError。钩子捕获后
  /// 走标准失败链路,保证 cancel 能平衡 native 侧 listenerCount。
  listenSetupFailed,
  /// B04 修复:重试定时器触发时应用在后台,直接(重)订阅必抛
  /// ForegroundServiceStartNotAllowedException,因此把重试挂起,等回到前台再恢复。
  retryDeferred,
  ingestStarted,
  ingestAcknowledged,
  ingestRejected,
  ingestFailed,
  operationStarted,
  operationCompleted,
  operationFailed,
  eventHandlerFailed,
  jobsRecovered,
  /// 备份/整体恢复功能取消后的升级兼容:旧版本遗留的 m6_backup / m6_restore
  /// 任务在启动时被终结为 cancelled 的数量。
  legacyJobsRetired,
  jobFailed,
  jobRecoveryFailed,
  jobWakeFailed,
  refreshFailed,
}

enum DiagnosticReason {
  invalidCoordinates,
  minimumInterval,
  nearbyMerge,
  noSink,
  staleGeneration,
  unknownSession,
  sessionClosed,
  invalidPoint,
  invalidLat,
  invalidLng,
  invalidAccuracy,
  invalidSpeed,
  invalidTime,
  duplicateInBatch,
  other,
  permissionDenied,
  locationServiceDisabled,
  permissionRestricted,
  permissionGranted,
  resumed,
  inactive,
  paused,
  detached,
  hidden,
  debug,
  profile,
}

/// Local test-build diagnostics. Never accepts messages, coordinates, IDs,
/// paths or arbitrary maps: only events, fixed reasons and numeric counters.
class DiagnosticLog {
  static final instance = DiagnosticLog(
    enabled: !const bool.fromEnvironment('dart.vm.product'),
  );

  final bool enabled;
  final int maxFileBytes;
  final int maxPendingRecords;
  static const _revision =
      String.fromEnvironment('APP_BUILD_REVISION', defaultValue: 'unknown');
  File? _current;
  File? _previous;
  Future<void> _pending = Future<void>.value();
  int _queued = 0;
  int _bytes = 0;
  bool _repairNeeded = false;
  int droppedRecords = 0;
  int writeFailures = 0;

  DiagnosticLog({
    required this.enabled,
    this.maxFileBytes = 1024 * 1024,
    this.maxPendingRecords = 256,
  })  : assert(maxFileBytes >= 512),
        assert(maxPendingRecords > 0);

  /// The caller supplies Android's app-specific external files/diagnostics.
  /// Failure must not prevent startup or affect recording.
  Future<void> initialize(Directory directory) async {
    if (!enabled) return;
    await flush();
    try {
      await directory.create(recursive: true);
      final current = File('${directory.path}/app.jsonl');
      final previous = File('${directory.path}/app.previous.jsonl');
      _bytes = await current.exists() ? await current.length() : 0;
      _current = current;
      _previous = previous;
      await _repairTail();
    } catch (_) {
      writeFailures++;
      _current = null;
      _previous = null;
    }
  }

  void record(
    DiagnosticEvent event, {
    DiagnosticReason? reason,
    Object? error,
    StackTrace? stack,
    int? attempt,
    int? delayMs,
    int? intervalMs,
    int? accepted,
    int? rejected,
    int? duplicates,
    int? callbackCount,
    int? count,
  }) {
    if (!enabled) return;
    if (_current == null || _queued >= maxPendingRecords) {
      droppedRecords++;
      return;
    }
    // No exception.toString(): plugin/SQLite messages may contain private data.
    final data = <String, Object>{
      'schema': 1,
      'timeUtc': DateTime.now().toUtc().toIso8601String(),
      'event': event.name,
      if (event == DiagnosticEvent.appStarted)
        'buildRevision': RegExp(r'^[a-fA-F0-9]{7,40}$').hasMatch(_revision)
            ? _revision
            : 'unknown',
      if (reason != null) 'reason': reason.name,
      if (error != null) 'errorType': _errorType(error),
      if (stack != null) 'stackFrames': _sourceFrames(stack),
      if (attempt != null) 'attempt': attempt,
      if (delayMs != null) 'delayMs': delayMs,
      if (intervalMs != null) 'intervalMs': intervalMs,
      if (accepted != null) 'accepted': accepted,
      if (rejected != null) 'rejected': rejected,
      if (duplicates != null) 'duplicates': duplicates,
      if (callbackCount != null) 'callbackCount': callbackCount,
      if (count != null) 'count': count,
      'droppedRecords': droppedRecords,
      'writeFailures': writeFailures,
    };
    final bytes = utf8.encode('${jsonEncode(data)}\n');
    if (bytes.length > maxFileBytes) {
      droppedRecords++;
      return;
    }
    _queued++;
    _pending = _pending.then((_) async {
      try {
        final current = _current!;
        if (_repairNeeded) await _repairTail();
        if (_bytes + bytes.length > maxFileBytes) {
          final previous = _previous!;
          if (await previous.exists()) await previous.delete();
          if (await current.exists()) await current.rename(previous.path);
          _bytes = 0;
        }
        await current.writeAsBytes(bytes, mode: FileMode.append, flush: true);
        _bytes += bytes.length;
      } catch (_) {
        writeFailures++;
        _repairNeeded = true;
      } finally {
        _queued--;
      }
    });
  }

  Future<void> flush() => _pending;

  // Repair an interrupted append without removing complete earlier records.
  Future<void> _repairTail() async {
    final current = _current!;
    if (await current.exists()) {
      final bytes = await current.readAsBytes();
      final validLength = bytes.lastIndexOf(10) + 1;
      if (validLength != bytes.length) {
        final file = await current.open(mode: FileMode.append);
        try {
          await file.truncate(validLength);
        } finally {
          await file.close();
        }
      }
      _bytes = validLength;
    } else {
      _bytes = 0;
    }
    _repairNeeded = false;
  }

  // Only project package locations are retained, never raw stack text/paths.
  static List<String> _sourceFrames(StackTrace stack) => RegExp(
        r'package:(?:travel_diary_app|td_core|td_m[1-6]_[a-z_]+)/[a-zA-Z0-9_/.]+\.dart:\d+(?::\d+)?',
      ).allMatches(stack.toString()).take(4).map((m) => m.group(0)!).toList();

  static String _errorType(Object error) {
    final type = error.runtimeType.toString();
    return type.length > 80 ? type.substring(0, 80) : type;
  }
}
