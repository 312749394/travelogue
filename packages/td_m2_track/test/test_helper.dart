/// M2 测试装配:按 SCHEMA.md 契约 DDL 直接建 M1 的表并插入可控轨迹
/// (模拟 M1 写入方;M2 只读这些表),再组装 M2TrackModule。
library;

import 'package:td_core/td_core.dart';
import 'package:td_m2_track/td_m2_track.dart';

/// SCHEMA.md「M1 旅行与记录」的契约 DDL(测试建表用)。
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
  '''
CREATE TABLE recording_session (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  state TEXT NOT NULL,              -- starting/recording/pausing/paused/blocked/stopping/stopped
  desired_state TEXT NOT NULL,      -- recording / paused / stopped(持久化意图)
  native_session_token TEXT,
  operation_id TEXT NOT NULL,       -- 幂等启动/停止
  mode TEXT,                        -- 采样策略标识,如 'balanced'
  started_at_utc INTEGER,
  stopped_at_utc INTEGER,
  last_persisted_seq INTEGER,
  blocked_reason TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);''',
  'CREATE INDEX idx_session_trip ON recording_session (trip_id, state);',
  '''
CREATE TABLE raw_track_point (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  ingest_seq INTEGER NOT NULL,      -- 全局递增入库序
  captured_at_utc INTEGER NOT NULL, -- 原始采集时间,不可改写
  received_at_utc INTEGER NOT NULL,
  source_lat REAL,                  -- 来源坐标(未转换)
  source_lng REAL,
  source_crs TEXT,                  -- 默认 'WGS84'
  lat REAL,                         -- WGS84 规范化坐标
  lng REAL,
  normalization_version TEXT,
  accuracy REAL,
  speed REAL,
  altitude REAL,
  provider TEXT,
  source_key TEXT,                  -- 原生平台点标识,用于去重
  created_at INTEGER NOT NULL
);''',
  'CREATE UNIQUE INDEX idx_point_dedupe ON raw_track_point (session_id, source_key);',
  'CREATE INDEX idx_point_trip_seq ON raw_track_point (trip_id, ingest_seq);',
  '''
CREATE TABLE recording_gap (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  start_utc INTEGER NOT NULL,
  end_utc INTEGER,                  -- NULL = 缺口尚未结束(开放)
  reason TEXT NOT NULL,             -- user_pause / location_lost / app_interrupted / app_interrupted / power / manual
  confirmed_by_user INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);''',
  'CREATE INDEX idx_gap_session ON recording_gap (session_id, start_utc);',
  '''
CREATE TABLE import_source (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  file_hash TEXT NOT NULL,
  format TEXT NOT NULL,
  imported_at_utc INTEGER NOT NULL,
  time_quality TEXT,                -- known / partial / none
  coordinate_system TEXT,
  point_count INTEGER,
  created_at INTEGER NOT NULL
);''',
  '''
-- 入库水位(M1 写,M2 读):按旅行记录已收最大 ingest_seq
CREATE TABLE track_ingest_watermark (
  trip_id TEXT PRIMARY KEY,
  last_ingest_seq INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);''',
];

class Harness {
  final AppDatabase adb = AppDatabase.memory();
  late final EventBus bus;
  final events = <AppEvent>[];
  late final M2TrackModule m2;
  var nowMs = 1726960000000; // 2024-09-22 00:00:00 UTC 附近
  var _seq = 0;

  Harness({void Function(String phase, Map<String, Object?> info)? onPhase}) {
    for (final ddl in m1ContractDdl) {
      adb.db.execute(ddl);
    }
    bus = EventBus(clock: () => nowMs);
    m2 = M2TrackModule(
      adb: adb,
      bus: bus,
      clock: () => nowMs,
      onEnginePhase: onPhase,
    );
    m2.migrate();
    bus.subscribe(events.add);
  }

  CommandContext ctx({int? expectedRevision}) =>
      CommandContext(requestId: newRequestId(), expectedRevision: expectedRevision);

  void advanceMs(int ms) => nowMs += ms;

  /// 插入一个旅行(直接写 M1 表,模拟 M1)。
  String newTrip(String title, {String phase = 'active'}) {
    final id = newId('trip');
    adb.db.execute('''
      INSERT INTO trip (id, title, phase, revision, created_at, updated_at)
      VALUES (?, ?, ?, 1, ?, ?)
    ''', [id, title, phase, nowMs, nowMs]);
    return id;
  }

  String newSession(String tripId) {
    final id = newId('ses');
    adb.db.execute('''
      INSERT INTO recording_session (id, trip_id, state, desired_state, operation_id, created_at, updated_at)
      VALUES (?, ?, 'recording', 'recording', ?, ?, ?)
    ''', [id, tripId, newId('op'), nowMs, nowMs]);
    return id;
  }

  /// 插入原始轨迹点:显式 ingest_seq 递增并推进旅行水位。
  String pt(String tripId, String sessionId, int capturedAtUtc, double lat,
      double lng,
      {double? accuracy}) {
    final id = newId('pt');
    final seq = ++_seq;
    adb.db.execute('''
      INSERT INTO raw_track_point (id, trip_id, session_id, ingest_seq,
          captured_at_utc, received_at_utc, source_lat, source_lng, source_crs,
          lat, lng, normalization_version, accuracy, created_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'WGS84', ?, ?, 'wgs84:identity', ?, ?)
    ''', [
      id, tripId, sessionId, seq, capturedAtUtc, nowMs,
      lat, lng, lat, lng, accuracy, nowMs,
    ]);
    adb.db.execute('''
      INSERT INTO track_ingest_watermark (trip_id, last_ingest_seq, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(trip_id) DO UPDATE SET
        last_ingest_seq = MAX(track_ingest_watermark.last_ingest_seq, excluded.last_ingest_seq),
        updated_at = excluded.updated_at
    ''', [tripId, seq, nowMs]);
    return id;
  }

  /// 记录缺口(endUtc 为 null 表示开放缺口)。
  void gap(String tripId, String sessionId, int startUtc, int? endUtc) {
    adb.db.execute('''
      INSERT INTO recording_gap (id, trip_id, session_id, start_utc, end_utc,
          reason, confirmed_by_user, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, 'user_pause', 0, ?, ?)
    ''', [newId('gap'), tripId, sessionId, startUtc, endUtc, nowMs, nowMs]);
  }

  int watermark(String tripId) {
    final rows = adb.rows(
        'SELECT last_ingest_seq FROM track_ingest_watermark WHERE trip_id = ?',
        [tripId]);
    return rows.isEmpty ? 0 : rows.first['last_ingest_seq'] as int;
  }

  /// 安排并排空该旅行的分析任务,返回执行结果。
  EngineExecution scheduleAndDrain(String tripId,
      {UtcRange? dirtyRange, String reason = 'new_points'}) {
    final ref = m2.analysis.schedule(tripId,
        dirtyRange: dirtyRange, reason: reason, ctx: ctx());
    return m2.engine.executeJob(ref.jobId);
  }
}

/// 1 度纬度 ≈ 111194.93 米;常用步长换算。
const double degLatM = 111194.92664455874;

/// 生成给定米数对应的纬度偏移(度)。
double degForM(num m) => m / degLatM;
