/// 命令幂等存储(SCHEMA.md「命令幂等」共享模式,M4 实例使用 m4_cmd_dedupe):
/// 同 request_id + 同 input_hash → 返回上次已完成结果;
/// 同 request_id 不同输入 → 拒绝;result_json 为 NULL 表示
/// 上次执行尚在进行(崩溃/重启后按持久化意图续跑,不重复副作用)。
/// 与 M2/M3 的 DedupeStore 同构(表名不同)。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:td_core/td_core.dart';

/// FNV-1a 64 位稳定哈希:跨进程/跨重启结果一致
/// (Dart 的 String.hashCode 不保证跨运行稳定,不能用于落盘幂等键)。
int stableHashBytes(List<int> bytes) {
  final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final view = ByteData.sublistView(data);
  var h = 0xcbf29ce484222325;
  final full = data.length ~/ 8;
  for (var i = 0; i < full; i++) {
    final word = view.getUint64(i * 8);
    for (var b = 0; b < 8; b++) {
      h ^= (word >> (8 * b)) & 0xff;
      h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
  }
  for (var i = full * 8; i < data.length; i++) {
    h ^= data[i];
    h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return h;
}

/// 十六进制形式的稳定哈希。
String stableHash(String s) =>
    stableHashBytes(utf8.encode(s)).toRadixString(16);

class DedupeEntry {
  final String requestId;
  final String inputHash;

  /// NULL 表示命令尚在进行(未完成)。
  final String? resultJson;

  const DedupeEntry(this.requestId, this.inputHash, this.resultJson);
}

class DedupeStore {
  final AppDatabase adb;
  final NowMs now;

  DedupeStore(this.adb, {NowMs? clock}) : now = clock ?? systemNowMs;

  DedupeEntry? find(String requestId) {
    final rows = adb.rows(
        'SELECT input_hash, result_json FROM m4_cmd_dedupe WHERE request_id = ?',
        [requestId]);
    if (rows.isEmpty) return null;
    return DedupeEntry(
      requestId,
      rows.first['input_hash'] as String,
      rows.first['result_json'] as String?,
    );
  }

  /// 在命令的第一个副作用事务内登记;幂等窗口自此打开。
  void begin(String requestId, String inputHash) {
    adb.db.execute(
      'INSERT OR IGNORE INTO m4_cmd_dedupe (request_id, input_hash, result_json, created_at) VALUES (?, ?, NULL, ?)',
      [requestId, inputHash, now()],
    );
  }

  /// 记录已完成结果;只补写,不覆盖既有结果。
  void complete(String requestId, String resultJson) {
    adb.db.execute(
      'UPDATE m4_cmd_dedupe SET result_json = ? WHERE request_id = ? AND result_json IS NULL',
      [resultJson, requestId],
    );
  }

  /// 便捷入口:返回已完成结果;requestId 被复用于不同输入时抛 InvalidInput;
  /// 无记录或记录尚在进行时返回 null(调用方继续执行)。
  String? completedResult(String requestId, String inputHash) {
    final entry = find(requestId);
    if (entry == null) return null;
    if (entry.inputHash != inputHash) {
      throw InvalidInput('同一 requestId 被复用于不同输入',
          {'requestId': requestId});
    }
    return entry.resultJson;
  }
}
