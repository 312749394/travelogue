/// td_m6_data：M6 设置、隐私、空间、删除协调与退役功能升级兼容。
///
/// 完整备份/整体恢复已取消：备份与恢复的执行实现、模型和页面入口均已移除。
/// 仅保留 `backup_record` / `restore_record` 历史表与历史行(只读)、
/// 新安装下的空历史表,以及启动时停用旧任务的兼容逻辑。
library;

export 'src/deletion.dart';
export 'src/legacy_job_retirement.dart';
export 'src/migrations.dart';
export 'src/models.dart';
export 'src/module.dart';
export 'src/settings.dart';
export 'src/storage.dart';
