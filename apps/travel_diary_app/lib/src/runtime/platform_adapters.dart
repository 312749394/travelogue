import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:td_core/td_core.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:td_m3_media/td_m3_media.dart';

import 'location_sampling.dart';
import 'diagnostic_log.dart';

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
  final Map<String, CollectorNativeStatus> _statuses = {};
  StreamSubscription<Position>? _subscription;
  Timer? _retryTimer;
  Timer? _watchdogTimer;
  DateTime? _lastPositionAt;
  bool _watchdogFired = false;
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
  })  : _positionStream = positionStream ??
            ((settings) =>
                Geolocator.getPositionStream(locationSettings: settings)),
        _currentPosition = currentPosition ??
            ((settings) =>
                Geolocator.getCurrentPosition(locationSettings: settings)),
        _log = diagnosticLog ?? DiagnosticLog.instance,
        _retryDelay = retryDelay ??
            ((attempt) => Duration(
                  seconds: _retrySeconds[attempt <= 1
                      ? 0
                      : (attempt >= _retrySeconds.length
                          ? _retrySeconds.length - 1
                          : attempt - 1)],
                ));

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
        _lastPositionAt = DateTime.now();
        _watchdogFired = false;
        // 投递链自愈:单次投递失败不得污染整条链,否则后续所有定位点会被静默丢弃。
        _pendingDelivery = _pendingDelivery.then(
          (_) => _deliver(token, generation, position),
          onError: (_) {},
        );
      },
      onError: (Object error) {
        unawaited(_handleStreamFailure(token, generation, error));
      },
      onDone: () {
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

