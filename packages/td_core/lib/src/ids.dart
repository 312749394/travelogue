import 'dart:math';

/// 本地生成的全局唯一业务 ID(架构总览 §3.1:不以数据库自增 ID 作为业务标识)。
/// 格式:`<prefix>_<时间可排序部分><随机部分>`,26 字符左右,全进程唯一。
final Random _random = Random.secure();

String newId([String prefix = 'id']) {
  final ts = DateTime.now().toUtc().microsecondsSinceEpoch;
  final timePart = ts.toRadixString(36).padLeft(10, '0');
  final randomPart = List.generate(12, (_) => _random.nextInt(36))
      .map((i) => i.toRadixString(36))
      .join();
  return '${prefix}_$timePart$randomPart';
}

/// 幂等重试使用的请求 ID。
String newRequestId() => newId('req');

/// 事件 ID。
String newEventId() => newId('evt');
