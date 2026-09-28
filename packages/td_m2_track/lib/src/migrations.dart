/// M2 迁移。DDL 逐字取自 packages/SCHEMA.md(M2 轨迹整理;
/// 另含 SCHEMA.md「命令幂等」共享模式的 cmd_dedupe,因 M1 迁移可能
/// 已创建同名表,此处用 IF NOT EXISTS 以便两模块共存),owner 名为 'm2'。
/// 升级只追加新版本,不回改已有版本。
library;

import 'package:td_core/td_core.dart';

/// M2 的 schema 迁移列表。
const List<Migration> m2Migrations = [
  Migration(1, 'm2_base', [
    // ---- SCHEMA.md:命令幂等(可选共享模式,允许与 m1 迁移共存)----
    '''
CREATE TABLE IF NOT EXISTS cmd_dedupe (
  request_id TEXT PRIMARY KEY,
  input_hash TEXT NOT NULL,
  result_json TEXT,
  created_at INTEGER NOT NULL
)''',
    // ---- SCHEMA.md:M2 轨迹整理(td_m2_track 拥有)----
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
-- 当前版本指针(短事务切换)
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
CREATE TABLE segment (
  id TEXT PRIMARY KEY,
  analysis_run_id TEXT NOT NULL,
  trip_id TEXT NOT NULL,
  source_anchor TEXT NOT NULL,
  start_utc INTEGER NOT NULL,
  end_utc INTEGER NOT NULL,
  from_stay_id TEXT,
  to_stay_id TEXT,
  geometry TEXT,                    -- JSON [[lat,lng],...]
  distance REAL,                    -- 米;补绘估计段单列 is_estimated
  mode TEXT NOT NULL,               -- walk / bike / motor / unknown
  mode_source TEXT NOT NULL,        -- algorithm / user
  confidence REAL,
  is_estimated INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);''',
    'CREATE INDEX idx_segment_run ON segment (analysis_run_id);',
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
    '''
CREATE TABLE track_correction (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  kind TEXT NOT NULL,               -- ignore_points / restore_points / mark_gap / set_stay_center / set_mode
  source_anchor TEXT,               -- JSON:影响的会话与时间/序号范围
  payload TEXT NOT NULL,            -- JSON 参数
  revision INTEGER NOT NULL DEFAULT 1,
  superseded_id TEXT,               -- undo 指向被撤销的修正
  deleted_at INTEGER,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);''',
    'CREATE INDEX idx_correction_trip ON track_correction (trip_id, revision);',
    '''
-- 待处理区间(增量分析输入)
CREATE TABLE pending_range (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  start_utc INTEGER NOT NULL,
  end_utc INTEGER NOT NULL,
  reason TEXT NOT NULL,             -- new_points / late_points / correction / import / rebuild
  created_at INTEGER NOT NULL
);''',
    'CREATE INDEX idx_pending_trip ON pending_range (trip_id, start_utc);',
  ]),
];
