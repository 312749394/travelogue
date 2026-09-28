/// td_m4_journal:M4 游记。
///
/// Suggestions/SuggestionsQuery(建议生成任务与待处理列表)、SuggestionEngine
/// (执行器:从 M2 当前分析的停留生成建议,anchor 对齐、忽略记忆、
/// 媒体候选关联)、Organizer/OrganizerQuery(建议草稿/确认/忽略/恢复的
/// 唯一入口与整理队列只读聚合)、JournalCommands(手动足迹、草稿、确认、
/// 更新、可见性、媒体重排、软删除)、JournalQuery(时间线与足迹详情)。
///
/// 产品前提见 docs/modules/M4-游记.md;跨包表结构遵循 packages/SCHEMA.md:
/// 直接 SQL 只读 M1 trip、M2 current_analysis/analysis_run/stay/track_issue、
/// M3 media_asset/match_candidate/match_decision,不写任何上游模块的表。
library;

export 'src/dedupe.dart';
export 'src/journal_commands.dart';
export 'src/journal_query.dart';
export 'src/journal_store.dart';
export 'src/migrations.dart';
export 'src/models.dart';
export 'src/module.dart';
export 'src/organizer.dart';
export 'src/suggestions.dart';
