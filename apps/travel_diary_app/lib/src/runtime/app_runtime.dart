import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:path_provider/path_provider.dart';
import 'package:td_core/td_core.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:td_m2_track/td_m2_track.dart' as m2;
import 'package:td_m3_media/td_m3_media.dart' as m3;
import 'package:td_m4_journal/td_m4_journal.dart' as m4;
import 'package:td_m5_map/td_m5_map.dart';
import 'package:td_m6_data/td_m6_data.dart';

import 'platform_adapters.dart';
import 'diagnostic_log.dart';

class AppRuntime extends ChangeNotifier {
  final AppDatabase database;
  final EventBus bus;
  final FlutterNativeCollector collector;
  final FlutterPhotoSource photoSource;
  final M1RecordingModule m1;
  final m2.M2TrackModule m2Module;
  final m3.M3MediaModule m3Module;
  final m4.M4JournalModule m4Module;
  final M5MapModule m5;
  final M6DataModule m6;

  List<TripSummary> trips = const [];
  String? selectedTripId;
  String? selectedStepId;
  String? lastError;
  String? locationWarning;
  bool busy = false;
  bool _jobsScheduled = false;
  Timer? _jobWakeTimer;
  bool _disposed = false;
  int _positionSequence = 0;

  static const _runnableJobKinds = <String>[
    m2.AnalysisEngine.jobKind,
    m3.MediaIndex.jobKind,
    m3.MediaStorage.jobKind,
    m3.MediaMatching.jobKind,
    m4.SuggestionEngine.jobKind,
    ExportFlow.jobKind,
    BackupFlow.jobKind,
    RestoreFlow.jobKind,
    TripDeletionFlow.jobKind,
  ];

  TripDetail? _cachedTripDetail;
  List<m4.TimelineItem>? _cachedTimeline;
  List<m4.ReviewQueueItem>? _cachedReviewItems;
  MapScene? _cachedMapScene;
  String? _cachedTripId;

  AppRuntime._({
    required this.database,
    required this.bus,
    required this.collector,
    required this.photoSource,
    required this.m1,
    required this.m2Module,
    required this.m3Module,
    required this.m4Module,
    required this.m5,
    required this.m6,
  });

  static Future<AppRuntime> bootstrap({String? dataRootPath}) async {
    DiagnosticLog.instance.record(DiagnosticEvent.bootstrapStarted);
    final support =
        dataRootPath == null ? await getApplicationSupportDirectory() : null;
    final dataRoot = Directory(
      dataRootPath ?? '${support!.path}${Platform.pathSeparator}travel_diary',
    )..createSync(recursive: true);
    final databasePath =
        '${dataRoot.path}${Platform.pathSeparator}travel_diary.sqlite';
    final exports = Directory(
      '${dataRoot.path}${Platform.pathSeparator}exports',
    )..createSync(recursive: true);
    final maps = Directory(
      '${dataRoot.path}${Platform.pathSeparator}map_cache',
    )..createSync(recursive: true);

    final database = AppDatabase.file(databasePath);
    final bus = EventBus();
    final collector = FlutterNativeCollector();
    final photoSource = FlutterPhotoSource();
    final m1 = M1RecordingModule(
      adb: database,
      bus: bus,
      location: FlutterLocationAdapter(),
      collector: collector,
      files: FlutterFileAdapter(),
    );
    final m2Module = m2.M2TrackModule(adb: database, bus: bus);
    final m3Module = m3.M3MediaModule(
      adb: database,
      bus: bus,
      adapter: photoSource,
      filesRootDir: dataRoot.path,
    );
    final m4Module = m4.M4JournalModule(
      adb: database,
      bus: bus,
      localDate: (utcMs, _) {
        final local = DateTime.fromMillisecondsSinceEpoch(utcMs).toLocal();
        return '${local.year.toString().padLeft(4, '0')}-'
            '${local.month.toString().padLeft(2, '0')}-'
            '${local.day.toString().padLeft(2, '0')}';
      },
    );
    final m5 = M5MapModule(
      adb: database,
      bus: bus,
      exportRoot: exports.path,
    );
    final m6 = M6DataModule(
      adb: database,
      bus: bus,
      dataRoot: dataRoot.path,
      exportRoot: exports.path,
      mapCacheRoot: maps.path,
      databasePath: databasePath,
    );
    database.migrate();
    // This app owns the only Dart job executor; a restarted process may
    // reclaim every job left running by its predecessor.
    final recoveredJobs = m1.jobs.recoverStaleRunning(maxAge: null);
    DiagnosticLog.instance.record(
      DiagnosticEvent.jobsRecovered,
      count: recoveredJobs.length,
    );

    final runtime = AppRuntime._(
      database: database,
      bus: bus,
      collector: collector,
      photoSource: photoSource,
      m1: m1,
      m2Module: m2Module,
      m3Module: m3Module,
      m4Module: m4Module,
      m5: m5,
      m6: m6,
    );
    collector.onPosition = runtime._ingestPosition;
    collector.onError = (error) {
      runtime.lastError = runtime._message(error);
      runtime.locationWarning = runtime.lastError;
      runtime.refresh();
      // A stream failure can arrive just before M1 commits its start result.
      // Reconcile on the next event-loop turn so the UI never stays "recording"
      // after the native collector has disappeared.
      unawaited(Future<void>.delayed(Duration.zero, () async {
        try {
          await runtime.m1.recovery.recoverIntegrity(applyRepair: true);
        } catch (recoveryError) {
          runtime.lastError = runtime._message(recoveryError);
        }
        runtime.refresh();
      }));
    };
    const temporaryLocationMessage = '定位暂时不可用，正在自动重试';
    const watchdogMessage = '定位信号中断超过10分钟，正在自动恢复';
    // B04 修复:后台挂起的重试有明确的可见状态,不再是永远的"正在自动恢复"。
    const backgroundInterruptedMessage = '后台定位中断，回到前台后自动恢复';
    collector.onTemporaryError = (error) {
      runtime.lastError = switch (error) {
        WatchdogTimeoutError _ => watchdogMessage,
        BackgroundLocationInterruptedError _ => backgroundInterruptedMessage,
        _ => temporaryLocationMessage,
      };
      runtime.locationWarning = runtime.lastError;
      runtime.refresh();
    };
    collector.onRecovered = () {
      if (runtime.lastError == temporaryLocationMessage ||
          runtime.lastError == watchdogMessage ||
          runtime.lastError == backgroundInterruptedMessage) {
        runtime.lastError = null;
      }
      runtime.refresh();
    };
    // B04 修复:回到前台时让 collector 立即恢复被挂起的定位流,而不是等看门狗。
    ForegroundSignal.addListener(runtime._handleForegroundResumed);
    runtime._wireEvents();
    await m1.recovery.recoverIntegrity(applyRepair: true);
    // 清理过期命令幂等记录(cmd_dedupe 按批次累积,无界增长)。
    m1.pruneCommandDedupe();
    // M3 托管副本完整性核对(A10):清理中断临时文件、补登"已移动未记账"、
    // 丢失文件如实失败;被重排为 queued 的条目续传复制任务。
    final copyReport = m3Module.storage.recoverCopyIntegrity();
    if (copyReport.resetToQueued.isNotEmpty) {
      m3Module.storage.ensureManagedCopy(copyReport.resetToQueued);
    }
    runtime.refresh();
    runtime._scheduleJobs();
    DiagnosticLog.instance.record(DiagnosticEvent.bootstrapCompleted);
    return runtime;
  }

  /// B04 修复:应用回到前台时的恢复入口。若定位流曾因后台挂起或看门狗触发
  /// 而中断,立即尝试重建,而不是等下一个看门狗/重试周期。
  void _handleForegroundResumed() {
    collector.notifyForegroundResumed();
    _safeRefresh();
  }

  void _wireEvents() {    bus.subscribe((event) {
      try {
        if (event.kind == AppEvent.trackBatchCommitted &&
            event.tripId != null) {
          m2Module.analysis.schedule(
            event.tripId!,
            ctx: _context('analyze'),
          );
        } else if (event.kind == AppEvent.analysisPublished &&
            event.tripId != null) {
          m3Module.matching.schedule(event.tripId!);
          m4Module.suggestions.schedule(
            event.tripId!,
            ctx: _context('suggest'),
          );
        } else if (event.kind == AppEvent.mediaIndexed &&
            event.tripId != null) {
          m3Module.matching.schedule(event.tripId!);
        }
      } catch (error, stack) {
        DiagnosticLog.instance.record(
          DiagnosticEvent.eventHandlerFailed,
          error: error,
          stack: stack,
        );
        lastError = _message(error);
      }
      _safeRefresh();
      _scheduleJobs();
    });
  }

  Future<void> _ingestPosition(String token, Position position) async {
    DiagnosticLog.instance.record(DiagnosticEvent.ingestStarted);
    try {
      final sequence = _positionSequence++;
      final ack = await m1.trackIngest.appendBatch(
          token,
          [
            TrackObservation(
              capturedAtUtc: position.timestamp.millisecondsSinceEpoch,
              lat: position.latitude,
              lng: position.longitude,
              accuracy: position.accuracy,
              speed: position.speed < 0 ? null : position.speed,
              altitude: position.altitude,
              provider: 'geolocator',
              sourceKey:
                  '${position.timestamp.microsecondsSinceEpoch}-$sequence',
            ),
          ],
          'geo-${position.timestamp.microsecondsSinceEpoch}-$sequence');
      DiagnosticLog.instance.record(
        DiagnosticEvent.ingestAcknowledged,
        accepted: ack.accepted,
        rejected: ack.rejected.length,
        duplicates: ack.duplicates,
        reason: switch (ack.batchError) {
          'unknown_session' => DiagnosticReason.unknownSession,
          'session_closed' => DiagnosticReason.sessionClosed,
          null => null,
          _ => DiagnosticReason.other,
        },
      );
      for (final rejection in ack.rejected) {
        DiagnosticLog.instance.record(
          DiagnosticEvent.ingestRejected,
          reason: switch (rejection.reason) {
            'invalid_lat' => DiagnosticReason.invalidLat,
            'invalid_lng' => DiagnosticReason.invalidLng,
            'invalid_accuracy' => DiagnosticReason.invalidAccuracy,
            'invalid_speed' => DiagnosticReason.invalidSpeed,
            'invalid_captured_at' => DiagnosticReason.invalidTime,
            'duplicate_in_batch' => DiagnosticReason.duplicateInBatch,
            _ => DiagnosticReason.invalidPoint,
          },
        );
      }
      // 入库确认不可丢弃:batchError 表示整批未落盘(unknown_session/session_closed)。
      // 必须抛为可见错误,绝不能让上游误以为已存储(否则采样器会 markStored,
      // 定位点被静默丢弃——2026-09-28 零定位点故障的疑似诱因之一)。
      if (ack.batchError != null) {
        throw StateError('定位入库失败(${ack.batchError}):该定位点未保存');
      }
      if (ack.accepted == 0 && ack.rejected.isNotEmpty) {
        throw StateError(
          '定位点被拒收(${ack.rejected.map((r) => r.reason).join(',')}):未保存',
        );
      }
      locationWarning = null;
      refresh();
    } catch (error, stack) {
      DiagnosticLog.instance
          .record(DiagnosticEvent.ingestFailed, error: error, stack: stack);
      rethrow;
    }
  }

  bool hasFirstFixForSession(String sessionId) =>
      (database.rows(
        'SELECT COUNT(*) AS c FROM raw_track_point WHERE session_id = ? AND lat IS NOT NULL',
        [sessionId],
      ).first['c'] as int) > 0;

  bool hasFirstFixForTrip(String tripId) =>
      (database.rows(
        "SELECT COUNT(*) AS c FROM raw_track_point p "
        "JOIN recording_session s ON s.id = p.session_id "
        "WHERE s.trip_id = ? AND s.state = 'recording' AND p.lat IS NOT NULL",
        [tripId],
      ).first['c'] as int) > 0;

  CommandContext _context(String operation, {int? expectedRevision}) =>
      CommandContext(
        requestId: '$operation-${DateTime.now().microsecondsSinceEpoch}',
        expectedRevision: expectedRevision,
      );

  void refresh() {
    _cachedTripDetail = null;
    _cachedTimeline = null;
    _cachedReviewItems = null;
    _cachedMapScene = null;
    _cachedTripId = null;
    trips = m1.tripQuery.list(limit: 200).items;
    if (selectedTripId != null && !trips.any((t) => t.id == selectedTripId)) {
      selectedTripId = null;
    }
    if (!_disposed) notifyListeners();
  }

  Future<TripSummary?> createTrip(String title, {bool startRecording = true}) =>
      _perform(() async {
        final result = await m1.tripCommands.create(
          TripCreateInput(
            title: title,
            fallbackTimeZone: DateTime.now().timeZoneName,
          ),
          _context('create-trip'),
        );
        selectedTripId = result.value.id;
        if (startRecording) {
          try {
            await startRecordingFor(result.value.id);
          } catch (_) {
            // The trip itself is already durable. The user can grant location
            // permission and start recording from its detail screen.
          }
        }
        refresh();
        return trips.where((item) => item.id == result.value.id).firstOrNull;
      });

  Future<void> importGpx(String tripId, String filePath) => _perform(() async {
        await m1.trackImport.importGpx(
          filePath,
          GpxImportOptions(tripId: tripId),
          _context('import-gpx'),
        );
        m2Module.analysis.schedule(
          tripId,
          reason: m2.PendingReason.import,
          ctx: _context('analyze-gpx'),
        );
        _scheduleJobs();
      });

  Future<void> selectTrip(String tripId) async {
    if (selectedTripId != tripId) {
      selectedTripId = tripId;
      selectedStepId = null;
      _cachedTripDetail = null;
      _cachedTimeline = null;
      _cachedReviewItems = null;
      _cachedMapScene = null;
      _cachedTripId = null;
      notifyListeners();
    }
  }

  /// 打开“新建足迹”前调用:清除上次选中的足迹,
  /// 否则编辑器会读到旧的 selectedStepId 并预填成同一条足迹。
  void beginNewStep() {
    if (selectedStepId != null) {
      selectedStepId = null;
      if (!_disposed) notifyListeners();
    }
  }

  TripDetail? get selectedTripDetail {
    final id = selectedTripId;
    if (id == null) return null;
    if (_cachedTripDetail != null && _cachedTripDetail!.trip.id == id) {
      return _cachedTripDetail;
    }
    try {
      _cachedTripDetail = m1.tripQuery.get(id);
      return _cachedTripDetail;
    } catch (_) {
      return null;
    }
  }

  List<m4.TimelineItem> get timeline {
    final id = selectedTripId;
    if (id == null) return const [];
    if (_cachedTimeline != null && _cachedTripId == id) {
      return _cachedTimeline!;
    }
    _cachedTimeline =
        m4Module.query.timeline(id, includeDrafts: true, limit: 200).items;
    _cachedTripId = id;
    return _cachedTimeline!;
  }

  List<m4.ReviewQueueItem> get reviewItems {
    final id = selectedTripId;
    if (id == null) return const [];
    if (_cachedReviewItems != null && _cachedTripId == id) {
      return _cachedReviewItems!;
    }
    _cachedReviewItems =
        m4Module.organizerQuery.reviewQueue(id, limit: 200).items;
    _cachedTripId = id;
    return _cachedReviewItems!;
  }

  MapScene get selectedMapScene {
    final id = selectedTripId;
    if (id == null) {
      return const MapScene(
        tripId: '',
        revision: 'empty',
        routes: [],
        gaps: [],
        markers: [],
        baseMapState: 'unavailable',
        updating: false,
      );
    }
    if (_cachedMapScene != null && _cachedMapScene!.tripId == id) {
      return _cachedMapScene!;
    }
    _cachedMapScene = m5.mapQuery.tripScene(id, baseMapAvailable: true);
    return _cachedMapScene!;
  }

  Future<void> confirmSuggestion(String suggestionId) => _perform(() async {
        final rows = database.rows(
          'SELECT * FROM step_suggestion WHERE id = ?',
          [suggestionId],
        );
        if (rows.isEmpty) throw const InvalidInput('建议不存在');
        final suggestion = m4.StepSuggestion.fromRow(rows.first);
        final start = suggestion.suggestedStartUtc;
        final now = DateTime.now();
        final date = start == null
            ? '${now.year.toString().padLeft(4, '0')}-'
                '${now.month.toString().padLeft(2, '0')}-'
                '${now.day.toString().padLeft(2, '0')}'
            : null;
        final result = m4Module.organizer.confirmSuggestion(
          suggestionId,
          m4.StepContent(
            title: suggestion.suggestedPlace ?? '途中停留',
            startUtc: start,
            endUtc: suggestion.suggestedEndUtc,
            timeQuality:
                start == null ? m4.TimeQuality.dateOnly : m4.TimeQuality.known,
            localDate: date,
            lat: suggestion.suggestedLat,
            lng: suggestion.suggestedLng,
            placeName: suggestion.suggestedPlace,
            media: [
              for (var i = 0; i < suggestion.mediaCandidates.length; i++)
                m4.StepMediaInput(
                  mediaId: suggestion.mediaCandidates[i],
                  sortOrder: i,
                  isCover: i == 0,
                ),
            ],
            status: m4.StepStatus.confirmed,
          ),
          _context('confirm-suggestion'),
          expectedSourceRevision: suggestion.sourceRevision,
        );
        if (result.changed) {
          throw const InvalidStateError('建议刚刚更新，请重新查看后确认');
        }
        await _ensureMediaCopies(suggestion.mediaCandidates);
      });

  Future<void> dismissSuggestion(String suggestionId) => _perform(() async {
        m4Module.organizer.dismissSuggestion(
          suggestionId,
          _context('dismiss-suggestion'),
        );
      });

  Future<void> decideMedia(
    String mediaId, {
    String? place,
  }) =>
      _perform(() async {
        final tripId = selectedTripId;
        if (tripId == null) throw const InvalidStateError('请先选择旅行');
        m3Module.matching.recordDecision(
          tripId,
          mediaId,
          m3.DecisionInput(
            decision: place == null
                ? m3.DecisionKind.rejected
                : m3.DecisionKind.accepted,
            chosenPlace: place,
          ),
          _context('media-decision'),
        );
      });

  m4.StepDetail? get selectedStep {
    final id = selectedStepId;
    if (id == null) return null;
    try {
      return m4Module.query.getStep(id);
    } catch (_) {
      return null;
    }
  }

  Future<void> startRecordingFor(String tripId) => _perform(() async {
        final trip = m1.tripQuery.get(tripId).trip;
        // Android 13+ 请求通知权限:前台服务通知是"正在记录"的系统可见
        // 提示;请求结果不阻塞记录启动,失败只影响通知显示。
        unawaited(SystemPermissions.requestNotificationPermission());
        final result = await m1.flow.start(
          tripId,
          const CollectorConfig(
            mode: 'sparse',
            intervalMs: 300000,
            distanceFilterM: 30,
          ),
          _context('start-recording', expectedRevision: trip.revision),
        );
        if (!result.value.ok) {
          throw InvalidStateError(
            result.value.blockedReason ?? '无法开始位置记录',
          );
        }
        locationWarning = null;
        final sessionId = result.value.sessionId;
        if (sessionId != null) {
          final token = m1.recordingQuery.byId(sessionId)?.nativeSessionToken;
          if (token != null) unawaited(collector.primeFirstFix(token));
        }
      });

  Future<void> toggleRecording() => _perform(() async {
        final detail = selectedTripDetail;
        if (detail == null) return;
        final session = detail.openSession;
        if (session == null || session.state == 'blocked') {
          await startRecordingFor(detail.trip.id);
        } else if (session.state == 'paused') {
          final result = await m1.flow.resume(
            session.id,
            _context('resume-recording',
                expectedRevision: detail.trip.revision),
          );
          if (!result.value.ok) {
            throw InvalidStateError(result.value.blockedReason ?? '无法继续位置记录');
          }
          locationWarning = null;
          final token = m1.recordingQuery.byId(session.id)?.nativeSessionToken;
          if (token != null) unawaited(collector.primeFirstFix(token));
        } else {
          await m1.flow.pause(
            session.id,
            _context('pause-recording', expectedRevision: detail.trip.revision),
          );
        }
      });

  Future<void> finishSelectedTrip() => _perform(() async {
        final detail = selectedTripDetail;
        if (detail == null) return;
        await m1.flow.finish(
          detail.trip.id,
          _context('finish-trip', expectedRevision: detail.trip.revision),
        );
      });

  Future<m4.Step> createStep({
    required String title,
    required String body,
    String? place,
    List<String> mediaIds = const [],
  }) =>
      _perform(() async {
        final tripId = selectedTripId;
        if (tripId == null) throw const InvalidStateError('请先选择旅行');
        final now = DateTime.now();
        final value = m4Module.commands.createManualStep(
          tripId,
          m4.StepContent(
            title: title.trim().isEmpty ? null : title.trim(),
            body: body.trim().isEmpty ? null : body.trim(),
            startUtc: now.millisecondsSinceEpoch,
            timeZone: now.timeZoneName,
            placeName: place,
            media: [
              for (var i = 0; i < mediaIds.length; i++)
                m4.StepMediaInput(
                  mediaId: mediaIds[i],
                  sortOrder: i,
                  isCover: i == 0,
                ),
            ],
            status: m4.StepStatus.confirmed,
          ),
          _context('create-step'),
        );
        selectedStepId = value.id;
        await _ensureMediaCopies(mediaIds);
        return value;
      });

  Future<m4.Step> saveStep({
    required String title,
    required String body,
    String? place,
    List<String> mediaIds = const [],
  }) =>
      _perform(() async {
        final current = selectedStep;
        if (current == null) {
          return createStep(
            title: title,
            body: body,
            place: place,
            mediaIds: mediaIds,
          );
        }
        var result = m4Module.commands.updateStep(
          current.step.id,
          m4.StepPatch(
            title: title.trim(),
            body: body.trim(),
            placeName: place?.trim(),
          ),
          _context('update-step', expectedRevision: current.step.revision),
        );
        final oldIds = [for (final item in current.media) item.mediaId];
        if (!listEquals(oldIds, mediaIds)) {
          result = m4Module.commands.setMedia(
            result.id,
            [
              for (var i = 0; i < mediaIds.length; i++)
                m4.StepMediaInput(
                  mediaId: mediaIds[i],
                  sortOrder: i,
                  isCover: i == 0,
                ),
            ],
            _context('set-step-media', expectedRevision: result.revision),
          );
        }
        // Also retry copies after a previous source or storage failure when
        // the user saves without changing the photo selection.
        await _ensureMediaCopies(mediaIds);
        return result;
      });

  Future<void> _ensureMediaCopies(List<String> mediaIds) async {
    if (mediaIds.isEmpty) return;
    // (mediaId, platformAssetId) 配对:没有平台引用的媒体照常走复制流程,
    // 由复制任务按源不可用如实报错。
    final pairs = <(String, String?)>[];
    for (final id in mediaIds) {
      final rows = database.rows(
        'SELECT platform_asset_id FROM media_asset WHERE id = ?',
        [id],
      );
      final platformId =
          rows.isEmpty ? null : rows.first['platform_asset_id'] as String?;
      pairs.add((id, platformId));
    }
    try {
      // 修复:分批预载与复制,峰值内存只持有小批原图——原先一次预载
      // 全部所选原图,几十张大图即可达数百 MB。
      const batchSize = 4;
      var incomplete = false;
      for (var i = 0; i < pairs.length; i += batchSize) {
        final batch = pairs.sublist(
            i, i + batchSize > pairs.length ? pairs.length : i + batchSize);
        await photoSource.preloadOriginals([
          for (final (_, platformId) in batch)
            if (platformId != null) platformId
        ]);
        m3Module.storage.ensureManagedCopy(
          [for (final (id, _) in batch) id],
          ctx: _context('copy-media'),
        );
        m3Module.runOnePendingJob();
        if (batch.any(
            (p) => m3Module.storage.stateOf(p.$1) != m3.ManagedCopyState.ready)) {
          incomplete = true;
        }
      }
      _scheduleJobs();
      if (incomplete) {
        throw const InvalidStateError('部分照片副本尚未保存完成，请稍后重试');
      }
    } catch (error) {
      _scheduleJobs();
      throw InvalidStateError('足迹已保存，但照片副本未完成：${_message(error)}');
    }
    final tripId = selectedTripId;
    if (tripId != null) {
      final trip = m1.tripQuery.get(tripId).trip;
      if (trip.coverMediaId == null) {
        await m1.tripCommands.update(
          tripId,
          TripPatch(coverMediaId: mediaIds.first),
          _context('set-trip-cover', expectedRevision: trip.revision),
        );
      }
    }
  }

  List<m3.MediaSummary> get selectedTripMedia {
    final tripId = selectedTripId;
    if (tripId == null) return const [];
    return m3Module.query
        .list(m3.MediaFilter(tripId: tripId), limit: 200)
        .items;
  }

  Future<int> scanPhotos() => _perform(() async {
        final tripId = selectedTripId;
        if (tripId == null) throw const InvalidStateError('请先选择旅行');
        final detail = m1.tripQuery.get(tripId);
        final start = detail.trip.actualStartUtc ??
            detail.trip.plannedStartUtc ??
            DateTime.now()
                .subtract(const Duration(days: 14))
                .millisecondsSinceEpoch;
        final end =
            detail.trip.actualEndUtc ?? DateTime.now().millisecondsSinceEpoch;
        final range = m3.TimeRange(startUtc: start, endUtc: end);
        final count = await photoSource.scanPages(
          range: range,
          onPage: (_) async {
            m3Module.index.scan(
              tripId: tripId,
              timeRange: range,
              scope: photoSource.getCapabilities().scope,
              ctx: _context('scan-photos'),
            );
            m3Module.runOnePendingJob();
          },
        );
        _scheduleJobs();
        return count;
      });

  Future<String> exportSelectedGpx() => _perform(() async {
        final tripId = selectedTripId;
        if (tripId == null) throw const InvalidStateError('请先选择旅行');
        final preview = m5.trackExport.preview(
          tripId,
          const TrackExportScope(),
          const ExportPrivacyPolicy(),
        );
        m5.exportFlow.start(preview.previewId, _context('export-gpx'));
        m5.runOnePendingJob();
        final rows = database.rows(
          'SELECT file_name FROM export_record WHERE id = ?',
          [preview.previewId],
        );
        final path = rows.isEmpty ? null : rows.first['file_name'] as String?;
        if (path == null) throw const InvalidStateError('轨迹导出失败');
        return path;
      });

  Future<String> exportSelectedStory() => _perform(() async {
        final tripId = selectedTripId;
        if (tripId == null) throw const InvalidStateError('请先选择旅行');
        final recap = m5.recaps.create(
          tripId,
          const RecapOptions(),
          _context('create-recap'),
        );
        final preview = m5.exportFlow.preview(
          recap.id,
          ExportFormat.longImageSvg,
          const ExportPrivacyPolicy(),
        );
        m5.exportFlow.start(preview.previewId, _context('export-story'));
        m5.runOnePendingJob();
        final rows = database.rows(
          'SELECT file_name FROM export_record WHERE id = ?',
          [preview.previewId],
        );
        final path = rows.isEmpty ? null : rows.first['file_name'] as String?;
        if (path == null) throw const InvalidStateError('游记导出失败');
        return path;
      });

  Future<String> createBackup({bool allowIncomplete = false}) =>
      _perform(() async {
        final databasePath = m6.storageQuery.databasePath!;
        final output = Directory(
          '${File(databasePath).parent.path}${Platform.pathSeparator}backups',
        )..createSync(recursive: true);
        final plan = m6.backupFlow.preflight(BackupOptions(
          outputDirectory: output.path,
          allowIncomplete: allowIncomplete,
        ));
        if (!plan.complete && !allowIncomplete) {
          throw InvalidStateError(
            '有 ${plan.missingMediaIds.length} 张照片尚未完整保存，暂不能生成完整备份',
          );
        }
        m6.backupFlow.create(plan.planId, _context('backup'));
        m6.runOnePendingJob();
        final rows = database.rows(
          'SELECT file_name FROM backup_record WHERE id = ?',
          [plan.planId],
        );
        final path = rows.isEmpty ? null : rows.first['file_name'] as String?;
        if (path == null) throw const InvalidStateError('备份失败');
        return path;
      });

  Future<void> updateSettings(Map<String, Object?> patch) => _perform(() async {
        final snapshot = m6.settingsQuery.snapshot();
        m6.settingsCommands.update(
          patch,
          _context('settings', expectedRevision: snapshot.revision),
        );
      });

  Future<int> clearThumbnailCache() => _perform(() async {
        final result = m6.storageCommands.clearRebuildableCache(
          CacheScope.thumbnails,
          _context('clear-thumbnails'),
        );
        return result.removedFiles;
      });

  Future<T> _perform<T>(Future<T> Function() operation) async {
    DiagnosticLog.instance.record(DiagnosticEvent.operationStarted);
    busy = true;
    lastError = null;
    if (!_disposed) notifyListeners();
    try {
      final result = await operation();
      DiagnosticLog.instance.record(DiagnosticEvent.operationCompleted);
      return result;
    } catch (error, stack) {
      DiagnosticLog.instance.record(
        DiagnosticEvent.operationFailed,
        error: error,
        stack: stack,
      );
      lastError = _message(error);
      rethrow;
    } finally {
      busy = false;
      refresh();
    }
  }

  String _message(Object error) => switch (error) {
        AppException e => e.message,
        _ => error.toString(),
      };

  void _scheduleJobs() {
    if (_jobsScheduled || _disposed) return;
    _jobWakeTimer?.cancel();
    _jobWakeTimer = null;
    _jobsScheduled = true;
    Timer.run(_runJobs);
  }

  void _runJobs() {
    _jobsScheduled = false;
    if (_disposed) return;
    var didWork = false;
    var runningBefore = <String>{};
    var capturedRunning = false;
    var failed = false;
    try {
      runningBefore = _runningJobIds();
      capturedRunning = true;
      didWork = m2Module.engine.executeNext() != null;
      if (!didWork) didWork = m3Module.runOnePendingJob();
      if (!didWork) didWork = m4Module.runOnePendingJob();
      if (!didWork) didWork = m5.runOnePendingJob();
      if (!didWork) didWork = m6.runOnePendingJob();
    } catch (error, stack) {
      failed = true;
      DiagnosticLog.instance.record(DiagnosticEvent.jobFailed, error: error, stack: stack);
      lastError = _message(error);
      if (capturedRunning) {
        try {
          // Module runners claim their own jobs. Only requeue a job claimed
          // in this turn, leaving unrelated running jobs untouched.
          for (final id in _runningJobIds().difference(runningBefore)) {
            m1.jobs.fail(id, error.toString());
            didWork = true;
          }
        } catch (recoveryError, stack) {
          DiagnosticLog.instance.record(
            DiagnosticEvent.jobRecoveryFailed,
            error: recoveryError,
            stack: stack,
          );
          lastError = _message(recoveryError);
        }
      }
    }
    _safeRefresh();
    if (didWork) {
      _scheduleJobs();
    } else {
      _scheduleNextJobWake(
        minimumDelay: failed ? const Duration(seconds: 2) : Duration.zero,
      );
    }
  }

  Set<String> _runningJobIds() => database
      .rows("SELECT job_id FROM job WHERE state = 'running'")
      .map((row) => row['job_id'] as String)
      .toSet();

  void _scheduleNextJobWake({required Duration minimumDelay}) {
    if (_disposed) return;
    try {
      final placeholders = List.filled(_runnableJobKinds.length, '?').join(',');
      final rows = database.rows(
        "SELECT MIN(COALESCE(next_run_at, ?)) AS next_at FROM job "
        "WHERE kind IN ($placeholders) AND state IN ('queued','waiting') "
        "AND cancel_requested = 0",
        [DateTime.now().millisecondsSinceEpoch, ..._runnableJobKinds],
      );
      final nextAt = rows.first['next_at'] as int?;
      if (nextAt == null) return;
      final untilDue = nextAt - DateTime.now().millisecondsSinceEpoch;
      final delayMs = untilDue > minimumDelay.inMilliseconds
          ? untilDue
          : minimumDelay.inMilliseconds;
      _jobWakeTimer?.cancel();
      _jobWakeTimer = Timer(Duration(milliseconds: delayMs), _scheduleJobs);
    } catch (error, stack) {
      DiagnosticLog.instance.record(
        DiagnosticEvent.jobWakeFailed,
        error: error,
        stack: stack,
      );
      lastError = _message(error);
    }
  }

  /// 后台任务/事件总线里的刷新:数据库查询一旦抛错不能把未处理异常
  /// 抛给 Timer 或事件总线(会触发红屏),只记录 lastError。
  void _safeRefresh() {
    try {
      refresh();
    } catch (error, stack) {
      DiagnosticLog.instance.record(
        DiagnosticEvent.refreshFailed,
        error: error,
        stack: stack,
      );
      lastError = _message(error);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ForegroundSignal.removeListener(_handleForegroundResumed);
    _jobWakeTimer?.cancel();
    _jobWakeTimer = null;
    unawaited(collector.dispose());
    database.close();
    super.dispose();
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
