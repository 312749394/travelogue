library;

import 'dart:io';

import 'package:td_core/td_core.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:td_m2_track/td_m2_track.dart';
import 'package:td_m3_media/td_m3_media.dart';
import 'package:td_m4_journal/td_m4_journal.dart';
import 'package:td_m5_map/td_m5_map.dart';
import 'package:td_m6_data/td_m6_data.dart';

class Harness {
  final AppDatabase adb = AppDatabase.memory();
  late final EventBus bus;
  late final Directory root;
  late final Directory dataRoot;
  late final Directory exportRoot;
  late final Directory mapRoot;
  late final M6DataModule m6;
  var nowMs = 1800000000000;

  Harness() {
    adb.registerMigrations('m1', m1Migrations);
    adb.registerMigrations('m2', m2Migrations);
    adb.registerMigrations('m3', m3Migrations);
    adb.registerMigrations('m4', m4Migrations);
    adb.registerMigrations('m5', m5Migrations);
    root = Directory.systemTemp.createTempSync('td_m6_test_');
    dataRoot = Directory('${root.path}${Platform.pathSeparator}data');
    exportRoot = Directory('${root.path}${Platform.pathSeparator}exports');
    mapRoot = Directory('${root.path}${Platform.pathSeparator}maps');
    bus = EventBus(clock: () => nowMs);
    m6 = M6DataModule(
        adb: adb,
        bus: bus,
        dataRoot: dataRoot.path,
        exportRoot: exportRoot.path,
        mapCacheRoot: mapRoot.path,
        clock: () => nowMs);
    m6.migrate();
  }

  void dispose() {
    adb.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  }

  CommandContext ctx({int? expectedRevision}) => CommandContext(
      requestId: newRequestId(), expectedRevision: expectedRevision);

  String trip({String title = '测试旅行'}) {
    final id = newId('trip');
    adb.db.execute('''
      INSERT INTO trip (id, title, phase, revision, created_at, updated_at)
      VALUES (?, ?, 'active', 1, ?, ?)
    ''', [id, title, nowMs, nowMs]);
    return id;
  }

  String step(String tripId) {
    final id = newId('step');
    adb.db.execute('''
      INSERT INTO step (id, trip_id, title, time_quality, local_date, status,
        visibility, revision, created_at, updated_at)
      VALUES (?, ?, '足迹', 'known', '2027-01-15', 'confirmed', 'visible', 1, ?, ?)
    ''', [id, tripId, nowMs, nowMs]);
    return id;
  }

  String media(String ownerTripId, List<String> stepIds,
      {bool available = true}) {
    final id = newId('media');
    adb.db.execute('''
      INSERT INTO media_asset (id, trip_id, source_kind, source_ref, time_status,
        type, availability, created_at, updated_at)
      VALUES (?, ?, 'manual_pick', ?, 'known', 'photo', 'localAccessible', ?, ?)
    ''', [id, ownerTripId, 'source-$id', nowMs, nowMs]);
    for (final stepId in stepIds) {
      adb.db.execute('''
        INSERT INTO step_media (id, step_id, media_id, sort_order, is_cover, created_at)
        VALUES (?, ?, ?, 0, 0, ?)
      ''', [newId('sm'), stepId, id, nowMs]);
    }
    if (available) {
      final mediaDir =
          Directory('${dataRoot.path}${Platform.pathSeparator}media')
            ..createSync(recursive: true);
      final file = File('${mediaDir.path}${Platform.pathSeparator}$id.jpg');
      file.writeAsBytesSync([1, 2, 3, 4, 5]);
      adb.db.execute('''
        INSERT INTO managed_media (media_id, relative_path, content_hash,
          byte_size, copy_state, updated_at)
        VALUES (?, ?, 'test-hash', 5, 'ready', ?)
      ''', [id, 'media/$id.jpg', nowMs]);
    }
    return id;
  }

  void activeSession(String tripId) {
    adb.db.execute('''
      INSERT INTO recording_session (id, trip_id, state, desired_state,
        operation_id, created_at, updated_at)
      VALUES (?, ?, 'recording', 'recording', ?, ?, ?)
    ''', [newId('session'), tripId, newId('op'), nowMs, nowMs]);
  }
}
