library;

import 'package:td_core/td_core.dart';

/// 已取消的备份/整体恢复功能的遗留任务停用处理。
///
/// 升级到取消备份恢复的版本后,旧版本数据库里可能还留有 `m6_backup` /
/// `m6_restore` 两种 kind 的任务。它们不能再被认领、执行或重试,必须在
/// 启动时一次性终结。`backup_record` / `restore_record` 历史表与历史行
/// 保持只读,不属于本文件职责范围。
abstract final class LegacyJobRetirement {
  /// 已退役、不再执行的任务 kind。
  static const Set<String> retiredKinds = {'m6_backup', 'm6_restore'};

  /// 终结原因码,写入 `job.last_error` 供诊断。固定值,不含路径、
  /// 用户内容或设备数据。
  static const String reasonCode = 'feature_retired';

  /// 把两个旧 kind 的 queued/running/waiting 任务设为 cancelled 终态。
  ///
  /// 调用时机:`AppRuntime.bootstrap()` 中 `database.migrate()` 之后、
  /// `recoverStaleRunning()` 之前,保证旧任务不会被先恢复成可执行状态。
  /// 幂等:多次调用结果一致;succeeded/failed/cancelled 等既有终态保持
  /// 原样;其他 kind(分析、照片复制、导出、永久删除等)不受影响。
  /// 返回本次终结的任务数。
  static int retire(JobQueue jobs) =>
      jobs.cancelRetiredKinds(retiredKinds, reason: reasonCode);
}
