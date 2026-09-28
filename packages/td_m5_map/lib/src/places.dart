library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:td_core/td_core.dart';

import 'adapters.dart';
import 'db_util.dart';
import 'models.dart';

class PlaceSearch {
  final AppDatabase adb;
  final PlaceProvider? provider;
  final NowMs now;
  final Duration cacheTtl;

  PlaceSearch(
      {required this.adb,
      this.provider,
      NowMs? clock,
      this.cacheTtl = const Duration(days: 7)})
      : now = clock ?? systemNowMs;

  PlaceSearchResult search(String query,
      {GeoBounds? bounds,
      PlaceNetworkPolicy networkPolicy = PlaceNetworkPolicy.online}) {
    final q = query.trim();
    if (q.isEmpty) throw const InvalidInput('地点搜索词不能为空');
    final key = _key('search', '$q:${jsonEncode(bounds?.toJson())}');
    final cached = _cachedList(key);
    if (networkPolicy == PlaceNetworkPolicy.cacheOnly) {
      return PlaceSearchResult(cached.$1, fromCache: true, stale: cached.$2);
    }
    final p = provider;
    if (p == null) {
      if (cached.$1.isNotEmpty) {
        return PlaceSearchResult(cached.$1, fromCache: true, stale: cached.$2);
      }
      throw const NetworkUnavailable('未配置在线地点供应商');
    }
    try {
      final items = p.search(q, bounds: bounds);
      _putCache(key, [for (final i in items) i.toJson()]);
      return PlaceSearchResult(items, fromCache: false);
    } on AppException {
      if (cached.$1.isNotEmpty) {
        return PlaceSearchResult(cached.$1, fromCache: true, stale: true);
      }
      rethrow;
    }
  }

  String _key(String op, String input) =>
      '${provider?.providerId ?? 'none'}:$op:${_stableHash(input)}';

  (List<PlaceCandidate>, bool) _cachedList(String key) {
    final rows = adb.rows(
        'SELECT response, expires_at_utc FROM place_query_cache WHERE query_key = ?',
        [key]);
    if (rows.isEmpty) return (const [], false);
    final decoded = jsonDecode(rows.first['response'] as String) as List;
    return (
      [
        for (final v in decoded)
          PlaceCandidate.fromJson((v as Map).cast<String, Object?>())
      ],
      dbInt(rows.first['expires_at_utc'])! < now()
    );
  }

  void _putCache(String key, Object response) {
    final ts = now();
    adb.db.execute('''
      INSERT INTO place_query_cache (query_key, response, fetched_at_utc, expires_at_utc)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(query_key) DO UPDATE SET response = excluded.response,
        fetched_at_utc = excluded.fetched_at_utc,
        expires_at_utc = excluded.expires_at_utc
    ''', [key, jsonEncode(response), ts, ts + cacheTtl.inMilliseconds]);
  }
}

class PlaceResolver {
  final AppDatabase adb;
  final PlaceProvider? provider;
  final NowMs now;
  final Duration cacheTtl;

  PlaceResolver(
      {required this.adb,
      this.provider,
      NowMs? clock,
      this.cacheTtl = const Duration(days: 30)})
      : now = clock ?? systemNowMs;

  PlaceResolution resolve(Coordinate coordinate,
      {PlaceNetworkPolicy networkPolicy = PlaceNetworkPolicy.online}) {
    _validateCoordinate(coordinate);
    final manual = _nearestManual(coordinate);
    if (manual != null) {
      return PlaceResolution(
          candidate: PlaceCandidate(
              coordinate: manual.coordinate,
              displayName: manual.displayName,
              vendorPlaceId: manual.vendorPlaceId,
              source: 'manual'),
          fromCache: true);
    }
    final key = '${provider?.providerId ?? 'none'}:resolve:'
        '${coordinate.lat.toStringAsFixed(5)},${coordinate.lng.toStringAsFixed(5)}';
    final cached = _cached(key);
    if (networkPolicy == PlaceNetworkPolicy.cacheOnly) {
      return PlaceResolution(
          candidate: cached,
          fromCache: cached != null,
          unavailable: cached == null);
    }
    final p = provider;
    if (p == null) {
      return PlaceResolution(
          candidate: cached,
          fromCache: cached != null,
          unavailable: cached == null);
    }
    try {
      final value = p.resolve(coordinate);
      final ts = now();
      adb.db.execute('''
        INSERT INTO place_query_cache (query_key, response, fetched_at_utc, expires_at_utc)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(query_key) DO UPDATE SET response = excluded.response,
          fetched_at_utc = excluded.fetched_at_utc,
          expires_at_utc = excluded.expires_at_utc
      ''', [key, jsonEncode(value.toJson()), ts, ts + cacheTtl.inMilliseconds]);
      return PlaceResolution(candidate: value);
    } on AppException {
      if (cached != null) {
        return PlaceResolution(candidate: cached, fromCache: true);
      }
      return const PlaceResolution(unavailable: true);
    }
  }

  PlaceCandidate? _cached(String key) {
    final rows = adb.rows(
        'SELECT response FROM place_query_cache WHERE query_key = ?', [key]);
    return rows.isEmpty
        ? null
        : PlaceCandidate.fromJson(jsonMap(rows.first['response'] as String));
  }

  Place? _nearestManual(Coordinate coordinate) {
    Place? best;
    var bestDistance = double.infinity;
    for (final row in adb.rows('SELECT * FROM place WHERE is_manual = 1')) {
      final place = Place.fromRow(row);
      final d = geoDistanceMeters(coordinate, place.coordinate);
      if (d <= 50 && d < bestDistance) {
        best = place;
        bestDistance = d;
      }
    }
    return best;
  }
}

class Places {
  final AppDatabase adb;
  final NowMs now;
  Places(this.adb, {NowMs? clock}) : now = clock ?? systemNowMs;

  Place createCustom(CustomPlaceInput input, CommandContext ctx) {
    _validateCoordinate(input.coordinate);
    final name = input.displayName.trim();
    if (name.isEmpty) throw const InvalidInput('地点名称不能为空');
    final hash = _stableHash(
        'create:${input.coordinate.lat}:${input.coordinate.lng}:$name');
    final done = _dedupe(ctx.requestId, hash);
    if (done != null) return Place.fromRow(jsonMap(done));
    final ts = now();
    final id = newId('plc');
    adb.transaction(() {
      _begin(ctx.requestId, hash);
      adb.db.execute('''
        INSERT INTO place (id, lat, lng, display_name, source, vendor_place_id,
          is_manual, revision, created_at, updated_at)
        VALUES (?, ?, ?, ?, 'manual', NULL, 1, 1, ?, ?)
      ''', [id, input.coordinate.lat, input.coordinate.lng, name, ts, ts]);
      _complete(ctx.requestId,
          jsonEncode(adb.rows('SELECT * FROM place WHERE id = ?', [id]).first));
    });
    return get(id);
  }

  Place rename(String placeId, String displayName, CommandContext ctx) {
    final name = displayName.trim();
    if (name.isEmpty) throw const InvalidInput('地点名称不能为空');
    final hash = _stableHash('rename:$placeId:$name');
    final done = _dedupe(ctx.requestId, hash);
    if (done != null) return Place.fromRow(jsonMap(done));
    final current = get(placeId);
    if (ctx.expectedRevision != null &&
        ctx.expectedRevision != current.revision) {
      throw ConflictError(current.revision);
    }
    adb.transaction(() {
      _begin(ctx.requestId, hash);
      adb.db.execute('''
        UPDATE place SET display_name = ?, source = 'manual', is_manual = 1,
          revision = revision + 1, updated_at = ? WHERE id = ?
      ''', [name, now(), placeId]);
      _complete(
          ctx.requestId,
          jsonEncode(
              adb.rows('SELECT * FROM place WHERE id = ?', [placeId]).first));
    });
    return get(placeId);
  }

  Place get(String id) {
    final rows = adb.rows('SELECT * FROM place WHERE id = ?', [id]);
    if (rows.isEmpty) throw InvalidInput('地点不存在: $id');
    return Place.fromRow(rows.first);
  }

  String? _dedupe(String requestId, String hash) {
    final rows = adb.rows(
        'SELECT input_hash, result_json FROM m5_cmd_dedupe WHERE request_id = ?',
        [requestId]);
    if (rows.isEmpty) return null;
    if (rows.first['input_hash'] != hash) {
      throw InvalidInput('同一 requestId 被复用于不同输入');
    }
    return dbText(rows.first['result_json']);
  }

  void _begin(String requestId, String hash) => adb.db.execute(
      'INSERT OR IGNORE INTO m5_cmd_dedupe (request_id, input_hash, created_at) VALUES (?, ?, ?)',
      [requestId, hash, now()]);
  void _complete(String requestId, String result) => adb.db.execute(
      'UPDATE m5_cmd_dedupe SET result_json = ? WHERE request_id = ?',
      [result, requestId]);
}

void _validateCoordinate(Coordinate c) {
  if (!c.lat.isFinite ||
      !c.lng.isFinite ||
      c.lat < -90 ||
      c.lat > 90 ||
      c.lng < -180 ||
      c.lng > 180) {
    throw const InvalidInput('坐标超出 WGS84 有效范围');
  }
}

double geoDistanceMeters(Coordinate a, Coordinate b) {
  const radius = 6371000.0;
  double rad(double v) => v * math.pi / 180;
  final dLat = rad(b.lat - a.lat);
  final dLng = rad(b.lng - a.lng);
  final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(rad(a.lat)) *
          math.cos(rad(b.lat)) *
          math.sin(dLng / 2) *
          math.sin(dLng / 2);
  return radius * 2 * math.atan2(math.sqrt(h), math.sqrt(1 - h));
}

String _stableHash(String value) {
  var h = 0xcbf29ce484222325;
  for (final b in utf8.encode(value)) {
    h ^= b;
    h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return h.toRadixString(16);
}
