/// M3 迁移(owner 'm3')。M3 四张表的 DDL 逐字来自 packages/SCHEMA.md;
/// 另建模块私有命令幂等表 m3_cmd_dedupe(SCHEMA「命令幂等」可选模式的 M3 实例,
/// 加 m3_ 前缀避免与其他模块的同形表冲突)。
library;

import 'package:td_core/td_core.dart';

const Migration m3MigrationV1 = Migration(
  1,
  'm3_media_init',
  [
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
    )
''',
    'CREATE INDEX idx_asset_trip ON media_asset (trip_id, normalized_time_utc)',
    '''
    CREATE TABLE managed_media (
      media_id TEXT PRIMARY KEY,
      relative_path TEXT NOT NULL,      -- 形如 media/<mediaId>.jpg
      content_hash TEXT NOT NULL,
      byte_size INTEGER NOT NULL,
      copy_state TEXT NOT NULL,         -- none / queued / copying / ready / failed
      error TEXT,
      updated_at INTEGER NOT NULL
    )
''',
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
    )
''',
    'CREATE INDEX idx_candidate_media ON match_candidate (media_id)',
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
    )
''',
    'CREATE UNIQUE INDEX idx_decision_media ON match_decision (media_id)',
    '''
    CREATE TABLE m3_cmd_dedupe (
      request_id TEXT PRIMARY KEY,
      input_hash TEXT NOT NULL,
      result_json TEXT,
      created_at INTEGER NOT NULL
    )
''',
  ],
);

const List<Migration> m3Migrations = [m3MigrationV1, m3MigrationV2];

/// v2:相册扫描逐张按 platform_asset_id 查找(media_index._findByPlatformId),
/// 需要以 platform_asset_id 为首列的索引。升级只追加,不回改 v1。
const Migration m3MigrationV2 = Migration(
  2,
  'm3_platform_asset_index',
  [
    'CREATE INDEX idx_asset_platform_id ON media_asset (platform_asset_id);',
  ],
);
