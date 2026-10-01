library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:td_core/td_core.dart';

import 'adapters.dart';
import 'db_util.dart';
import 'models.dart';

class BackupFlow {
  static const jobKind = 'm6_backup';

  final AppDatabase adb;
  final JobQueue jobs;
  final Directory managedRoot;
  final Directory workRoot;
  final NowMs now;

  BackupFlow(
      {required this.adb,
      required this.jobs,
      required this.managedRoot,
      required this.workRoot,
      NowMs? clock})
      : now = clock ?? systemNowMs {
    workRoot.createSync(recursive: true);
  }

  BackupPreflight preflight(BackupOptions options) {
    final output = Directory(options.outputDirectory);
    output.createSync(recursive: true);
    final tripFilter = options.includeTrashed
        ? ''
        : 'WHERE a.trip_id IS NULL OR t.deleted_at IS NULL';
    final rows = adb.rows('''
      SELECT DISTINCT a.id AS media_id, m.relative_path, m.byte_size,
        m.copy_state
      FROM media_asset a
      LEFT JOIN managed_media m ON m.media_id = a.id
      LEFT JOIN trip t ON t.id = a.trip_id
      $tripFilter
      ORDER BY a.id
    ''');
    final media = <BackupMediaItem>[];
    final missing = <String>[];
    var estimatedBytes = 0;
    for (final row in rows) {
      final id = row['media_id'] as String;
      final relative = dbText(row['relative_path']) ?? 'media/$id';
      final declaredSize = dbInt(row['byte_size']) ?? 0;
      final file = _managedFile(managedRoot, relative);
      final available = row['copy_state'] == 'ready' && file.existsSync();
      final size = available ? file.lengthSync() : declaredSize;
      media.add(BackupMediaItem(
          mediaId: id,
          relativePath: relative,
          byteSize: size,
          available: available));
      if (available) {
        estimatedBytes += size;
      } else {
        missing.add(id);
      }
    }
    final tripCount = dbInt(adb
        .rows(
            'SELECT COUNT(*) AS c FROM trip${options.includeTrashed ? '' : ' WHERE deleted_at IS NULL'}')
        .first['c'])!;
    final plan = BackupPreflight(
        planId: newId('backup'),
        options: options,
        tripCount: tripCount,
        media: List.unmodifiable(media),
        missingMediaIds: List.unmodifiable(missing),
        estimatedBytes: estimatedBytes);
    final ts = now();
    adb.db.execute('''
      INSERT INTO backup_record (id, plan_json, state, created_at, updated_at)
      VALUES (?, ?, 'previewed', ?, ?)
    ''', [plan.planId, jsonEncode(plan.toJson()), ts, ts]);
    return plan;
  }

  JobRef create(String planId, CommandContext ctx) {
    final rows = adb.rows('SELECT * FROM backup_record WHERE id = ?', [planId]);
    if (rows.isEmpty) throw InvalidInput('备份计划不存在: $planId');
    final plan =
        BackupPreflight.fromJson(jsonMap(rows.first['plan_json'] as String));
    if (!plan.complete && !plan.options.allowIncomplete) {
      throw InvalidStateError(
          '备份中有 ${plan.missingMediaIds.length} 个缺失媒体，需先恢复或允许不完整备份');
    }
    adb.db.execute(
        "UPDATE backup_record SET state = 'queued', updated_at = ? WHERE id = ?",
        [now(), planId]);
    final job = jobs.enqueue(
        kind: jobKind,
        dedupeKey: 'm6_backup:$planId',
        payload: jsonEncode({'planId': planId, 'requestId': ctx.requestId}));
    return JobRef(jobId: job.jobId, state: job.state.name);
  }

  String execute(Job job) {
    final planId = jsonMap(job.payload!)['planId'] as String;
    final row =
        adb.rows('SELECT plan_json FROM backup_record WHERE id = ?', [planId]);
    if (row.isEmpty) {
      jobs.fail(job.jobId, '备份计划已丢失', maxAttempts: 1);
      throw const InvalidStateError('备份计划已丢失');
    }
    final plan =
        BackupPreflight.fromJson(jsonMap(row.first['plan_json'] as String));
    final output = Directory(plan.options.outputDirectory)
      ..createSync(recursive: true);
    final finalFile = File(
        '${output.path}${Platform.pathSeparator}travel_diary_${plan.planId}.zip');
    final partFile = File('${finalFile.path}.part');
    final snapshot =
        File('${workRoot.path}${Platform.pathSeparator}${plan.planId}.sqlite');
    try {
      adb.db.execute(
          "UPDATE backup_record SET state = 'running', updated_at = ? WHERE id = ?",
          [now(), planId]);
      if (snapshot.existsSync()) snapshot.deleteSync();
      adb.db.execute("VACUUM INTO '${_sqlString(snapshot.absolute.path)}'");
      // 以执行时的快照库为准复核媒体清单:preflight 之后新索引的媒体必须
      // 进入备份,否则还原后 managed_media 行没有对应文件;preflight 之后
      // 被删除的媒体不再打包。plan.media 只是预览估算,不是打包依据。
      var mediaRows = const <Map<String, Object?>>[];
      var tripCount = 0;
      AppDatabase? staged;
      try {
        staged = AppDatabase.file(snapshot.path);
        final tripFilter = plan.options.includeTrashed
            ? ''
            : 'WHERE a.trip_id IS NULL OR t.deleted_at IS NULL';
        mediaRows = staged.rows('''
          SELECT DISTINCT a.id AS media_id, m.relative_path, m.byte_size,
            m.copy_state
          FROM media_asset a
          LEFT JOIN managed_media m ON m.media_id = a.id
          LEFT JOIN trip t ON t.id = a.trip_id
          $tripFilter
          ORDER BY a.id
        ''');
        tripCount = dbInt(staged
            .rows(
                'SELECT COUNT(*) AS c FROM trip${plan.options.includeTrashed ? '' : ' WHERE deleted_at IS NULL'}')
            .first['c'])!;
      } finally {
        staged?.close();
      }
      final payloads = <String, List<int>>{
        'database.sqlite': snapshot.readAsBytesSync(),
      };
      final missing = <String>[];
      for (final row in mediaRows) {
        final id = row['media_id'] as String;
        final relative = dbText(row['relative_path']) ?? 'media/$id';
        final file = _managedFile(managedRoot, relative);
        if (row['copy_state'] != 'ready' || !file.existsSync()) {
          missing.add(id);
          continue;
        }
        payloads[_safeMediaEntry(id, relative)] = file.readAsBytesSync();
      }
      if (missing.isNotEmpty && !plan.options.allowIncomplete) {
        throw InvalidStateError('备份执行时发现 ${missing.length} 个媒体不可用');
      }
      final checksums = <String, Object?>{};
      for (final entry in payloads.entries) {
        checksums[entry.key] = {
          'sha256': sha256.convert(entry.value).toString(),
          'size': entry.value.length,
        };
      }
      final manifest = <String, Object?>{
        'formatVersion': 1,
        'createdAtUtc': now(),
        'complete': missing.isEmpty,
        'tripCount': tripCount,
        'missingMediaIds': missing,
        'includeTrashed': plan.options.includeTrashed,
      };
      final archive = Archive();
      _addJson(archive, 'manifest.json', manifest);
      _addJson(archive, 'checksums.json', checksums);
      for (final entry in payloads.entries) {
        archive
            .addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
      }
      final encoded = ZipEncoder().encode(archive);
      if (encoded == null) throw StateError('ZIP 编码失败');
      partFile.writeAsBytesSync(encoded, flush: true);
      if (jobs.isCancelRequested(job.jobId)) {
        partFile.deleteSync();
        adb.db.execute(
            "UPDATE backup_record SET state = 'cancelled', updated_at = ? WHERE id = ?",
            [now(), planId]);
        // 修复:执行器发现取消必须终结任务(此前只置位标志,任务永久 running)。
        jobs.terminateCancelled(job.jobId);
        return '';
      }
      if (finalFile.existsSync()) finalFile.deleteSync();
      partFile.renameSync(finalFile.path);
      adb.db.execute('''
        UPDATE backup_record SET state = 'succeeded', file_name = ?,
          incomplete_report = ?, updated_at = ? WHERE id = ?
      ''', [
        finalFile.path,
        missing.isEmpty ? null : jsonEncode(missing),
        now(),
        planId
      ]);
      jobs.complete(job.jobId,
          resultJson: jsonEncode({'filePath': finalFile.path}));
      return finalFile.path;
    } catch (e) {
      if (partFile.existsSync()) partFile.deleteSync();
      adb.db.execute(
          "UPDATE backup_record SET state = 'failed', updated_at = ? WHERE id = ?",
          [now(), planId]);
      jobs.fail(job.jobId, e.toString(), maxAttempts: 1);
      rethrow;
    } finally {
      if (snapshot.existsSync()) snapshot.deleteSync();
      final wal = File('${snapshot.path}-wal');
      final shm = File('${snapshot.path}-shm');
      if (wal.existsSync()) wal.deleteSync();
      if (shm.existsSync()) shm.deleteSync();
    }
  }
}

class BackupQuery {
  BackupValidation validate(String filePath) {
    final errors = <String>[];
    final missing = <String>[];
    Map<String, Object?>? manifest;
    try {
      final file = File(filePath);
      if (!file.existsSync()) {
        return BackupValidation(
            filePath: filePath,
            valid: false,
            complete: false,
            errors: const ['备份文件不存在'],
            missingItems: const []);
      }
      final archive =
          ZipDecoder().decodeBytes(file.readAsBytesSync(), verify: true);
      final entries = <String, ArchiveFile>{};
      for (final entry in archive.files) {
        if (!_isSafeEntry(entry.name)) {
          errors.add('不安全的归档路径: ${entry.name}');
          continue;
        }
        if (entries.containsKey(entry.name)) {
          errors.add('归档中有重复路径: ${entry.name}');
        } else if (entry.isFile) {
          entries[entry.name] = entry;
        }
      }
      for (final required in const [
        'manifest.json',
        'checksums.json',
        'database.sqlite'
      ]) {
        if (!entries.containsKey(required)) missing.add(required);
      }
      if (entries['manifest.json'] != null) {
        manifest = _decodeObject(_bytes(entries['manifest.json']!));
        if (manifest['formatVersion'] != 1) {
          errors.add('不支持的备份格式版本');
        }
      }
      if (entries['checksums.json'] != null) {
        final checksums = _decodeObject(_bytes(entries['checksums.json']!));
        for (final item in checksums.entries) {
          final entry = entries[item.key];
          if (entry == null) {
            missing.add(item.key);
            continue;
          }
          final expected = (item.value as Map).cast<String, Object?>();
          final content = _bytes(entry);
          if (expected['size'] != content.length ||
              expected['sha256'] != sha256.convert(content).toString()) {
            errors.add('校验和不匹配: ${item.key}');
          }
        }
      }
    } catch (e) {
      errors.add('无法读取备份: $e');
    }
    final complete = manifest?['complete'] == true && missing.isEmpty;
    return BackupValidation(
        filePath: filePath,
        valid: errors.isEmpty && missing.isEmpty,
        complete: complete,
        errors: List.unmodifiable(errors),
        missingItems: List.unmodifiable(missing),
        manifest: manifest);
  }
}

class RestoreFlow {
  static const jobKind = 'm6_restore';

  final AppDatabase adb;
  final JobQueue jobs;
  final BackupQuery backups;
  final RestoreTarget target;
  final Directory workRoot;
  final NowMs now;

  RestoreFlow(
      {required this.adb,
      required this.jobs,
      required this.backups,
      required this.target,
      required this.workRoot,
      NowMs? clock})
      : now = clock ?? systemNowMs {
    workRoot.createSync(recursive: true);
  }

  RestorePlan preview(String backupFile) {
    final validation = backups.validate(backupFile);
    if (!validation.valid) {
      throw InvalidInput('备份校验失败: ${validation.errors.join('; ')}');
    }
    final plan = RestorePlan(
        planId: newId('restore'),
        backupFile: backupFile,
        validation: validation);
    final ts = now();
    adb.db.execute('''
      INSERT INTO restore_record (id, backup_file, validation_json, plan_json,
        state, created_at, updated_at)
      VALUES (?, ?, ?, ?, 'previewed', ?, ?)
    ''', [
      plan.planId,
      backupFile,
      jsonEncode(validation.toJson()),
      jsonEncode(plan.toJson()),
      ts,
      ts
    ]);
    return plan;
  }

  JobRef restore(String planId, CommandContext ctx) {
    final rows = adb.rows(
        "SELECT id FROM restore_record WHERE id = ? AND state = 'previewed'",
        [planId]);
    if (rows.isEmpty) throw InvalidStateError('恢复计划不存在或已启动: $planId');
    adb.db.execute(
        "UPDATE restore_record SET state = 'queued', updated_at = ? WHERE id = ?",
        [now(), planId]);
    final job = jobs.enqueue(
        kind: jobKind,
        dedupeKey: 'm6_restore:$planId',
        payload: jsonEncode({'planId': planId, 'requestId': ctx.requestId}));
    return JobRef(jobId: job.jobId, state: job.state.name);
  }

  void execute(Job job) {
    final planId = jsonMap(job.payload!)['planId'] as String;
    final rows = adb
        .rows('SELECT backup_file FROM restore_record WHERE id = ?', [planId]);
    if (rows.isEmpty) {
      jobs.fail(job.jobId, '恢复计划已丢失', maxAttempts: 1);
      throw const InvalidStateError('恢复计划已丢失');
    }
    final backupFile = rows.first['backup_file'] as String;
    final validation = backups.validate(backupFile);
    if (!validation.valid) {
      _fail(planId, job.jobId, validation.errors.join('; '));
      throw InvalidInput('备份校验失败');
    }
    final stage = Directory('${workRoot.path}${Platform.pathSeparator}$planId')
      ..createSync(recursive: true);
    final dbFile =
        File('${stage.path}${Platform.pathSeparator}database.sqlite');
    final mediaDir = Directory('${stage.path}${Platform.pathSeparator}media')
      ..createSync(recursive: true);
    try {
      adb.db.execute(
          "UPDATE restore_record SET state = 'running', updated_at = ? WHERE id = ?",
          [now(), planId]);
      final archive = ZipDecoder()
          .decodeBytes(File(backupFile).readAsBytesSync(), verify: true);
      for (final entry in archive.files.where((e) => e.isFile)) {
        if (!_isSafeEntry(entry.name)) {
          throw InvalidInput('不安全的归档路径: ${entry.name}');
        }
        if (entry.name == 'database.sqlite') {
          dbFile.writeAsBytesSync(_bytes(entry), flush: true);
        } else if (entry.name.startsWith('media/')) {
          final relative = entry.name.substring('media/'.length);
          final output = _stageFile(mediaDir, relative);
          output.parent.createSync(recursive: true);
          output.writeAsBytesSync(_bytes(entry), flush: true);
        }
      }
      AppDatabase? stagedDb;
      try {
        stagedDb = AppDatabase.file(dbFile.path);
        final check = stagedDb.rows('PRAGMA integrity_check');
        if (check.isEmpty || check.first.values.first != 'ok') {
          throw const InvalidInput('备份数据库完整性检查失败');
        }
        final ts = now();
        stagedDb.db.execute('''
          UPDATE recording_session SET state = 'stopped', desired_state = 'stopped',
            stopped_at_utc = COALESCE(stopped_at_utc, ?), updated_at = ?
          WHERE state != 'stopped' OR desired_state != 'stopped'
        ''', [ts, ts]);
        stagedDb.db.execute('''
          UPDATE job SET state = 'cancelled', cancel_requested = 1, updated_at = ?
          WHERE state IN ('queued', 'running', 'waiting')
        ''', [ts]);
      } catch (dbError) {
        if (dbError is AppException) rethrow;
        throw InvalidInput('备份数据库已损坏: $dbError');
      } finally {
        stagedDb?.close();
      }
      if (jobs.isCancelRequested(job.jobId)) {
        throw const InvalidStateError('恢复任务已取消');
      }
      target.prepareForRestore();
      target.commitRestore(dbFile.path, mediaDir.path);
      adb.db.execute(
          "UPDATE restore_record SET state = 'succeeded', updated_at = ? WHERE id = ?",
          [now(), planId]);
      jobs.complete(job.jobId);
    } catch (e) {
      _fail(planId, job.jobId, e.toString());
      rethrow;
    } finally {
      if (stage.existsSync()) stage.deleteSync(recursive: true);
    }
  }

  void _fail(String planId, String jobId, String error) {
    adb.db.execute('''
      UPDATE restore_record SET state = 'failed', error = ?, updated_at = ?
      WHERE id = ?
    ''', [error, now(), planId]);
    jobs.fail(jobId, error, maxAttempts: 1);
  }
}

void _addJson(Archive archive, String name, Object value) {
  final bytes = utf8.encode(jsonEncode(value));
  archive.addFile(ArchiveFile(name, bytes.length, bytes));
}

Map<String, Object?> _decodeObject(List<int> bytes) {
  final value = jsonDecode(utf8.decode(bytes));
  if (value is! Map) throw const FormatException('JSON 顶层必须为对象');
  return value.cast<String, Object?>();
}

List<int> _bytes(ArchiveFile file) => (file.content as List).cast<int>();

bool _isSafeEntry(String name) {
  if (name.isEmpty || name.contains('\\') || name.startsWith('/')) return false;
  if (RegExp(r'^[A-Za-z]:').hasMatch(name)) return false;
  final parts = name.split('/');
  return !parts.any((p) => p.isEmpty || p == '.' || p == '..');
}

String _safeMediaEntry(String mediaId, String relativePath) {
  final normalized = relativePath.replaceAll('\\', '/');
  if (!_isSafeEntry(normalized)) throw InvalidInput('非法媒体路径: $relativePath');
  final dot = normalized.lastIndexOf('.');
  final extension = dot < 0 ? '' : normalized.substring(dot);
  final safeId = mediaId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  return 'media/$safeId$extension';
}

File _managedFile(Directory root, String relativePath) {
  final normalized = relativePath.replaceAll('\\', '/');
  if (!_isSafeEntry(normalized)) throw InvalidInput('非法媒体路径: $relativePath');
  final path = [root.absolute.path, ...normalized.split('/')]
      .join(Platform.pathSeparator);
  final file = File(path).absolute;
  final rootPrefix =
      '${root.absolute.path}${Platform.pathSeparator}'.toLowerCase();
  if (!file.path.toLowerCase().startsWith(rootPrefix)) {
    throw InvalidInput('媒体路径越界: $relativePath');
  }
  return file;
}

File _stageFile(Directory root, String relativePath) {
  if (!_isSafeEntry(relativePath)) throw InvalidInput('非法媒体路径: $relativePath');
  final file = File([root.absolute.path, ...relativePath.split('/')]
          .join(Platform.pathSeparator))
      .absolute;
  final prefix = '${root.absolute.path}${Platform.pathSeparator}'.toLowerCase();
  if (!file.path.toLowerCase().startsWith(prefix)) {
    throw InvalidInput('恢复路径越界: $relativePath');
  }
  return file;
}

String _sqlString(String value) => value.replaceAll("'", "''");
