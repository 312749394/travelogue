/// 平台相册适配器抽象(架构总览 §2.2「平台相册、文件选择适配器」的 M3 边界)。
/// 纯 Dart 环境不存在平台相册:本包只定义接口,平台通道由宿主壳工程实现;
/// 测试使用内存假实现(见 test/fake_photo_source.dart)。
library;

import 'models.dart';

/// 适配器侧的一条资产观测元数据。
class PhotoAssetMeta {
  /// 平台资产 ID(相册局部唯一)。
  final String assetId;

  /// 平台来源引用(URI/路径等),存入 media_asset.source_ref。
  final String? sourceRef;

  /// 拍摄时间(UTC 毫秒);null = 时间未知。
  final int? capturedAtUtc;

  /// 平台层面多解(如无时区的本地时间可能落在多个行程)。
  final bool timeAmbiguous;
  final bool timeZoneKnown;
  final String? timeZone;
  final double? lat;
  final double? lng;
  final MediaType type;
  final int? sizeBytes;
  final String fileExt;
  final MediaAvailability availability;

  const PhotoAssetMeta({
    required this.assetId,
    this.sourceRef,
    this.capturedAtUtc,
    this.timeAmbiguous = false,
    this.timeZoneKnown = false,
    this.timeZone,
    this.lat,
    this.lng,
    this.type = MediaType.photo,
    this.sizeBytes,
    this.fileExt = 'jpg',
    this.availability = MediaAvailability.localAccessible,
  });
}

/// 枚举查询:范围与范围提示。
class PhotoListQuery {
  final TimeRange range;

  /// 调用方期望的枚举范围;适配器同时受自身真实授权约束。
  final AlbumScope scopeHint;

  const PhotoListQuery({required this.range, this.scopeHint = AlbumScope.all});
}

abstract interface class PhotoSourceAdapter {
  /// 相册授权能力(M3 §4 MediaPermissions.getCapabilities 的数据来源)。
  MediaCapabilities getCapabilities();

  /// 枚举授权范围内的资产。scope=selected 时只返回系统选择器选中的资产;
  /// scope=none 时返回空列表。含不可读资产(missing/permissionLost/cloudOnly/
  /// unsupported),由调用方按 availability 如实记录。
  List<PhotoAssetMeta> listAssets(PhotoListQuery query);

  /// 按 ID 取资产元数据,供手动选择(importSelection)使用。
  /// 不受扫描授权范围限制——系统选择器的每次选择本身就是一次授权;
  /// 找不到的 ID 直接不返回。
  List<PhotoAssetMeta> assetsByIds(Iterable<String> assetIds);

  /// 读本地字节。missing/permissionLost/unsupported/cloudOnly 分别抛
  /// SourceUnavailable,details['reason'] 如实区分。
  List<int> readLocal(PhotoAssetMeta asset);

  /// 获取云端原图。无网络或被拒绝时抛 NetworkUnavailable。
  List<int> fetchCloud(PhotoAssetMeta asset);
}

/// Optional source capability for a compact JPEG preview. Sources that do not
/// implement this continue to use original bytes as the thumbnail fallback.
abstract interface class PhotoThumbnailSource {
  List<int> readThumbnail(PhotoAssetMeta asset);
}
