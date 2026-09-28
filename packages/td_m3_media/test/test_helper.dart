/// M3 测试装配:上游表(M1/M2 契约 DDL)+ 可控假相册适配器 + 临时文件根。
library;

import 'dart:convert';
import 'dart:io';

import 'package:td_core/td_core.dart';
import 'package:td_m3_media/td_m3_media.dart';

const int minute = 60 * 1000;
final int day = DateTime.utc(2024, 9, 21).millisecondsSinceEpoch;

/// 纬度 1 度 ≈ 111195 米(测试用线性换算)。
double degForM(num m) => m / 111195.0;

/// SCHEMA.md 中 M1/M2 与 M3 相关的表(测试直接建表,模拟上游写入)。
const List<String> upstreamDdl = [
  '''
CREATE TABLE trip (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  phase TEXT NOT NULL,
  planned_start_utc INTEGER,
  planned_end_utc INTEGER,
  actual_start_utc INTEGER,
  actual_end_utc INTEGER,
  fallback_time_zone TEXT,
  cover_media_id TEXT,
  notes TEXT,
  revision INTEGER NOT NULL DEFAULT 1,
  deleted_at INTEGER,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''',
  '''
CREATE TABLE recording_session (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  state TEXT NOT NULL,
  desired_state TEXT NOT NULL,
  native_session_token TEXT,
  operation_id TEXT NOT NULL,
  mode TEXT,
  started_at_utc INTEGER,
  stopped_at_utc INTEGER,
  last_persisted_seq INTEGER,
  blocked_reason TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''',
  '''
CREATE TABLE raw_track_point (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  ingest_seq INTEGER NOT NULL,
  captured_at_utc INTEGER NOT NULL,
  received_at_utc INTEGER NOT NULL,
  source_lat REAL,
  source_lng REAL,
  source_crs TEXT,
  lat REAL,
  lng REAL,
  normalization_version TEXT,
  accuracy REAL,
  speed REAL,
  altitude REAL,
  provider TEXT,
  source_key TEXT,
  created_at INTEGER NOT NULL
)''',
  '''
CREATE TABLE recording_gap (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  start_utc INTEGER NOT NULL,
  end_utc INTEGER,
  reason TEXT NOT NULL,
  confirmed_by_user INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''',
  '''
CREATE TABLE analysis_run (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  input_high_watermark INTEGER NOT NULL,
  track_revision INTEGER NOT NULL,
  correction_revision INTEGER NOT NULL,
  algorithm_version TEXT NOT NULL,
  config_hash TEXT NOT NULL,
  range_start_utc INTEGER,
  range_end_utc INTEGER,
  state TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''',
  '''
CREATE TABLE current_analysis (
  trip_id TEXT PRIMARY KEY,
  run_id TEXT NOT NULL,
  published_at_utc INTEGER NOT NULL
)''',
  '''
CREATE TABLE stay (
  id TEXT PRIMARY KEY,
  analysis_run_id TEXT NOT NULL,
  trip_id TEXT NOT NULL,
  source_anchor TEXT NOT NULL,
  arrival_utc INTEGER NOT NULL,
  departure_utc INTEGER,
  center_lat REAL NOT NULL,
  center_lng REAL NOT NULL,
  radius REAL,
  confidence REAL,
  is_open INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
)''',
  '''
CREATE TABLE segment (
  id TEXT PRIMARY KEY,
  analysis_run_id TEXT NOT NULL,
  trip_id TEXT NOT NULL,
  source_anchor TEXT NOT NULL,
  start_utc INTEGER NOT NULL,
  end_utc INTEGER NOT NULL,
  from_stay_id TEXT,
  to_stay_id TEXT,
  geometry TEXT,
  distance REAL,
  mode TEXT NOT NULL,
  mode_source TEXT NOT NULL,
  confidence REAL,
  is_estimated INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
)''',
];

/// 可控假相册。
class FakePhotos implements PhotoSourceAdapter {
  MediaCapabilities capabilities = const MediaCapabilities(
      scope: AlbumScope.all, canReadLocation: true, canReselect: true);

  /// 系统选择器选中的资产(scope=selected 时可见)。
  final selectedIds = <String>{};

  final assets = <String, PhotoAssetMeta>{};
  final localBytes = <String, List<int>>{};
  final cloudBytes = <String, List<int>>{};

  /// readLocal 抛错时 SourceUnavailable.details['reason']。
  final localFailReasons = <String, String>{};
  bool cloudFails = false;
  int cloudFetchCount = 0;

  void addAsset(
    String assetId, {
    int? capturedAtUtc,
    double? lat,
    double? lng,
    MediaAvailability availability = MediaAvailability.localAccessible,
    bool timeAmbiguous = false,
    MediaType type = MediaType.photo,
    String fileExt = 'jpg',
  }) {
    assets[assetId] = PhotoAssetMeta(
      assetId: assetId,
      sourceRef: 'content://media/$assetId',
      capturedAtUtc: capturedAtUtc,
      lat: lat,
      lng: lng,
      availability: availability,
      timeAmbiguous: timeAmbiguous,
      timeZoneKnown: true,
      type: type,
      fileExt: fileExt,
    );
    localBytes[assetId] = utf8.encode('local-bytes-of-$assetId');
    cloudBytes[assetId] = utf8.encode('cloud-bytes-of-$assetId');
  }

  @override
  MediaCapabilities getCapabilities() => capabilities;

  @override
  List<PhotoAssetMeta> listAssets(PhotoListQuery query) {
    if (capabilities.scope == AlbumScope.none) return const [];
    return [
      for (final m in assets.values)
        // range 是枚举提示，平台实现允许返回更宽集合；业务层必须复核。
        if (_visible(m)) m,
    ];
  }

  bool _visible(PhotoAssetMeta m) =>
      capabilities.scope != AlbumScope.selected ||
      selectedIds.contains(m.assetId);

  @override
  List<PhotoAssetMeta> assetsByIds(Iterable<String> assetIds) => [
        for (final id in assetIds)
          if (assets[id] != null) assets[id]!
      ];

  @override
  List<int> readLocal(PhotoAssetMeta asset) {
    final reason = localFailReasons[asset.assetId];
    if (reason != null) {
      throw SourceUnavailable('本地读取失败', {'reason': reason});
    }
    final bytes = localBytes[asset.assetId];
    if (bytes == null) {
      throw const SourceUnavailable('本地读取失败', {'reason': 'missing'});
    }
    return bytes;
  }

  @override
  List<int> fetchCloud(PhotoAssetMeta asset) {
    cloudFetchCount++;
    if (cloudFails) {
      throw const NetworkUnavailable('云端获取失败(模拟无网络)');
    }
    return cloudBytes[asset.assetId] ?? utf8.encode('cloud-$asset');
  }
}

class Harness {
  final AppDatabase adb = AppDatabase.memory();
  late final EventBus bus;
  final FakePhotos photos = FakePhotos();
  final events = <AppEvent>[];
  late final Directory tempRoot;
  late final M3MediaModule m3;
  var nowMs = day + 8 * 60 * minute;
  int seq = 0;

  Harness({MatchConfig? matchConfig, bool cloudFetchAllowed = false}) {
    for (final ddl in upstreamDdl) {
      adb.db.execute(ddl);
    }
    bus = EventBus(clock: () => nowMs);
    tempRoot = Directory.systemTemp.createTempSync('td_m3_test_');
    m3 = M3MediaModule(
      adb: adb,
      bus: bus,
      adapter: photos,
      filesRootDir: tempRoot.path,
      clock: () => nowMs,
      cloudFetchAllowed: cloudFetchAllowed,
      matchConfig: matchConfig,
    );
    m3.migrate();
    bus.subscribe(events.add);
  }

  void dispose() {
    adb.close();
    tempRoot.deleteSync(recursive: true);
  }

  CommandContext ctx({int? expectedRevision}) => CommandContext(
      requestId: newRequestId(), expectedRevision: expectedRevision);

  String newTrip(String title,
      {int? startUtc, int? endUtc, bool deleted = false}) {
    final id = newId('trip');
    adb.db.execute('''
      INSERT INTO trip (id, title, phase, actual_start_utc, actual_end_utc,
                        revision, deleted_at, created_at, updated_at)
      VALUES (?, ?, 'active', ?, ?, 1, ?, ?, ?)
    ''', [
      id,
      title,
      startUtc ?? day + 9 * 60 * minute,
      endUtc ?? day + 18 * 60 * minute,
      deleted ? nowMs : null,
      nowMs,
      nowMs,
    ]);
    return id;
  }

  String newSession(String tripId) {
    final id = newId('sess');
    adb.db.execute('''
      INSERT INTO recording_session (id, trip_id, state, desired_state, operation_id,
                                     created_at, updated_at)
      VALUES (?, ?, 'stopped', 'stopped', ?, ?, ?)
    ''', [id, tripId, newId('op'), nowMs, nowMs]);
    return id;
  }

  String pt(String tripId, String sessionId, int capturedAt,
      {double lat = 30.0, double lng = 120.0}) {
    final id = newId('pt');
    adb.db.execute('''
      INSERT INTO raw_track_point (id, trip_id, session_id, ingest_seq,
          captured_at_utc, received_at_utc, lat, lng, created_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
    ''', [id, tripId, sessionId, ++seq, capturedAt, nowMs, lat, lng, nowMs]);
    return id;
  }

  void gap(String tripId, String sessionId, int startUtc, int? endUtc) {
    adb.db.execute('''
      INSERT INTO recording_gap (id, trip_id, session_id, start_utc, end_utc,
                                 reason, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, 'user_pause', ?, ?)
    ''', [newId('gap'), tripId, sessionId, startUtc, endUtc, nowMs, nowMs]);
  }

  /// 建一个"当前分析版本"并挂一个停留,返回 (runId, stayId)。
  (String, String) analysisWithStay(
    String tripId, {
    required int arrivalUtc,
    required int departureUtc,
    double lat = 30.0,
    double lng = 120.0,
  }) {
    final runId = newId('run');
    adb.db.execute('''
      INSERT INTO analysis_run (id, trip_id, input_high_watermark, track_revision,
          correction_revision, algorithm_version, config_hash, state, created_at, updated_at)
      VALUES (?, ?, 999, 1, 0, 'test', 'test', 'ready', ?, ?)
    ''', [runId, tripId, nowMs, nowMs]);
    adb.db.execute('''
      INSERT INTO current_analysis (trip_id, run_id, published_at_utc)
      VALUES (?, ?, ?)
      ON CONFLICT(trip_id) DO UPDATE SET run_id = excluded.run_id
    ''', [tripId, runId, nowMs]);
    final stayId = newId('stay');
    adb.db.execute('''
      INSERT INTO stay (id, analysis_run_id, trip_id, source_anchor, arrival_utc,
          departure_utc, center_lat, center_lng, radius, confidence, is_open, created_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, 100, 0.9, 0, ?)
    ''', [
      stayId,
      runId,
      tripId,
      '{"sessionId":"s","startUtc":$arrivalUtc,"endUtc":$departureUtc}',
      arrivalUtc,
      departureUtc,
      lat,
      lng,
      nowMs,
    ]);
    return (runId, stayId);
  }

  String insertAssetRow(
    String tripId,
    int? capturedAt, {
    double? lat,
    double? lng,
    String timeStatus = 'known',
    MediaAvailability availability = MediaAvailability.localAccessible,
  }) {
    final id = newId('mas');
    adb.db.execute('''
      INSERT INTO media_asset (id, trip_id, platform_asset_id, source_kind, source_ref,
          original_time_utc, time_status, normalized_time_utc, original_lat, original_lng,
          type, availability, created_at, updated_at)
      VALUES (?, ?, ?, 'system_album', ?, ?, ?, NULL, ?, ?, 'photo', ?, ?, ?)
    ''', [
      id,
      tripId,
      'plat_$id',
      'content://$id',
      capturedAt,
      timeStatus,
      lat,
      lng,
      availability.name,
      nowMs,
      nowMs,
    ]);
    return id;
  }

  /// 执行全部待处理任务并返回执行数。
  int drainJobs() {
    var n = 0;
    while (m3.runOnePendingJob()) {
      n++;
    }
    return n;
  }
}
