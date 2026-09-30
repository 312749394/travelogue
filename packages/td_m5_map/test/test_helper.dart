library;

import 'dart:convert';
import 'dart:io';

import 'package:td_core/td_core.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:td_m2_track/td_m2_track.dart';
import 'package:td_m3_media/td_m3_media.dart';
import 'package:td_m4_journal/td_m4_journal.dart';
import 'package:td_m5_map/td_m5_map.dart';

const day = 1726963200000;
const minute = 60000;

class FakePlaces implements PlaceProvider {
  @override
  String get providerId => 'fake';
  bool fail = false;
  int searchCalls = 0;
  int resolveCalls = 0;

  @override
  PlaceCandidate resolve(Coordinate coordinate) {
    resolveCalls++;
    if (fail) throw const NetworkUnavailable('offline');
    return PlaceCandidate(
        coordinate: coordinate, displayName: '西湖', vendorPlaceId: 'west-lake');
  }

  @override
  List<PlaceCandidate> search(String query, {GeoBounds? bounds}) {
    searchCalls++;
    if (fail) throw const NetworkUnavailable('offline');
    return const [
      PlaceCandidate(
          coordinate: Coordinate(30.25, 120.15),
          displayName: '西湖',
          vendorPlaceId: 'west-lake')
    ];
  }
}

class Harness {
  final AppDatabase adb = AppDatabase.memory();
  late final EventBus bus;
  late final Directory root;
  late final FakePlaces provider;
  late final M5MapModule m5;
  var nowMs = day + 8 * 60 * minute;

  Harness() {
    adb.registerMigrations('m1', m1Migrations);
    adb.registerMigrations('m2', m2Migrations);
    adb.registerMigrations('m3', m3Migrations);
    adb.registerMigrations('m4', m4Migrations);
    bus = EventBus(clock: () => nowMs);
    root = Directory.systemTemp.createTempSync('td_m5_test_');
    provider = FakePlaces();
    m5 = M5MapModule(
        adb: adb,
        bus: bus,
        exportRoot: '${root.path}${Platform.pathSeparator}exports',
        placeProvider: provider,
        clock: () => nowMs);
    m5.migrate();
  }

  void dispose() {
    adb.close();
    root.deleteSync(recursive: true);
  }

  CommandContext ctx({int? expectedRevision}) => CommandContext(
      requestId: newRequestId(), expectedRevision: expectedRevision);

  String trip({String title = '杭州慢游'}) {
    final id = newId('trip');
    adb.db.execute('''
      INSERT INTO trip (id, title, phase, actual_start_utc, actual_end_utc,
        fallback_time_zone, revision, created_at, updated_at)
      VALUES (?, ?, 'finished', ?, ?, '+08:00', 1, ?, ?)
    ''', [id, title, day, day + 2 * Duration.millisecondsPerDay, nowMs, nowMs]);
    return id;
  }

  String analysis(String tripId) {
    final run = newId('run');
    adb.db.execute('''
      INSERT INTO analysis_run (id, trip_id, input_high_watermark, track_revision,
        correction_revision, algorithm_version, config_hash, range_start_utc,
        range_end_utc, state, created_at, updated_at)
      VALUES (?, ?, 10, 1, 0, 'test', 'cfg', ?, ?, 'ready', ?, ?)
    ''', [
      run,
      tripId,
      day,
      day + 2 * Duration.millisecondsPerDay,
      nowMs,
      nowMs
    ]);
    adb.db.execute(
        'INSERT INTO current_analysis VALUES (?, ?, ?)', [tripId, run, nowMs]);
    return run;
  }

  String segment(String runId, String tripId,
      {bool estimated = false,
      double distance = 1000,
      int start = day,
      int end = day + 30 * minute,
      List<List<double>>? geometry}) {
    final id = newId('seg');
    final points = geometry ??
        [
          [30.0, 120.0],
          [30.0, 120.001],
          [30.0, 120.002],
          [30.0, 120.003],
          [30.0, 120.004],
          [30.0, 120.005]
        ];
    adb.db.execute('''
      INSERT INTO segment (id, analysis_run_id, trip_id, source_anchor,
        start_utc, end_utc, geometry, distance, mode, mode_source,
        confidence, is_estimated, created_at)
      VALUES (?, ?, ?, '{}', ?, ?, ?, ?, 'walk', 'algorithm', 0.9, ?, ?)
    ''', [
      id,
      runId,
      tripId,
      start,
      end,
      jsonEncode(points),
      distance,
      estimated ? 1 : 0,
      nowMs
    ]);
    return id;
  }

  String stay(String runId, String tripId) {
    final id = newId('stay');
    adb.db.execute('''
      INSERT INTO stay (id, analysis_run_id, trip_id, source_anchor, arrival_utc,
        departure_utc, center_lat, center_lng, confidence, is_open, created_at)
      VALUES (?, ?, ?, '{}', ?, ?, 30.25, 120.15, 0.9, 0, ?)
    ''', [id, runId, tripId, day, day + 20 * minute, nowMs]);
    return id;
  }

  /// B01 回归:往 raw_track_point 插原始定位点。
  String rawPoint(String tripId,
      {double lat = 30.26,
      double lng = 120.16,
      int seq = 1,
      int? capturedAt}) {
    final id = newId('pt');
    final session = newId('sess');
    adb.db.execute('''
      INSERT INTO raw_track_point (id, trip_id, session_id, ingest_seq,
        captured_at_utc, received_at_utc, source_lat, source_lng, source_crs,
        lat, lng, created_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'WGS84', ?, ?, ?)
    ''', [
      id,
      tripId,
      session,
      seq,
      capturedAt ?? (day + seq * minute),
      nowMs,
      lat,
      lng,
      lat,
      lng,
      nowMs
    ]);
    return id;
  }

  String step(String tripId,
      {double lat = 30.25,
      double lng = 120.15,
      String visibility = 'visible',
      String status = 'confirmed',
      String? title}) {
    final id = newId('step');
    adb.db.execute('''
      INSERT INTO step (id, trip_id, title, body, start_utc, end_utc,
        time_quality, local_date, time_zone, lat, lng, place_name_snapshot,
        status, visibility, revision, created_at, updated_at)
      VALUES (?, ?, ?, '正文', ?, ?, 'known', '2024-09-22', '+08:00', ?, ?,
        '西湖', ?, ?, 1, ?, ?)
    ''', [
      id,
      tripId,
      title ?? '足迹',
      day,
      day + minute,
      lat,
      lng,
      status,
      visibility,
      nowMs,
      nowMs
    ]);
    return id;
  }

  String media(String tripId, String stepId, {bool ready = true}) {
    final media = newId('media');
    adb.db.execute('''
      INSERT INTO media_asset (id, trip_id, source_kind, source_ref, time_status,
        type, availability, created_at, updated_at)
      VALUES (?, ?, 'systemAlbum', ?, 'known', 'photo', 'localAccessible', ?, ?)
    ''', [media, tripId, 'ref-$media', nowMs, nowMs]);
    adb.db.execute('''
      INSERT INTO step_media (id, step_id, media_id, sort_order, is_cover, created_at)
      VALUES (?, ?, ?, 0, 1, ?)
    ''', [newId('sm'), stepId, media, nowMs]);
    if (ready) {
      adb.db.execute('''
        INSERT INTO managed_media (media_id, relative_path, content_hash, byte_size,
          copy_state, updated_at) VALUES (?, ?, 'hash', 10, 'ready', ?)
      ''', [media, 'media/$media.jpg', nowMs]);
    }
    return media;
  }
}
