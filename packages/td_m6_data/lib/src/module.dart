library;

import 'dart:io';

import 'package:td_core/td_core.dart';
import 'package:td_m1_recording/td_m1_recording.dart';

import 'adapters.dart';
import 'backup.dart';
import 'deletion.dart';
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
  late final BackupQuery backupQuery;
  late final BackupFlow backupFlow;
  late final RestoreFlow restoreFlow;
  late final TripDeletionFlow tripDeletionFlow;

  M6DataModule(
      {required this.adb,
      required this.bus,
      required String dataRoot,
      required String exportRoot,
      required String mapCacheRoot,
      String? databasePath,
      RestoreTarget? restoreTarget,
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
    final work = Directory('${root.path}${Platform.pathSeparator}m6_work')
      ..createSync(recursive: true);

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
    backupQuery = BackupQuery();
    backupFlow = BackupFlow(
        adb: adb, jobs: jobs, managedRoot: root, workRoot: work, clock: now);
    restoreFlow = RestoreFlow(
        adb: adb,
        jobs: jobs,
        backups: backupQuery,
        target: restoreTarget ?? const _UnavailableRestoreTarget(),
        workRoot: work,
        clock: now);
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

  /// 领取并执行一个待处理的 M6 任务(backup / restore / purge)。
  /// 执行器抛错时先把本轮领取的任务转为失败重试(仍非终态才处理,
  /// 执行器内部已自行 fail 的不重复),再原样上抛——否则按文档循环调用
  /// 的嵌入方会把任务永久卡在 running。
  bool runOnePendingJob() {
    var job = jobs.claimNext(kind: BackupFlow.jobKind);
    if (job != null) {
      try {
        backupFlow.execute(job);
      } catch (error) {
        _failIfRunning(job.jobId, error);
        rethrow;
      }
      return true;
    }
    job = jobs.claimNext(kind: RestoreFlow.jobKind);
    if (job != null) {
      try {
        restoreFlow.execute(job);
      } catch (error) {
        _failIfRunning(job.jobId, error);
        rethrow;
      }
      return true;
    }
    job = jobs.claimNext(kind: TripDeletionFlow.jobKind);
    if (job != null) {
      try {
        tripDeletionFlow.execute(job);
      } catch (error) {
        _failIfRunning(job.jobId, error);
        rethrow;
      }
      return true;
    }
    return false;
  }

  void _failIfRunning(String jobId, Object error) {
    final j = jobs.byId(jobId);
    if (j != null && !j.isTerminal) {
      jobs.fail(jobId, error.toString());
    }
  }
}

class _UnavailableRestoreTarget implements RestoreTarget {
  const _UnavailableRestoreTarget();

  @override
  void prepareForRestore() {
    throw const InvalidStateError('应用壳未提供整体恢复适配器');
  }

  @override
  void commitRestore(String stagedDatabasePath, String stagedMediaDirectory) {
    throw const InvalidStateError('应用壳未提供整体恢复适配器');
  }
}
