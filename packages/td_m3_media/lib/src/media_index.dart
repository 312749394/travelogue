/// M3 媒体索引:授权范围内扫描(scan,持久化任务 kind='m3_scan')与手动导入。
///
/// 幂等:同一 platform_asset_id 不重复建资产,重复扫描更新既有行。
/// 扫描汇总(ScanSummary)随任务 result 落盘,必须体现授权覆盖范围——
/// 不能把"只能看到选中照片"报告成"这一天没有照片"。
library;

import 'package:crypto/crypto.dart' as crypto;
import 'package:td_core/td_core.dart';

import 'db_util.dart';
import 'managed_files.dart';
import 'models.dart';
import 'photo_source.dart';

class MediaIndex {
  static const jobKind = 'm3_scan';

  final AppDatabase adb;
  final JobQueue jobs;
  final EventBus bus;
  final PhotoSourceAdapter adapter;
  final ManagedFiles files;
  final NowMs now;

  MediaIndex({
    required this.adb,
    required this.jobs,
    required this.bus,
    required this.adapter,
    required this.files,
    NowMs? clock,
  }) : now = clock ?? systemNowMs;

  /// 发起一次扫描任务。timeRange 为调用方期望的过滤窗口(可空);
  /// 执行器会与旅行范围(M1 trip 的 planned/actual)求交集。
  JobRef scan({
    required String tripId,
    TimeRange? timeRange,
    AlbumScope scope = AlbumScope.all,
    CommandContext? ctx,
  }) {
    final tripRows = adb
        .rows('SELECT revision, deleted_at FROM trip WHERE id = ?', [tripId]);
    if (tripRows.isEmpty || dbInt(tripRows.first['deleted_at']) != null) {
      throw InvalidStateError('旅行不存在或已删除: $tripId');
    }
    final inputRevision = dbInt(tripRows.first['revision']);
    final dedupeKey =
        'm3_scan:$tripId:${timeRange?.startUtc}:${timeRange?.endUtc}:${scope.name}';
    final job = jobs.enqueue(
      kind: jobKind,
      dedupeKey: dedupeKey,
      tripId: tripId,
      inputRevision: inputRevision,
      payload: jsonOf({
        'tripId': tripId,
        'startUtc': timeRange?.startUtc,
        'endUtc': timeRange?.endUtc,
        'scope': scope.name,
        'requestId': ctx?.requestId,
      }),
    );
    return JobRef(
        jobId: job.jobId,
        state: job.state.name,
        inputRevision: job.inputRevision);
  }

  /// 执行扫描任务(由任务运行器调用,可重复执行)。
  ScanSummary executeScan(Job job) {
    final payload = dbJsonMap(job.payload);
    final tripId = payload['tripId'] as String;
    final requested = TimeRange(
      startUtc: dbInt(payload['startUtc']),
      endUtc: dbInt(payload['endUtc']),
    );
    final requestedScope = AlbumScope.parse(payload['scope'] as String);
    final capabilities = adapter.getCapabilities();

    final tripRows = adb.rows(
      'SELECT planned_start_utc, planned_end_utc, actual_start_utc, actual_end_utc, deleted_at '
      'FROM trip WHERE id = ?',
      [tripId],
    );
    if (tripRows.isEmpty || dbInt(tripRows.first['deleted_at']) != null) {
      final summary = ScanSummary(
        tripId: tripId,
        scope: AlbumScope.none,
        canReadLocation: capabilities.canReadLocation,
        assetsSeen: 0,
        newAssets: 0,
        updatedAssets: 0,
        skippedOutsideRange: 0,
        unknownTime: 0,
        byAvailability: const {},
        skipped: true,
      );
      jobs.complete(job.jobId, resultJson: jsonOf(summary.toJson()));
      bus.emit(AppEvent.mediaIndexed,
          tripId: tripId, payload: summary.toJson());
      return summary;
    }

    final t = tripRows.first;
    // 修复:结束侧只看实际结束时间——尚未结束的旅行(进行中)不再被
    // planned_end 截断,否则超过计划结束时间之后拍的照片会一直被当作
    // 范围外跳过,索引持续缺失。null 端点在 TimeRange 语义里是不限。
    final tripRange = TimeRange(
      startUtc: dbInt(t['actual_start_utc']) ?? dbInt(t['planned_start_utc']),
      endUtc: dbInt(t['actual_end_utc']),
    );
    final effective = requested.intersection(tripRange);

    // 实际生效的授权范围 = 请求范围与系统授权中较窄者。
    final granted = capabilities.scope;
    final effectiveScope =
        requestedScope.rank <= granted.rank ? requestedScope : granted;

    final metas = (effective == null || effectiveScope == AlbumScope.none)
        ? const <PhotoAssetMeta>[]
        : adapter.listAssets(
            PhotoListQuery(range: effective, scopeHint: effectiveScope),
          );

    var created = 0;
    var updated = 0;
    var skippedOutside = 0;
    var unknownTime = 0;
    final byAvailability = <MediaAvailability, int>{};
    final newAssetIds = <String>[];

    for (final meta in metas) {
      final captured = meta.capturedAtUtc;
      if (captured != null &&
          effective != null &&
          !effective.contains(captured)) {
        skippedOutside++;
        continue;
      }

      // 多可能行程:拍摄时间同时落在其他未删除旅行范围内 → ambiguous。
      var ambiguous = meta.timeAmbiguous;
      if (!ambiguous &&
          captured != null &&
          _overlapsOtherTrip(tripId, captured)) {
        ambiguous = true;
      }
      final timeStatus = captured == null
          ? MediaTimeStatus.unknown
          : (ambiguous ? MediaTimeStatus.ambiguous : MediaTimeStatus.known);
      if (timeStatus != MediaTimeStatus.known) unknownTime++;

      var availability = meta.availability;
      String? contentHash;
      String? thumbRel;
      final mediaId = _findByPlatformId(meta.assetId)?.id ?? newId('mas');
      if (availability == MediaAvailability.localAccessible) {
        // 本地读校验 + 缩略图 + 内容哈希(哈希供复制协议校验用)。
        try {
          final bytes = adapter.readLocal(meta);
          contentHash = crypto.sha256.convert(bytes).toString();
          final thumbnail = adapter is PhotoThumbnailSource
              ? (adapter as PhotoThumbnailSource).readThumbnail(meta)
              : bytes;
          thumbRel = files.writeThumbnail(mediaId, thumbnail);
        } on SourceUnavailable catch (e) {
          availability = _availabilityFromReason(dbText(e.details['reason']));
        }
      }

      final (asset, wasCreated) = _upsertAsset(
        meta,
        timeStatus: timeStatus,
        availability: availability,
        contentHash: contentHash,
        thumbRel: thumbRel,
        tripId: tripId,
        sourceKind: MediaSourceKind.systemAlbum,
        createId: mediaId,
      );
      if (wasCreated) {
        created++;
        newAssetIds.add(asset.id);
      } else {
        updated++;
      }
      byAvailability[availability] = (byAvailability[availability] ?? 0) + 1;
    }

    final summary = ScanSummary(
      tripId: tripId,
      scope: effectiveScope,
      canReadLocation: capabilities.canReadLocation,
      rangeStartUtc: effective?.startUtc,
      rangeEndUtc: effective?.endUtc,
      assetsSeen: metas.length,
      newAssets: created,
      updatedAssets: updated,
      skippedOutsideRange: skippedOutside,
      unknownTime: unknownTime,
      byAvailability: byAvailability,
    );
    jobs.complete(job.jobId, resultJson: jsonOf(summary.toJson()));
    bus.emit(AppEvent.mediaIndexed, tripId: tripId, payload: {
      ...summary.toJson(),
      'newAssetIds': newAssetIds,
    });
    return summary;
  }

  /// 手动选择的资产入索引(系统选择器授权,不受扫描授权范围限制)。
  /// 找不到的引用跳过,不假报成功。
  List<MediaAsset> importSelection(Iterable<String> assetIds,
      {CommandContext? ctx}) {
    final metas = adapter.assetsByIds(assetIds);
    final byId = {for (final m in metas) m.assetId: m};
    final result = <MediaAsset>[];
    for (final assetId in assetIds) {
      final meta = byId[assetId];
      if (meta == null) continue;

      var availability = meta.availability;
      String? contentHash;
      String? thumbRel;
      final mediaId = _findByPlatformId(meta.assetId)?.id ?? newId('mas');
      if (availability == MediaAvailability.localAccessible) {
        try {
          final bytes = adapter.readLocal(meta);
          contentHash = crypto.sha256.convert(bytes).toString();
          final thumbnail = adapter is PhotoThumbnailSource
              ? (adapter as PhotoThumbnailSource).readThumbnail(meta)
              : bytes;
          thumbRel = files.writeThumbnail(mediaId, thumbnail);
        } on SourceUnavailable catch (e) {
          availability = _availabilityFromReason(dbText(e.details['reason']));
        }
      }
      final timeStatus = meta.capturedAtUtc == null
          ? (meta.timeAmbiguous
              ? MediaTimeStatus.ambiguous
              : MediaTimeStatus.unknown)
          : MediaTimeStatus.known;
      final (asset, _) = _upsertAsset(
        meta,
        timeStatus: timeStatus,
        availability: availability,
        contentHash: contentHash,
        thumbRel: thumbRel,
        tripId: null,
        sourceKind: MediaSourceKind.manualPick,
        createId: mediaId,
      );
      result.add(asset);
    }
    if (result.isNotEmpty) {
      bus.emit(AppEvent.mediaIndexed, payload: {
        'source': 'manual_selection',
        'mediaIds': [for (final a in result) a.id],
      });
    }
    return result;
  }

  /// 批量校正相机时间偏移:只改 normalized_time = original + offset,
  /// 原始时间(original_time_utc)保留(A07)。返回校正的媒体数。
  int correctCameraOffset({
    required List<String> mediaIds,
    required int offsetMs,
    CommandContext? ctx,
  }) {
    var count = 0;
    adb.transaction(() {
      for (final id in mediaIds) {
        final rows = adb.rows(
            'SELECT original_time_utc FROM media_asset WHERE id = ?', [id]);
        if (rows.isEmpty) throw InvalidInput('媒体不存在: $id');
        final original = dbInt(rows.first['original_time_utc']);
        if (original == null) continue; // 原始时间未知,无从校正
        adb.db.execute(
          'UPDATE media_asset SET normalized_time_utc = ?, updated_at = ? WHERE id = ?',
          [original + offsetMs, now(), id],
        );
        count++;
      }
    });
    if (count > 0) {
      bus.emit(AppEvent.mediaIndexed, payload: {
        'timeCorrected': mediaIds,
        'offsetMs': offsetMs,
      });
    }
    return count;
  }

  /// 读取某次扫描任务的汇总(任务完成后)。
  ScanSummary? scanSummary(String jobId) {
    final result = jobs.byId(jobId)?.result;
    if (result == null) return null;
    return ScanSummary.fromJson(dbJsonMap(result));
  }

  MediaAsset? assetById(String id) {
    final rows = adb.rows('SELECT * FROM media_asset WHERE id = ?', [id]);
    return rows.isEmpty ? null : MediaAsset.fromRow(rows.first);
  }

  // -------------------------------------------------------------------------

  MediaAsset? _findByPlatformId(String platformAssetId) {
    final rows = adb.rows(
      'SELECT * FROM media_asset WHERE platform_asset_id = ? '
      'ORDER BY created_at LIMIT 1',
      [platformAssetId],
    );
    return rows.isEmpty ? null : MediaAsset.fromRow(rows.first);
  }

  /// upsert 一条资产观测。重复扫描幂等:platform_asset_id 相同只更新。
  /// normalized_time_utc 属于解释值,更新时保留已有校正,不写回。
  (MediaAsset, bool) _upsertAsset(
    PhotoAssetMeta meta, {
    required MediaTimeStatus timeStatus,
    required MediaAvailability availability,
    required String? contentHash,
    required String? thumbRel,
    required String? tripId,
    required MediaSourceKind sourceKind,
    String? createId,
  }) {
    final existing = _findByPlatformId(meta.assetId);
    final ts = now();
    if (existing == null) {
      final id = createId ?? newId('mas');
      adb.transaction(() {
        adb.db.execute('''
          INSERT INTO media_asset (id, trip_id, platform_asset_id, source_kind, source_ref,
            original_time_utc, time_status, normalized_time_utc, time_zone,
            original_lat, original_lng, type, size, thumbnail_rel_path, content_hash,
            availability, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, NULL, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ''', [
          id,
          tripId,
          meta.assetId,
          sourceKind.name,
          meta.sourceRef ?? meta.assetId,
          meta.capturedAtUtc,
          timeStatus.name,
          meta.timeZone,
          meta.lat,
          meta.lng,
          meta.type.name,
          meta.sizeBytes,
          thumbRel,
          contentHash,
          availability.name,
          ts,
          ts,
        ]);
      });
      return (assetById(id)!, true);
    }
    adb.transaction(() {
      adb.db.execute('''
        UPDATE media_asset SET
          trip_id = COALESCE(trip_id, ?),
          original_time_utc = ?,
          time_status = ?,
          time_zone = ?,
          original_lat = ?,
          original_lng = ?,
          type = ?,
          size = ?,
          thumbnail_rel_path = COALESCE(?, thumbnail_rel_path),
          content_hash = COALESCE(?, content_hash),
          availability = ?,
          updated_at = ?
        WHERE id = ?
      ''', [
        tripId,
        meta.capturedAtUtc,
        timeStatus.name,
        meta.timeZone,
        meta.lat,
        meta.lng,
        meta.type.name,
        meta.sizeBytes,
        thumbRel,
        contentHash,
        availability.name,
        ts,
        existing.id,
      ]);
    });
    return (assetById(existing.id)!, false);
  }

  bool _overlapsOtherTrip(String tripId, int atMs) {
    final rows = adb.rows('''
      SELECT id FROM trip
      WHERE id != ? AND deleted_at IS NULL
        AND COALESCE(actual_start_utc, planned_start_utc) IS NOT NULL
        AND COALESCE(actual_start_utc, planned_start_utc) <= ?
        AND (COALESCE(actual_end_utc, planned_end_utc) IS NULL
             OR ? <= COALESCE(actual_end_utc, planned_end_utc))
    ''', [tripId, atMs, atMs]);
    return rows.isNotEmpty;
  }

  MediaAvailability _availabilityFromReason(String? reason) => switch (reason) {
        'permissionLost' => MediaAvailability.permissionLost,
        'cloudOnly' => MediaAvailability.cloudOnly,
        'unsupported' => MediaAvailability.unsupported,
        _ => MediaAvailability.missing,
      };
}
