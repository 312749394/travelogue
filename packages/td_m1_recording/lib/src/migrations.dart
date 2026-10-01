/// M1 迁移。DDL 逐字取自 packages/SCHEMA.md(M1 旅行与记录;
/// 以及共享的 cmd_dedupe 幂等模式),owner 名为 'm1'。
/// 升级只追加新版本,不回改已有版本。
library;

import 'package:td_core/td_core.dart';

/// M1 的 schema 迁移列表。
const List<Migration> m1Migrations = [
  Migration(1, 'm1_base', [
    // ---- SCHEMA.md:命令幂等(可选共享模式)----
    '''
CREATE TABLE cmd_dedupe (
  request_id TEXT PRIMARY KEY,
  input_hash TEXT NOT NULL,
  result_json TEXT,
  created_at INTEGER NOT NULL
)''',
    // ---- SCHEMA.md:M1 旅行与记录(td_m1_recording 拥有)----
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
  reason TEXT NOT NULL,             -- user_pause / location_lost / app_interrupted / power / manual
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
  ]),
  Migration(2, 'm1_point_ingest_seq_index', [
    // 修复:入库热路径按全局 MAX(ingest_seq) 取水位(每个定位批次一次),
    // 没有以 ingest_seq 为首列的索引时 SQLite 退化为全表/全索引扫描,
    // 代价随总点数线性增长;GPX 大导入同理且发生在导入事务内。
    'CREATE INDEX idx_point_ingest_seq ON raw_track_point (ingest_seq);',
  ]),
];
