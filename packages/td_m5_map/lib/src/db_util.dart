library;

import 'dart:convert';

int? dbInt(Object? value) => switch (value) {
      null => null,
      int v => v,
      num v => v.toInt(),
      _ => int.tryParse(value.toString()),
    };

double? dbDouble(Object? value) => switch (value) {
      null => null,
      double v => v,
      num v => v.toDouble(),
      _ => double.tryParse(value.toString()),
    };

String? dbText(Object? value) => value?.toString();

Map<String, Object?> jsonMap(String value) =>
    (jsonDecode(value) as Map).cast<String, Object?>();

List<Object?> jsonList(String? value) =>
    value == null ? const [] : (jsonDecode(value) as List).cast<Object?>();
