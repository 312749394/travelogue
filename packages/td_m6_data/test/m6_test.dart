import 'dart:io';

import 'package:td_core/td_core.dart';
import 'package:td_m6_data/td_m6_data.dart';
import 'package:test/test.dart';

import 'test_helper.dart';

void main() {
  group('设置、隐私与空间', () {
    test('设置更新可幂等，并发布变更事件', () {
      final h = Harness();
      addTearDown(h.dispose);
      final events = <AppEvent>[];
      h.bus.subscribe(events.add, kind: AppEvent.settingsChanged);
      final ctx = h.ctx(expectedRevision: 0);
      final result = h.m6.settingsCommands.update({'units': 'imperial'}, ctx);
      expect(result.values['units'], 'imperial');
      expect(h.m6.settingsCommands.update({'units': 'imperial'}, ctx).revision,
          result.revision);
      expect(events, hasLength(1));
      expect(() => h.m6.settingsCommands.update({'units': 'unknown'}, h.ctx()),
          throwsA(isA<InvalidInput>()));
    });

    test('隐私区域校验及增删改', () {
      final h = Harness();
      addTearDown(h.dispose);
      final zone = h.m6.privacyZones.add(
          const PrivacyZoneInput(name: '家', lat: 30, lng: 120, radius: 200),
          h.ctx());
      expect(h.m6.privacyZones.list().single.name, '家');
      expect(
          h.m6.privacyZones
              .update(
                  zone.id,
                  const PrivacyZoneInput(
                      name: '住所', lat: 30, lng: 120, radius: 300),
                  h.ctx())
              .radius,
          300);
      h.m6.privacyZones.remove(zone.id, h.ctx());
      expect(h.m6.privacyZones.list(), isEmpty);
      expect(
          () => h.m6.privacyZones.add(
              const PrivacyZoneInput(lat: 100, lng: 0, radius: 10), h.ctx()),
          throwsA(isA<InvalidInput>()));
    });

    test('清理只删可重建缓存，不删托管媒体', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final media = h.media(trip, [h.step(trip)]);
      final managed = File(
          '${h.dataRoot.path}${Platform.pathSeparator}media${Platform.pathSeparator}$media.jpg');
      final cacheFiles = [
        File(
            '${h.dataRoot.path}${Platform.pathSeparator}thumbs${Platform.pathSeparator}a.jpg'),
        File('${h.exportRoot.path}${Platform.pathSeparator}a.svg'),
        File('${h.mapRoot.path}${Platform.pathSeparator}a.tile'),
      ];
      for (final file in cacheFiles) {
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync([1, 2, 3]);
      }
      final result =
          h.m6.storageCommands.clearRebuildableCache(CacheScope.all, h.ctx());
      expect(result.removedFiles, 3);
      expect(result.freedBytes, 9);
      expect(managed.existsSync(), isTrue);
    });
  });

  group('备份与恢复退役兼容', () {
    /// 用指定 kind 和状态种一颗"旧版本遗留任务"。
    Job seedLegacyJob(Harness h, String kind, JobState target) {
      final job =
          h.m6.jobs.enqueue(kind: kind, dedupeKey: '$kind-${newId('seed')}');
      switch (target) {
        case JobState.queued:
          return job;
        case JobState.running:
          return h.m6.jobs.claimNext(kind: kind)!;
        case JobState.waiting:
          h.m6.jobs.claimNext(kind: kind);
          h.m6.jobs.waitFor(job.jobId, h.nowMs + 60000);
          return h.m6.jobs.byId(job.jobId)!;
        case JobState.succeeded:
          h.m6.jobs.claimNext(kind: kind);
          h.m6.jobs.complete(job.jobId);
          return h.m6.jobs.byId(job.jobId)!;
        case JobState.failed:
          h.m6.jobs.claimNext(kind: kind);
          h.m6.jobs.fail(job.jobId, 'old error', maxAttempts: 1);
          return h.m6.jobs.byId(job.jobId)!;
        case JobState.cancelled:
          h.m6.jobs.requestCancel(job.jobId);
          return h.m6.jobs.byId(job.jobId)!;
      }
    }

    Map<String, Object?> jobRow(Harness h, Job job) =>
        h.adb.rows('SELECT * FROM job WHERE job_id = ?', [job.jobId]).single;

    test('只终结两个旧 kind 的非终态任务,其他 kind 不受影响', () {
      final h = Harness();
      addTearDown(h.dispose);
      final legacy = <Job>[];
      for (final kind in LegacyJobRetirement.retiredKinds) {
        legacy.add(seedLegacyJob(h, kind, JobState.queued));
        legacy.add(seedLegacyJob(h, kind, JobState.running));
        legacy.add(seedLegacyJob(h, kind, JobState.waiting));
        legacy.add(seedLegacyJob(h, kind, JobState.succeeded));
        legacy.add(seedLegacyJob(h, kind, JobState.failed));
        legacy.add(seedLegacyJob(h, kind, JobState.cancelled));
      }
      // 其他 kind 的任务:导出、复制、永久删除各一,都处于可执行状态。
      final others = <Job>[
        seedLegacyJob(h, 'm5_export', JobState.queued),
        seedLegacyJob(h, 'm3_copy', JobState.waiting),
        seedLegacyJob(h, 'm6_purge', JobState.running),
      ];
      final before = {
        for (final j in others) j.jobId: jobRow(h, j),
      };

      final retired = h.m6.retireLegacyJobs();
      expect(retired, 6, reason: '每 kind 3 个非终态,共 6 个');

      for (final job in legacy) {
        final row = jobRow(h, job);
        if (job.state == JobState.succeeded ||
            job.state == JobState.failed ||
            job.state == JobState.cancelled) {
          expect(row['state'], job.state.name,
              reason: '既有终态保持原样:${job.kind}/${job.state.name}');
          expect(row['last_error'] == LegacyJobRetirement.reasonCode, isFalse,
              reason: '既有终态不写退役原因码');
        } else {
          expect(row['state'], 'cancelled',
              reason: '非终态必须终结:${job.kind}/${job.state.name}');
          expect(row['cancel_requested'], 1);
          expect(row['next_run_at'], isNull, reason: '清除计划唤醒时间');
          expect(row['last_error'], LegacyJobRetirement.reasonCode);
          expect(row['updated_at'], h.nowMs);
        }
      }
      for (final job in others) {
        final row = jobRow(h, job);
        expect(row['state'], before[job.jobId]!['state'],
            reason: '其他 kind 不受影响:${job.kind}');
      }
      // 退役后的旧任务不能再被认领。
      for (final kind in LegacyJobRetirement.retiredKinds) {
        expect(h.m6.jobs.claimNext(kind: kind), isNull);
      }
    });

    test('连续调用两次结果一致,停止的旧任务不会重新等待', () {
      final h = Harness();
      addTearDown(h.dispose);
      seedLegacyJob(h, 'm6_backup', JobState.queued);
      seedLegacyJob(h, 'm6_restore', JobState.waiting);

      expect(h.m6.retireLegacyJobs(), 2);
      expect(h.m6.retireLegacyJobs(), 0, reason: '幂等:第二次没有非终态可终结');
      expect(
          h.adb.rows(
              "SELECT COUNT(*) AS c FROM job WHERE kind IN ('m6_backup','m6_restore') AND state IN ('queued','running','waiting')"),
          [
            {'c': 0}
          ]);
    });

    test('backup_record/restore_record 历史表与历史行保留只读', () {
      final h = Harness();
      addTearDown(h.dispose);
      const planJson = '{"planId":"backup-old-1"}';
      const restorePlanJson = '{"planId":"restore-old-1"}';
      h.adb.db.execute('''
        INSERT INTO backup_record (id, plan_json, state, created_at, updated_at)
        VALUES ('backup-old-1', ?, 'succeeded', ?, ?)
      ''', [planJson, h.nowMs, h.nowMs]);
      h.adb.db.execute('''
        INSERT INTO restore_record (id, backup_file, plan_json, state,
          created_at, updated_at)
        VALUES ('restore-old-1', '/tmp/old.zip', ?, 'failed', ?, ?)
      ''', [restorePlanJson, h.nowMs, h.nowMs]);
      seedLegacyJob(h, 'm6_backup', JobState.running);

      h.m6.retireLegacyJobs();

      final backupRow = h.adb.rows(
          'SELECT * FROM backup_record WHERE id = ?', ['backup-old-1']).single;
      expect(backupRow['plan_json'], planJson);
      expect(backupRow['state'], 'succeeded', reason: '历史行状态不被重写');
      final restoreRow = h.adb.rows('SELECT * FROM restore_record WHERE id = ?',
          ['restore-old-1']).single;
      expect(restoreRow['plan_json'], restorePlanJson);
      expect(restoreRow['state'], 'failed', reason: '历史行状态不被重写');
    });

    test('新版本不再自动创建备份/恢复工作目录', () {
      final h = Harness();
      addTearDown(h.dispose);
      expect(
          Directory('${h.dataRoot.path}${Platform.pathSeparator}m6_work')
              .existsSync(),
          isFalse,
          reason: '旧版会创建 m6_work,新版不再创建');
      expect(
          Directory('${h.dataRoot.path}${Platform.pathSeparator}backups')
              .existsSync(),
          isFalse,
          reason: '旧版运行时创建 backups,新版不再创建');
    });

    test('runOnePendingJob 不再领取旧 kind 任务,只执行永久删除', () {
      final h = Harness();
      addTearDown(h.dispose);
      final legacy = seedLegacyJob(h, 'm6_backup', JobState.queued);
      expect(h.m6.runOnePendingJob(), isFalse, reason: 'runner 已删除备份/恢复执行分支');
      expect(h.m6.jobs.byId(legacy.jobId)!.state, JobState.queued,
          reason: '旧任务不被 runner 认领,留待启动退役处理');
    });
  });

  group('删除协调', () {
    test('永久删除执行器抛错时任务转为等待重试,不残留 running', () {
      final h = Harness();
      addTearDown(h.dispose);
      final job = h.m6.jobs.enqueue(
        kind: TripDeletionFlow.jobKind,
        dedupeKey: 'm6_purge:bad-payload',
        payload: '{not json',
      );

      expect(() => h.m6.runOnePendingJob(), throwsFormatException);
      final failed = h.m6.jobs.byId(job.jobId)!;
      expect(failed.state, JobState.waiting);
      expect(failed.lastError, isNotEmpty);
      expect(failed.attempts, 1);
      expect(failed.nextRunAtMs, greaterThan(h.nowMs));
    });

    test('永久删除执行器已经终结失败时,不再重复处理', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final job = h.m6.jobs.enqueue(
        kind: TripDeletionFlow.jobKind,
        dedupeKey: 'm6_purge:live-trip',
        tripId: trip,
        payload: '{"tripId":"$trip"}',
      );

      expect(() => h.m6.runOnePendingJob(), throwsA(isA<InvalidStateError>()));
      final failed = h.m6.jobs.byId(job.jobId)!;
      expect(failed.state, JobState.failed);
      expect(failed.lastError, '旅行不在回收站');
      expect(failed.attempts, 1);
      expect(
          h.adb.rows('SELECT id FROM trip WHERE id = ?', [trip]), isNotEmpty);
    });

    test('永久删除保留其他旅行共享媒体，最后一个引用删除后再清理', () async {
      final h = Harness();
      addTearDown(h.dispose);
      final tripA = h.trip(title: 'A');
      final tripB = h.trip(title: 'B');
      final stepA = h.step(tripA);
      final stepB = h.step(tripB);
      final media = h.media(tripA, [stepA, stepB]);
      final mediaFile = File(
          '${h.dataRoot.path}${Platform.pathSeparator}media${Platform.pathSeparator}$media.jpg');

      await h.m6.tripDeletionFlow.trash(tripA, h.ctx());
      h.m6.tripDeletionFlow.purge(tripA, h.ctx());
      expect(h.m6.runOnePendingJob(), isTrue);
      expect(h.adb.rows('SELECT id FROM trip WHERE id = ?', [tripA]), isEmpty);
      expect(mediaFile.existsSync(), isTrue);
      expect(
          h.adb.rows('SELECT trip_id FROM media_asset WHERE id = ?',
              [media]).single['trip_id'],
          isNull);

      await h.m6.tripDeletionFlow.trash(tripB, h.ctx());
      h.m6.tripDeletionFlow.purge(tripB, h.ctx());
      expect(h.m6.runOnePendingJob(), isTrue);
      expect(mediaFile.existsSync(), isFalse);
      expect(h.adb.rows('SELECT id FROM media_asset WHERE id = ?', [media]),
          isEmpty);
    });

    test('永久删除防护:未关闭会话拒绝 trash 与 purge,会话关闭后可清除', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final media = h.media(trip, [h.step(trip)]);
      h.activeSession(trip);

      // M1 trash 入口拒绝;M6 协同路径继承该防护。
      expect(() => h.m6.tripDeletionFlow.trash(trip, h.ctx()),
          throwsA(isA<InvalidStateError>()));

      // 直接置 deleted_at 模拟已进入回收站的遗留状态:purge 入队仍被拒。
      h.adb.db.execute(
          'UPDATE trip SET deleted_at = ? WHERE id = ?', [h.nowMs, trip]);
      expect(() => h.m6.tripDeletionFlow.purge(trip, h.ctx()),
          throwsA(isA<InvalidStateError>()));
      expect(h.m6.runOnePendingJob(), isFalse, reason: '没有任务被入队');
      expect(h.adb.rows('SELECT id FROM trip WHERE id = ?', [trip]), isNotEmpty,
          reason: '拒绝路径不得删除任何数据');

      // 会话关闭后可正常清除,会话行与媒体一并清理。
      h.adb.db.execute(
          "UPDATE recording_session SET state = 'stopped', desired_state = 'stopped' WHERE trip_id = ?",
          [trip]);
      h.m6.tripDeletionFlow.purge(trip, h.ctx());
      expect(h.m6.runOnePendingJob(), isTrue);
      expect(h.adb.rows('SELECT id FROM trip WHERE id = ?', [trip]), isEmpty);
      expect(
          h.adb.rows(
              'SELECT id FROM recording_session WHERE trip_id = ?', [trip]),
          isEmpty);
      expect(h.adb.rows('SELECT id FROM media_asset WHERE id = ?', [media]),
          isEmpty);
    });
  });

  group('M6 扩展边界与鲁棒性验证', () {
    test('隐私区域越界坐标与非正半径拒绝', () {
      final h = Harness();
      addTearDown(h.dispose);
      expect(
          () => h.m6.privacyZones.add(
              const PrivacyZoneInput(lat: 30, lng: 120, radius: 0), h.ctx()),
          throwsA(isA<InvalidInput>()));
      expect(
          () => h.m6.privacyZones.add(
              const PrivacyZoneInput(lat: 30, lng: 120, radius: -50), h.ctx()),
          throwsA(isA<InvalidInput>()));
      expect(
          () => h.m6.privacyZones.update('non-existent-zone',
              const PrivacyZoneInput(lat: 30, lng: 120, radius: 100), h.ctx()),
          throwsA(isA<InvalidInput>()));
    });

    test('缓存目录不存在时清理不报错，存储统计正常返回', () {
      final h = Harness();
      addTearDown(h.dispose);
      final clean =
          h.m6.storageCommands.clearRebuildableCache(CacheScope.all, h.ctx());
      expect(clean.removedFiles, 0);
      expect(clean.freedBytes, 0);

      final usage = h.m6.storageQuery.usage();
      expect(usage.totalBytes, greaterThanOrEqualTo(0));
      expect(usage.databaseBytes, greaterThanOrEqualTo(0));
    });

    group('B03 数据库空间统计含 WAL/SHM', () {
      StorageQuery _query(String? dbPath, Directory root) => StorageQuery(
            databasePath: dbPath,
            mediaRoot: root,
            thumbnailRoot: root,
            exportRoot: root,
            mapCacheRoot: root,
          );

      void _write(File f, int size) {
        f.writeAsBytesSync(List.filled(size, 1));
      }

      test('主库+WAL+SHM 三者合计', () {
        final root = Directory.systemTemp.createTempSync('td_b03_');
        addTearDown(() => root.deleteSync(recursive: true));
        final db = File('${root.path}/app.db');
        _write(db, 4096);
        _write(File('${root.path}/app.db-wal'), 1900000);
        _write(File('${root.path}/app.db-shm'), 32768);
        final usage = _query(db.path, root).usage();
        expect(usage.databaseBytes, 4096 + 1900000 + 32768);
      });

      test('仅主库时等于主库大小', () {
        final root = Directory.systemTemp.createTempSync('td_b03_');
        addTearDown(() => root.deleteSync(recursive: true));
        final db = File('${root.path}/app.db');
        _write(db, 8192);
        final usage = _query(db.path, root).usage();
        expect(usage.databaseBytes, 8192);
      });

      test('databasePath 为 null 时为 0', () {
        final root = Directory.systemTemp.createTempSync('td_b03_');
        addTearDown(() => root.deleteSync(recursive: true));
        final usage = _query(null, root).usage();
        expect(usage.databaseBytes, 0);
      });

      test('主库不存在但 WAL 残留时仍计 WAL', () {
        final root = Directory.systemTemp.createTempSync('td_b03_');
        addTearDown(() => root.deleteSync(recursive: true));
        _write(File('${root.path}/app.db-wal'), 1000);
        final usage = _query('${root.path}/app.db', root).usage();
        expect(usage.databaseBytes, 1000);
      });
    });

    test('旅行回收站软删除、恢复与未进回收站时拒绝清除', () async {
      final h = Harness();
      addTearDown(h.dispose);
      final tripId = h.trip(title: '测试旅行');

      expect(() => h.m6.tripDeletionFlow.purge(tripId, h.ctx()),
          throwsA(isA<InvalidStateError>()));

      await h.m6.tripDeletionFlow.trash(tripId, h.ctx());
      final trashed =
          h.adb.rows('SELECT deleted_at FROM trip WHERE id = ?', [tripId]);
      expect(trashed.first['deleted_at'], isNotNull);

      await h.m6.tripDeletionFlow.restore(tripId, h.ctx());
      final restored =
          h.adb.rows('SELECT deleted_at FROM trip WHERE id = ?', [tripId]);
      expect(restored.first['deleted_at'], isNull);
    });
  });
}
