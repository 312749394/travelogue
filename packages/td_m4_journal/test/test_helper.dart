/// M4 测试装配:按 SCHEMA.md 契约 DDL 直接建上游(M1/M2/M3)的表并
/// 插入可控数据(模拟上游写入方;M4 只读这些表),再组装 M4JournalModule。
/// 可变时钟 + 固定 +8 偏移的当地日期推定,保证日期分组可精确断言。
library;

import 'dart:convert';

import 'package:td_core/td_core.dart';
import 'package:td_m4_journal/td_m4_journal.dart';

/// SCHEMA.md 契约 DDL:M1 trip(M4 只读)。
const List<String> m1ContractDdl = [
  '''
CREATE TABLE trip (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  phase TEXT NOT NULL,              -- draft / active / finished
  planned_start_utc INTEGER,
  planned_end_utc INTEGER,
  actual_start_utc INTEGER,
  actual_end_utc INTEGER,
  fallback_time_zone TEXT,          -- IANA 名称或 NULL
  cover_media_id TEXT,
  notes TEXT,
  revision INTEGER NOT NULL DEFAULT 1,
  deleted_at INTEGER,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);''',
];

/// SCHEMA.md 契约 DDL:M2 analysis_run / current_analysis / stay / track_issue。
const List<String> m2ContractDdl = [
  '''
CREATE TABLE analysis_run (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  input_high_watermark INTEGER NOT NULL,  -- 本轮处理到的最大 ingest_seq
  track_revision INTEGER NOT NULL,        -- 计算开始时的输入版本快照
  correction_revision INTEGER NOT NULL,
  algorithm_version TEXT NOT NULL,
  config_hash TEXT NOT NULL,
  range_start_utc INTEGER,
  range_end_utc INTEGER,
  state TEXT NOT NULL,                    -- computing / ready / failed / superseded
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);''',
  'CREATE INDEX idx_run_trip ON analysis_run (trip_id, created_at);',
  '''
CREATE TABLE current_analysis (
  trip_id TEXT PRIMARY KEY,
  run_id TEXT NOT NULL,
  published_at_utc INTEGER NOT NULL
);''',
  '''
CREATE TABLE stay (
  id TEXT PRIMARY KEY,
  analysis_run_id TEXT NOT NULL,
  trip_id TEXT NOT NULL,
  source_anchor TEXT NOT NULL,      -- JSON: {sessionId, startUtc, endUtc} 等来源证据
  arrival_utc INTEGER NOT NULL,
  departure_utc INTEGER,            -- NULL = 开放停留
  center_lat REAL NOT NULL,
  center_lng REAL NOT NULL,
  radius REAL,
  confidence REAL,
  is_open INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);''',
  'CREATE INDEX idx_stay_run ON stay (analysis_run_id);',
  '''
CREATE TABLE track_issue (
  id TEXT PRIMARY KEY,
  analysis_run_id TEXT NOT NULL,
  trip_id TEXT NOT NULL,
  range_start_utc INTEGER,
  range_end_utc INTEGER,
  kind TEXT NOT NULL,               -- duplicate / teleport / low_accuracy / gap_suspect
  evidence TEXT,                    -- JSON
  resolution_state TEXT NOT NULL,   -- open / ignored / resolved
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);''',
];

/// SCHEMA.md 契约 DDL:M3 media_asset / match_candidate / match_decision。
const List<String> m3ContractDdl = [
  '''
CREATE TABLE media_asset (
  id TEXT PRIMARY KEY,
  trip_id TEXT,
  platform_asset_id TEXT,
  source_kind TEXT NOT NULL,        -- system_album / manual_pick / import
  source_ref TEXT NOT NULL,
  original_time_utc INTEGER,
  time_status TEXT NOT NULL,        -- known / unknown / ambiguous
  normalized_time_utc INTEGER,      -- 应用相机偏移等解释后的时间
  time_zone TEXT,
  original_lat REAL,
  original_lng REAL,
  type TEXT NOT NULL,               -- photo / video
  size INTEGER,
  thumbnail_rel_path TEXT,
  content_hash TEXT,
  availability TEXT NOT NULL,       -- localAccessible / cloudOnly / permissionLost / missing / unsupported
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);''',
  'CREATE INDEX idx_asset_trip ON media_asset (trip_id, normalized_time_utc);',
  '''
CREATE TABLE match_candidate (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  media_id TEXT NOT NULL,
  analysis_run_id TEXT,
  anchor_kind TEXT,                 -- stay / point / manual
  anchor_id TEXT,                   -- stay.id 或原始点 id
  method TEXT,                      -- exif_and_track / time_only / user
  time_delta_ms INTEGER,
  distance REAL,
  confidence REAL,
  evidence TEXT,                    -- JSON
  reject_reason TEXT,               -- 拒绝原因;可匹配为 NULL
  created_at INTEGER NOT NULL
);''',
  'CREATE INDEX idx_candidate_media ON match_candidate (media_id);',
  '''
CREATE TABLE match_decision (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  media_id TEXT NOT NULL,
  candidate_id TEXT,
  decision TEXT NOT NULL,           -- accepted / rejected / pending
  chosen_lat REAL,                  -- 人工选择的位置
  chosen_lng REAL,
  chosen_place TEXT,
  source TEXT NOT NULL,             -- user / acceptedSuggestion
  revision INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);''',
  'CREATE UNIQUE INDEX idx_decision_media ON match_decision (media_id);',
];

/// 2024-09-22T00:00:00Z;常用锚点时间由此偏移。
const int day0 = 1726963200000;

class Harness {
  final AppDatabase adb = AppDatabase.memory();
  late final EventBus bus;
  final events = <AppEvent>[];
  late final M4JournalModule m4;
  var nowMs = 1726960000000;
  var _seq = 0;

  Harness({SuggestionConfig? config}) {
    for (final ddl in [...m1ContractDdl, ...m2ContractDdl, ...m3ContractDdl]) {
      adb.db.execute(ddl);
    }
    bus = EventBus(clock: () => nowMs);
    m4 = M4JournalModule(
      adb: adb,
      bus: bus,
      clock: () => nowMs,
      suggestConfig: config,
      localDate: fixedOffsetLocalDate(const Duration(hours: 8)),
    );
    m4.migrate();
    bus.subscribe(events.add);
  }

  CommandContext ctx({int? expectedRevision}) =>
      CommandContext(requestId: newRequestId(), expectedRevision: expectedRevision);

  void advanceMs(int ms) => nowMs += ms;

  // ---- 上游数据注入 ----

  String newTrip(String title, {String? timeZone}) {
    final id = newId('trip');
    adb.db.execute('''
      INSERT INTO trip (id, title, phase, fallback_time_zone, revision,
          actual_start_utc, created_at, updated_at)
      VALUES (?, ?, 'active', ?, 1, ?, ?, ?)
    ''', [id, title, timeZone ?? '+08:00', day0, nowMs, nowMs]);
    return id;
  }

  /// 发布一个新的 M2 当前分析版本,返回 runId。
  String publishRun(String tripId) {
    final runId = newId('run');
    adb.db.execute('''
      INSERT INTO analysis_run (id, trip_id, input_high_watermark, track_revision,
          correction_revision, algorithm_version, config_hash, state, created_at, updated_at)
      VALUES (?, ?, 100, 1, 0, 'm2-analysis/1', 'hash', 'ready', ?, ?)
    ''', [runId, tripId, nowMs, nowMs]);
    adb.db.execute('''
      INSERT INTO current_analysis (trip_id, run_id, published_at_utc)
      VALUES (?, ?, ?)
      ON CONFLICT(trip_id) DO UPDATE SET
        run_id = excluded.run_id, published_at_utc = excluded.published_at_utc
    ''', [tripId, runId, nowMs]);
    return runId;
  }

  /// 插入一个停留;endUtc 为 null 表示开放停留。anchor 含独立序号保证唯一。
  String addStay(
    String runId,
    String tripId, {
    required int arrivalUtc,
    int? departureUtc,
    double lat = 39.9,
    double lng = 116.4,
    double? confidence = 0.9,
  }) {
    final id = newId('stay');
    final n = ++_seq;
    final anchor = {
      'sessionId': 'ses-$n',
      'sessionIds': ['ses-$n'],
      'startUtc': arrivalUtc,
      'endUtc': departureUtc ?? arrivalUtc,
    };
    adb.db.execute('''
      INSERT INTO stay (id, analysis_run_id, trip_id, source_anchor, arrival_utc,
          departure_utc, center_lat, center_lng, radius, confidence, is_open, created_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, 50, ?, ?, ?)
    ''', [
      id, runId, tripId, jsonEncode(anchor), arrivalUtc, departureUtc,
      lat, lng, confidence, departureUtc == null ? 1 : 0, nowMs,
    ]);
    return id;
  }

  /// 插入媒体资产(规范化时间即拍摄解释后时间)。
  String addMedia(String tripId, {int? normalizedTimeUtc}) {
    final id = newId('md');
    adb.db.execute('''
      INSERT INTO media_asset (id, trip_id, source_kind, source_ref, original_time_utc,
          time_status, normalized_time_utc, time_zone, type, availability,
          created_at, updated_at)
      VALUES (?, ?, 'system_album', ?, ?, 'known', ?, '+08:00', 'photo',
          'localAccessible', ?, ?)
    ''', [
      id, tripId, 'ref-$id', normalizedTimeUtc, normalizedTimeUtc, nowMs, nowMs,
    ]);
    return id;
  }

  /// 插入匹配候选(rejectReason 非空表示被拒)。
  String addCandidate(
    String tripId,
    String mediaId,
    String? runId, {
    double? confidence = 0.8,
    String? rejectReason,
  }) {
    final id = newId('cand');
    adb.db.execute('''
      INSERT INTO match_candidate (id, trip_id, media_id, analysis_run_id,
          anchor_kind, method, confidence, reject_reason, created_at)
      VALUES (?, ?, ?, ?, 'stay', 'exif_and_track', ?, ?, ?)
    ''', [id, tripId, mediaId, runId, confidence, rejectReason, nowMs]);
    return id;
  }

  /// 插入匹配决定(有决定的媒体不再进整理队列)。
  String addDecision(String tripId, String mediaId, String? candidateId) {
    final id = newId('decm');
    adb.db.execute('''
      INSERT INTO match_decision (id, trip_id, media_id, candidate_id, decision,
          source, revision, created_at, updated_at)
      VALUES (?, ?, ?, ?, 'accepted', 'user', 1, ?, ?)
    ''', [id, tripId, mediaId, candidateId, nowMs, nowMs]);
    return id;
  }

  /// 插入轨迹异常(默认 open)。
  String addIssue(String runId, String tripId, String kind,
      {String resolutionState = 'open'}) {
    final id = newId('iss');
    adb.db.execute('''
      INSERT INTO track_issue (id, analysis_run_id, trip_id, range_start_utc,
          range_end_utc, kind, evidence, resolution_state, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, '{}', ?, ?, ?)
    ''', [
      id, runId, tripId, day0, day0 + 60000, kind, resolutionState, nowMs, nowMs,
    ]);
    return id;
  }

  /// 安排并执行该旅行的建议生成任务。
  SuggestExecution scheduleAndDrain(String tripId, {UtcRange? changedRange}) {
    final ref = m4.suggestions.schedule(tripId,
        changedRange: changedRange, ctx: ctx());
    return m4.engine.executeJob(ref.jobId);
  }

  /// 该旅行的全部建议行。
  List<StepSuggestion> suggestionRows(String tripId) => adb
      .rows('SELECT * FROM step_suggestion WHERE trip_id = ? ORDER BY created_at, id',
          [tripId])
      .map(StepSuggestion.fromRow)
      .toList();

  StepSuggestion? suggestionByAnchor(String tripId, String anchor) {
    final rows = adb.rows(
        'SELECT * FROM step_suggestion WHERE trip_id = ? AND source_anchor = ?',
        [tripId, anchor]);
    return rows.isEmpty ? null : StepSuggestion.fromRow(rows.first);
  }

  int countRows(String table, [String? where, List<Object?> params = const []]) {
    final rows = adb.rows(
        'SELECT COUNT(*) AS c FROM $table${where == null ? '' : ' WHERE $where'}',
        params);
    return rows.first['c'] as int;
  }
}
