/// SQLite 读取的宽松类型转换与 JSON 辅助。
/// REAL 列可能返回 int、INTEGER 列可能返回 num,统一在此收口,配合 strict-casts。
library;

import 'dart:convert';

int? dbInt(Object? v) => v == null ? null : (v as num).toInt();

double? dbDouble(Object? v) => v == null ? null : (v as num).toDouble();

String? dbText(Object? v) => v == null ? null : v as String;

bool dbBool(Object? v) => (v == null ? 0 : (v as num).toInt()) == 1;

/// 读 JSON 文本列为 Map;NULL 返回空 Map。
Map<String, Object?> dbJsonMap(Object? v) => v == null
    ? <String, Object?>{}
    : (jsonDecode(v as String) as Map).cast<String, Object?>();

/// 读 JSON 文本列为 List;NULL 返回空 List。
List<Object?> dbJsonList(Object? v) =>
    v == null ? <Object?>[] : jsonDecode(v as String) as List;

/// 编码为 JSON 文本(写入 TEXT 列或任务 payload/result)。
String jsonOf(Map<String, Object?> m) => jsonEncode(m);
