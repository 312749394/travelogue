/// M4 业务模型与输入/结果契约(M4 文档 §3、§4;架构总览 §3、§4)。
/// 所有时间为 UTC 毫秒;可空数值未知用 NULL,不以 0 占位;
/// Step 及其媒体关联是用户内容,算法建议永不覆盖(架构总览 §3.2)。
library;

import 'dart:convert';

// ---------------------------------------------------------------------------
// 状态枚举(TEXT 列存文档中的英文小写状态名)
// ---------------------------------------------------------------------------

/// step_suggestion.status。
class SuggestionStatus {
  static const pending = 'pending';
  static const accepted = 'accepted';
  static const dismissed = 'dismissed';
}

/// suggestion_decision.decision。已忽略和已接受决定长期保留;
/// restored 是撤销忽略的新历史行,不改写既有决定(M4 §4)。
class SuggestionDecisionKind {
  static const accepted = 'accepted';
  static const dismissed = 'dismissed';
  static const restored = 'restored';
}

/// step.status(架构总览 §3.3)。
class StepStatus {
  static const draft = 'draft';
  static const confirmed = 'confirmed';
}

/// step.visibility:与草稿状态独立;隐藏只影响默认游记展示(架构总览 §3.3)。
class StepVisibility {
  static const visible = 'visible';
  static const hidden = 'hidden';

  static const all = {visible, hidden};
}

/// step.time_quality(架构总览 §3.1:精确时间未知可留空,不擅自推定)。
class TimeQuality {
  static const known = 'known';
  static const dateOnly = 'date_only';
  static const unknown = 'unknown';

  static const all = {known, dateOnly, unknown};
}

/// step_source_link.source_type。
class StepSourceType {
  static const stay = 'stay';
  static const suggestion = 'suggestion';
  static const import = 'import';
}

/// step_source_link.link_state。
class StepLinkState {
  static const linked = 'linked';
  static const needsReview = 'needsReview';
  static const broken = 'broken';
}

/// UTC 时间区间(闭区间,毫秒)。与 M2 契约同形;本包按 SCHEMA.md 约定
/// 直接 SQL 只读上游表,不 import 并行收尾中的上游包,故自持该小类型。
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

// ---------------------------------------------------------------------------
// 当地日期推定(架构总览 §3.1 日期分组)
// ---------------------------------------------------------------------------

/// UTC 毫秒 + 时区名 → 'yyyy-MM-dd' 当地日期。
/// 纯 Dart 无内嵌 IANA 时区库,默认实现只识别固定偏移('+08:00' 形式),
/// 其余按 UTC 推定;应用壳可注入真实时区实现替换。
typedef LocalDateResolver = String Function(int utcMs, String? timeZone);

final RegExp _fixedOffset = RegExp(r'^([+-])(\d{2}):(\d{2})$');

/// 默认推定:可解析 '+HH:MM' / '-HH:MM' 时应用偏移,否则按 UTC。
String utcLocalDate(int utcMs, String? timeZone) {
  var ms = utcMs;
  final tz = timeZone;
  if (tz != null) {
    final m = _fixedOffset.firstMatch(tz);
    if (m != null) {
      final sign = m.group(1) == '-' ? -1 : 1;
      final h = int.parse(m.group(2)!);
      final min = int.parse(m.group(3)!);
      ms += sign * (h * 60 + min) * 60000;
    }
  }
  return _isoDate(DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true));
}

/// 固定偏移的当地日期推定(测试与无 IANA 库环境使用)。
LocalDateResolver fixedOffsetLocalDate(Duration offset) =>
    (utcMs, _) => _isoDate(DateTime.fromMillisecondsSinceEpoch(
        utcMs + offset.inMilliseconds,
        isUtc: true));

String _isoDate(DateTime dt) {
  final s = dt.toIso8601String(); // UTC DateTime → yyyy-MM-ddTHH:mm:ss...
  return s.substring(0, 10);
}

/// 'yyyy-MM-dd' 格式校验。
bool isValidLocalDate(String s) =>
    RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s);

/// 日期范围(按 local_date 字符串比较,定长格式下字典序即时间序)。
class LocalDateRange {
  final String start;
  final String end;

  const LocalDateRange(this.start, this.end);
}

// ---------------------------------------------------------------------------
// 持久化模型(字段对应 packages/SCHEMA.md 的 M4 表结构契约)
// ---------------------------------------------------------------------------

/// 足迹建议(step_suggestion)。sourceAnchor 逐字复用 M2 stay 的
/// source_anchor JSON,是重算对齐的唯一依据(M4 §3)。
class StepSuggestion {
  final String id;
  final String tripId;
  final String sourceAnchor;
  final int? sourceRevision;
  final int? suggestedStartUtc;
  final int? suggestedEndUtc;
  final double? suggestedLat;
  final double? suggestedLng;
  final String? suggestedPlace;
  final List<String> mediaCandidates;
  final Map<String, Object?> reasons;
  final String status;
  final int createdAt;
  final int updatedAt;

  const StepSuggestion({
    required this.id,
    required this.tripId,
    required this.sourceAnchor,
    this.sourceRevision,
    this.suggestedStartUtc,
    this.suggestedEndUtc,
    this.suggestedLat,
    this.suggestedLng,
    this.suggestedPlace,
    this.mediaCandidates = const [],
    this.reasons = const {},
    required this.status,
    required this.createdAt,
    required this.updatedAt,
  });

  static StepSuggestion fromRow(Map<String, Object?> r) => StepSuggestion(
        id: r['id'] as String,
        tripId: r['trip_id'] as String,
        sourceAnchor: r['source_anchor'] as String,
        sourceRevision: r['source_revision'] as int?,
        suggestedStartUtc: r['suggested_start_utc'] as int?,
        suggestedEndUtc: r['suggested_end_utc'] as int?,
        suggestedLat: (r['suggested_lat'] as num?)?.toDouble(),
        suggestedLng: (r['suggested_lng'] as num?)?.toDouble(),
        suggestedPlace: r['suggested_place'] as String?,
        mediaCandidates: [
          for (final v
              in (jsonDecode(r['media_candidates'] as String? ?? '[]') as List))
            v as String,
        ],
        reasons: r['reasons'] == null
            ? const {}
            : (jsonDecode(r['reasons'] as String) as Map)
                .cast<String, Object?>(),
        status: r['status'] as String,
        createdAt: r['created_at'] as int,
        updatedAt: r['updated_at'] as int,
      );

  /// 当前建议值摘要(差异预览的「新值」侧)。
  Map<String, Object?> snapshot() => {
        'startUtc': suggestedStartUtc,
        'endUtc': suggestedEndUtc,
        'lat': suggestedLat,
        'lng': suggestedLng,
        'place': suggestedPlace,
        'mediaCandidates': mediaCandidates,
      };
}

/// 建议决定(suggestion_decision)。只追加,不更新:忽略与接受长期保留,
/// 撤销忽略写 restored 新行(M4 §4)。
class SuggestionDecision {
  final String id;
  final String tripId;
  final String sourceAnchor;
  final String decision;
  final String? resultStepId;
  final int decidedAtUtc;
  final int createdAt;

  const SuggestionDecision({
    required this.id,
    required this.tripId,
    required this.sourceAnchor,
    required this.decision,
    this.resultStepId,
    required this.decidedAtUtc,
    required this.createdAt,
  });

  static SuggestionDecision fromRow(Map<String, Object?> r) => SuggestionDecision(
        id: r['id'] as String,
        tripId: r['trip_id'] as String,
        sourceAnchor: r['source_anchor'] as String,
        decision: r['decision'] as String,
        resultStepId: r['result_step_id'] as String?,
        decidedAtUtc: r['decided_at_utc'] as int,
        createdAt: r['created_at'] as int,
      );

  Map<String, Object?> toRowJson() => {
        'id': id,
        'tripId': tripId,
        'sourceAnchor': sourceAnchor,
        'decision': decision,
        'resultStepId': resultStepId,
        'decidedAtUtc': decidedAtUtc,
        'createdAt': createdAt,
      };

  static SuggestionDecision fromRowJson(Map<String, Object?> j) =>
      SuggestionDecision(
        id: j['id'] as String,
        tripId: j['tripId'] as String,
        sourceAnchor: j['sourceAnchor'] as String,
        decision: j['decision'] as String,
        resultStepId: j['resultStepId'] as String?,
        decidedAtUtc: j['decidedAtUtc'] as int,
        createdAt: j['createdAt'] as int,
      );
}

/// 足迹(step)。placeNameSnapshot 防地点缓存刷新改写旧游记(M4 §3)。
class Step {
  final String id;
  final String tripId;
  final String? title;
  final String? body;
  final int? startUtc;
  final int? endUtc;

  /// known / date_only / unknown。
  final String timeQuality;

  /// 'yyyy-MM-dd',事件发生地当地日期。
  final String localDate;
  final String? timeZone;
  final double? lat;
  final double? lng;
  final String? placeNameSnapshot;
  final String? placeId;

  /// draft / confirmed。
  final String status;

  /// visible / hidden。
  final String visibility;
  final int revision;

  /// 由建议生成时回链 step_suggestion.id。
  final String? suggestionId;
  final int? deletedAt;
  final int createdAt;
  final int updatedAt;

  const Step({
    required this.id,
    required this.tripId,
    this.title,
    this.body,
    this.startUtc,
    this.endUtc,
    required this.timeQuality,
    required this.localDate,
    this.timeZone,
    this.lat,
    this.lng,
    this.placeNameSnapshot,
    this.placeId,
    required this.status,
    this.visibility = StepVisibility.visible,
    required this.revision,
    this.suggestionId,
    this.deletedAt,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get isDeleted => deletedAt != null;
  bool get hasTime => startUtc != null;

  static Step fromRow(Map<String, Object?> r) => Step(
        id: r['id'] as String,
        tripId: r['trip_id'] as String,
        title: r['title'] as String?,
        body: r['body'] as String?,
        startUtc: r['start_utc'] as int?,
        endUtc: r['end_utc'] as int?,
        timeQuality: r['time_quality'] as String,
        localDate: r['local_date'] as String,
        timeZone: r['time_zone'] as String?,
        lat: (r['lat'] as num?)?.toDouble(),
        lng: (r['lng'] as num?)?.toDouble(),
        placeNameSnapshot: r['place_name_snapshot'] as String?,
        placeId: r['place_id'] as String?,
        status: r['status'] as String,
        visibility: r['visibility'] as String,
        revision: r['revision'] as int,
        suggestionId: r['suggestion_id'] as String?,
        deletedAt: r['deleted_at'] as int?,
        createdAt: r['created_at'] as int,
        updatedAt: r['updated_at'] as int,
      );

  Map<String, Object?> toRowJson() => {
        'id': id,
        'tripId': tripId,
        'title': title,
        'body': body,
        'startUtc': startUtc,
        'endUtc': endUtc,
        'timeQuality': timeQuality,
        'localDate': localDate,
        'timeZone': timeZone,
        'lat': lat,
        'lng': lng,
        'placeNameSnapshot': placeNameSnapshot,
        'placeId': placeId,
        'status': status,
        'visibility': visibility,
        'revision': revision,
        'suggestionId': suggestionId,
        'deletedAt': deletedAt,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  static Step fromRowJson(Map<String, Object?> j) => Step(
        id: j['id'] as String,
        tripId: j['tripId'] as String,
        title: j['title'] as String?,
        body: j['body'] as String?,
        startUtc: j['startUtc'] as int?,
        endUtc: j['endUtc'] as int?,
        timeQuality: j['timeQuality'] as String,
        localDate: j['localDate'] as String,
        timeZone: j['timeZone'] as String?,
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
        placeNameSnapshot: j['placeNameSnapshot'] as String?,
        placeId: j['placeId'] as String?,
        status: j['status'] as String,
        visibility: j['visibility'] as String,
        revision: j['revision'] as int,
        suggestionId: j['suggestionId'] as String?,
        deletedAt: j['deletedAt'] as int?,
        createdAt: j['createdAt'] as int,
        updatedAt: j['updatedAt'] as int,
      );
}

/// 足迹来源关联(step_source_link)。
class StepSourceLink {
  final String stepId;
  final String sourceType;
  final String sourceAnchor;
  final String? analysisRunId;
  final String linkState;

  const StepSourceLink({
    required this.stepId,
    required this.sourceType,
    required this.sourceAnchor,
    this.analysisRunId,
    required this.linkState,
  });

  static StepSourceLink fromRow(Map<String, Object?> r) => StepSourceLink(
        stepId: r['step_id'] as String,
        sourceType: r['source_type'] as String,
        sourceAnchor: r['source_anchor'] as String,
        analysisRunId: r['analysis_run_id'] as String?,
        linkState: r['link_state'] as String,
      );
}

/// 足迹媒体关联(step_media)。一张媒体允许被多个足迹引用;
/// 移除一个关联不清除其他引用(M4 §5 / A16)。
class StepMedia {
  final String id;
  final String stepId;
  final String mediaId;
  final int sortOrder;
  final String? caption;
  final bool isCover;

  const StepMedia({
    required this.id,
    required this.stepId,
    required this.mediaId,
    required this.sortOrder,
    this.caption,
    required this.isCover,
  });

  static StepMedia fromRow(Map<String, Object?> r) => StepMedia(
        id: r['id'] as String,
        stepId: r['step_id'] as String,
        mediaId: r['media_id'] as String,
        sortOrder: r['sort_order'] as int,
        caption: r['caption'] as String?,
        isCover: (r['is_cover'] as int) == 1,
      );

  Map<String, Object?> toJsonRow() => {
        'id': id,
        'stepId': stepId,
        'mediaId': mediaId,
        'sortOrder': sortOrder,
        'caption': caption,
        'isCover': isCover ? 1 : 0,
      };

  static StepMedia fromRowJson(Map<String, Object?> j) => StepMedia(
        id: j['id'] as String,
        stepId: j['stepId'] as String,
        mediaId: j['mediaId'] as String,
        sortOrder: j['sortOrder'] as int,
        caption: j['caption'] as String?,
        isCover: (j['isCover'] as int?) == 1,
      );
}

/// 用户标签(tag)。标签是可选扩展,不阻止保存基础足迹(M4 §5)。
class Tag {
  final String id;
  final String name;
  final int createdAt;

  const Tag({required this.id, required this.name, required this.createdAt});

  static Tag fromRow(Map<String, Object?> r) => Tag(
        id: r['id'] as String,
        name: r['name'] as String,
        createdAt: r['created_at'] as int,
      );
}

// ---------------------------------------------------------------------------
// 输入契约
// ---------------------------------------------------------------------------

/// 一条媒体关联的用户提交值(排序/说明/封面,M4 §5)。
class StepMediaInput {
  final String mediaId;
  final int? sortOrder;
  final String? caption;
  final bool isCover;

  const StepMediaInput({
    required this.mediaId,
    this.sortOrder,
    this.caption,
    this.isCover = false,
  });

  Map<String, Object?> toJson() => {
        'mediaId': mediaId,
        'sortOrder': sortOrder,
        'caption': caption,
        'isCover': isCover,
      };

  static StepMediaInput fromJson(Map<String, Object?> j) => StepMediaInput(
        mediaId: j['mediaId'] as String,
        sortOrder: j['sortOrder'] as int?,
        caption: j['caption'] as String?,
        isCover: j['isCover'] == true,
      );
}

/// 足迹内容完整快照(创建与确认建议时提交的「用户提交值」)。
/// 标量内容字段为最终值(null 即空);localDate 缺省时由 startUtc 推定;
/// timeZone 为 null 时沿用草稿/建议值;media/tags 为 null 表示保持现状,
/// 提供列表则整体替换。
class StepContent {
  final String? title;
  final String? body;
  final int? startUtc;
  final int? endUtc;
  final String timeQuality;
  final String? localDate;
  final String? timeZone;
  final double? lat;
  final double? lng;
  final String? placeName;
  final String? placeId;

  /// photo / video 之外无约束;null = 保持既有关联。
  final List<StepMediaInput>? media;

  /// 标签名列表;null = 保持既有标签。
  final List<String>? tags;

  /// 创建状态:draft / confirmed。
  final String status;

  const StepContent({
    this.title,
    this.body,
    this.startUtc,
    this.endUtc,
    this.timeQuality = TimeQuality.known,
    this.localDate,
    this.timeZone,
    this.lat,
    this.lng,
    this.placeName,
    this.placeId,
    this.media,
    this.tags,
    this.status = StepStatus.draft,
  });

  Map<String, Object?> toJson() => {
        'title': title,
        'body': body,
        'startUtc': startUtc,
        'endUtc': endUtc,
        'timeQuality': timeQuality,
        'localDate': localDate,
        'timeZone': timeZone,
        'lat': lat,
        'lng': lng,
        'placeName': placeName,
        'placeId': placeId,
        'media': [for (final m in media ?? const <StepMediaInput>[]) m.toJson()],
        'tags': tags,
        'status': status,
      };

  static StepContent fromJson(Map<String, Object?> j) => StepContent(
        title: j['title'] as String?,
        body: j['body'] as String?,
        startUtc: j['startUtc'] as int?,
        endUtc: j['endUtc'] as int?,
        timeQuality: j['timeQuality'] as String? ?? TimeQuality.known,
        localDate: j['localDate'] as String?,
        timeZone: j['timeZone'] as String?,
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
        placeName: j['placeName'] as String?,
        placeId: j['placeId'] as String?,
        media: [
          for (final m in (j['media'] as List? ?? const []))
            StepMediaInput.fromJson((m as Map).cast<String, Object?>()),
        ],
        tags: [for (final t in (j['tags'] as List? ?? const [])) t as String],
        status: j['status'] as String? ?? StepStatus.draft,
      );
}

/// 足迹局部修改(null = 不修改;nullFields 列出要清空为 NULL 的字段名,
/// 取值:title/body/startUtc/endUtc/lat/lng/placeName/placeId/timeZone/
/// localDate)。timeQuality 改为 date_only/unknown 时自动清空起止时间。
class StepPatch {
  static const knownNullFields = {
    'title', 'body', 'startUtc', 'endUtc', 'lat', 'lng',
    'placeName', 'placeId', 'timeZone', 'localDate',
  };

  final String? title;
  final String? body;
  final int? startUtc;
  final int? endUtc;
  final String? timeQuality;
  final String? localDate;
  final String? timeZone;
  final double? lat;
  final double? lng;
  final String? placeName;
  final String? placeId;
  final Set<String> nullFields;

  const StepPatch({
    this.title,
    this.body,
    this.startUtc,
    this.endUtc,
    this.timeQuality,
    this.localDate,
    this.timeZone,
    this.lat,
    this.lng,
    this.placeName,
    this.placeId,
    this.nullFields = const {},
  });

  bool clears(String f) => nullFields.contains(f);

  Map<String, Object?> toJson() {
    final nf = nullFields.toList()..sort();
    return {
      'title': title,
      'body': body,
      'startUtc': startUtc,
      'endUtc': endUtc,
      'timeQuality': timeQuality,
      'localDate': localDate,
      'timeZone': timeZone,
      'lat': lat,
      'lng': lng,
      'placeName': placeName,
      'placeId': placeId,
      'nullFields': nf,
    };
  }
}

// ---------------------------------------------------------------------------
// 查询与流程结果
// ---------------------------------------------------------------------------

/// JournalQuery.getStep 的结果:内容 + 媒体 + 来源关联 + 标签 + revision。
class StepDetail {
  final Step step;
  final List<StepMedia> media;
  final List<StepSourceLink> links;
  final List<Tag> tags;

  const StepDetail({
    required this.step,
    required this.media,
    required this.links,
    required this.tags,
  });
}

/// 时间线条目:按 local_date 分组、start_utc 排序;
/// hasTime=false 的足迹进入当天「时间未定」分组(M4 §4)。
class TimelineItem {
  final Step step;
  final int mediaCount;
  final String? coverMediaId;

  const TimelineItem({
    required this.step,
    required this.mediaCount,
    this.coverMediaId,
  });

  bool get hasTime => step.startUtc != null;
}

/// SuggestionsQuery.listPending 的条目:建议 + 复用中的编辑草稿 + 最近决定。
class SuggestionDetail {
  final StepSuggestion suggestion;
  final Step? draftStep;
  final SuggestionDecision? lastDecision;

  const SuggestionDetail({
    required this.suggestion,
    this.draftStep,
    this.lastDecision,
  });
}

/// 整理队列条目(只读聚合投影,不另建业务状态,M4 §4)。
/// 三类来源:suggestion(M4 待处理建议)、media_match(M3 无决定且
/// 候选被拒/低置信的媒体)、track_issue(M2 当前版本未解决异常)。
class ReviewQueueItem {
  final String id;

  /// suggestion / media_match / track_issue。
  final String type;

  /// 原因摘要(人可读)。
  final String reason;

  /// 来源细节(stayDurationMs、mediaId、issue kind 等)。
  final Map<String, Object?> payload;

  /// 可执行命令提示(UI 据此路由到所属模块的处理入口)。
  final List<String> allowedActions;
  final int createdAt;

  const ReviewQueueItem({
    required this.id,
    required this.type,
    required this.reason,
    this.payload = const {},
    required this.allowedActions,
    required this.createdAt,
  });
}

/// Organizer.confirmSuggestion 的结果。
/// changed=true 表示建议在编辑期间被重算改变(source_revision 不符),
/// 此时 step 为 null,携带新旧值摘要;草稿未消耗,允许改走独立足迹保存。
class StepConfirmation {
  final Step? step;
  final List<StepMedia> media;
  final bool changed;

  /// 建议此前已确认:幂等返回原 Step,未产生新写入。
  final bool alreadyConfirmed;
  final int sourceRevision;

  /// 编辑时的期望值摘要(来源快照);无历史时为 null。
  final Map<String, Object?>? previousSuggested;

  /// 当前建议值摘要。
  final Map<String, Object?>? latestSuggested;

  const StepConfirmation({
    this.step,
    this.media = const [],
    this.changed = false,
    this.alreadyConfirmed = false,
    required this.sourceRevision,
    this.previousSuggested,
    this.latestSuggested,
  });

  Map<String, Object?> toJson() => {
        'step': step?.toRowJson(),
        'media': [for (final m in media) m.toJsonRow()],
        'changed': changed,
        'alreadyConfirmed': alreadyConfirmed,
        'sourceRevision': sourceRevision,
        'previousSuggested': previousSuggested,
        'latestSuggested': latestSuggested,
      };

  static StepConfirmation fromJson(Map<String, Object?> j) => StepConfirmation(
        step: j['step'] == null
            ? null
            : Step.fromRowJson(
                (j['step'] as Map).cast<String, Object?>()),
        media: [
          for (final m in (j['media'] as List? ?? const []))
            StepMedia.fromRowJson((m as Map).cast<String, Object?>()),
        ],
        changed: j['changed'] == true,
        alreadyConfirmed: j['alreadyConfirmed'] == true,
        sourceRevision: j['sourceRevision'] as int? ?? 0,
        previousSuggested:
            (j['previousSuggested'] as Map?)?.cast<String, Object?>(),
        latestSuggested:
            (j['latestSuggested'] as Map?)?.cast<String, Object?>(),
      );
}
