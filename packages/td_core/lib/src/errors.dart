/// 通用错误类型,对应架构总览 §4「常见错误」。
/// 模块抛出这些错误,UI/应用层据此决定提示与可用操作。
sealed class AppException implements Exception {
  final String code;
  final String message;
  final Map<String, Object?> details;
  final AppException? cause;

  const AppException(this.code, this.message,
      {this.details = const {}, this.cause});

  @override
  String toString() =>
      '$runtimeType($code): $message'
      '${details.isEmpty ? '' : ' $details'}';
}

/// 输入校验失败。
class InvalidInput extends AppException {
  const InvalidInput(
      [String message = '输入不合法', Map<String, Object?> details = const {}])
      : super('InvalidInput', message, details: details);
}

/// 前置状态不满足(例如对已结束旅行开始记录)。
class InvalidStateError extends AppException {
  const InvalidStateError(
      [String message = '当前状态不允许该操作',
      Map<String, Object?> details = const {}])
      : super('InvalidState', message, details: details);
}

/// 乐观并发冲突:expectedRevision 与当前修订不符。
class ConflictError extends AppException {
  final int currentRevision;
  const ConflictError(this.currentRevision,
      [String message = '数据已被修改,请刷新后重试'])
      : super('Conflict', message);
}

/// 缺少系统权限(定位、相册等)。
class PermissionRequired extends AppException {
  const PermissionRequired(
      [String message = '需要系统权限', Map<String, Object?> details = const {}])
      : super('PermissionRequired', message, details: details);
}

/// 外部来源不可用(相册失效、导入文件损坏等)。
class SourceUnavailable extends AppException {
  const SourceUnavailable(
      [String message = '来源不可用', Map<String, Object?> details = const {}])
      : super('SourceUnavailable', message, details: details);
}

/// 存储空间不足。
class StorageFull extends AppException {
  const StorageFull(
      [String message = '存储空间不足', Map<String, Object?> details = const {}])
      : super('StorageFull', message, details: details);
}

/// 平台限制(后台启动被拒、系统策略阻止等)。
class PlatformRestricted extends AppException {
  const PlatformRestricted(
      [String message = '系统限制该操作', Map<String, Object?> details = const {}])
      : super('PlatformRestricted', message, details: details);
}

/// 网络不可用(在线地图、地点解析等可降级能力)。
class NetworkUnavailable extends AppException {
  const NetworkUnavailable(
      [String message = '网络不可用', Map<String, Object?> details = const {}])
      : super('NetworkUnavailable', message, details: details);
}
