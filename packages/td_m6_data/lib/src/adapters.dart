library;

/// 应用壳在校验完成后负责原子切换数据库与媒体目录。
/// M6 只把已验证的暂存路径交给该边界，失败时原数据保持不变。
abstract interface class RestoreTarget {
  void prepareForRestore();
  void commitRestore(String stagedDatabasePath, String stagedMediaDirectory);
}
