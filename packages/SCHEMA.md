# 跨包表结构契约(SCHEMA)

本文是六个模块包并行开发期间共享的**表结构契约**。各模块把「本模块拥有的表」的 DDL **逐字**复制进自己的迁移;读其他模块的表时(仅第一波 M2/M3 允许直接 SQL 读)按本文列名查询。第二波 M4/M5/M6 优先 import 上游包的公开 API,不直接写上游模块的 SQL。

- 所有时间一律 **UTC 毫秒整数**(列名以 `_utc` 结尾或 `*_at`)。
- 所有业务表主键为 TEXT 业务 ID(`td_core.newId` 生成)。
- `revision INTEGER NOT NULL DEFAULT 1`:每次业务修改 +1,用于乐观并发。
- `deleted_at INTEGER`:软删除标记,NULL 表示未删除。
- `created_at INTEGER NOT NULL`、`updated_at INTEGER NOT NULL`:通用审计列。
- 枚举值以 TEXT 存储文档中的英文小写状态名。
- 可空数值(坐标/海拔/速度/精度)未知用 NULL,不以 0 占位。

## 命令幂等(可选共享模式)

需要幂等重试的写命令可建表:

```sql
CREATE TABLE cmd_dedupe (
  request_id TEXT PRIMARY KEY,
  input_hash TEXT NOT NULL,
  result_json TEXT,
  created_at INTEGER NOT NULL
)
```

同 `request_id` + 同 `input_hash` → 返回上次结果;同 ID 不同输入 → 抛 `InvalidInput`。

## M1 旅行与记录(td_m1_recording 拥有)

```sql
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
);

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
);
CREATE INDEX idx_session_trip ON recording_session (trip_id, state);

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
);
CREATE UNIQUE INDEX idx_point_dedupe ON raw_track_point (session_id, source_key);
CREATE INDEX idx_point_trip_seq ON raw_track_point (trip_id, ingest_seq);
-- v2:入库水位按全局 MAX(ingest_seq) 取值,需要以 ingest_seq 为首列的索引
CREATE INDEX idx_point_ingest_seq ON raw_track_point (ingest_seq);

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
);
CREATE INDEX idx_gap_session ON recording_gap (session_id, start_utc);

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
);

-- 入库水位(M1 写,M2 读):按旅行记录已收最大 ingest_seq
CREATE TABLE track_ingest_watermark (
  trip_id TEXT PRIMARY KEY,
  last_ingest_seq INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
```

## M2 轨迹整理(td_m2_track 拥有;只读 M1 的 raw_track_point / recording_gap / track_ingest_watermark)

```sql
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
);
CREATE INDEX idx_run_trip ON analysis_run (trip_id, created_at);

-- 当前版本指针(短事务切换)
CREATE TABLE current_analysis (
  trip_id TEXT PRIMARY KEY,
  run_id TEXT NOT NULL,
  published_at_utc INTEGER NOT NULL
);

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
);
CREATE INDEX idx_stay_run ON stay (analysis_run_id);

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
);
CREATE INDEX idx_segment_run ON segment (analysis_run_id);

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
);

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
);
CREATE INDEX idx_correction_trip ON track_correction (trip_id, revision);

-- 待处理区间(增量分析输入)
CREATE TABLE pending_range (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  start_utc INTEGER NOT NULL,
  end_utc INTEGER NOT NULL,
  reason TEXT NOT NULL,             -- new_points / late_points / correction / import / rebuild
  created_at INTEGER NOT NULL
);
CREATE INDEX idx_pending_trip ON pending_range (trip_id, start_utc);
```

## M3 媒体与匹配(td_m3_media 拥有;只读 M1 的 trip / raw_track_point / recording_gap 与 M2 的 analysis_run / stay / segment)

```sql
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
);
CREATE INDEX idx_asset_trip ON media_asset (trip_id, normalized_time_utc);

CREATE TABLE managed_media (
  media_id TEXT PRIMARY KEY,
  relative_path TEXT NOT NULL,      -- 形如 media/<mediaId>.jpg
  content_hash TEXT NOT NULL,
  byte_size INTEGER NOT NULL,
  copy_state TEXT NOT NULL,         -- none / queued / copying / ready / failed
  error TEXT,
  updated_at INTEGER NOT NULL
);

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
);
CREATE INDEX idx_candidate_media ON match_candidate (media_id);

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
);
CREATE UNIQUE INDEX idx_decision_media ON match_decision (media_id);
```

托管文件布局:应用数据目录下 `media/<mediaId>.<ext>`,`relative_path` 存相对路径。缩略图 `thumbs/<mediaId>.jpg`(可重建)。

## M4 游记(td_m4_journal 拥有)

```sql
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

CREATE TABLE suggestion_decision (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  source_anchor TEXT NOT NULL,
  decision TEXT NOT NULL,           -- accepted / dismissed / restored
  result_step_id TEXT,
  decided_at_utc INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);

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

CREATE TABLE step_source_link (
  step_id TEXT NOT NULL,
  source_type TEXT NOT NULL,        -- stay / suggestion / import
  source_anchor TEXT NOT NULL,
  analysis_run_id TEXT,
  link_state TEXT NOT NULL,         -- linked / needsReview / broken
  PRIMARY KEY (step_id, source_type, source_anchor)
);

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

CREATE TABLE tag (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE TABLE step_tag (
  tag_id TEXT NOT NULL,
  step_id TEXT NOT NULL,
  PRIMARY KEY (tag_id, step_id)
);
```

## M5 地图与回顾(td_m5_map 拥有;聚合读取 M1—M4)

```sql
CREATE TABLE place (
  id TEXT PRIMARY KEY,
  lat REAL NOT NULL,
  lng REAL NOT NULL,
  display_name TEXT NOT NULL,
  source TEXT NOT NULL,             -- online / manual / cache
  vendor_place_id TEXT,
  is_manual INTEGER NOT NULL DEFAULT 0,
  revision INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE TABLE place_query_cache (
  query_key TEXT PRIMARY KEY,
  response TEXT NOT NULL,           -- JSON
  fetched_at_utc INTEGER NOT NULL,
  expires_at_utc INTEGER NOT NULL
);

CREATE TABLE recap_definition (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  title TEXT,
  options TEXT NOT NULL,            -- JSON:内容选择、隐私策略、模板
  step_order TEXT,                  -- JSON [stepId,...] 独立展示顺序
  revision INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE TABLE export_record (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  format TEXT NOT NULL,             -- long_image_svg / gpx
  recap_id TEXT,
  preview_json TEXT NOT NULL,
  file_name TEXT,
  state TEXT NOT NULL,              -- previewed / generating / done / failed / cancelled
  revision INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
```

导出适配:纯 Dart 环境无位图中文渲染能力,「基础长图」以**确定性 SVG** 实现(内嵌照片用 base64 data URI);GPX 输出标准 XML。UI 壳工程后续可替换为位图渲染,接口不变。

## M6 数据与设置(td_m6_data 拥有)

```sql
CREATE TABLE settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,              -- JSON
  updated_at INTEGER NOT NULL
);

CREATE TABLE privacy_zone (
  id TEXT PRIMARY KEY,
  name TEXT,
  lat REAL NOT NULL,
  lng REAL NOT NULL,
  radius REAL NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

-- 历史兼容(2026-10-02 起完整备份与整体恢复已取消):
-- backup_record / restore_record 两张表及其历史行保留,当前流程不再写入;
-- DDL 保持原样以维持数据库结构一致。
CREATE TABLE backup_record (
  id TEXT PRIMARY KEY,
  plan_json TEXT NOT NULL,
  state TEXT NOT NULL,              -- running / succeeded / failed / cancelled
  file_name TEXT,
  incomplete_report TEXT,           -- JSON 缺项清单;完整为 NULL
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE TABLE restore_record (
  id TEXT PRIMARY KEY,
  backup_file TEXT NOT NULL,
  validation_json TEXT,
  plan_json TEXT,
  state TEXT NOT NULL,              -- previewed / running / succeeded / failed
  error TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
```

## 跨包读取权限矩阵

| 包 | 允许直接 SQL 读(仅第一波) | 第二波起允许 import |
|---|---|---|
| td_m2_track | m1 的 raw_track_point / recording_gap / track_ingest_watermark / trip | td_m1_recording |
| td_m3_media | m1 的 trip / raw_track_point / recording_gap; m2 的 analysis_run / stay / segment | td_m1_recording, td_m2_track |
| td_m4_journal | — | m1—m3 全部 |
| td_m5_map | — | m1—m4 全部 |
| td_m6_data | — | m1—m5 全部 |

> 2026-10-02 修订:td_m3_media 的匹配按时间/坐标核对原始轨迹与缺口,需要对
> m1 的 raw_track_point 与 recording_gap 做只读访问(与 M2 同类只读,不写)。
> 此前实现已如此读取但矩阵未登记,现按实际读写边界补记。

任何包不得直接 UPDATE/DELETE 其他模块拥有的表;跨模块写一律通过该模块公开服务,并共享 `AppDatabase.transaction`(td_core 已支持嵌套)。
