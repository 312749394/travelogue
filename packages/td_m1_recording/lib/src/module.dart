/// M1 模块装配:注册迁移、注入适配器与时钟,组装全部公开服务。
/// 生产环境由应用壳提供 LocationAdapter / NativeCollector / FileAdapter 实现;
/// 测试注入可控假实现。本包不实现任何平台通道。
library;

import 'package:td_core/td_core.dart';

import 'adapters.dart';
import 'dedupe.dart';
import 'gpx_import.dart';
import 'migrations.dart';
import 'recording_recovery.dart';
import 'recording_service.dart';
import 'track_service.dart';
import 'trip_service.dart';

class M1RecordingModule {
  final AppDatabase adb;
  final EventBus bus;
  final NowMs now;
  final LocationAdapter location;
  final NativeCollector collector;
  final FileAdapter files;
  late final JobQueue jobs;

  late final DedupeStore dedupe;
  late final TripCommands tripCommands;
  late final TripQuery tripQuery;
  late final RecordingFlow flow;
  late final RecordingQuery recordingQuery;
  late final GapCommands gapCommands;
  late final TrackIngest trackIngest;
  late final TrackQuery trackQuery;
  late final TrackImport trackImport;
  late final RecordingRecovery recovery;

  M1RecordingModule({
    required this.adb,
    required this.bus,
    required this.location,
    required this.collector,
    required this.files,
    NowMs? clock,
    void Function(String tripId)? onTripTrashed,
  })  : now = clock ?? systemNowMs {
    adb.registerMigrations('m1', m1Migrations);
    jobs = JobQueue(adb, clock: now);
    dedupe = DedupeStore(adb, clock: now);
    tripCommands = TripCommands(
        adb: adb, now: now, dedupe: dedupe, onTripTrashed: onTripTrashed);
    tripQuery = TripQuery(adb);
    flow = RecordingFlow(
      adb: adb,
      bus: bus,
      now: now,
      location: location,
      collector: collector,
      dedupe: dedupe,
    );
    recordingQuery =
        RecordingQuery(adb: adb, now: now, location: location);
    gapCommands = GapCommands(adb: adb, now: now, dedupe: dedupe);
    trackIngest =
        TrackIngest(adb: adb, bus: bus, now: now, dedupe: dedupe);
    trackQuery = TrackQuery(adb);
    trackImport =
        TrackImport(adb: adb, files: files, jobs: jobs, now: now, dedupe: dedupe);
    recovery = RecordingRecovery(
        adb: adb, collector: collector, bus: bus, now: now);
  }

  /// 应用所有未执行迁移(启动时调用一次)。
  void migrate({void Function(String owner, int version)? onApplied}) =>
      adb.migrate(onApplied: onApplied);

  /// 清理过期的命令幂等记录,返回删除行数。cmd_dedupe 按轨迹批次累积
  /// 完整 ack JSON,无界增长;幂等重试窗口(同 request_id 的客户端重试)
  /// 远短于保留期,过期行可安全删除。建议启动时调用一次。
  int pruneCommandDedupe({Duration retention = const Duration(days: 30)}) {
    final cutoff = now() - retention.inMilliseconds;
    adb.db.execute('DELETE FROM cmd_dedupe WHERE created_at < ?', [cutoff]);
    return adb.db.updatedRows;
  }
}
