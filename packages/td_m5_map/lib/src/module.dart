library;

import 'package:td_core/td_core.dart';

import 'adapters.dart';
import 'exports.dart';
import 'map_query.dart';
import 'migrations.dart';
import 'places.dart';
import 'recaps.dart';
import 'stats.dart';

class M5MapModule {
  final AppDatabase adb;
  final EventBus bus;
  final NowMs now;
  late final JobQueue jobs;
  late final PlaceSearch placeSearch;
  late final PlaceResolver placeResolver;
  late final Places places;
  late final MapQuery mapQuery;
  late final TripStatsQuery stats;
  late final Recaps recaps;
  late final ExportFlow exportFlow;
  late final TrackExport trackExport;
  late final ExportQuery exportQuery;

  M5MapModule(
      {required this.adb,
      required this.bus,
      required String exportRoot,
      PlaceProvider? placeProvider,
      NowMs? clock})
      : now = clock ?? systemNowMs {
    adb.registerMigrations('m5', m5Migrations);
    jobs = JobQueue(adb, clock: now);
    placeSearch = PlaceSearch(adb: adb, provider: placeProvider, clock: now);
    placeResolver =
        PlaceResolver(adb: adb, provider: placeProvider, clock: now);
    places = Places(adb, clock: now);
    mapQuery = MapQuery(adb);
    stats = TripStatsQuery(adb);
    recaps = Recaps(adb, clock: now);
    exportFlow = ExportFlow(
        adb: adb,
        jobs: jobs,
        recaps: recaps,
        stats: stats,
        outputRootPath: exportRoot,
        clock: now);
    trackExport = TrackExport(exportFlow);
    exportQuery = ExportQuery(adb, jobs);
  }

  void migrate({void Function(String owner, int version)? onApplied}) =>
      adb.migrate(onApplied: onApplied);

  /// 领取并执行一个待处理的 M5 任务(m5_export)。
  /// 执行器抛错时先把本轮领取的任务转为失败重试(仍非终态才处理,
  /// 执行器内部已自行 fail 的不重复),再原样上抛——否则按文档循环调用
  /// 的嵌入方会把任务永久卡在 running。
  bool runOnePendingJob() {
    final job = jobs.claimNext(kind: ExportFlow.jobKind);
    if (job == null) return false;
    try {
      exportFlow.execute(job);
    } catch (error) {
      final j = jobs.byId(job.jobId);
      if (j != null && !j.isTerminal) {
        jobs.fail(job.jobId, error.toString());
      }
      rethrow;
    }
    return true;
  }
}
