/// MediaStorage(M3 §6 保存协议):托管副本复制、恢复核对与引用清理。
///
/// 复制协议:读源 → 写临时文件 → 用 package:crypto 校验内容哈希 →
/// 移到 `media/<mediaId>.<ext>` → copy_state=ready。只有 ready 才算完整保存。
/// 失败保留关联与 error,可重试;磁盘满(注入 SpaceChecker)抛 StorageFull 并停止
/// 后续条目;recoverCopyIntegrity 清理孤立临时文件并核对"已移动但未更新库"的文件。
/// 每次状态变化发 MediaCopyStateChanged。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:td_core/td_core.dart';

import 'db_util.dart';
import 'managed_files.dart';
import 'models.dart';
import 'photo_source.dart';

/// 返回可用空间字节数;null 检查器表示不检查。测试注入可变实现。
typedef FreeBytesChecker = int Function();

class MediaStorage {
  static const jobKind = 'm3_copy';

  final AppDatabase adb;
  final JobQueue jobs;
  final EventBus bus;
  final PhotoSourceAdapter adapter;
  final ManagedFiles files;
  final NowMs now;

  /// 是否允许为 cloudOnly 资产经网络复制原图(独立设置,允许联网 ≠ 默认允许)。
  final bool cloudFetchAllowed;

  /// 可用空间检查;返回值 < 需要字节数时抛 StorageFull。
  final FreeBytesChecker? freeBytesChecker;

  MediaStorage({
    required this.adb,
    required this.jobs,
    required this.bus,
    required this.adapter,
    required this.files,
    NowMs? clock,
    required this.cloudFetchAllowed,
    this.freeBytesChecker,
  }) : now = clock ?? systemNowMs;

  /// 为媒体排队托管复制。已 ready 的媒体跳过;failed 的重置为 queued 重试。
  /// 同一批媒体在活动任务存在时合并(dedupeKey 由 id 集合派生)。
  JobRef ensureManagedCopy(List<String> mediaIds, {CommandContext? ctx}) {
    final ids = mediaIds.toSet().toList();
    if (ids.isEmpty) throw const InvalidInput('mediaIds 不能为空');
    final assets = <MediaAsset>[];
    for (final id in ids) {
      final rows = adb.rows('SELECT * FROM media_asset WHERE id = ?', [id]);
      if (rows.isEmpty) throw InvalidInput('媒体不存在: $id');
      assets.add(MediaAsset.fromRow(rows.first));
    }

    final keySeed = (ids.toList()..sort()).join(',');
    final key =
        crypto.sha256.convert(utf8.encode(keySeed)).toString().substring(0, 24);
    final tripId = assets
        .map((a) => a.tripId)
        .firstWhere((t) => t != null, orElse: () => null);
    var job = jobs.enqueue(
      kind: jobKind,
      dedupeKey: 'm3_copy:$key',
      tripId: tripId,
      payload: jsonOf({'mediaIds': ids, 'requestId': ctx?.requestId}),
    );

    // 同键任务失败后由 JobQueue 进入延迟 waiting。用户显式点“重试”时
    // 应立即恢复，而不是继续等待旧退避时间；运行中的同键任务则不改状态。
    if (job.state == JobState.waiting && jobs.retryNow(job.jobId)) {
      job = jobs.byId(job.jobId)!;
    }

    final queued = <String>[];
    if (job.state != JobState.running) {
      adb.transaction(() {
        for (final a in assets) {
          final row = managedBy(a.id);
          if (row != null && row.copyState == ManagedCopyState.ready) continue;
          _markState(
              a.id, 'media/${a.id}.${_extOf(a)}', ManagedCopyState.queued);
          queued.add(a.id);
        }
      });
    }
    for (final id in queued) {
      _emitState(id, ManagedCopyState.queued, null);
    }
    return JobRef(
        jobId: job.jobId,
        state: job.state.name,
        inputRevision: job.inputRevision);
  }

  /// 执行复制任务(由任务运行器调用;可重复执行,ready 的条目跳过)。
  CopyJobResult executeCopy(Job job) {
    final payload = dbJsonMap(job.payload);
    final mediaIds = [
      for (final v in (payload['mediaIds'] as List? ?? const [])) v as String,
    ];

    final ready = <String>[];
    final failed = <Map<String, Object?>>[];
    var stoppedForStorage = false;
    var cancelled = false;

    for (final mediaId in mediaIds) {
      if (jobs.isCancelRequested(job.jobId)) {
        cancelled = true;
        break;
      }

      final assetRows =
          adb.rows('SELECT * FROM media_asset WHERE id = ?', [mediaId]);
      if (assetRows.isEmpty) {
        failed.add({'mediaId': mediaId, 'error': 'media_asset 缺失'});
        continue;
      }
      final asset = MediaAsset.fromRow(assetRows.first);
      final rel = 'media/$mediaId.${_extOf(asset)}';
      if (stateOf(mediaId) == ManagedCopyState.ready) {
        ready.add(mediaId);
        continue;
      }

      _markState(mediaId, rel, ManagedCopyState.copying);
      _emitState(mediaId, ManagedCopyState.copying, null);

      // 1) 读源
      List<int> bytes;
      try {
        bytes = _readSource(asset);
      } on AppException catch (e) {
        _markState(mediaId, rel, ManagedCopyState.failed, error: e.message);
        _emitState(mediaId, ManagedCopyState.failed, e.message);
        failed.add({'mediaId': mediaId, 'error': e.message});
        continue;
      }

      // 2) 空间检查(磁盘满:当前条目失败并停止,未开始条目保持 queued)
      try {
        _spaceCheck(bytes.length);
      } on StorageFull catch (e) {
        _markState(mediaId, rel, ManagedCopyState.failed, error: e.message);
        _emitState(mediaId, ManagedCopyState.failed, e.message);
        failed.add({'mediaId': mediaId, 'error': 'StorageFull'});
        jobs.fail(job.jobId, e.message);
        stoppedForStorage = true;
        break;
      }

      // 3) 临时文件 + 哈希校验(回读落盘内容:内存哈希无法发现写盘损坏,
      //    掉电/坏块可能产生"哈希一致但内容损坏"的 ready 副本)
      final tmpPath = files.tmpFilePath('$mediaId.copy.part');
      files.writeBytes(tmpPath, bytes);
      final written = File(tmpPath).readAsBytesSync();
      final hash = crypto.sha256.convert(written).toString();
      if (written.length != bytes.length ||
          (asset.contentHash != null && asset.contentHash != hash)) {
        files.deleteIfExists(tmpPath);
        const msg = 'hash mismatch: 落盘内容与已记录哈希不符';
        _markState(mediaId, rel, ManagedCopyState.failed, error: msg);
        _emitState(mediaId, ManagedCopyState.failed, msg);
        failed.add({'mediaId': mediaId, 'error': msg});
        continue;
      }

      // 4) 移到稳定路径 → ready(只有 ready 才算完整保存)
      files.moveOverwrite(tmpPath, files.mediaFilePath(rel));
      _markReady(mediaId, rel, hash, bytes.length);
      ready.add(mediaId);
    }

    if (cancelled) {
      // 复核取消:按 cancelled 收尾,不假报成功,未开始条目保持 queued 可重试。
      adb.db.execute(
          "UPDATE job SET state = 'cancelled', updated_at = ? WHERE job_id = ?",
          [now(), job.jobId]);
    } else if (!stoppedForStorage) {
      if (failed.isEmpty) {
        jobs.complete(job.jobId,
            resultJson: jsonOf({'ready': ready, 'failed': failed}));
      } else {
        jobs.fail(
            job.jobId,
            '部分媒体复制失败: ${[
              for (final f in failed) '${f['mediaId']}:${f['error']}'
            ].join('; ')}');
      }
    }
    return CopyJobResult(
        ready: ready, failed: failed, stoppedForStorage: stoppedForStorage);
  }

  /// 启动核对(A10):清理孤立临时文件、核对"已移动但未更新库"的文件、
  /// 发现 ready 行文件丢失如实标记失败、删除无库记录的孤立托管文件。
  CopyIntegrityReport recoverCopyIntegrity() {
    files.ensureDirs();

    final tempDeleted = <String>[];
    final tmpDir = Directory(files.tmpDirPath);
    if (tmpDir.existsSync()) {
      for (final entity in tmpDir.listSync()) {
        if (entity is File) {
          entity.deleteSync();
          tempDeleted.add(_baseName(entity.path));
        }
      }
    }

    final promoted = <String>[];
    final resetToQueued = <String>[];
    final active = adb.rows(
        "SELECT * FROM managed_media WHERE copy_state IN ('queued','copying')");
    for (final r in active) {
      final mediaId = r['media_id'] as String;
      final rel = r['relative_path'] as String;
      final f = File(files.mediaFilePath(rel));
      if (!f.existsSync()) {
        // 复制中断(未移动):重新排队续传。
        if ((r['copy_state'] as String) == 'copying') {
          _updateState(mediaId, ManagedCopyState.queued, error: null);
          _emitState(mediaId, ManagedCopyState.queued, null);
          resetToQueued.add(mediaId);
        }
        continue;
      }
      // 已移动但未更新库:核对哈希后补登 ready,或删除重排。
      final bytes = f.readAsBytesSync();
      final hash = crypto.sha256.convert(bytes).toString();
      final rowHash = r['content_hash'] as String;
      final expected = rowHash.isNotEmpty ? rowHash : _assetHash(mediaId);
      if (expected == null || expected == hash) {
        _markReady(mediaId, rel, hash, bytes.length);
        promoted.add(mediaId);
      } else {
        f.deleteSync();
        _updateState(mediaId, ManagedCopyState.queued,
            error: 'recover: 文件哈希不符,已重新排队');
        _emitState(mediaId, ManagedCopyState.queued, null);
        resetToQueued.add(mediaId);
      }
    }

    final markedFailed = <String>[];
    for (final r in adb.rows(
        "SELECT media_id, relative_path FROM managed_media WHERE copy_state = 'ready'")) {
      final mediaId = r['media_id'] as String;
      if (!File(files.mediaFilePath(r['relative_path'] as String))
          .existsSync()) {
        const msg = 'recover: 托管文件丢失';
        _updateState(mediaId, ManagedCopyState.failed, error: msg);
        _emitState(mediaId, ManagedCopyState.failed, msg);
        markedFailed.add(mediaId);
      }
    }

    final orphanDeleted = <String>[];
    final mediaDir = Directory(files.mediaDir);
    if (mediaDir.existsSync()) {
      final known = adb
          .rows('SELECT relative_path FROM managed_media')
          .map((r) => r['relative_path'] as String)
          .toSet();
      for (final entity in mediaDir.listSync()) {
        if (entity is File) {
          final rel = 'media/${_baseName(entity.path)}';
          if (!known.contains(rel)) {
            entity.deleteSync();
            orphanDeleted.add(rel);
          }
        }
      }
    }

    return CopyIntegrityReport(
      orphanTempFilesDeleted: tempDeleted,
      promotedToReady: promoted,
      resetToQueued: resetToQueued,
      markedFailed: markedFailed,
      orphanManagedFilesDeleted: orphanDeleted,
    );
  }

  /// 引用清理支持(M6 调用):删除没有其他引用的托管文件(行 + 文件 + 缩略图)。
  /// 引用集合由调用方传入;保留相册原图(本模块从不触碰相册)。
  /// media_asset 观测元数据保留,便于重新导入。
  CleanupReport cleanupOrphans(Set<String> referencedMediaIds) {
    final removed = <String>[];
    var freed = 0;
    final rows = adb.rows('SELECT * FROM managed_media');
    for (final r in rows) {
      final mediaId = r['media_id'] as String;
      if (referencedMediaIds.contains(mediaId)) continue;
      final rel = r['relative_path'] as String;
      final f = File(files.mediaFilePath(rel));
      if (f.existsSync()) {
        freed += f.lengthSync();
        f.deleteSync();
      }
      files.deleteIfExists(files.thumbPath(mediaId));
      adb.transaction(() {
        adb.db
            .execute('DELETE FROM managed_media WHERE media_id = ?', [mediaId]);
      });
      removed.add(mediaId);
      bus.emit(AppEvent.mediaCopyStateChanged, entityId: mediaId, payload: {
        'mediaId': mediaId,
        'state': ManagedCopyState.none.name,
        'removed': true,
      });
    }
    return CleanupReport(removedMediaIds: removed, freedBytes: freed);
  }

  ManagedMedia? managedBy(String mediaId) {
    final rows =
        adb.rows('SELECT * FROM managed_media WHERE media_id = ?', [mediaId]);
    return rows.isEmpty ? null : ManagedMedia.fromRow(rows.first);
  }

  ManagedCopyState stateOf(String mediaId) =>
      managedBy(mediaId)?.copyState ?? ManagedCopyState.none;

  /// 把已取到的字节按复制协议落为托管副本(读源之外的入口,如云端读取后保存)。
  void ingestManagedBytes(String mediaId, List<int> bytes) {
    final rows = adb.rows('SELECT * FROM media_asset WHERE id = ?', [mediaId]);
    if (rows.isEmpty) throw InvalidInput('媒体不存在: $mediaId');
    final asset = MediaAsset.fromRow(rows.first);
    final rel = 'media/$mediaId.${_extOf(asset)}';
    _spaceCheck(bytes.length);
    final tmpPath = files.tmpFilePath('$mediaId.ingest.part');
    files.writeBytes(tmpPath, bytes);
    final hash = crypto.sha256.convert(bytes).toString();
    if (asset.contentHash != null && asset.contentHash != hash) {
      files.deleteIfExists(tmpPath);
      throw const SourceUnavailable(
          '内容校验失败: 源内容与已记录哈希不符', {'reason': 'hash_mismatch'});
    }
    _markState(mediaId, rel, ManagedCopyState.copying);
    _emitState(mediaId, ManagedCopyState.copying, null);
    files.moveOverwrite(tmpPath, files.mediaFilePath(rel));
    _markReady(mediaId, rel, hash, bytes.length);
  }

  // -------------------------------------------------------------------------

  List<int> _readSource(MediaAsset asset) {
    switch (asset.availability) {
      case MediaAvailability.localAccessible:
        return adapter.readLocal(_metaOf(asset));
      case MediaAvailability.cloudOnly:
        if (!cloudFetchAllowed) {
          throw const NetworkUnavailable('cloudOnly: 需要允许网络获取云端原图');
        }
        return adapter.fetchCloud(_metaOf(asset));
      case MediaAvailability.permissionLost:
        throw const SourceUnavailable(
            '原文件不可读: 相册权限已撤销', {'reason': 'permissionLost'});
      case MediaAvailability.missing:
        throw const SourceUnavailable('原文件不可读: 文件已删除', {'reason': 'missing'});
      case MediaAvailability.unsupported:
        throw const SourceUnavailable(
            '原文件不可读: 格式不受支持', {'reason': 'unsupported'});
    }
  }

  PhotoAssetMeta _metaOf(MediaAsset a) {
    if (a.platformAssetId == null) {
      throw SourceUnavailable('媒体没有平台资产引用,无法从相册读取', {'mediaId': a.id});
    }
    return PhotoAssetMeta(
      assetId: a.platformAssetId!,
      sourceRef: a.sourceRef,
      capturedAtUtc: a.originalTimeUtc,
      type: a.type,
      availability: a.availability,
    );
  }

  String _extOf(MediaAsset asset) {
    if (asset.platformAssetId != null) {
      final metas = adapter.assetsByIds([asset.platformAssetId!]);
      if (metas.isNotEmpty) return metas.first.fileExt;
    }
    return asset.type == MediaType.video ? 'mp4' : 'jpg';
  }

  void _spaceCheck(int needed) {
    final checker = freeBytesChecker;
    if (checker == null) return;
    final free = checker();
    if (free < needed) {
      throw StorageFull('存储空间不足: 需要 $needed 字节, 剩余 $free 字节',
          {'neededBytes': needed, 'freeBytes': free});
    }
  }

  void _markState(
    String mediaId,
    String rel,
    ManagedCopyState state, {
    String? error,
  }) {
    final ts = now();
    adb.transaction(() {
      final exists = adb.rows(
          'SELECT media_id FROM managed_media WHERE media_id = ?',
          [mediaId]).isNotEmpty;
      if (exists) {
        adb.db.execute(
          'UPDATE managed_media SET relative_path = ?, copy_state = ?, error = ?, updated_at = ? '
          'WHERE media_id = ?',
          [rel, state.name, error, ts, mediaId],
        );
      } else {
        // 未 ready 前哈希/大小未知,按契约 NOT NULL 用空值占位;ready 时回填。
        adb.db.execute(
          'INSERT INTO managed_media (media_id, relative_path, content_hash, byte_size, '
          'copy_state, error, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
          [mediaId, rel, '', 0, state.name, error, ts],
        );
      }
    });
  }

  void _updateState(String mediaId, ManagedCopyState state, {String? error}) {
    adb.transaction(() {
      adb.db.execute(
        'UPDATE managed_media SET copy_state = ?, error = ?, updated_at = ? WHERE media_id = ?',
        [state.name, error, now(), mediaId],
      );
    });
  }

  void _markReady(String mediaId, String rel, String hash, int byteSize) {
    final ts = now();
    adb.transaction(() {
      final exists = adb.rows(
          'SELECT media_id FROM managed_media WHERE media_id = ?',
          [mediaId]).isNotEmpty;
      if (exists) {
        adb.db.execute(
          "UPDATE managed_media SET relative_path = ?, content_hash = ?, byte_size = ?, "
          "copy_state = 'ready', error = NULL, updated_at = ? WHERE media_id = ?",
          [rel, hash, byteSize, ts, mediaId],
        );
      } else {
        adb.db.execute(
          'INSERT INTO managed_media (media_id, relative_path, content_hash, byte_size, '
          "copy_state, error, updated_at) VALUES (?, ?, ?, ?, 'ready', NULL, ?)",
          [mediaId, rel, hash, byteSize, ts],
        );
      }
      // 副本哈希回填资产观测(content_hash 尚无时),供后续核对。
      adb.db.execute(
        'UPDATE media_asset SET content_hash = COALESCE(content_hash, ?), updated_at = ? '
        'WHERE id = ?',
        [hash, ts, mediaId],
      );
    });
    _emitState(mediaId, ManagedCopyState.ready, null);
  }

  void _emitState(String mediaId, ManagedCopyState state, String? error) {
    bus.emit(AppEvent.mediaCopyStateChanged, entityId: mediaId, payload: {
      'mediaId': mediaId,
      'state': state.name,
      'error': error,
    });
  }

  String? _assetHash(String mediaId) {
    final rows = adb
        .rows('SELECT content_hash FROM media_asset WHERE id = ?', [mediaId]);
    return rows.isEmpty ? null : dbText(rows.first['content_hash']);
  }

  String _baseName(String path) =>
      path.replaceAll(r'\', '/').split('/').where((s) => s.isNotEmpty).last;
}
