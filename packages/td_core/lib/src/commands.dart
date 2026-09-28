/// 通用接口契约(架构总览 §4):命令上下文、命令结果、分页、任务引用。
/// 设计级签名,不绑定网络协议或具体 UI 框架。
library;

import 'dart:convert';

/// 每个写命令的上下文。同一 requestId + 相同输入的重试返回已完成结果;
/// 不同输入复用同一 requestId 会被拒绝(由各模块仓储实现该语义)。
class CommandContext {
  final String requestId;

  /// 乐观并发:携带时与当前修订比对,不匹配返回 Conflict。
  final int? expectedRevision;

  const CommandContext({required this.requestId, this.expectedRevision});
}

class CommandResult<T> {
  final T value;
  final int revision;
  final List<String> warnings;

  const CommandResult(this.value,
      {required this.revision, this.warnings = const []});
}

/// 分页结果。nextCursor 为不透明游标,由查询方生成与解释。
class Page<T> {
  final List<T> items;
  final String? nextCursor;
  final int revision;

  const Page(this.items, {this.nextCursor, required this.revision});

  bool get hasMore => nextCursor != null;
}

/// 长任务引用。通过 JobQueue.observe(jobId) 查询进度,支持取消与恢复。
class JobRef {
  final String jobId;
  final String state;
  final int? inputRevision;

  const JobRef({required this.jobId, required this.state, this.inputRevision});

  @override
  String toString() => 'JobRef($jobId, $state)';
}

/// 不透明分页游标:base64(JSON)。查询实现把它编码为稳定的取数位置,
/// 不承诺任何内部结构。
class CursorCodec {
  static String encode(Map<String, Object?> value) =>
      base64Url.encode(utf8.encode(jsonEncode(value)));

  static Map<String, Object?> decode(String cursor) {
    final decoded = jsonDecode(utf8.decode(base64Url.decode(cursor)));
    if (decoded is Map<String, Object?>) return decoded;
    throw const FormatException('游标格式不正确');
  }
}
