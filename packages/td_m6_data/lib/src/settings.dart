library;

import 'dart:convert';

import 'package:td_core/td_core.dart';

import 'db_util.dart';
import 'models.dart';

const Map<String, Object?> defaultSettings = {
  'units': 'metric',
  'mediaCopyPolicy': 'managed',
  'cloudMediaNetwork': 'wifi_only',
  'mapNetworkEnabled': true,
  'analysisProfile': 'default',
};

class SettingsQuery {
  final AppDatabase adb;
  const SettingsQuery(this.adb);

  SettingsSnapshot snapshot() {
    final values = <String, Object?>{...defaultSettings};
    var revision = 0;
    for (final row in adb.rows('SELECT * FROM settings ORDER BY key')) {
      values[row['key'] as String] = jsonDecode(row['value'] as String);
      final updated = dbInt(row['updated_at']) ?? 0;
      if (updated > revision) revision = updated;
    }
    return SettingsSnapshot(Map.unmodifiable(values), revision);
  }
}

class SettingsCommands {
  final AppDatabase adb;
  final EventBus bus;
  final NowMs now;
  final SettingsQuery query;
  SettingsCommands(this.adb, this.bus, this.query, {NowMs? clock})
      : now = clock ?? systemNowMs;

  SettingsSnapshot update(Map<String, Object?> patch, CommandContext ctx) {
    if (patch.isEmpty) return query.snapshot();
    final unknown =
        patch.keys.where((k) => !defaultSettings.containsKey(k)).toList();
    if (unknown.isNotEmpty) throw InvalidInput('未知设置项: ${unknown.join(', ')}');
    _validate(patch);
    final hash = _hash(jsonEncode(_sorted(patch)));
    final done = _completed(ctx.requestId, hash);
    if (done != null) {
      final j = jsonMap(done);
      return SettingsSnapshot(
          (j['values'] as Map).cast<String, Object?>(), dbInt(j['revision'])!);
    }
    final current = query.snapshot();
    if (ctx.expectedRevision != null &&
        ctx.expectedRevision != current.revision) {
      throw ConflictError(current.revision);
    }
    final clockValue = now();
    final ts = clockValue <= current.revision
        ? current.revision + 1
        : clockValue;
    adb.transaction(() {
      _begin(ctx.requestId, hash);
      for (final e in patch.entries) {
        adb.db.execute('''
          INSERT INTO settings (key, value, updated_at) VALUES (?, ?, ?)
          ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
        ''', [e.key, jsonEncode(e.value), ts]);
      }
      final result = query.snapshot();
      _finish(ctx.requestId, jsonEncode(result.toJson()));
    });
    final result = query.snapshot();
    bus.emit(AppEvent.settingsChanged,
        revision: result.revision, payload: patch);
    return result;
  }

  void _validate(Map<String, Object?> patch) {
    final units = patch['units'];
    if (units != null && units != 'metric' && units != 'imperial') {
      throw const InvalidInput('units 仅支持 metric / imperial');
    }
    final map = patch['mapNetworkEnabled'];
    if (map != null && map is! bool) {
      throw const InvalidInput('mapNetworkEnabled 必须为布尔值');
    }
  }

  Map<String, Object?> _sorted(Map<String, Object?> input) =>
      {for (final key in input.keys.toList()..sort()) key: input[key]};

  String? _completed(String requestId, String hash) {
    final rows = adb.rows(
        'SELECT input_hash, result_json FROM m6_cmd_dedupe WHERE request_id = ?',
        [requestId]);
    if (rows.isEmpty) return null;
    if (rows.first['input_hash'] != hash) {
      throw InvalidInput('同一 requestId 被复用于不同输入');
    }
    return dbText(rows.first['result_json']);
  }

  void _begin(String requestId, String hash) => adb.db.execute(
      'INSERT OR IGNORE INTO m6_cmd_dedupe (request_id, input_hash, created_at) VALUES (?, ?, ?)',
      [requestId, hash, now()]);
  void _finish(String requestId, String result) => adb.db.execute(
      'UPDATE m6_cmd_dedupe SET result_json = ? WHERE request_id = ?',
      [result, requestId]);
}

class PrivacyZones {
  final AppDatabase adb;
  final NowMs now;
  PrivacyZones(this.adb, {NowMs? clock}) : now = clock ?? systemNowMs;

  List<PrivacyZone> list() => adb
      .rows('SELECT * FROM privacy_zone ORDER BY created_at, id')
      .map(PrivacyZone.fromRow)
      .toList();

  PrivacyZone add(PrivacyZoneInput input, CommandContext ctx) {
    _validate(input);
    final id = newId('pz');
    final ts = now();
    adb.db.execute('''
      INSERT INTO privacy_zone (id, name, lat, lng, radius, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?)
    ''', [id, input.name?.trim(), input.lat, input.lng, input.radius, ts, ts]);
    return _get(id);
  }

  PrivacyZone update(String id, PrivacyZoneInput input, CommandContext ctx) {
    _validate(input);
    _get(id);
    adb.db.execute('''
      UPDATE privacy_zone SET name = ?, lat = ?, lng = ?, radius = ?, updated_at = ? WHERE id = ?
    ''', [input.name?.trim(), input.lat, input.lng, input.radius, now(), id]);
    return _get(id);
  }

  void remove(String id, CommandContext ctx) {
    _get(id);
    adb.db.execute('DELETE FROM privacy_zone WHERE id = ?', [id]);
  }

  PrivacyZone _get(String id) {
    final rows = adb.rows('SELECT * FROM privacy_zone WHERE id = ?', [id]);
    if (rows.isEmpty) throw InvalidInput('隐私区域不存在: $id');
    return PrivacyZone.fromRow(rows.first);
  }

  void _validate(PrivacyZoneInput i) {
    if (!i.lat.isFinite ||
        !i.lng.isFinite ||
        i.lat < -90 ||
        i.lat > 90 ||
        i.lng < -180 ||
        i.lng > 180) {
      throw const InvalidInput('隐私区域坐标无效');
    }
    if (!i.radius.isFinite || i.radius <= 0) {
      throw const InvalidInput('隐私区域半径必须大于 0');
    }
  }
}

String _hash(String value) {
  var h = 0xcbf29ce484222325;
  for (final b in utf8.encode(value)) {
    h ^= b;
    h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return h.toRadixString(16);
}
