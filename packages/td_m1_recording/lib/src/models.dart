/// M1 业务模型与输入/结果契约(M1 文档 §3、§4;架构总览 §3、§4)。
/// 所有时间为 UTC 毫秒;可空数值未知用 NULL,不以 0 占位;
/// 原始观测(来源坐标、采集时间)一经落盘不可改写。
library;

/// 旅行(M1 拥有表 `trip`)。phase: draft / active / finished。
class Trip {
  final String id;
  final String title;
  final String phase;
  final int? plannedStartUtc;
  final int? plannedEndUtc;
  final int? actualStartUtc;
  final int? actualEndUtc;
  final String? fallbackTimeZone;
  final String? coverMediaId;
  final String? notes;
  final int revision;
  final int? deletedAt;
  final int createdAt;
  final int updatedAt;

  const Trip({
    required this.id,
    required this.title,
    required this.phase,
    this.plannedStartUtc,
    this.plannedEndUtc,
    this.actualStartUtc,
    this.actualEndUtc,
    this.fallbackTimeZone,
    this.coverMediaId,
    this.notes,
    required this.revision,
    this.deletedAt,
    required this.createdAt,
    required this.updatedAt,
  });

  static Trip fromRow(Map<String, Object?> r) => Trip(
        id: r['id'] as String,
        title: r['title'] as String,
        phase: r['phase'] as String,
        plannedStartUtc: r['planned_start_utc'] as int?,
        plannedEndUtc: r['planned_end_utc'] as int?,
        actualStartUtc: r['actual_start_utc'] as int?,
        actualEndUtc: r['actual_end_utc'] as int?,
        fallbackTimeZone: r['fallback_time_zone'] as String?,
        coverMediaId: r['cover_media_id'] as String?,
        notes: r['notes'] as String?,
        revision: r['revision'] as int,
        deletedAt: r['deleted_at'] as int?,
        createdAt: r['created_at'] as int,
        updatedAt: r['updated_at'] as int,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'phase': phase,
        'plannedStartUtc': plannedStartUtc,
        'plannedEndUtc': plannedEndUtc,
        'actualStartUtc': actualStartUtc,
        'actualEndUtc': actualEndUtc,
        'fallbackTimeZone': fallbackTimeZone,
        'coverMediaId': coverMediaId,
        'notes': notes,
        'revision': revision,
        'deletedAt': deletedAt,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  static Trip fromJson(Map<String, Object?> j) => Trip(
        id: j['id'] as String,
        title: j['title'] as String,
        phase: j['phase'] as String,
        plannedStartUtc: j['plannedStartUtc'] as int?,
        plannedEndUtc: j['plannedEndUtc'] as int?,
        actualStartUtc: j['actualStartUtc'] as int?,
        actualEndUtc: j['actualEndUtc'] as int?,
        fallbackTimeZone: j['fallbackTimeZone'] as String?,
        coverMediaId: j['coverMediaId'] as String?,
        notes: j['notes'] as String?,
        revision: j['revision'] as int,
        deletedAt: j['deletedAt'] as int?,
        createdAt: j['createdAt'] as int,
        updatedAt: j['updatedAt'] as int,
      );

  bool get isDeleted => deletedAt != null;
  bool get isFinished => phase == 'finished';
}

/// 记录会话(M1 拥有表 `recording_session`)。
/// state: starting/recording/pausing/paused/blocked/stopping/stopped;
/// desiredState 为持久化意图: recording / paused / stopped。
class RecordingSession {
  final String id;
  final String tripId;
  final String state;
  final String desiredState;
  final String? nativeSessionToken;

  /// 幂等启动/停止操作 ID。
  final String operationId;
  final String? mode;
  final int? startedAtUtc;
  final int? stoppedAtUtc;
  final int? lastPersistedSeq;
  final String? blockedReason;
  final int createdAt;
  final int updatedAt;

  const RecordingSession({
    required this.id,
    required this.tripId,
    required this.state,
    required this.desiredState,
    this.nativeSessionToken,
    required this.operationId,
    this.mode,
    this.startedAtUtc,
    this.stoppedAtUtc,
    this.lastPersistedSeq,
    this.blockedReason,
    required this.createdAt,
    required this.updatedAt,
  });

  static RecordingSession fromRow(Map<String, Object?> r) => RecordingSession(
        id: r['id'] as String,
        tripId: r['trip_id'] as String,
        state: r['state'] as String,
        desiredState: r['desired_state'] as String,
        nativeSessionToken: r['native_session_token'] as String?,
        operationId: r['operation_id'] as String,
        mode: r['mode'] as String?,
        startedAtUtc: r['started_at_utc'] as int?,
        stoppedAtUtc: r['stopped_at_utc'] as int?,
        lastPersistedSeq: r['last_persisted_seq'] as int?,
        blockedReason: r['blocked_reason'] as String?,
        createdAt: r['created_at'] as int,
        updatedAt: r['updated_at'] as int,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'tripId': tripId,
        'state': state,
        'desiredState': desiredState,
        'nativeSessionToken': nativeSessionToken,
        'operationId': operationId,
        'mode': mode,
        'startedAtUtc': startedAtUtc,
        'stoppedAtUtc': stoppedAtUtc,
        'lastPersistedSeq': lastPersistedSeq,
        'blockedReason': blockedReason,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  /// 全应用最多一个未关闭会话:状态非 stopped 即视为未关闭。
  bool get isUnclosed => state != 'stopped';
}

/// 原始轨迹点(M1 拥有表 `raw_track_point`)。
/// 来源坐标与采集时间为原始观测,不可改写;lat/lng 为 WGS84 规范化坐标。
class RawTrackPoint {
  final String id;
  final String tripId;
  final String sessionId;
  final int ingestSeq;
  final int capturedAtUtc;
  final int receivedAtUtc;
  final double? sourceLat;
  final double? sourceLng;
  final String? sourceCrs;
  final double? lat;
  final double? lng;
  final String? normalizationVersion;
  final double? accuracy;
  final double? speed;
  final double? altitude;
  final String? provider;
  final String? sourceKey;
  final int createdAt;

  const RawTrackPoint({
    required this.id,
    required this.tripId,
    required this.sessionId,
    required this.ingestSeq,
    required this.capturedAtUtc,
    required this.receivedAtUtc,
    this.sourceLat,
    this.sourceLng,
    this.sourceCrs,
    this.lat,
    this.lng,
    this.normalizationVersion,
    this.accuracy,
    this.speed,
    this.altitude,
    this.provider,
    this.sourceKey,
    required this.createdAt,
  });

  static RawTrackPoint fromRow(Map<String, Object?> r) => RawTrackPoint(
        id: r['id'] as String,
        tripId: r['trip_id'] as String,
        sessionId: r['session_id'] as String,
        ingestSeq: r['ingest_seq'] as int,
        capturedAtUtc: r['captured_at_utc'] as int,
        receivedAtUtc: r['received_at_utc'] as int,
        sourceLat: (r['source_lat'] as num?)?.toDouble(),
        sourceLng: (r['source_lng'] as num?)?.toDouble(),
        sourceCrs: r['source_crs'] as String?,
        lat: (r['lat'] as num?)?.toDouble(),
        lng: (r['lng'] as num?)?.toDouble(),
        normalizationVersion: r['normalization_version'] as String?,
        accuracy: (r['accuracy'] as num?)?.toDouble(),
        speed: (r['speed'] as num?)?.toDouble(),
        altitude: (r['altitude'] as num?)?.toDouble(),
        provider: r['provider'] as String?,
        sourceKey: r['source_key'] as String?,
        createdAt: r['created_at'] as int,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'tripId': tripId,
        'sessionId': sessionId,
        'ingestSeq': ingestSeq,
        'capturedAtUtc': capturedAtUtc,
        'receivedAtUtc': receivedAtUtc,
        'sourceLat': sourceLat,
        'sourceLng': sourceLng,
        'sourceCrs': sourceCrs,
        'lat': lat,
        'lng': lng,
        'normalizationVersion': normalizationVersion,
        'accuracy': accuracy,
        'speed': speed,
        'altitude': altitude,
        'provider': provider,
        'sourceKey': sourceKey,
        'createdAt': createdAt,
      };
}

/// 记录缺口(M1 拥有表 `recording_gap`)。
/// reason: user_pause / location_lost / app_interrupted / power / manual。
class RecordingGap {
  final String id;
  final String tripId;
  final String sessionId;
  final int startUtc;

  /// NULL = 缺口尚未结束(开放)。
  final int? endUtc;
  final String reason;
  final bool confirmedByUser;
  final int createdAt;
  final int updatedAt;

  const RecordingGap({
    required this.id,
    required this.tripId,
    required this.sessionId,
    required this.startUtc,
    this.endUtc,
    required this.reason,
    required this.confirmedByUser,
    required this.createdAt,
    required this.updatedAt,
  });

  static RecordingGap fromRow(Map<String, Object?> r) => RecordingGap(
        id: r['id'] as String,
        tripId: r['trip_id'] as String,
        sessionId: r['session_id'] as String,
        startUtc: r['start_utc'] as int,
        endUtc: r['end_utc'] as int?,
        reason: r['reason'] as String,
        confirmedByUser: (r['confirmed_by_user'] as int) == 1,
        createdAt: r['created_at'] as int,
        updatedAt: r['updated_at'] as int,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'tripId': tripId,
        'sessionId': sessionId,
        'startUtc': startUtc,
        'endUtc': endUtc,
        'reason': reason,
        'confirmedByUser': confirmedByUser,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  static RecordingGap fromJson(Map<String, Object?> j) => RecordingGap(
        id: j['id'] as String,
        tripId: j['tripId'] as String,
        sessionId: j['sessionId'] as String,
        startUtc: j['startUtc'] as int,
        endUtc: j['endUtc'] as int?,
        reason: j['reason'] as String,
        confirmedByUser: j['confirmedByUser'] as bool,
        createdAt: j['createdAt'] as int,
        updatedAt: j['updatedAt'] as int,
      );

  bool get isOpen => endUtc == null;
}

/// 导入来源(M1 拥有表 `import_source`)。
/// time_quality: known / partial / none。
class ImportSource {
  final String id;
  final String tripId;
  final String fileHash;
  final String format;
  final int importedAtUtc;
  final String? timeQuality;
  final String? coordinateSystem;
  final int? pointCount;
  final int createdAt;

  const ImportSource({
    required this.id,
    required this.tripId,
    required this.fileHash,
    required this.format,
    required this.importedAtUtc,
    this.timeQuality,
    this.coordinateSystem,
    this.pointCount,
    required this.createdAt,
  });

  static ImportSource fromRow(Map<String, Object?> r) => ImportSource(
        id: r['id'] as String,
        tripId: r['trip_id'] as String,
        fileHash: r['file_hash'] as String,
        format: r['format'] as String,
        importedAtUtc: r['imported_at_utc'] as int,
        timeQuality: r['time_quality'] as String?,
        coordinateSystem: r['coordinate_system'] as String?,
        pointCount: r['point_count'] as int?,
        createdAt: r['created_at'] as int,
      );
}

// ---------------------------------------------------------------------------
// 输入与查询结果
// ---------------------------------------------------------------------------

class TripCreateInput {
  final String title;
  final int? plannedStartUtc;
  final int? plannedEndUtc;
  final String? notes;
  final String? coverMediaId;
  final String? fallbackTimeZone;

  const TripCreateInput({
    required this.title,
    this.plannedStartUtc,
    this.plannedEndUtc,
    this.notes,
    this.coverMediaId,
    this.fallbackTimeZone,
  });
}

/// 部分更新:null 表示不修改该字段。
class TripPatch {
  final String? title;
  final int? plannedStartUtc;
  final int? plannedEndUtc;
  final String? notes;
  final String? coverMediaId;
  final String? fallbackTimeZone;

  const TripPatch({
    this.title,
    this.plannedStartUtc,
    this.plannedEndUtc,
    this.notes,
    this.coverMediaId,
    this.fallbackTimeZone,
  });
}

class TripListFilter {
  final String? phase;
  final bool includeDeleted;

  const TripListFilter({this.phase, this.includeDeleted = false});
}

/// UI 稳定模型(架构总览 §7):旅行列表条目,含实际记录状态投影。
class TripSummary {
  final String id;
  final String title;
  final String phase;
  final int? plannedStartUtc;
  final int? plannedEndUtc;
  final int? actualStartUtc;
  final int? actualEndUtc;
  final String? coverMediaId;
  final String? fallbackTimeZone;
  final int revision;
  final int? deletedAt;
  final int updatedAt;

  /// 该旅行未关闭会话的状态;无未关闭会话时为 null。
  /// 注意:phase=active 不代表定位一定正常,以 RecorderStatus 为准。
  final String? recordingState;

  const TripSummary({
    required this.id,
    required this.title,
    required this.phase,
    this.plannedStartUtc,
    this.plannedEndUtc,
    this.actualStartUtc,
    this.actualEndUtc,
    this.coverMediaId,
    this.fallbackTimeZone,
    required this.revision,
    this.deletedAt,
    required this.updatedAt,
    this.recordingState,
  });
}

class TripDetail {
  final Trip trip;
  final RecordingSession? openSession;
  final int rawPointCount;
  final int? firstPointAtUtc;
  final int? lastPointAtUtc;
  final List<RecordingGap> openGaps;

  const TripDetail({
    required this.trip,
    this.openSession,
    required this.rawPointCount,
    this.firstPointAtUtc,
    this.lastPointAtUtc,
    required this.openGaps,
  });
}

/// RecordingFlow 命令的返回值。ok=false 表示本次请求未完成
/// (被阻止或等待原生确认),调用方不得当作成功展示。
class RecordingCommandResult {
  /// 完成关闭协议或旅行直接结束时为 null(无会话可指)。
  final String? sessionId;
  final String? tripId;

  /// 命令后的会话状态;无会话的 finish 为 'finished'。
  final String state;
  final bool ok;
  final String? blockedReason;
  final String? tripPhase;

  const RecordingCommandResult({
    this.sessionId,
    this.tripId,
    required this.state,
    required this.ok,
    this.blockedReason,
    this.tripPhase,
  });

  Map<String, Object?> toJson() => {
        'sessionId': sessionId,
        'tripId': tripId,
        'state': state,
        'ok': ok,
        'blockedReason': blockedReason,
        'tripPhase': tripPhase,
      };

  static RecordingCommandResult fromJson(Map<String, Object?> j) =>
      RecordingCommandResult(
        sessionId: j['sessionId'] as String?,
        tripId: j['tripId'] as String?,
        state: j['state'] as String,
        ok: j['ok'] as bool,
        blockedReason: j['blockedReason'] as String?,
        tripPhase: j['tripPhase'] as String?,
      );
}

/// UI 稳定模型(架构总览 §7):记录状态条数据。
class RecorderStatus {
  final String sessionId;
  final String tripId;
  final String state;
  final String desiredState;
  final String? blockedReason;
  final String? mode;
  final int? startedAtUtc;
  final int? stoppedAtUtc;

  /// 最后一个已入库点的采集时间(定位最后观测时间)。
  final int? lastObservedAtUtc;

  /// 最后一个已入库点的接收时间(最后落盘时间)。
  final int? lastPersistedAtUtc;
  final int? lastPersistedSeq;
  final int persistedPointCount;

  /// 是否已收到带坐标的首个定位点(成功启动但无首点 = 等待定位)。
  final bool hasFirstFix;
  final bool isLocationFresh;
  final String permission;
  final List<String> allowedActions;

  const RecorderStatus({
    required this.sessionId,
    required this.tripId,
    required this.state,
    required this.desiredState,
    this.blockedReason,
    this.mode,
    this.startedAtUtc,
    this.stoppedAtUtc,
    this.lastObservedAtUtc,
    this.lastPersistedAtUtc,
    this.lastPersistedSeq,
    required this.persistedPointCount,
    required this.hasFirstFix,
    required this.isLocationFresh,
    required this.permission,
    required this.allowedActions,
  });
}

/// 单点拒收原因。
class IngestRejection {
  final String? sourceKey;
  final String reason;

  const IngestRejection(this.sourceKey, this.reason);

  Map<String, Object?> toJson() => {'sourceKey': sourceKey, 'reason': reason};

  static IngestRejection fromJson(Map<String, Object?> j) =>
      IngestRejection(j['sourceKey'] as String?, j['reason'] as String);
}

/// appendBatch 的确认。落盘提交成功后才返回;重复批次幂等返回相同内容。
class IngestAck {
  final String sourceBatchId;
  final String? sessionId;
  final String? tripId;

  /// 批次级拒收原因(unknown_session / session_closed);null 表示批次被受理。
  final String? batchError;
  final int accepted;
  final int duplicates;
  final List<IngestRejection> rejected;

  /// 本批次持久化到的最大 ingest_seq(全局游标);无新增点时为 null。
  final int? persistedThroughIngestSeq;

  /// 提交后该旅行的入库水位(track_ingest_watermark.last_ingest_seq)。
  final int tripWatermark;

  const IngestAck({
    required this.sourceBatchId,
    this.sessionId,
    this.tripId,
    this.batchError,
    required this.accepted,
    required this.duplicates,
    required this.rejected,
    this.persistedThroughIngestSeq,
    required this.tripWatermark,
  });

  Map<String, Object?> toJson() => {
        'sourceBatchId': sourceBatchId,
        'sessionId': sessionId,
        'tripId': tripId,
        'batchError': batchError,
        'accepted': accepted,
        'duplicates': duplicates,
        'rejected': [for (final r in rejected) r.toJson()],
        'persistedThroughIngestSeq': persistedThroughIngestSeq,
        'tripWatermark': tripWatermark,
      };

  static IngestAck fromJson(Map<String, Object?> j) => IngestAck(
        sourceBatchId: j['sourceBatchId'] as String,
        sessionId: j['sessionId'] as String?,
        tripId: j['tripId'] as String?,
        batchError: j['batchError'] as String?,
        accepted: j['accepted'] as int,
        duplicates: j['duplicates'] as int,
        rejected: [
          for (final r in j['rejected'] as List)
            IngestRejection.fromJson(r as Map<String, Object?>),
        ],
        persistedThroughIngestSeq: j['persistedThroughIngestSeq'] as int?,
        tripWatermark: j['tripWatermark'] as int,
      );
}

/// 轨迹读取范围(时间范围为采集时间;排序方式决定游标形态)。
enum TrackRangeOrder { capturedAt, ingestSeq }

class TrackRange {
  final int? startUtc;
  final int? endUtc;
  final TrackRangeOrder orderBy;

  const TrackRange({this.startUtc, this.endUtc, this.orderBy = TrackRangeOrder.capturedAt});
}

/// readNew 的返回:全局按 ingest_seq 递增的增量批次。
class PointBatch {
  final List<RawTrackPoint> points;
  final bool hasMore;
  final int maxIngestSeq;

  const PointBatch({
    required this.points,
    required this.hasMore,
    required this.maxIngestSeq,
  });
}

/// GPX 导入选项。
class GpxImportOptions {
  final String tripId;

  /// 来源坐标系,默认 WGS84;非 WGS84 只保留来源坐标,不擅自转换。
  final String coordinateSystem;

  const GpxImportOptions({required this.tripId, this.coordinateSystem = 'WGS84'});
}

/// 显式标记缺口的输入。reason 见 [RecordingGap]。
class GapMarkInput {
  final int? startUtc;
  final int? endUtc;
  final String reason;
  final bool confirmedByUser;

  const GapMarkInput({
    this.startUtc,
    this.endUtc,
    required this.reason,
    this.confirmedByUser = false,
  });
}

/// 恢复检查发现项(供启动时核对;M1 文档 §2、§5)。
class IntegrityFinding {
  final String sessionId;
  final String tripId;
  final String dbState;
  final String desiredState;

  /// 原生侧实际状态:running / paused / missing。
  final String collectorState;
  final String kind;
  final String detail;
  final bool repaired;

  const IntegrityFinding({
    required this.sessionId,
    required this.tripId,
    required this.dbState,
    required this.desiredState,
    required this.collectorState,
    required this.kind,
    required this.detail,
    required this.repaired,
  });
}

class IntegrityReport {
  final int checkedSessions;
  final List<IntegrityFinding> findings;

  const IntegrityReport({required this.checkedSessions, required this.findings});
}
