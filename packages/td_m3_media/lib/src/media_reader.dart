/// MediaReader(M3 §4):缩略图与原图读取。
///
/// 读取优先级:托管副本 → 平台(本地/按策略云端)。仅缩略图可用时结果里
/// 明确标记"非原图"(isOriginal=false),UI 不得当作原图成功。
/// missing / permissionLost / cloudOnly(网络不允许)按各自错误如实区分。
library;

import 'dart:io';

import 'package:td_core/td_core.dart';

import 'managed_files.dart';
import 'media_storage.dart';
import 'models.dart';
import 'photo_source.dart';

class MediaReader {
  final AppDatabase adb;
  final PhotoSourceAdapter adapter;
  final MediaStorage storage;
  final ManagedFiles files;

  const MediaReader({
    required this.adb,
    required this.adapter,
    required this.storage,
    required this.files,
  });

  /// 读取缩略图。纯 Dart 环境不做位图解码,[size] 为展示尺寸意图,
  /// 缓存文件统一为 `thumbs/<mediaId>.jpg`(可重建)。
  MediaReadResult thumbnail(String mediaId, {int size = 512}) {
    final asset = _asset(mediaId);
    final thumb = File(files.thumbPath(mediaId));
    if (thumb.existsSync()) {
      return _result(asset, thumb.readAsBytesSync(),
          isOriginal: false, source: 'thumbFile');
    }
    final managed = storage.managedBy(mediaId);
    final managedFile = managed == null
        ? null
        : File(files.mediaFilePath(managed.relativePath));
    if (managed?.copyState == ManagedCopyState.ready &&
        managedFile!.existsSync()) {
      final bytes = managedFile.readAsBytesSync();
      files.writeThumbnail(mediaId, bytes); // 缓存,便于下次直接命中
      return _result(asset, bytes, isOriginal: false, source: 'managedCopy');
    }
    if (asset.availability == MediaAvailability.localAccessible) {
      final bytes = adapter.readLocal(_metaOf(asset));
      files.writeThumbnail(mediaId, bytes);
      return _result(asset, bytes, isOriginal: false, source: 'platformLocal');
    }
    throw _unavailableError(asset, what: '缩略图');
  }

  /// 读取原图。
  ///
  /// - 有托管副本 → 直接返回(availability 变化不影响已存副本);
  /// - localAccessible → 读平台本地;
  /// - cloudOnly → [networkPolicy] 允许时经 PhotoSourceAdapter.fetchCloud,
  ///   [saveManagedCopyOnCloudFetch] 为真时顺带落托管副本;
  ///   不允许时抛 NetworkUnavailable(可等待联网);
  /// - missing / permissionLost / unsupported → 各自的 SourceUnavailable。
  /// [allowThumbnailFallback] 为真且仅缩略图可用时,返回明确标记"非原图"的结果。
  MediaReadResult original(
    String mediaId, {
    NetworkPolicy networkPolicy = NetworkPolicy.disallow,
    bool allowThumbnailFallback = false,
    bool saveManagedCopyOnCloudFetch = false,
  }) {
    final asset = _asset(mediaId);
    final managed = storage.managedBy(mediaId);
    final managedFile = managed == null
        ? null
        : File(files.mediaFilePath(managed.relativePath));
    if (managed?.copyState == ManagedCopyState.ready &&
        managedFile!.existsSync()) {
      final bytes = managedFile.readAsBytesSync();
      return _result(asset, bytes, isOriginal: true, source: 'managedCopy');
    }
    switch (asset.availability) {
      case MediaAvailability.localAccessible:
        return _result(
          asset,
          adapter.readLocal(_metaOf(asset)),
          isOriginal: true,
          source: 'platformLocal',
        );
      case MediaAvailability.cloudOnly:
        if (networkPolicy == NetworkPolicy.allow) {
          final bytes = adapter.fetchCloud(_metaOf(asset));
          if (saveManagedCopyOnCloudFetch) {
            storage.ingestManagedBytes(mediaId, bytes);
          }
          return _result(asset, bytes,
              isOriginal: true, source: 'platformCloud');
        }
        if (allowThumbnailFallback) return _thumbFallback(asset);
        throw NetworkUnavailable('原图仅在云端,需允许网络获取', {'mediaId': mediaId});
      case MediaAvailability.permissionLost:
      case MediaAvailability.missing:
      case MediaAvailability.unsupported:
        if (allowThumbnailFallback) return _thumbFallback(asset);
        throw _unavailableError(asset, what: '原图');
    }
  }

  // -------------------------------------------------------------------------

  MediaReadResult _thumbFallback(MediaAsset asset) {
    final thumb = File(files.thumbPath(asset.id));
    if (!thumb.existsSync()) throw _unavailableError(asset, what: '原图');
    return MediaReadResult(
      mediaId: asset.id,
      bytes: thumb.readAsBytesSync(),
      isOriginal: false,
      source: 'thumbFile',
      availability: asset.availability,
      note: 'thumbnail_only: 原图当前不可用,此为缩略图',
    );
  }

  AppException _unavailableError(MediaAsset asset, {required String what}) {
    switch (asset.availability) {
      case MediaAvailability.cloudOnly:
        return NetworkUnavailable(
            '$what仅在云端,需允许网络获取', {'mediaId': asset.id, 'reason': 'cloudOnly'});
      case MediaAvailability.permissionLost:
        return SourceUnavailable('$what不可用: 相册权限已撤销',
            {'mediaId': asset.id, 'reason': 'permissionLost'});
      case MediaAvailability.missing:
        return SourceUnavailable(
            '$what不可用: 原文件已删除', {'mediaId': asset.id, 'reason': 'missing'});
      case MediaAvailability.unsupported:
        return SourceUnavailable(
            '$what不可用: 格式不受支持', {'mediaId': asset.id, 'reason': 'unsupported'});
      case MediaAvailability.localAccessible:
        return SourceUnavailable(
            '$what读取失败', {'mediaId': asset.id, 'reason': 'read_failed'});
    }
  }

  MediaAsset _asset(String mediaId) {
    final rows = adb.rows('SELECT * FROM media_asset WHERE id = ?', [mediaId]);
    if (rows.isEmpty) throw InvalidInput('媒体不存在: $mediaId');
    return MediaAsset.fromRow(rows.first);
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

  MediaReadResult _result(
    MediaAsset asset,
    List<int> bytes, {
    required bool isOriginal,
    required String source,
  }) {
    return MediaReadResult(
      mediaId: asset.id,
      bytes: bytes,
      isOriginal: isOriginal,
      source: source,
      availability: asset.availability,
    );
  }
}
