/// M2 业务模型与输入/结果契约(M2 文档 §3、§4;架构总览 §3、§4)。
/// 所有时间为 UTC 毫秒;可空数值未知用 NULL,不以 0 占位;
/// M1 的原始观测只读,本包的停留/移动段/异常为派生结果,可整体重算。
library;

import 'dart:convert';

import 'package:td_core/td_core.dart' show JobRef;

/// UTC 时间区间(闭区间,毫秒)。
class UtcRange {
  final int startUtc;
  final int endUtc;

  const UtcRange(this.startUtc, this.endUtc);

  bool overlaps(UtcRange other) =>
      startUtc <= other.endUtc && other.startUtc <= endUtc;

  Map<String, Object?> toJson() => {'startUtc': startUtc, 'endUtc': endUtc};

  static UtcRange fromJson(Map<String, Object?> j) =>
      UtcRange(j['startUtc'] as int, j['endUtc'] as int);
}

/// 修正类型(track_correction.kind)。
class CorrectionKind {
  static const ignorePoints = 'ignore_points';
  static const restorePoints = 'restore_points';
  static const markGap = 'mark_gap';
  static const setStayCenter = 'set_stay_center';
  static const setMode = 'set_mode';

  static const all = {
    ignorePoints,
    restorePoints,
    markGap,
    setStayCenter,
    setMode,
  };
}

/// 异常类型(track_issue.kind)。
class IssueKind {
  static const duplicate = 'duplicate';
  static const teleport = 'teleport';
  static const lowAccuracy = 'low_accuracy';
  static const gapSuspect = 'gap_suspect';
}

/// 交通方式(segment.mode)。
class SegmentMode {
  static const walk = 'walk';
  static const bike = 'bike';
  static const motor = 'motor';
  static const unknown = 'unknown';

  static const all = {walk, bike, motor, unknown};
}

/// 待处理区间原因(pending_range.reason)。
class PendingReason {
  static const newPoints = 'new_points';
  static const latePoints = 'late_points';
  static const correction = 'correction';
  static const import = 'import';
  static const rebuild = 'rebuild';

  static const all = {newPoints, latePoints, correction, import, rebuild};
}

/// 分析版本(M2 拥有表 analysis_run)。
/// state: computing / ready / failed / superseded。
class AnalysisRun {
  final String id;
  final String tripId;

  /// 本轮处理到的最大 ingest_seq(输入水位快照)。
  final int inputHighWatermark;

  /// 计算开始时的输入版本快照(trip.revision,仅记录不参与校验)。
  final int trackRevision;

  /// 计算开始时的人工修正版本快照(发布时校验未变)。
  final int correctionRevision;
  final String algorithmVersion;
  final String configHash;
  final int? rangeStartUtc;
  final int? rangeEndUtc;

  /// computing / ready / failed / superseded。
  final String state;
  final int createdAt;
  final int updatedAt;

  const AnalysisRun({
    required this.id,
    required this.tripId,
    required this.inputHighWatermark,
    required this.trackRevision,
    required this.correctionRevision,
    required this.algorithmVersion,
    required this.configHash,
    this.rangeStartUtc,
    this.rangeEndUtc,
    required this.state,
    required this.createdAt,
    required this.updatedAt,
  });

  static AnalysisRun fromRow(Map<String, Object?> r) => AnalysisRun(
        id: r['id'] as String,
        tripId: r['trip_id'] as String,
        inputHighWatermark: r['input_high_watermark'] as int,
        trackRevision: r['track_revision'] as int,
        correctionRevision: r['correction_revision'] as int,
        algorithmVersion: r['algorithm_version'] as String,
        configHash: r['config_hash'] as String,
        rangeStartUtc: r['range_start_utc'] as int?,
        rangeEndUtc: r['range_end_utc'] as int?,
        state: r['state'] as String,
        createdAt: r['created_at'] as int,
        updatedAt: r['updated_at'] as int,
      );

  bool get isCurrent => state == 'ready';
}

/// 停留(M2 拥有表 stay)。departureUtc 为 NULL 表示开放停留(尚未离开)。
class Stay {
  final String id;
  final String analysisRunId;
  final String tripId;

  /// JSON 来源证据:{"sessionId":...,"sessionIds":[...],"startUtc":...,"endUtc":...}。
  /// 不引用易变派生 ID,重算后可据此对齐(M2 文档 §3)。
  final String sourceAnchor;
  final int arrivalUtc;
  final int? departureUtc;
  final double centerLat;
  final double centerLng;
  final double? radius;
  final double? confidence;
  final bool isOpen;
  final int createdAt;

  const Stay({
    required this.id,
    required this.analysisRunId,
    required this.tripId,
    required this.sourceAnchor,
    required this.arrivalUtc,
    this.departureUtc,
    required this.centerLat,
    required this.centerLng,
    this.radius,
    this.confidence,
    required this.isOpen,
    required this.createdAt,
  });

  Map<String, Object?> get sourceAnchorJson =>
      (jsonDecode(sourceAnchor) as Map).cast<String, Object?>();

  /// 开放停留的结束时刻回退到锚点记录的最后观测时间
  /// (不是 arrival:跨午夜/跨批次的开放停留必须能看出已覆盖的时长)。
  int get endUtc =>
      departureUtc ?? (sourceAnchorJson['endUtc'] as int? ?? arrivalUtc);

  static Stay fromRow(Map<String, Object?> r) => Stay(
        id: r['id'] as String,
        analysisRunId: r['analysis_run_id'] as String,
        tripId: r['trip_id'] as String,
        sourceAnchor: r['source_anchor'] as String,
        arrivalUtc: r['arrival_utc'] as int,
        departureUtc: r['departure_utc'] as int?,
        centerLat: (r['center_lat'] as num).toDouble(),
        centerLng: (r['center_lng'] as num).toDouble(),
        radius: (r['radius'] as num?)?.toDouble(),
        confidence: (r['confidence'] as num?)?.toDouble(),
        isOpen: (r['is_open'] as int) == 1,
        createdAt: r['created_at'] as int,
      );
}

/// 移动段(M2 拥有表 segment)。
/// mode: walk/bike/motor/unknown;modeSource: algorithm/user;
/// isEstimated: 人工补画几何是估计数据,单列不算观测(本包不生成,保留字段)。
class Segment {
  final String id;
  final String analysisRunId;
  final String tripId;
  final String sourceAnchor;
  final int startUtc;
  final int endUtc;
  final String? fromStayId;
  final String? toStayId;

  /// JSON [[lat,lng],...],参与几何的有效观测顶点。
  final List<List<double>> geometry;

  /// 米;被忽略/低精度点不计入;不跨缺口。
  final double? distance;
  final String mode;
  final String modeSource;
  final double? confidence;
  final bool isEstimated;
  final int createdAt;

  const Segment({
    required this.id,
    required this.analysisRunId,
    required this.tripId,
    required this.sourceAnchor,
    required this.startUtc,
    required this.endUtc,
    this.fromStayId,
    this.toStayId,
    required this.geometry,
    this.distance,
    required this.mode,
    required this.modeSource,
    this.confidence,
    required this.isEstimated,
    required this.createdAt,
  });

  static Segment fromRow(Map<String, Object?> r) => Segment(
        id: r['id'] as String,
        analysisRunId: r['analysis_run_id'] as String,
        tripId: r['trip_id'] as String,
        sourceAnchor: r['source_anchor'] as String,
        startUtc: r['start_utc'] as int,
        endUtc: r['end_utc'] as int,
        fromStayId: r['from_stay_id'] as String?,
        toStayId: r['to_stay_id'] as String?,
        geometry: [
          for (final v
              in (jsonDecode(r['geometry'] as String? ?? '[]') as List))
            [
              ((v as List)[0] as num).toDouble(),
              (v[1] as num).toDouble(),
            ],
        ],
        distance: (r['distance'] as num?)?.toDouble(),
        mode: r['mode'] as String,
        modeSource: r['mode_source'] as String,
        confidence: (r['confidence'] as num?)?.toDouble(),
        isEstimated: (r['is_estimated'] as int) == 1,
        createdAt: r['created_at'] as int,
      );
}

/// 轨迹异常(M2 拥有表 track_issue)。resolutionState: open/ignored/resolved。
class TrackIssue {
  final String id;
  final String analysisRunId;
  final String tripId;
  final int? rangeStartUtc;
  final int? rangeEndUtc;

  /// duplicate / teleport / low_accuracy / gap_suspect。
  final String kind;

  /// JSON 证据(点 ID、隐含速度、精度等)。
  final String? evidence;
  final String resolutionState;
  final int createdAt;
  final int updatedAt;

  const TrackIssue({
    required this.id,
    required this.analysisRunId,
    required this.tripId,
    this.rangeStartUtc,
    this.rangeEndUtc,
    required this.kind,
    this.evidence,
    required this.resolutionState,
    required this.createdAt,
    required this.updatedAt,
  });

  Map<String, Object?> get evidenceJson => evidence == null
      ? const {}
      : (jsonDecode(evidence!) as Map).cast<String, Object?>();

  static TrackIssue fromRow(Map<String, Object?> r) => TrackIssue(
        id: r['id'] as String,
        analysisRunId: r['analysis_run_id'] as String,
        tripId: r['trip_id'] as String,
        rangeStartUtc: r['range_start_utc'] as int?,
        rangeEndUtc: r['range_end_utc'] as int?,
        kind: r['kind'] as String,
        evidence: r['evidence'] as String?,
        resolutionState: r['resolution_state'] as String,
        createdAt: r['created_at'] as int,
        updatedAt: r['updated_at'] as int,
      );
}

/// 人工修正(M2 拥有表 track_correction)。
/// undo 通过 supersededId 指向被撤销的修正;带 supersededId 的行只作废目标,自身不再生效。
class TrackCorrection {
  final String id;
  final String tripId;
  final String kind;
  final String? sourceAnchor;

  /// JSON 参数(时间/序号范围、坐标、方式等)。
  final String payload;
  final int revision;
  final String? supersededId;
  final int? deletedAt;
  final int createdAt;
  final int updatedAt;

  const TrackCorrection({
    required this.id,
    required this.tripId,
    required this.kind,
    this.sourceAnchor,
    required this.payload,
    required this.revision,
    this.supersededId,
    this.deletedAt,
    required this.createdAt,
    required this.updatedAt,
  });

  Map<String, Object?> get payloadJson =>
      (jsonDecode(payload) as Map).cast<String, Object?>();

  Map<String, Object?> get sourceAnchorJson => sourceAnchor == null
      ? const {}
      : (jsonDecode(sourceAnchor!) as Map).cast<String, Object?>();

  UtcRange? get range {
    final p = payloadJson;
    final s = p['startUtc'];
    final e = p['endUtc'];
    if (s is int && e is int) return UtcRange(s, e);
    return null;
  }

  static TrackCorrection fromRow(Map<String, Object?> r) => TrackCorrection(
        id: r['id'] as String,
        tripId: r['trip_id'] as String,
        kind: r['kind'] as String,
        sourceAnchor: r['source_anchor'] as String?,
        payload: r['payload'] as String,
        revision: r['revision'] as int,
        supersededId: r['superseded_id'] as String?,
        deletedAt: r['deleted_at'] as int?,
        createdAt: r['created_at'] as int,
        updatedAt: r['updated_at'] as int,
      );

  Map<String, Object?> toRowJson() => {
        'id': id,
        'tripId': tripId,
        'kind': kind,
        'sourceAnchor': sourceAnchor,
        'payload': payload,
        'revision': revision,
        'supersededId': supersededId,
        'deletedAt': deletedAt,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  static TrackCorrection fromRowJson(Map<String, Object?> j) =>
      TrackCorrection(
        id: j['id'] as String,
        tripId: j['tripId'] as String,
        kind: j['kind'] as String,
        sourceAnchor: j['sourceAnchor'] as String?,
        payload: j['payload'] as String,
        revision: j['revision'] as int,
        supersededId: j['supersededId'] as String?,
        deletedAt: j['deletedAt'] as int?,
        createdAt: j['createdAt'] as int,
        updatedAt: j['updatedAt'] as int,
      );
}

/// 待处理区间(M2 拥有表 pending_range)。reason 见 [PendingReason]。
class PendingRange {
  final String id;
  final String tripId;
  final int startUtc;
  final int endUtc;
  final String reason;
  final int createdAt;

  const PendingRange({
    required this.id,
    required this.tripId,
    required this.startUtc,
    required this.endUtc,
    required this.reason,
    required this.createdAt,
  });

  static PendingRange fromRow(Map<String, Object?> r) => PendingRange(
        id: r['id'] as String,
        tripId: r['trip_id'] as String,
        startUtc: r['start_utc'] as int,
        endUtc: r['end_utc'] as int,
        reason: r['reason'] as String,
        createdAt: r['created_at'] as int,
      );
}

// ---------------------------------------------------------------------------
// 算法参数(实验初值,不作准确性承诺;全部可注入,不硬编码在算法里)
// ---------------------------------------------------------------------------

/// 轨迹分析参数。默认值为 M2 文档 §6 的实验初值(约 200 米 / 20 分钟),
/// 阈值边界(速度分类、跳点)按架构总览 §3.1 单位:米、毫秒、米/秒。
class TrackAnalysisConfig {
  static const String algorithmVersion = 'm2-analysis/1';

  /// 停留识别半径(米)。
  final double stayRadiusM;

  /// 最短停留时长(毫秒)。
  final int stayMinMs;

  /// 精度超过该值(米)的点不参与几何,记 low_accuracy 异常。
  final double maxAccuracyM;

  /// 精度对停留半径的放宽权重(考虑定位精度,0.5 = 放宽一半精度值)。
  final double accuracyRadiusWeight;

  /// 群聚内相邻点最大采样间隔(毫秒):超过则拆分群聚,
  /// 避免把相隔很久的同位置点之间整体判为停留。
  final int maxIntraStayGapMs;

  /// 相邻有效点间隔达到该值(毫秒)且无缺口记录时,记 gap_suspect 异常。
  final int suspectGapMs;

  /// 重复点判定:时间差(毫秒)与距离(米)同时小于阈值。
  final int duplicateMaxDtMs;
  final double duplicateMaxDistM;

  /// 相邻点隐含速度超过该值(米/秒)记 teleport 异常(点保留,不擅自过滤)。
  final double teleportMaxSpeedMps;

  /// 交通方式速度阈值(米/秒):低于 walk 为步行,低于 bike 为骑行,否则机动车。
  final double walkMaxSpeedMps;
  final double bikeMaxSpeedMps;

  /// 距离小于该值(米)的段不做方式分类(数据不足,unknown)。
  final double minModeDistanceM;

  /// 窗口边界上下文:区间前后各加载的点数与时间范围。
  final int contextPointCount;
  final int contextTimeMs;

  const TrackAnalysisConfig({
    this.stayRadiusM = 200,
    this.stayMinMs = 20 * 60 * 1000,
    this.maxAccuracyM = 100,
    this.accuracyRadiusWeight = 0.5,
    this.maxIntraStayGapMs = 30 * 60 * 1000,
    this.suspectGapMs = 30 * 60 * 1000,
    this.duplicateMaxDtMs = 1000,
    this.duplicateMaxDistM = 1.0,
    this.teleportMaxSpeedMps = 200,
    this.walkMaxSpeedMps = 1.5,
    this.bikeMaxSpeedMps = 5.0,
    this.minModeDistanceM = 25,
    this.contextPointCount = 12,
    this.contextTimeMs = 30 * 60 * 1000,
  });

  Map<String, Object?> toJson() => {
        'algorithmVersion': algorithmVersion,
        'stayRadiusM': stayRadiusM,
        'stayMinMs': stayMinMs,
        'maxAccuracyM': maxAccuracyM,
        'accuracyRadiusWeight': accuracyRadiusWeight,
        'maxIntraStayGapMs': maxIntraStayGapMs,
        'suspectGapMs': suspectGapMs,
        'duplicateMaxDtMs': duplicateMaxDtMs,
        'duplicateMaxDistM': duplicateMaxDistM,
        'teleportMaxSpeedMps': teleportMaxSpeedMps,
        'walkMaxSpeedMps': walkMaxSpeedMps,
        'bikeMaxSpeedMps': bikeMaxSpeedMps,
        'minModeDistanceM': minModeDistanceM,
        'contextPointCount': contextPointCount,
        'contextTimeMs': contextTimeMs,
      };

  static TrackAnalysisConfig fromJson(Map<String, Object?> j) =>
      TrackAnalysisConfig(
        stayRadiusM: (j['stayRadiusM'] as num?)?.toDouble() ?? 200,
        stayMinMs: (j['stayMinMs'] as num?)?.toInt() ?? 20 * 60 * 1000,
        maxAccuracyM: (j['maxAccuracyM'] as num?)?.toDouble() ?? 100,
        accuracyRadiusWeight:
            (j['accuracyRadiusWeight'] as num?)?.toDouble() ?? 0.5,
        maxIntraStayGapMs:
            (j['maxIntraStayGapMs'] as num?)?.toInt() ?? 30 * 60 * 1000,
        suspectGapMs: (j['suspectGapMs'] as num?)?.toInt() ?? 30 * 60 * 1000,
        duplicateMaxDtMs: (j['duplicateMaxDtMs'] as num?)?.toInt() ?? 1000,
        duplicateMaxDistM:
            (j['duplicateMaxDistM'] as num?)?.toDouble() ?? 1.0,
        teleportMaxSpeedMps:
            (j['teleportMaxSpeedMps'] as num?)?.toDouble() ?? 200,
        walkMaxSpeedMps: (j['walkMaxSpeedMps'] as num?)?.toDouble() ?? 1.5,
        bikeMaxSpeedMps: (j['bikeMaxSpeedMps'] as num?)?.toDouble() ?? 5.0,
        minModeDistanceM:
            (j['minModeDistanceM'] as num?)?.toDouble() ?? 25,
        contextPointCount:
            (j['contextPointCount'] as num?)?.toInt() ?? 12,
        contextTimeMs: (j['contextTimeMs'] as num?)?.toInt() ?? 30 * 60 * 1000,
      );
}

// ---------------------------------------------------------------------------
// 查询结果与命令契约
// ---------------------------------------------------------------------------

/// TrackAnalysisQuery.getCurrent 的结果:当前版本全景 + 整理状态。
/// updating=true 表示有分析任务在途,此时 run 为上一个完整结果
/// (M2 文档 §5:计算期间继续展示上一个完整结果,并标记正在更新)。
class AnalysisSnapshot {
  final String tripId;
  final bool hasCurrent;
  final AnalysisRun? run;
  final List<Stay> stays;
  final List<Segment> segments;
  final List<TrackIssue> issues;

  /// 本轮分析已处理到的 ingest_seq(当前版本的输入水位)。
  final int inputHighWatermark;

  /// M1 记录的旅行入库水位(可能领先于分析水位)。
  final int tripIngestWatermark;
  final List<PendingRange> pendingRanges;
  final bool updating;
  final int correctionRevision;

  /// 观测距离合计(米):有效观测连续区间、不跨缺口、不含被忽略点。
  final double observedDistanceM;

  const AnalysisSnapshot({
    required this.tripId,
    required this.hasCurrent,
    this.run,
    required this.stays,
    required this.segments,
    required this.issues,
    required this.inputHighWatermark,
    required this.tripIngestWatermark,
    required this.pendingRanges,
    required this.updating,
    required this.correctionRevision,
    required this.observedDistanceM,
  });
}

/// 一次人工修正的输入(参数 JSON 含时间或序号范围,见各工厂)。
class CorrectionInput {
  final String kind;
  final Map<String, Object?> payload;

  const CorrectionInput(this.kind, this.payload);

  factory CorrectionInput.ignorePoints({
    required int startUtc,
    required int endUtc,
    List<String>? pointIds,
  }) =>
      CorrectionInput(CorrectionKind.ignorePoints, {
        'startUtc': startUtc,
        'endUtc': endUtc,
        if (pointIds != null) 'pointIds': pointIds,
      });

  factory CorrectionInput.restorePoints({
    required int startUtc,
    required int endUtc,
    List<String>? pointIds,
  }) =>
      CorrectionInput(CorrectionKind.restorePoints, {
        'startUtc': startUtc,
        'endUtc': endUtc,
        if (pointIds != null) 'pointIds': pointIds,
      });

  factory CorrectionInput.markGap({
    required int startUtc,
    required int endUtc,
  }) =>
      CorrectionInput(CorrectionKind.markGap, {
        'startUtc': startUtc,
        'endUtc': endUtc,
      });

  factory CorrectionInput.setStayCenter({
    required int startUtc,
    required int endUtc,
    required double lat,
    required double lng,
  }) =>
      CorrectionInput(CorrectionKind.setStayCenter, {
        'startUtc': startUtc,
        'endUtc': endUtc,
        'lat': lat,
        'lng': lng,
      });

  factory CorrectionInput.setMode({
    required int startUtc,
    required int endUtc,
    required String mode,
  }) =>
      CorrectionInput(CorrectionKind.setMode, {
        'startUtc': startUtc,
        'endUtc': endUtc,
        'mode': mode,
      });

  Map<String, Object?> toJson() => {'kind': kind, 'payload': payload};

  static CorrectionInput fromJson(Map<String, Object?> j) => CorrectionInput(
        j['kind'] as String,
        (j['payload'] as Map).cast<String, Object?>(),
      );

  UtcRange? get range {
    final s = payload['startUtc'];
    final e = payload['endUtc'];
    if (s is int && e is int) return UtcRange(s, e);
    return null;
  }

  /// 输入校验:返回 null 表示合法,否则为错误说明。
  String? validate() {
    if (!CorrectionKind.all.contains(kind)) return '未知修正类型: $kind';
    final s = payload['startUtc'];
    final e = payload['endUtc'];
    if (s is! int || e is! int) return '需要 startUtc/endUtc 时间范围';
    if (e < s) return 'endUtc 不能早于 startUtc';
    if (s <= 0) return 'startUtc 必须为正数';
    switch (kind) {
      case CorrectionKind.markGap:
        return null; // 起止时间已具备
      case CorrectionKind.setStayCenter:
        final lat = payload['lat'];
        final lng = payload['lng'];
        if (lat is! num || lng is! num) return '需要 lat/lng 坐标';
        if (lat < -90 || lat > 90) return 'lat 超出范围';
        if (lng < -180 || lng > 180) return 'lng 超出范围';
        return null;
      case CorrectionKind.setMode:
        final mode = payload['mode'];
        if (mode is! String || !SegmentMode.all.contains(mode)) {
          return 'mode 必须为 walk/bike/motor/unknown';
        }
        return null;
      case CorrectionKind.ignorePoints:
      case CorrectionKind.restorePoints:
        final ids = payload['pointIds'];
        if (ids != null && (ids is! List || ids.isEmpty)) {
          return 'pointIds 须为非空列表或省略';
        }
        return null;
      default:
        return '未知修正类型: $kind';
    }
  }
}

/// apply / undo 的结果。
class CorrectionResult {
  final TrackCorrection correction;

  /// 随修正安排的分析任务(可能并入该旅行已在途的任务)。
  final JobRef? job;
  final List<String> warnings;

  const CorrectionResult({
    required this.correction,
    this.job,
    this.warnings = const [],
  });

  Map<String, Object?> toJson() => {
        'correction': correction.toRowJson(),
        'job': job == null
            ? null
            : {
                'jobId': job!.jobId,
                'state': job!.state,
                'inputRevision': job!.inputRevision,
              },
        'warnings': warnings,
      };

  static CorrectionResult fromJson(Map<String, Object?> j) => CorrectionResult(
        correction: TrackCorrection.fromRowJson(
            (j['correction'] as Map).cast<String, Object?>()),
        job: j['job'] == null
            ? null
            : JobRef(
                jobId: (j['job'] as Map)['jobId'] as String,
                state: (j['job'] as Map)['state'] as String,
                inputRevision: (j['job'] as Map)['inputRevision'] as int?,
              ),
        warnings: [
          for (final w in (j['warnings'] as List? ?? const [])) w as String,
        ],
      );
}

/// 纠错预览(M2 文档 §4:基准修订、受影响区间、距离变化及待核对关联)。
/// 预览不写入正式修正;确认时校验基准,已变化则要求重新预览。
class CorrectionPreview {
  final CorrectionInput correction;

  /// 预览时的修正版本基准(apply 时校验未变)。
  final int baseCorrectionRevision;

  /// 预览时的入库水位基准。
  final int baseWatermark;
  final List<UtcRange> affectedRanges;

  /// 受影响的停留(时间范围证据,供待核对关联)。
  final List<UtcRange> affectedStayRanges;
  final List<UtcRange> affectedSegmentRanges;

  /// 忽略/恢复类修正的距离影响(米);其他类型为 null。
  final double? distanceBeforeM;
  final double? distanceAfterM;
  final double? distanceDeltaM;

  /// 该修正是否触发重新整理(本包所有类型都会触发)。
  final bool triggersReanalysis;
  final List<String> warnings;

  const CorrectionPreview({
    required this.correction,
    required this.baseCorrectionRevision,
    required this.baseWatermark,
    required this.affectedRanges,
    required this.affectedStayRanges,
    required this.affectedSegmentRanges,
    this.distanceBeforeM,
    this.distanceAfterM,
    this.distanceDeltaM,
    required this.triggersReanalysis,
    this.warnings = const [],
  });

  Map<String, Object?> toJson() => {
        'correction': correction.toJson(),
        'baseCorrectionRevision': baseCorrectionRevision,
        'baseWatermark': baseWatermark,
        'affectedRanges': [for (final r in affectedRanges) r.toJson()],
        'affectedStayRanges': [for (final r in affectedStayRanges) r.toJson()],
        'affectedSegmentRanges': [
          for (final r in affectedSegmentRanges) r.toJson()
        ],
        'distanceBeforeM': distanceBeforeM,
        'distanceAfterM': distanceAfterM,
        'distanceDeltaM': distanceDeltaM,
        'triggersReanalysis': triggersReanalysis,
        'warnings': warnings,
      };

  static CorrectionPreview fromJson(Map<String, Object?> j) =>
      CorrectionPreview(
        correction: CorrectionInput.fromJson(
            (j['correction'] as Map).cast<String, Object?>()),
        baseCorrectionRevision: j['baseCorrectionRevision'] as int,
        baseWatermark: j['baseWatermark'] as int,
        affectedRanges: [
          for (final r in (j['affectedRanges'] as List))
            UtcRange.fromJson((r as Map).cast<String, Object?>()),
        ],
        affectedStayRanges: [
          for (final r in (j['affectedStayRanges'] as List))
            UtcRange.fromJson((r as Map).cast<String, Object?>()),
        ],
        affectedSegmentRanges: [
          for (final r in (j['affectedSegmentRanges'] as List))
            UtcRange.fromJson((r as Map).cast<String, Object?>()),
        ],
        distanceBeforeM: (j['distanceBeforeM'] as num?)?.toDouble(),
        distanceAfterM: (j['distanceAfterM'] as num?)?.toDouble(),
        distanceDeltaM: (j['distanceDeltaM'] as num?)?.toDouble(),
        triggersReanalysis: j['triggersReanalysis'] as bool? ?? true,
        warnings: [
          for (final w in (j['warnings'] as List? ?? const [])) w as String,
        ],
      );
}
