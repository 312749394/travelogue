/// M2 模块装配:注册迁移、注入时钟与默认算法参数,组装全部公开服务。
/// 生产环境由应用壳在收到 M1 的 TrackBatchCommitted 等事件后调用
/// TrackAnalysis.schedule;执行器由应用层任务循环驱动(executeNext/drain)。
library;

import 'package:td_core/td_core.dart';

import 'analysis_engine.dart';
import 'analysis_service.dart';
import 'corrections.dart';
import 'dedupe.dart';
import 'migrations.dart';
import 'models.dart';

class M2TrackModule {
  final AppDatabase adb;
  final EventBus bus;
  final NowMs now;

  /// 默认算法参数(实验初值,可被 rebuild(tripId, config) 按次覆盖)。
  final TrackAnalysisConfig defaultConfig;

  /// 执行阶段钩子(测试注入:在计算与发布之间观察/干预)。
  final void Function(String phase, Map<String, Object?> info)? onEnginePhase;

  late final JobQueue jobs;
  late final DedupeStore dedupe;
  late final CorrectionStore correctionStore;
  late final TrackAnalysis analysis;
  late final AnalysisEngine engine;
  late final TrackAnalysisQuery query;
  late final TrackCorrections corrections;
  late final TrackCorrectionsQuery correctionsQuery;

  M2TrackModule({
    required this.adb,
    required this.bus,
    NowMs? clock,
    TrackAnalysisConfig? defaultConfig,
    void Function(String phase, Map<String, Object?> info)? onEnginePhase,
  })  : now = clock ?? systemNowMs,
        defaultConfig = defaultConfig ?? const TrackAnalysisConfig(),
        onEnginePhase = onEnginePhase {
    adb.registerMigrations('m2', m2Migrations);
    jobs = JobQueue(adb, clock: now);
    dedupe = DedupeStore(adb, clock: now);
    correctionStore = CorrectionStore(adb);
    analysis = TrackAnalysis(adb: adb, jobs: jobs, now: now);
    engine = AnalysisEngine(
      adb: adb,
      jobs: jobs,
      bus: bus,
      now: now,
      defaultConfig: this.defaultConfig,
      corrections: correctionStore,
      onPhase: onEnginePhase,
    );
    query = TrackAnalysisQuery(adb: adb, jobs: jobs);
    corrections = TrackCorrections(
      adb: adb,
      jobs: jobs,
      now: now,
      dedupe: dedupe,
      store: correctionStore,
    );
    correctionsQuery = TrackCorrectionsQuery(adb: adb, jobs: jobs);
  }

  /// 应用所有未执行迁移(启动时调用一次)。
  void migrate({void Function(String owner, int version)? onApplied}) =>
      adb.migrate(onApplied: onApplied);
}
