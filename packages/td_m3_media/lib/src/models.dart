/// M3 模型与枚举(字段对应 packages/SCHEMA.md 的 M3 表结构契约)。
library;

import 'package:td_core/td_core.dart';

import 'db_util.dart';

// ---------------------------------------------------------------------------
// 枚举
// ---------------------------------------------------------------------------

/// 相册授权范围(U00):all=全部照片;selected=仅系统选择器选中的照片;none=未授权。
enum AlbumScope {
  all,
  selected,
  none;

  static AlbumScope parse(String v) => AlbumScope.values.firstWhere(
        (e) => e.name == v,
        orElse: () => throw InvalidInput('未知的相册授权范围: $v'),
      );

  /// 授权宽窄排序:none < selected < all。取两者较窄者为实际扫描范围。
  int get rank => switch (this) {
        AlbumScope.all => 2,
        AlbumScope.selected => 1,
        AlbumScope.none => 0,
      };
}

/// 资产可用性(观测元数据;与托管副本状态独立)。
enum MediaAvailability {
  localAccessible,
  cloudOnly,
  permissionLost,
  missing,
  unsupported;

  static MediaAvailability parse(String v) => MediaAvailability.values.firstWhere(
        (e) => e.name == v,
        orElse: () => throw InvalidInput('未知的媒体可用性: $v'),
      );
}

enum MediaTimeStatus {
  known,
  unknown,
  ambiguous;

  static MediaTimeStatus parse(String v) => MediaTimeStatus.values.firstWhere(
        (e) => e.name == v,
        orElse: () => throw InvalidInput('未知的时间可信度: $v'),
      );
}

enum MediaSourceKind {
  systemAlbum,
  manualPick,
  import;

  static MediaSourceKind parse(String v) => MediaSourceKind.values.firstWhere(
        (e) => e.name == v,
        orElse: () => throw InvalidInput('未知的媒体来源: $v'),
      );
}

enum MediaType {
  photo,
  video;

  static MediaType parse(String v) => MediaType.values.firstWhere(
        (e) => e.name == v,
        orElse: () => throw InvalidInput('未知的媒体类型: $v'),
      );
}

/// 托管复制状态。none 表示从未请求复制(managed_media 无行)。
/// 只有 ready 才算完整保存;与 availability 独立(原图不可访问不影响已存副本)。
enum ManagedCopyState {
  none,
  queued,
  copying,
  ready,
  failed;

  static ManagedCopyState parse(String v) => ManagedCopyState.values.firstWhere(
        (e) => e.name == v,
        orElse: () => throw InvalidInput('未知的复制状态: $v'),
      );
}

enum DecisionKind {
  accepted,
  rejected,
  pending;

  static DecisionKind parse(String v) => DecisionKind.values.firstWhere(
        (e) => e.name == v,
        orElse: () => throw InvalidInput('未知的匹配决定: $v'),
      );
}

enum DecisionSource {
  user,
  acceptedSuggestion;

  static DecisionSource parse(String v) => DecisionSource.values.firstWhere(
        (e) => e.name == v,
        orElse: () => throw InvalidInput('未知的决定来源: $v'),
      );
}

/// 读取原图时的网络策略(架构总览:允许联网 ≠ 默认允许下载所有云端原图)。
enum NetworkPolicy { disallow, allow }

// ---------------------------------------------------------------------------
// 通用小类型
// ---------------------------------------------------------------------------

/// UTC 毫秒时间区间,边界可空表示不限。
class TimeRange {
  final int? startUtc;
  final int? endUtc;

  const TimeRange({this.startUtc, this.endUtc});

  bool contains(int t) =>
      (startUtc == null || t >= startUtc!) && (endUtc == null || t <= endUtc!);

  /// 交集;空集返回 null。null 边界按"不限"处理。
  TimeRange? intersection(TimeRange other) {
    final s = (startUtc != null && other.startUtc != null)
        ? (startUtc! > other.startUtc! ? startUtc : other.startUtc)
        : (startUtc ?? other.startUtc);
    final e = (endUtc != null && other.endUtc != null)
        ? (endUtc! < other.endUtc! ? endUtc : other.endUtc)
        : (endUtc ?? other.endUtc);
    if (s != null && e != null && s > e) return null;
    return TimeRange(startUtc: s, endUtc: e);
  }
}

/// 相册权限能力(U00 / M3 §4):经 PhotoSourceAdapter 返回。
class MediaCapabilities {
  final AlbumScope scope;
  final bool canReadLocation;
  final bool canReselect;

  const MediaCapabilities({
    required this.scope,
    required this.canReadLocation,
    required this.canReselect,
  });
}

// ---------------------------------------------------------------------------
// media_asset / managed_media
// ---------------------------------------------------------------------------

class MediaAsset {
  final String id;
  final String? tripId;
  final String? platformAssetId;
  final MediaSourceKind sourceKind;
  final String sourceRef;
  final int? originalTimeUtc;
  final MediaTimeStatus timeStatus;
  final int? normalizedTimeUtc;
  final String? timeZone;
  final double? originalLat;
  final double? originalLng;
  final MediaType type;
  final int? size;
  final String? thumbnailRelPath;
  final String? contentHash;
  final MediaAvailability availability;
  final int createdAt;
  final int updatedAt;

  const MediaAsset({
    required this.id,
    required this.tripId,
    required this.platformAssetId,
    required this.sourceKind,
    required this.sourceRef,
    required this.originalTimeUtc,
    required this.timeStatus,
    required this.normalizedTimeUtc,
    required this.timeZone,
    required this.originalLat,
    required this.originalLng,
    required this.type,
    required this.size,
    required this.thumbnailRelPath,
    required this.contentHash,
    required this.availability,
    required this.createdAt,
    required this.updatedAt,
  });

  factory MediaAsset.fromRow(Map<String, Object?> r) => MediaAsset(
        id: r['id'] as String,
        tripId: dbText(r['trip_id']),
        platformAssetId: dbText(r['platform_asset_id']),
        sourceKind: MediaSourceKind.parse(r['source_kind'] as String),
        sourceRef: r['source_ref'] as String,
        originalTimeUtc: dbInt(r['original_time_utc']),
        timeStatus: MediaTimeStatus.parse(r['time_status'] as String),
        normalizedTimeUtc: dbInt(r['normalized_time_utc']),
        timeZone: dbText(r['time_zone']),
        originalLat: dbDouble(r['original_lat']),
        originalLng: dbDouble(r['original_lng']),
        type: MediaType.parse(r['type'] as String),
        size: dbInt(r['size']),
        thumbnailRelPath: dbText(r['thumbnail_rel_path']),
        contentHash: dbText(r['content_hash']),
        availability: MediaAvailability.parse(r['availability'] as String),
        createdAt: dbInt(r['created_at'])!,
        updatedAt: dbInt(r['updated_at'])!,
      );

  /// 拍摄时间解释值:用户校正过的 normalized 优先,原始时间兜底。
  int? get effectiveTimeUtc => normalizedTimeUtc ?? originalTimeUtc;
}

class ManagedMedia {
  final String mediaId;
  final String relativePath;
  final String contentHash;
  final int byteSize;
  final ManagedCopyState copyState;
  final String? error;
  final int updatedAt;

  const ManagedMedia({
    required this.mediaId,
    required this.relativePath,
    required this.contentHash,
    required this.byteSize,
    required this.copyState,
    required this.error,
    required this.updatedAt,
  });

  factory ManagedMedia.fromRow(Map<String, Object?> r) => ManagedMedia(
        mediaId: r['media_id'] as String,
        relativePath: r['relative_path'] as String,
        contentHash: r['content_hash'] as String,
        byteSize: dbInt(r['byte_size'])!,
        copyState: ManagedCopyState.parse(r['copy_state'] as String),
        error: dbText(r['error']),
        updatedAt: dbInt(r['updated_at'])!,
      );
}

/// 列表 UI 摘要模型(media_asset LEFT JOIN managed_media)。
class MediaSummary {
  final String id;
  final String? tripId;
  final String? platformAssetId;
  final MediaSourceKind sourceKind;
  final String sourceRef;
  final int? originalTimeUtc;
  final int? normalizedTimeUtc;
  final MediaTimeStatus timeStatus;
  final String? timeZone;
  final double? lat;
  final double? lng;
  final MediaType type;
  final int? size;
  final MediaAvailability availability;
  final bool hasThumbnail;
  final ManagedCopyState copyState;
  final String? managedRelPath;
  final int updatedAt;

  const MediaSummary({
    required this.id,
    required this.tripId,
    required this.platformAssetId,
    required this.sourceKind,
    required this.sourceRef,
    required this.originalTimeUtc,
    required this.normalizedTimeUtc,
    required this.timeStatus,
    required this.timeZone,
    required this.lat,
    required this.lng,
    required this.type,
    required this.size,
    required this.availability,
    required this.hasThumbnail,
    required this.copyState,
    required this.managedRelPath,
    required this.updatedAt,
  });

  /// 列表排序键(与 MediaQuery.list 的 SQL 保持一致)。
  int get sortKey => normalizedTimeUtc ?? originalTimeUtc ?? updatedAt;

  factory MediaSummary.fromRow(Map<String, Object?> r) => MediaSummary(
        id: r['id'] as String,
        tripId: dbText(r['trip_id']),
        platformAssetId: dbText(r['platform_asset_id']),
        sourceKind: MediaSourceKind.parse(r['source_kind'] as String),
        sourceRef: r['source_ref'] as String,
        originalTimeUtc: dbInt(r['original_time_utc']),
        normalizedTimeUtc: dbInt(r['normalized_time_utc']),
        timeStatus: MediaTimeStatus.parse(r['time_status'] as String),
        timeZone: dbText(r['time_zone']),
        lat: dbDouble(r['original_lat']),
        lng: dbDouble(r['original_lng']),
        type: MediaType.parse(r['type'] as String),
        size: dbInt(r['size']),
        availability: MediaAvailability.parse(r['availability'] as String),
        hasThumbnail: dbText(r['thumbnail_rel_path']) != null,
        copyState: r['copy_state'] == null
            ? ManagedCopyState.none
            : ManagedCopyState.parse(r['copy_state'] as String),
        managedRelPath: dbText(r['managed_rel_path']),
        updatedAt: dbInt(r['updated_at'])!,
      );
}

/// MediaQuery.list 的过滤条件。
class MediaFilter {
  final String? tripId;
  final int? timeFromUtc;
  final int? timeToUtc;
  final MediaAvailability? availability;
  final MediaType? type;

  const MediaFilter({
    this.tripId,
    this.timeFromUtc,
    this.timeToUtc,
    this.availability,
    this.type,
  });

  const MediaFilter.empty() : this._();
  const MediaFilter._()
      : tripId = null,
        timeFromUtc = null,
        timeToUtc = null,
        availability = null,
        type = null;
}

// ---------------------------------------------------------------------------
// 媒体读取
// ---------------------------------------------------------------------------

/// MediaReader 的读取结果。isOriginal=false 时 UI 不得当作原图成功
/// (不把缩略图当原图,架构总览 A09)。
class MediaReadResult {
  final String mediaId;
  final List<int> bytes;
  final bool isOriginal;

  /// managedCopy / platformLocal / platformCloud / thumbFile。
  final String source;
  final MediaAvailability availability;

  /// 非原图降级说明等;正常为 null。
  final String? note;

  const MediaReadResult({
    required this.mediaId,
    required this.bytes,
    required this.isOriginal,
    required this.source,
    required this.availability,
    this.note,
  });

  bool get fromManagedCopy => source == 'managedCopy';
}

// ---------------------------------------------------------------------------
// 扫描汇总
// ---------------------------------------------------------------------------

/// 一次扫描的汇总(随任务 result 落盘,MediaIndex.scanSummary 可读)。
/// 必须体现授权覆盖范围:不能把"只能看到选中照片"报告成"这一天没有照片"。
class ScanSummary {
  final String tripId;

  /// 实际生效的授权范围(请求范围与系统授权中较窄者)。
  final AlbumScope scope;
  final bool canReadLocation;
  final int? rangeStartUtc;
  final int? rangeEndUtc;
  final int assetsSeen;
  final int newAssets;
  final int updatedAssets;
  final int skippedOutsideRange;
  final int unknownTime;
  final Map<MediaAvailability, int> byAvailability;

  /// 旅行不存在/已删除等原因直接跳过。
  final bool skipped;

  const ScanSummary({
    required this.tripId,
    required this.scope,
    required this.canReadLocation,
    this.rangeStartUtc,
    this.rangeEndUtc,
    required this.assetsSeen,
    required this.newAssets,
    required this.updatedAssets,
    required this.skippedOutsideRange,
    required this.unknownTime,
    required this.byAvailability,
    this.skipped = false,
  });

  /// 授权覆盖说明:all / selected_only / no_access。
  String get coverageNote => switch (scope) {
        AlbumScope.all => 'all',
        AlbumScope.selected => 'selected_only',
        AlbumScope.none => 'no_access',
      };

  Map<String, Object?> toJson() => {
        'tripId': tripId,
        'scope': scope.name,
        'coverageNote': coverageNote,
        'canReadLocation': canReadLocation,
        'rangeStartUtc': rangeStartUtc,
        'rangeEndUtc': rangeEndUtc,
        'assetsSeen': assetsSeen,
        'newAssets': newAssets,
        'updatedAssets': updatedAssets,
        'skippedOutsideRange': skippedOutsideRange,
        'unknownTime': unknownTime,
        'byAvailability': {
          for (final e in byAvailability.entries) e.key.name: e.value,
        },
        'skipped': skipped,
      };

  factory ScanSummary.fromJson(Map<String, Object?> j) => ScanSummary(
        tripId: j['tripId'] as String,
        scope: AlbumScope.parse(j['scope'] as String),
        canReadLocation: (j['canReadLocation'] as bool?) ?? false,
        rangeStartUtc: j['rangeStartUtc'] as int?,
        rangeEndUtc: j['rangeEndUtc'] as int?,
        assetsSeen: (j['assetsSeen'] as num?)?.toInt() ?? 0,
        newAssets: (j['newAssets'] as num?)?.toInt() ?? 0,
        updatedAssets: (j['updatedAssets'] as num?)?.toInt() ?? 0,
        skippedOutsideRange: (j['skippedOutsideRange'] as num?)?.toInt() ?? 0,
        unknownTime: (j['unknownTime'] as num?)?.toInt() ?? 0,
        byAvailability: {
          for (final e in ((j['byAvailability'] as Map?) ?? const {}).entries)
            MediaAvailability.parse(e.key as String): (e.value as num).toInt(),
        },
        skipped: (j['skipped'] as bool?) ?? false,
      );
}

// ---------------------------------------------------------------------------
// 匹配
// ---------------------------------------------------------------------------

/// 匹配阈值配置(M3 §5:可调参数,不硬编码"永远最近")。
class MatchConfig {
  /// 拍摄时间与锚点允许的最大时间差。
  final int maxTimeDeltaMs;

  /// 拍摄坐标与锚点允许的最大空间差(米)。
  final double maxDistanceM;

  /// 自动选定所需的最低置信度;低于则只保存候选不自动选定。
  final double minConfidence;

  const MatchConfig({
    this.maxTimeDeltaMs = 5 * 60 * 1000,
    this.maxDistanceM = 150,
    this.minConfidence = 0.5,
  });

  Map<String, Object?> toJson() => {
        'maxTimeDeltaMs': maxTimeDeltaMs,
        'maxDistanceM': maxDistanceM,
        'minConfidence': minConfidence,
      };

  factory MatchConfig.fromJson(Map<String, Object?> j) => MatchConfig(
        maxTimeDeltaMs: (j['maxTimeDeltaMs'] as num?)?.toInt() ?? 5 * 60 * 1000,
        maxDistanceM: (j['maxDistanceM'] as num?)?.toDouble() ?? 150,
        minConfidence: (j['minConfidence'] as num?)?.toDouble() ?? 0.5,
      );
}

class MatchCandidate {
  final String id;
  final String tripId;
  final String mediaId;
  final String? analysisRunId;

  /// stay / point / manual;拒绝候选可为 null。
  final String? anchorKind;

  /// stay.id 或 raw_track_point.id。
  final String? anchorId;

  /// exif_and_track / time_only / user。
  final String? method;
  final int? timeDeltaMs;
  final double? distance;
  final double? confidence;
  final Map<String, Object?> evidence;

  /// 拒绝原因(可匹配为 NULL):time_unknown / time_ambiguous / timezone_unknown /
  /// time_outside_recording / time_in_gap / time_location_conflict /
  /// distance_exceeds_threshold / time_delta_exceeds_threshold /
  /// low_confidence / no_track_data / no_current_analysis。
  final String? rejectReason;
  final int createdAt;

  const MatchCandidate({
    required this.id,
    required this.tripId,
    required this.mediaId,
    required this.analysisRunId,
    required this.anchorKind,
    required this.anchorId,
    required this.method,
    required this.timeDeltaMs,
    required this.distance,
    required this.confidence,
    required this.evidence,
    required this.rejectReason,
    required this.createdAt,
  });

  /// 低置信或被拒绝的候选不自动选定。
  bool isAutoSelectable(double minConfidence) =>
      rejectReason == null && (confidence ?? 0) >= minConfidence;

  factory MatchCandidate.fromRow(Map<String, Object?> r) => MatchCandidate(
        id: r['id'] as String,
        tripId: r['trip_id'] as String,
        mediaId: r['media_id'] as String,
        analysisRunId: dbText(r['analysis_run_id']),
        anchorKind: dbText(r['anchor_kind']),
        anchorId: dbText(r['anchor_id']),
        method: dbText(r['method']),
        timeDeltaMs: dbInt(r['time_delta_ms']),
        distance: dbDouble(r['distance']),
        confidence: dbDouble(r['confidence']),
        evidence: dbJsonMap(r['evidence']),
        rejectReason: dbText(r['reject_reason']),
        createdAt: dbInt(r['created_at'])!,
      );
}

class DecisionInput {
  final DecisionKind decision;
  final String? candidateId;
  final double? chosenLat;
  final double? chosenLng;
  final String? chosenPlace;
  final DecisionSource source;

  const DecisionInput({
    required this.decision,
    this.candidateId,
    this.chosenLat,
    this.chosenLng,
    this.chosenPlace,
    this.source = DecisionSource.user,
  });
}

class MatchDecision {
  final String id;
  final String tripId;
  final String mediaId;
  final String? candidateId;
  final DecisionKind decision;
  final double? chosenLat;
  final double? chosenLng;
  final String? chosenPlace;
  final DecisionSource source;
  final int revision;
  final int createdAt;
  final int updatedAt;

  const MatchDecision({
    required this.id,
    required this.tripId,
    required this.mediaId,
    required this.candidateId,
    required this.decision,
    required this.chosenLat,
    required this.chosenLng,
    required this.chosenPlace,
    required this.source,
    required this.revision,
    required this.createdAt,
    required this.updatedAt,
  });

  factory MatchDecision.fromRow(Map<String, Object?> r) => MatchDecision(
        id: r['id'] as String,
        tripId: r['trip_id'] as String,
        mediaId: r['media_id'] as String,
        candidateId: dbText(r['candidate_id']),
        decision: DecisionKind.parse(r['decision'] as String),
        chosenLat: dbDouble(r['chosen_lat']),
        chosenLng: dbDouble(r['chosen_lng']),
        chosenPlace: dbText(r['chosen_place']),
        source: DecisionSource.parse(r['source'] as String),
        revision: dbInt(r['revision'])!,
        createdAt: dbInt(r['created_at'])!,
        updatedAt: dbInt(r['updated_at'])!,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'tripId': tripId,
        'mediaId': mediaId,
        'candidateId': candidateId,
        'decision': decision.name,
        'chosenLat': chosenLat,
        'chosenLng': chosenLng,
        'chosenPlace': chosenPlace,
        'source': source.name,
        'revision': revision,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  factory MatchDecision.fromJson(Map<String, Object?> j) => MatchDecision(
        id: j['id'] as String,
        tripId: j['tripId'] as String,
        mediaId: j['mediaId'] as String,
        candidateId: j['candidateId'] as String?,
        decision: DecisionKind.parse(j['decision'] as String),
        chosenLat: (j['chosenLat'] as num?)?.toDouble(),
        chosenLng: (j['chosenLng'] as num?)?.toDouble(),
        chosenPlace: j['chosenPlace'] as String?,
        source: DecisionSource.parse(j['source'] as String),
        revision: (j['revision'] as num).toInt(),
        createdAt: (j['createdAt'] as num).toInt(),
        updatedAt: (j['updatedAt'] as num).toInt(),
      );
}

/// 重算与已有决定的差异提示(只提示,不覆盖)。
class DecisionDiff {
  final String mediaId;

  /// 已决定候选的锚点,形如 `stay:<id>` / `point:<id>`。
  final String? decidedAnchor;
  final String? newAnchor;
  final String note;

  const DecisionDiff({
    required this.mediaId,
    required this.decidedAnchor,
    required this.newAnchor,
    required this.note,
  });

  Map<String, Object?> toJson() => {
        'mediaId': mediaId,
        'decidedAnchor': decidedAnchor,
        'newAnchor': newAnchor,
        'note': note,
      };
}

/// 一次匹配任务的输出摘要(随任务 result 落盘)。
class MatchRunResult {
  final String tripId;
  final String? analysisRunId;
  final int candidatesCreated;
  final List<String> autoSelectableMediaIds;
  final List<DecisionDiff> diffs;

  const MatchRunResult({
    required this.tripId,
    required this.analysisRunId,
    required this.candidatesCreated,
    required this.autoSelectableMediaIds,
    required this.diffs,
  });

  Map<String, Object?> toJson() => {
        'tripId': tripId,
        'analysisRunId': analysisRunId,
        'candidatesCreated': candidatesCreated,
        'autoSelectableMediaIds': autoSelectableMediaIds,
        'diffs': [for (final d in diffs) d.toJson()],
      };

  factory MatchRunResult.fromJson(Map<String, Object?> j) => MatchRunResult(
        tripId: j['tripId'] as String,
        analysisRunId: j['analysisRunId'] as String?,
        candidatesCreated: (j['candidatesCreated'] as num?)?.toInt() ?? 0,
        autoSelectableMediaIds: [
          for (final v in (j['autoSelectableMediaIds'] as List? ?? const []))
            v as String,
        ],
        diffs: [
          for (final v in (j['diffs'] as List? ?? const []))
            DecisionDiff(
              mediaId: (v as Map)['mediaId'] as String,
              decidedAnchor: v['decidedAnchor'] as String?,
              newAnchor: v['newAnchor'] as String?,
              note: v['note'] as String,
            ),
        ],
      );
}

// ---------------------------------------------------------------------------
// 复制任务与清理的报告
// ---------------------------------------------------------------------------

class CopyJobResult {
  final List<String> ready;
  final List<Map<String, Object?>> failed;
  final bool stoppedForStorage;

  const CopyJobResult({
    required this.ready,
    required this.failed,
    required this.stoppedForStorage,
  });
}

class CopyIntegrityReport {
  /// 孤立临时文件(复制中断残留)。
  final List<String> orphanTempFilesDeleted;

  /// "已移动但未更新库"的文件,核对通过后补登 ready。
  final List<String> promotedToReady;

  /// 复制中断或哈希不符,重新排队等待续传。
  final List<String> resetToQueued;

  /// ready 但文件丢失,如实标记失败。
  final List<String> markedFailed;

  /// media/ 下没有库记录的孤立文件。
  final List<String> orphanManagedFilesDeleted;

  const CopyIntegrityReport({
    required this.orphanTempFilesDeleted,
    required this.promotedToReady,
    required this.resetToQueued,
    required this.markedFailed,
    required this.orphanManagedFilesDeleted,
  });
}

class CleanupReport {
  final List<String> removedMediaIds;
  final int freedBytes;

  const CleanupReport({required this.removedMediaIds, required this.freedBytes});
}
