/// td_m3_media:M3 媒体与匹配。
///
/// MediaPermissions(授权能力)、MediaIndex(扫描与手动导入、相机时间校正)、
/// MediaQuery(列表)、MediaReader(缩略图/原图读取)、MediaStorage(托管副本与
/// 恢复核对、引用清理)、MediaMatching/MediaMatchingQuery(照片匹配候选与决定)。
///
/// 产品前提:本地优先、允许联网、不接自有后台(见 docs/modules/M3-媒体与匹配.md)。
/// 平台相册经 PhotoSourceAdapter 抽象注入,本包不含平台通道。
library;

export 'src/db_util.dart';
export 'src/managed_files.dart';
export 'src/media_index.dart';
export 'src/media_matching.dart';
export 'src/media_permissions.dart';
export 'src/media_query.dart';
export 'src/media_reader.dart';
export 'src/media_storage.dart';
export 'src/migrations.dart';
export 'src/models.dart';
export 'src/module.dart';
export 'src/photo_source.dart';
