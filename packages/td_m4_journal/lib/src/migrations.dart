/// M4 迁移(owner 'm4')。M4 各表 DDL 逐字取自 packages/SCHEMA.md
/// (M4 游记);另建模块私有命令幂等表 m4_cmd_dedupe
/// (SCHEMA「命令幂等」可选模式的 M4 实例,加 m4_ 前缀避免与其他模块的
/// 同形表冲突)。升级只追加新版本,不回改已有版本。
library;

import 'package:td_core/td_core.dart';

/// M4 的 schema 迁移列表。
const List<Migration> m4Migrations = [
  Migration(1, 'm4_journal_init', [
    // ---- SCHEMA.md:M4 游记(td_m4_journal 拥有)----
    '''
CREATE TABLE step_suggestion (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  source_anchor TEXT NOT NULL,      -- 关联 stay 的 source_anchor,重算对齐依据
  source_revision INTEGER,
  suggested_start_utc INTEGER,
  suggested_end_utc INTEGER,
  suggested_lat REAL,
  suggested_lng REAL,
  suggested_place TEXT,
  media_candidates TEXT,            -- JSON [mediaId,...]
  reasons TEXT,                     -- JSON
  status TEXT NOT NULL,             -- pending / accepted / dismissed
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX idx_suggestion_anchor ON step_suggestion (trip_id, source_anchor);
''',
    '''
CREATE TABLE suggestion_decision (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  source_anchor TEXT NOT NULL,
  decision TEXT NOT NULL,           -- accepted / dismissed / restored
  result_step_id TEXT,
  decided_at_utc INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);
''',
    '''
CREATE TABLE step (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  title TEXT,
  body TEXT,
  start_utc INTEGER,
  end_utc INTEGER,
  time_quality TEXT NOT NULL,       -- known / date_only / unknown
  local_date TEXT NOT NULL,         -- 'yyyy-MM-dd',事件发生地当地日期
  time_zone TEXT,
  lat REAL,
  lng REAL,
  place_name_snapshot TEXT,         -- 地名快照,防缓存刷新改写
  place_id TEXT,
  status TEXT NOT NULL,             -- draft / confirmed
  visibility TEXT NOT NULL DEFAULT 'visible',  -- visible / hidden
  revision INTEGER NOT NULL DEFAULT 1,
  suggestion_id TEXT,               -- 由建议生成时回链
  deleted_at INTEGER,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE INDEX idx_step_trip_date ON step (trip_id, local_date, start_utc);
''',
    '''
CREATE TABLE step_source_link (
  step_id TEXT NOT NULL,
  source_type TEXT NOT NULL,        -- stay / suggestion / import
  source_anchor TEXT NOT NULL,
  analysis_run_id TEXT,
  link_state TEXT NOT NULL,         -- linked / needsReview / broken
  PRIMARY KEY (step_id, source_type, source_anchor)
);
''',
    '''
CREATE TABLE step_media (
  id TEXT PRIMARY KEY,
  step_id TEXT NOT NULL,
  media_id TEXT NOT NULL,
  sort_order INTEGER NOT NULL DEFAULT 0,
  caption TEXT,
  is_cover INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);
CREATE INDEX idx_step_media_step ON step_media (step_id, sort_order);
CREATE INDEX idx_step_media_media ON step_media (media_id);
''',
    '''
CREATE TABLE tag (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
''',
    '''
CREATE TABLE step_tag (
  tag_id TEXT NOT NULL,
  step_id TEXT NOT NULL,
  PRIMARY KEY (tag_id, step_id)
);
''',
    // ---- 模块私有:命令幂等(SCHEMA「命令幂等」共享模式的 M4 实例)----
    '''
CREATE TABLE m4_cmd_dedupe (
  request_id TEXT PRIMARY KEY,
  input_hash TEXT NOT NULL,
  result_json TEXT,
  created_at INTEGER NOT NULL
)
''',
  ]),
];
