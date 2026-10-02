library;

import 'dart:convert';

import 'db_util.dart';

class Coordinate {
  final double lat;
  final double lng;
  const Coordinate(this.lat, this.lng);
  Map<String, Object?> toJson() => {'lat': lat, 'lng': lng};
  factory Coordinate.fromJson(Map<String, Object?> j) =>
      Coordinate((j['lat'] as num).toDouble(), (j['lng'] as num).toDouble());
}

class GeoBounds {
  final double south;
  final double west;
  final double north;
  final double east;
  const GeoBounds(
      {required this.south,
      required this.west,
      required this.north,
      required this.east});
  bool contains(Coordinate c) =>
      c.lat >= south && c.lat <= north && c.lng >= west && c.lng <= east;
  Map<String, Object?> toJson() =>
      {'south': south, 'west': west, 'north': north, 'east': east};
}

class DateRange {
  final int? startUtc;
  final int? endUtc;
  const DateRange({this.startUtc, this.endUtc});
  bool overlaps(int? start, int? end) {
    final s = start ?? end;
    final e = end ?? start;
    if (s == null || e == null) return true;
    return (startUtc == null || e >= startUtc!) &&
        (endUtc == null || s <= endUtc!);
  }

  Map<String, Object?> toJson() => {'startUtc': startUtc, 'endUtc': endUtc};
}

enum PlaceNetworkPolicy { cacheOnly, online }

enum PlaceSource { online, manual, cache }

class Place {
  final String id;
  final Coordinate coordinate;
  final String displayName;
  final PlaceSource source;
  final String? vendorPlaceId;
  final bool isManual;
  final int revision;
  final int createdAt;
  final int updatedAt;
  const Place(
      {required this.id,
      required this.coordinate,
      required this.displayName,
      required this.source,
      required this.vendorPlaceId,
      required this.isManual,
      required this.revision,
      required this.createdAt,
      required this.updatedAt});
  factory Place.fromRow(Map<String, Object?> r) => Place(
      id: r['id'] as String,
      coordinate: Coordinate(dbDouble(r['lat'])!, dbDouble(r['lng'])!),
      displayName: r['display_name'] as String,
      source: PlaceSource.values.byName(r['source'] as String),
      vendorPlaceId: dbText(r['vendor_place_id']),
      isManual: dbInt(r['is_manual']) == 1,
      revision: dbInt(r['revision'])!,
      createdAt: dbInt(r['created_at'])!,
      updatedAt: dbInt(r['updated_at'])!);
  Map<String, Object?> toJson() => {
        'id': id,
        'lat': coordinate.lat,
        'lng': coordinate.lng,
        'displayName': displayName,
        'source': source.name,
        'vendorPlaceId': vendorPlaceId,
        'isManual': isManual,
        'revision': revision,
        'createdAt': createdAt,
        'updatedAt': updatedAt
      };
}

class CustomPlaceInput {
  final Coordinate coordinate;
  final String displayName;
  const CustomPlaceInput({required this.coordinate, required this.displayName});
}

class PlaceCandidate {
  final Coordinate coordinate;
  final String displayName;
  final String? vendorPlaceId;
  final String source;
  const PlaceCandidate(
      {required this.coordinate,
      required this.displayName,
      this.vendorPlaceId,
      this.source = 'online'});
  Map<String, Object?> toJson() => {
        'coordinate': coordinate.toJson(),
        'displayName': displayName,
        'vendorPlaceId': vendorPlaceId,
        'source': source
      };
  factory PlaceCandidate.fromJson(Map<String, Object?> j) => PlaceCandidate(
      coordinate:
          Coordinate.fromJson((j['coordinate'] as Map).cast<String, Object?>()),
      displayName: j['displayName'] as String,
      vendorPlaceId: j['vendorPlaceId'] as String?,
      source: j['source'] as String? ?? 'cache');
}

class PlaceSearchResult {
  final List<PlaceCandidate> items;
  final bool fromCache;
  final bool stale;
  const PlaceSearchResult(this.items,
      {required this.fromCache, this.stale = false});
}

class PlaceResolution {
  final PlaceCandidate? candidate;
  final bool fromCache;
  final bool unavailable;
  const PlaceResolution(
      {this.candidate, this.fromCache = false, this.unavailable = false});
}

enum MapFeatureKind { step, suggestion, issue, stay, livePoint }

class MapMarker {
  final String featureId;
  final MapFeatureKind kind;
  final String entityId;
  final Coordinate coordinate;
  final String? label;
  final int? atUtc;
  const MapMarker(
      {required this.featureId,
      required this.kind,
      required this.entityId,
      required this.coordinate,
      this.label,
      this.atUtc});
}

class MapRoute {
  final String featureId;
  final String segmentId;
  final List<Coordinate> points;
  final bool estimated;
  final String mode;
  final double distanceMeters;
  const MapRoute(
      {required this.featureId,
      required this.segmentId,
      required this.points,
      required this.estimated,
      required this.mode,
      required this.distanceMeters});
}

class MapGap {
  final String featureId;
  final String gapId;
  final int startUtc;
  final int? endUtc;
  final String reason;
  const MapGap(
      {required this.featureId,
      required this.gapId,
      required this.startUtc,
      required this.endUtc,
      required this.reason});
}

class MapScene {
  final String tripId;
  final String revision;
  final List<MapRoute> routes;
  final List<MapGap> gaps;
  final List<MapMarker> markers;
  final String baseMapState;
  final bool updating;

  /// 已入库原始定位点数量(含尚未被分析产出 segment/stay 的点)。
  /// UI 空态据此区分"等待首个定位点"与"路线生成中",而不是只看 routes/markers。
  final int rawPointCount;

  const MapScene(
      {required this.tripId,
      required this.revision,
      required this.routes,
      required this.gaps,
      required this.markers,
      required this.baseMapState,
      required this.updating,
      this.rawPointCount = 0});
}

class MapFocus {
  final String featureId;
  final Coordinate coordinate;
  final String stepId;
  const MapFocus(this.featureId, this.coordinate, this.stepId);
}

class SelectionTarget {
  final String featureId;
  final MapFeatureKind kind;
  final String entityId;
  const SelectionTarget(this.featureId, this.kind, this.entityId);
}

class TripStatistics {
  final String tripId;
  final double observedDistanceMeters;
  final double estimatedDistanceMeters;
  final int travelDays;
  final int recordingDurationMs;
  final int movingDurationMs;
  final int stayDurationMs;
  final int unknownDurationMs;
  final int visibleConfirmedSteps;
  final int hiddenSteps;
  final int draftSteps;
  final int uniqueMedia;
  final int incompleteMedia;
  final String revision;
  const TripStatistics(
      {required this.tripId,
      required this.observedDistanceMeters,
      required this.estimatedDistanceMeters,
      required this.travelDays,
      required this.recordingDurationMs,
      required this.movingDurationMs,
      required this.stayDurationMs,
      required this.unknownDurationMs,
      required this.visibleConfirmedSteps,
      required this.hiddenSteps,
      required this.draftSteps,
      required this.uniqueMedia,
      required this.incompleteMedia,
      required this.revision});
}

class RecapOptions {
  final String template;
  final bool includeHiddenSteps;
  final bool includeEstimatedRoutes;
  final bool includeMedia;
  const RecapOptions(
      {this.template = 'basic',
      this.includeHiddenSteps = false,
      this.includeEstimatedRoutes = false,
      this.includeMedia = true});
  Map<String, Object?> toJson() => {
        'template': template,
        'includeHiddenSteps': includeHiddenSteps,
        'includeEstimatedRoutes': includeEstimatedRoutes,
        'includeMedia': includeMedia
      };
  factory RecapOptions.fromJson(Map<String, Object?> j) => RecapOptions(
      template: j['template'] as String? ?? 'basic',
      includeHiddenSteps: j['includeHiddenSteps'] as bool? ?? false,
      includeEstimatedRoutes: j['includeEstimatedRoutes'] as bool? ?? false,
      includeMedia: j['includeMedia'] as bool? ?? true);
}

class RecapDefinition {
  final String id;
  final String tripId;
  final String? title;
  final RecapOptions options;
  final List<String> stepOrder;
  final int revision;
  final int createdAt;
  final int updatedAt;
  const RecapDefinition(
      {required this.id,
      required this.tripId,
      required this.title,
      required this.options,
      required this.stepOrder,
      required this.revision,
      required this.createdAt,
      required this.updatedAt});
  factory RecapDefinition.fromRow(Map<String, Object?> r) => RecapDefinition(
      id: r['id'] as String,
      tripId: r['trip_id'] as String,
      title: dbText(r['title']),
      options: RecapOptions.fromJson(jsonMap(r['options'] as String)),
      stepOrder: [
        for (final v in jsonList(dbText(r['step_order']))) v as String
      ],
      revision: dbInt(r['revision'])!,
      createdAt: dbInt(r['created_at'])!,
      updatedAt: dbInt(r['updated_at'])!);
  Map<String, Object?> toJson() => {
        'id': id,
        'tripId': tripId,
        'title': title,
        'options': options.toJson(),
        'stepOrder': stepOrder,
        'revision': revision,
        'createdAt': createdAt,
        'updatedAt': updatedAt
      };
}

class RecapPatch {
  final String? title;
  final RecapOptions? options;
  final List<String>? stepOrder;
  const RecapPatch({this.title, this.options, this.stepOrder});
}

class PrivacyCircle {
  final Coordinate center;
  final double radiusMeters;
  const PrivacyCircle(this.center, this.radiusMeters);
  Map<String, Object?> toJson() =>
      {'center': center.toJson(), 'radiusMeters': radiusMeters};
  factory PrivacyCircle.fromJson(Map<String, Object?> j) => PrivacyCircle(
      Coordinate.fromJson((j['center'] as Map).cast<String, Object?>()),
      (j['radiusMeters'] as num).toDouble());
}

class ExportPrivacyPolicy {
  final List<PrivacyCircle> hiddenZones;
  final bool hidePlaceNames;
  final bool stripMediaMetadata;
  const ExportPrivacyPolicy(
      {this.hiddenZones = const [],
      this.hidePlaceNames = false,
      this.stripMediaMetadata = true});
  Map<String, Object?> toJson() => {
        'hiddenZones': [for (final z in hiddenZones) z.toJson()],
        'hidePlaceNames': hidePlaceNames,
        'stripMediaMetadata': stripMediaMetadata
      };
  factory ExportPrivacyPolicy.fromJson(Map<String, Object?> j) =>
      ExportPrivacyPolicy(
          hiddenZones: [
            for (final z in (j['hiddenZones'] as List? ?? const []))
              PrivacyCircle.fromJson((z as Map).cast<String, Object?>())
          ],
          hidePlaceNames: j['hidePlaceNames'] as bool? ?? false,
          stripMediaMetadata: j['stripMediaMetadata'] as bool? ?? true);
}

enum ExportFormat { longImageSvg, gpx }

class TrackExportScope {
  final DateRange? dateRange;
  final bool includeEstimated;
  const TrackExportScope({this.dateRange, this.includeEstimated = false});
  Map<String, Object?> toJson() =>
      {'dateRange': dateRange?.toJson(), 'includeEstimated': includeEstimated};
}

/// 预览时冻结的足迹文本快照:生成期不再读实时 step,避免预览与生成之间
/// 的编辑被混进成品却沿用旧内容版本号(M5 文档 §75)。
class ExportStepSnapshot {
  final String stepId;
  final String? title;
  final String? body;
  final String? place;

  const ExportStepSnapshot({
    required this.stepId,
    this.title,
    this.body,
    this.place,
  });
  Map<String, Object?> toJson() => {
        'stepId': stepId,
        if (title != null) 'title': title,
        if (body != null) 'body': body,
        if (place != null) 'place': place,
      };
  factory ExportStepSnapshot.fromJson(Map<String, Object?> j) =>
      ExportStepSnapshot(
        stepId: j['stepId'] as String,
        title: j['title'] as String?,
        body: j['body'] as String?,
        place: j['place'] as String?,
      );
}

class ExportPreview {
  final String previewId;
  final String tripId;
  final String? recapId;
  final ExportFormat format;
  final String contentRevision;
  final List<String> stepIds;
  final List<ExportStepSnapshot> steps;
  final List<List<Coordinate>> routeParts;
  final List<String> missingMediaIds;
  final ExportPrivacyPolicy privacy;
  final String title;
  const ExportPreview(
      {required this.previewId,
      required this.tripId,
      required this.recapId,
      required this.format,
      required this.contentRevision,
      required this.stepIds,
      this.steps = const [],
      required this.routeParts,
      required this.missingMediaIds,
      required this.privacy,
      required this.title});
  Map<String, Object?> toJson() => {
        'previewId': previewId,
        'tripId': tripId,
        'recapId': recapId,
        'format': format.name,
        'contentRevision': contentRevision,
        'stepIds': stepIds,
        'steps': [for (final s in steps) s.toJson()],
        'routeParts': [
          for (final part in routeParts) [for (final p in part) p.toJson()]
        ],
        'missingMediaIds': missingMediaIds,
        'privacy': privacy.toJson(),
        'title': title
      };
  factory ExportPreview.fromJson(Map<String, Object?> j) => ExportPreview(
      previewId: j['previewId'] as String,
      tripId: j['tripId'] as String,
      recapId: j['recapId'] as String?,
      format: ExportFormat.values.byName(j['format'] as String),
      contentRevision: j['contentRevision'] as String,
      stepIds: [for (final v in j['stepIds'] as List) v as String],
      steps: [
        for (final s in (j['steps'] as List? ?? const []))
          ExportStepSnapshot.fromJson((s as Map).cast<String, Object?>())
      ],
      routeParts: [
        for (final part in j['routeParts'] as List)
          [
            for (final p in part as List)
              Coordinate.fromJson((p as Map).cast<String, Object?>())
          ]
      ],
      missingMediaIds: [
        for (final v in j['missingMediaIds'] as List) v as String
      ],
      privacy: ExportPrivacyPolicy.fromJson(
          (j['privacy'] as Map).cast<String, Object?>()),
      title: j['title'] as String);
  String encode() => jsonEncode(toJson());
}

class ExportProgress {
  final String previewId;
  final String state;
  final String? fileName;
  final String? error;
  const ExportProgress(
      {required this.previewId,
      required this.state,
      this.fileName,
      this.error});
}
