library;

import 'dart:io';

import 'package:td_core/td_core.dart';
import 'package:td_m1_recording/td_m1_recording.dart';

import 'deletion.dart';
import 'legacy_job_retirement.dart';
import 'migrations.dart';
import 'settings.dart';
import 'storage.dart';

class M6DataModule {
  final AppDatabase adb;
  final EventBus bus;
  final NowMs now;
  late final JobQueue jobs;
  late final SettingsQuery settingsQuery;
  late final SettingsCommands settingsCommands;
  late final PrivacyZones privacyZones;
  late final StorageQuery storageQuery;
  late final StorageCommands storageCommands;
  late final TripDeletionFlow tripDeletionFlow;

  M6DataModule(
      {required this.adb,
      required this.bus,
      required String dataRoot,
      required String exportRoot,
      required String mapCacheRoot,
      String? databasePath,
      NowMs? clock})
      : now = clock ?? systemNowMs {
    adb.registerMigrations('m6', m6Migrations);
    jobs = JobQueue(adb, clock: now);
    final root = Directory(dataRoot)..createSync(recursive: true);
    final media = Directory('${root.path}${Platform.pathSeparator}media')
      ..createSync(recursive: true);
    final thumbs = Directory('${root.path}${Platform.pathSeparator}thumbs')
      ..createSync(recursive: true);
    final exports = Directory(exportRoot)..createSync(recursive: true);
    final maps = Directory(mapCacheRoot)..createSync(recursive: true);

    settingsQuery = SettingsQuery(adb);
    settingsCommands = SettingsCommands(adb, bus, settingsQuery, clock: now);
    privacyZones = PrivacyZones(adb, clock: now);
    storageQuery = StorageQuery(
        databasePath: databasePath,
        mediaRoot: media,
        thumbnailRoot: thumbs,
        exportRoot: exports,
        mapCacheRoot: maps);
    storageCommands = StorageCommands(
        thumbnailRoot: thumbs, exportRoot: exports, mapCacheRoot: maps);
    final tripCommands =
        TripCommands(adb: adb, now: now, dedupe: DedupeStore(adb, clock: now));
    tripDeletionFlow = TripDeletionFlow(
        adb: adb,
        jobs: jobs,
        bus: bus,
        trips: tripCommands,
        managedRoot: root,
        clock: now);
  }

  void migrate({void Function(String owner, int version)? onApplied}) =>
      adb.migrate(onApplied: onApplied);

  /// 升级兼容:停用旧版本遗留的备份/整体恢复任务(见 legacy_job_retirement)。
  /// 必须在 migrate() 之后、任何任务恢复或调度之前调用一次;幂等。
  /// 返回本次终结的遗留任务数。
  int retireLegacyJobs() => LegacyJobRetirement.retire(jobs);

  bool runOnePendingJob() {
    final job = jobs.claimNext(kind: TripDeletionFlow.jobKind);
    if (job != null) {
      tripDeletionFlow.execute(job);
      return true;
    }
    return false;
  }
}
