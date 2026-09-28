library;

import 'dart:convert';

int? dbInt(Object? value) => switch (value) {
      null => null,
      int v => v,
      num v => v.toInt(),
      _ => int.tryParse(value.toString()),
    };
String? dbText(Object? value) => value?.toString();
double? dbDouble(Object? value) => switch (value) {
      null => null,
      num v => v.toDouble(),
      _ => double.tryParse(value.toString()),
    };
Map<String, Object?> jsonMap(String value) =>
    (jsonDecode(value) as Map).cast<String, Object?>();
