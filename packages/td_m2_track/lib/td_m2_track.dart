/// td_m2_track:M2 轨迹整理。
///
/// TrackAnalysis/TrackAnalysisQuery(分析任务与当前版本)、AnalysisEngine
/// (执行器:窗口规划、停留/移动段/异常算法、版本切换保护)、
/// TrackCorrections/TrackCorrectionsQuery(纠错预览/应用/撤销)。
///
/// 产品前提见 docs/modules/M2-轨迹整理.md;跨包表结构遵循 packages/SCHEMA.md:
/// 只读 M1 的 raw_track_point / recording_gap / track_ingest_watermark / trip,
/// 不改写任何原始观测。算法参数(约 200 米 / 20 分钟)是实验初值,
/// 通过 TrackAnalysisConfig 注入,不作准确性承诺。
library;

export 'src/analysis_engine.dart';
export 'src/analysis_service.dart';
export 'src/corrections.dart';
export 'src/dedupe.dart';
export 'src/geo.dart';
export 'src/migrations.dart';
export 'src/models.dart';
export 'src/module.dart';
