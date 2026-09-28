/// td_m1_recording:M1 旅行与记录。
///
/// TripCommands/TripQuery(旅行)、RecordingFlow/RecordingQuery/GapCommands
/// (记录会话与缺口)、TrackIngest/TrackQuery(原始轨迹)、TrackImport(GPX)、
/// RecordingRecovery(启动恢复检查)。
///
/// 产品前提:本地优先、允许联网、不接自有后台(见 docs/modules/M1-旅行与记录.md)。
/// 平台能力(定位、系统权限、文件)经 adapters.dart 抽象注入,本包不含平台通道。
library;

export 'src/adapters.dart';
export 'src/dedupe.dart';
export 'src/gpx_import.dart';
export 'src/migrations.dart';
export 'src/models.dart';
export 'src/module.dart';
export 'src/recording_recovery.dart';
export 'src/recording_service.dart';
export 'src/track_service.dart';
export 'src/trip_service.dart';
