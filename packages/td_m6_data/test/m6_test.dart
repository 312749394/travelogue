import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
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

  group('完整备份与校验', () {
    test('生成包含快照、媒体、清单和校验和的可校验 ZIP', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final media = h.media(trip, [h.step(trip)]);
      final file = h.makeBackup();
      final validation = h.m6.backupQuery.validate(file);
      expect(validation.valid, isTrue);
      expect(validation.complete, isTrue);
      expect(validation.manifest!['tripCount'], 1);
      final archive = ZipDecoder().decodeBytes(File(file).readAsBytesSync());
      expect(
          archive.files.map((f) => f.name),
          containsAll([
            'manifest.json',
            'checksums.json',
            'database.sqlite',
            'media/$media.jpg'
          ]));
    });

    test('执行时按快照复核:preflight 后新关联的媒体进入备份', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      h.media(trip, [h.step(trip)]);
      final plan = h.m6.backupFlow
          .preflight(BackupOptions(outputDirectory: h.backupRoot.path));
      final lateMedia = h.media(trip, [h.step(trip)]);
      expect(plan.media.map((m) => m.mediaId), isNot(contains(lateMedia)),
          reason: '前提:preflight 冻结的清单里还没有它');

      h.m6.backupFlow.create(plan.planId, h.ctx());
      expect(h.m6.runOnePendingJob(), isTrue);
      final file = h.adb.rows(
          'SELECT file_name FROM backup_record WHERE id = ?',
          [plan.planId]).first['file_name'] as String;
      final validation = h.m6.backupQuery.validate(file);
      expect(validation.valid, isTrue);
      expect(validation.complete, isTrue,
          reason: '快照库引用的媒体都有文件,必须标记完整');
      final archive = ZipDecoder().decodeBytes(File(file).readAsBytesSync());
      expect(archive.files.map((f) => f.name),
          contains('media/$lateMedia.jpg'),
          reason: 'preflight 之后索引的媒体必须进备份,否则还原后引用悬空');
    });

    test('执行时按快照复核:已删除的媒体不再打包且不算缺失', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final doomed = h.media(trip, [h.step(trip)]);
      final plan = h.m6.backupFlow
          .preflight(BackupOptions(outputDirectory: h.backupRoot.path));
      expect(plan.media.map((m) => m.mediaId), contains(doomed));

      // preflight 与执行之间,该媒体被删除流程清理。
      h.adb.db.execute('DELETE FROM step_media WHERE media_id = ?', [doomed]);
      h.adb.db.execute('DELETE FROM managed_media WHERE media_id = ?', [doomed]);
      h.adb.db.execute('DELETE FROM media_asset WHERE id = ?', [doomed]);

      h.m6.backupFlow.create(plan.planId, h.ctx());
      expect(h.m6.runOnePendingJob(), isTrue);
      final file = h.adb.rows(
          'SELECT file_name FROM backup_record WHERE id = ?',
          [plan.planId]).first['file_name'] as String;
      final archive = ZipDecoder().decodeBytes(File(file).readAsBytesSync());
      expect(archive.files.map((f) => f.name),
          isNot(contains('media/$doomed.jpg')),
          reason: '快照库不再引用的媒体不应产生无引用文件');
      final validation = h.m6.backupQuery.validate(file);
      expect(validation.complete, isTrue, reason: '快照自洽,应标记完整');
      expect(validation.manifest!['missingMediaIds'], isEmpty);
    });

    test('执行时快照内媒体文件丢失:默认失败,允许不完整时如实列缺', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final mediaId = h.media(trip, [h.step(trip)]);
      final plan = h.m6.backupFlow
          .preflight(BackupOptions(outputDirectory: h.backupRoot.path));
      File(
              '${h.dataRoot.path}${Platform.pathSeparator}media${Platform.pathSeparator}$mediaId.jpg')
          .deleteSync();

      h.m6.backupFlow.create(plan.planId, h.ctx());
      expect(() => h.m6.runOnePendingJob(), throwsA(isA<InvalidStateError>()));
      expect(
          h.adb.rows('SELECT state FROM backup_record WHERE id = ?',
              [plan.planId]).first['state'],
          'failed');

      final retry = h.m6.backupFlow.preflight(BackupOptions(
          outputDirectory: h.backupRoot.path, allowIncomplete: true));
      expect(retry.missingMediaIds, [mediaId]);
      h.m6.backupFlow.create(retry.planId, h.ctx());
      expect(h.m6.runOnePendingJob(), isTrue);
      final file = h.adb.rows(
          'SELECT file_name FROM backup_record WHERE id = ?',
          [retry.planId]).first['file_name'] as String;
      final validation = h.m6.backupQuery.validate(file);
      expect(validation.valid, isTrue);
      expect(validation.complete, isFalse);
      expect(validation.manifest!['missingMediaIds'], [mediaId]);
      expect(
          h.adb.rows('SELECT incomplete_report FROM backup_record WHERE id = ?',
              [retry.planId]).first['incomplete_report'],
          jsonEncode([mediaId]),
          reason: '完整备份的 incomplete_report 为 NULL,不完整时才列缺项');
    });

    test('缺图默认阻止；明确允许后生成不完整包并列出缺项', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final missing = h.media(trip, [h.step(trip)], available: false);
      final blocked = h.m6.backupFlow
          .preflight(BackupOptions(outputDirectory: h.backupRoot.path));
      expect(blocked.missingMediaIds, [missing]);
      expect(() => h.m6.backupFlow.create(blocked.planId, h.ctx()),
          throwsA(isA<InvalidStateError>()));

      final file = h.makeBackup(allowIncomplete: true);
      final validation = h.m6.backupQuery.validate(file);
      expect(validation.valid, isTrue);
      expect(validation.complete, isFalse);
      expect(validation.manifest!['missingMediaIds'], contains(missing));
    });

    test('篡改内容及路径穿越包都会被拒绝', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      h.media(trip, [h.step(trip)]);
      final file = h.makeBackup();
      final archive = ZipDecoder().decodeBytes(File(file).readAsBytesSync());
      final changed = Archive();
      for (final entry in archive.files) {
        final content = entry.name == 'database.sqlite'
            ? <int>[1, 2, 3]
            : (entry.content as List).cast<int>();
        changed.addFile(ArchiveFile(entry.name, content.length, content));
      }
      final corrupt =
          File('${h.backupRoot.path}${Platform.pathSeparator}bad.zip');
      corrupt.writeAsBytesSync(ZipEncoder().encode(changed)!);
      expect(h.m6.backupQuery.validate(corrupt.path).valid, isFalse);

      final hostile = Archive()
        ..addFile(ArchiveFile.string('../outside.txt', 'bad'))
        ..addFile(ArchiveFile.string('manifest.json',
            jsonEncode({'formatVersion': 1, 'complete': true})))
        ..addFile(ArchiveFile.string('checksums.json', '{}'))
        ..addFile(ArchiveFile('database.sqlite', 1, [0]));
      final hostileFile =
          File('${h.backupRoot.path}${Platform.pathSeparator}hostile.zip')
            ..writeAsBytesSync(ZipEncoder().encode(hostile)!);
      final result = h.m6.backupQuery.validate(hostileFile.path);
      expect(result.valid, isFalse);
      expect(result.errors.join(' '), contains('不安全'));
    });
  });

  group('整体恢复与删除协调', () {
    test('恢复前校验并把历史记录会话置为停止', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final media = h.media(trip, [h.step(trip)]);
      h.activeSession(trip);
      final file = h.makeBackup();
      final plan = h.m6.restoreFlow.preview(file);
      h.m6.restoreFlow.restore(plan.planId, h.ctx());
      expect(h.m6.runOnePendingJob(), isTrue);
      expect(h.restoreTarget.prepared, isTrue);
      expect(h.restoreTarget.committed, isTrue);
      expect(h.restoreTarget.restoredTrips, 1);
      expect(h.restoreTarget.sessionStates, everyElement('stopped'));
      expect(h.restoreTarget.mediaNames, contains('$media.jpg'));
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
          h.adb.rows('SELECT id FROM recording_session WHERE trip_id = ?',
              [trip]),
          isEmpty);
      expect(h.adb.rows('SELECT id FROM media_asset WHERE id = ?', [media]),
          isEmpty);
    });

    test('备份执行发现取消:任务终结为 cancelled,不残留 running', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      h.media(trip, [h.step(trip)]);
      final plan = h.m6.backupFlow
          .preflight(BackupOptions(outputDirectory: h.backupRoot.path));
      final ref = h.m6.backupFlow.create(plan.planId, h.ctx());

      // 模拟执行开始后、提交前的取消竞态。
      h.adb.db.execute(
          "UPDATE job SET state = 'running' WHERE job_id = ?", [ref.jobId]);
      h.m6.jobs.requestCancel(ref.jobId);

      h.m6.backupFlow.execute(h.m6.jobs.byId(ref.jobId)!);
      expect(
          h.adb.rows('SELECT state FROM job WHERE job_id = ?',
              [ref.jobId]).first['state'],
          'cancelled',
          reason: '执行器发现取消必须终结任务,不得永久停留在 running');
      expect(
          h.adb.rows('SELECT state FROM backup_record WHERE id = ?',
              [plan.planId]).first['state'],
          'cancelled');
    });
  });

  group('M6 扩展边界与鲁棒性验证', () {
    test('runOnePendingJob 执行器抛错:任务转为失败重试并上抛,不残留 running', () {
      final h = Harness();
      addTearDown(h.dispose);
      // 直接入队一个载荷损坏的任务,模拟执行器无法处理的坏任务。
      h.m6.jobs.enqueue(
          kind: 'm6_backup',
          dedupeKey: 'm6_backup:bad-payload',
          payload: 'not-json');
      expect(() => h.m6.runOnePendingJob(), throwsA(isA<FormatException>()),
          reason: '异常原样上抛,调用方(应用壳)仍可感知');
      final row = h.adb.rows(
              "SELECT state, last_error FROM job WHERE dedupe_key = 'm6_backup:bad-payload'")
          .first;
      expect(row['state'], isNot('running'),
          reason: '执行器抛错必须终结本轮领取的任务,不得永久卡在 running');
      expect(row['last_error'], isNotNull);
    });

    test('includeTrashed 过滤与非法 planId 拒绝', () {
      final h = Harness();
      addTearDown(h.dispose);
      h.trip(title: '正常旅行');
      final trashedTrip = h.trip(title: '回收站旅行');
      h.adb.db.execute(
          'UPDATE trip SET deleted_at = ? WHERE id = ?', [h.nowMs, trashedTrip]);

      final excludePlan = h.m6.backupFlow.preflight(
          BackupOptions(outputDirectory: h.backupRoot.path, includeTrashed: false));
      expect(excludePlan.tripCount, 1);

      final includePlan = h.m6.backupFlow.preflight(
          BackupOptions(outputDirectory: h.backupRoot.path, includeTrashed: true));
      expect(includePlan.tripCount, 2);

      expect(() => h.m6.backupFlow.create('non-existent-plan', h.ctx()),
          throwsA(isA<InvalidInput>()));
    });

    test('备份文件不存在与非 ZIP 文件校验如实失败', () {
      final h = Harness();
      addTearDown(h.dispose);
      final nonExistent = h.m6.backupQuery.validate('${h.backupRoot.path}/none.zip');
      expect(nonExistent.valid, isFalse);
      expect(nonExistent.errors.join('; '), contains('不存在'));

      final fakeFile = File('${h.backupRoot.path}/not_a_zip.zip')
        ..writeAsStringSync('this is plain text, not a zip');
      final notZip = h.m6.backupQuery.validate(fakeFile.path);
      expect(notZip.valid, isFalse);
      expect(notZip.errors.join('; '), contains('无法读取备份'));
    });

    test('恢复损坏或篡改的归档包被双层校验拦截且不执行提交', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      h.media(trip, [h.step(trip)]);
      final file = h.makeBackup();

      final archive = ZipDecoder().decodeBytes(File(file).readAsBytesSync());
      final corruptedBytes = List<int>.filled(1024, 0xFF);

      // 第一层防御：校验和不匹配，preview 阶段拦截
      final untrustedArchive = Archive();
      for (final entry in archive.files) {
        if (entry.name == 'database.sqlite') {
          untrustedArchive.addFile(ArchiveFile(entry.name, corruptedBytes.length, corruptedBytes));
        } else {
          untrustedArchive.addFile(entry);
        }
      }
      final untrustedZip = File('${h.backupRoot.path}/untrusted.zip')
        ..writeAsBytesSync(ZipEncoder().encode(untrustedArchive)!);

      expect(() => h.m6.restoreFlow.preview(untrustedZip.path),
          throwsA(isA<InvalidInput>()));

      // 第二层防御：即使伪造 checksums.json，解压后数据库 integrity_check 仍会拦截
      final forgedChecksums = <String, Object?>{};
      for (final entry in archive.files) {
        if (entry.name == 'checksums.json') {
          final map = jsonDecode(utf8.decode(entry.content as List<int>)) as Map<String, Object?>;
          for (final k in map.keys) {
            if (k == 'database.sqlite') {
              forgedChecksums[k] = {
                'size': corruptedBytes.length,
                'sha256': sha256.convert(corruptedBytes).toString(),
              };
            } else {
              forgedChecksums[k] = map[k];
            }
          }
        }
      }
      final forgedArchive = Archive();
      for (final entry in archive.files) {
        if (entry.name == 'database.sqlite') {
          forgedArchive.addFile(ArchiveFile(entry.name, corruptedBytes.length, corruptedBytes));
        } else if (entry.name == 'checksums.json') {
          final bytes = utf8.encode(jsonEncode(forgedChecksums));
          forgedArchive.addFile(ArchiveFile(entry.name, bytes.length, bytes));
        } else {
          forgedArchive.addFile(entry);
        }
      }
      final forgedZip = File('${h.backupRoot.path}/forged.zip')
        ..writeAsBytesSync(ZipEncoder().encode(forgedArchive)!);

      final plan = h.m6.restoreFlow.preview(forgedZip.path);
      h.m6.restoreFlow.restore(plan.planId, h.ctx());
      expect(() => h.m6.runOnePendingJob(), throwsA(isA<InvalidInput>()));
      expect(h.restoreTarget.committed, isFalse);
    });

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
      final clean = h.m6.storageCommands.clearRebuildableCache(CacheScope.all, h.ctx());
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
      final trashed = h.adb.rows('SELECT deleted_at FROM trip WHERE id = ?', [tripId]);
      expect(trashed.first['deleted_at'], isNotNull);

      await h.m6.tripDeletionFlow.restore(tripId, h.ctx());
      final restored = h.adb.rows('SELECT deleted_at FROM trip WHERE id = ?', [tripId]);
      expect(restored.first['deleted_at'], isNull);
    });
  });
}
