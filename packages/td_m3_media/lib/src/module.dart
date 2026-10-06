/// M3 模块装配:注册迁移、注入相册适配器与文件根,组装全部公开服务。
/// 生产环境由应用壳提供 PhotoSourceAdapter 实现;测试注入内存假实现。
library;

import 'package:td_core/td_core.dart';

import 'managed_files.dart';
import 'media_index.dart';
import 'media_matching.dart';
import 'media_permissions.dart';
import 'media_query.dart';
import 'media_reader.dart';
import 'media_storage.dart';
import 'migrations.dart';
import 'models.dart';
import 'photo_source.dart';

class M3MediaModule {
  final AppDatabase adb;
  final EventBus bus;
  final PhotoSourceAdapter adapter;
  final ManagedFiles files;
  final NowMs now;

  /// 是否允许为 cloudOnly 资产经网络获取原图(独立设置;
  /// 允许联网 ≠ 默认允许移动数据下载所有原图,M3 §4)。
  final bool cloudFetchAllowed;

  /// 可用空间检查(注入;null 不检查)。
  final FreeBytesChecker? freeBytesChecker;

  late final JobQueue jobs;
  late final MediaPermissions permissions;
  late final MediaIndex index;
  late final MediaQuery query;
  late final MediaReader reader;
  late final MediaStorage storage;
  late final MediaMatching matching;
  late final MediaMatchingQuery matchingQuery;

  M3MediaModule({
    required this.adb,
    required this.bus,
    required this.adapter,
    required String filesRootDir,
    NowMs? clock,
    this.cloudFetchAllowed = false,
    this.freeBytesChecker,
    MatchConfig? matchConfig,
  })  : files = ManagedFiles(filesRootDir),
        now = clock ?? systemNowMs {
    adb.registerMigrations('m3', m3Migrations);
    jobs = JobQueue(adb, clock: now);
    permissions = MediaPermissions(adapter);
    index = MediaIndex(
      adb: adb, jobs: jobs, bus: bus, adapter: adapter, files: files, clock: now);
    query = MediaQuery(adb);
    storage = MediaStorage(
      adb: adb, jobs: jobs, bus: bus, adapter: adapter, files: files,
      clock: now, cloudFetchAllowed: cloudFetchAllowed,
      freeBytesChecker: freeBytesChecker);
    reader = MediaReader(
      adb: adb, adapter: adapter, storage: storage, files: files);
    matching = MediaMatching(
        adb: adb, jobs: jobs, clock: now, matchConfig: matchConfig);
    matchingQuery = MediaMatchingQuery(adb);
    files.ensureDirs();
  }

  /// 应用所有未执行迁移(启动时调用一次)。
  void migrate({void Function(String owner, int version)? onApplied}) =>
      adb.migrate(onApplied: onApplied);

  /// 领取并执行一个待处理的 M3 任务(scan / copy / match)。
  /// 返回是否执行了任务;供应用层任务运行器循环调用。
  /// 提交前各执行器自行复核取消标记(A14)。
  /// 执行器抛错时先把本轮领取的任务转为失败重试(仍非终态才处理,
  /// 执行器内部已自行 fail 的不重复),再原样上抛——否则按文档循环调用
  /// 的嵌入方会把任务永久卡在 running。
  bool runOnePendingJob() {
    final job = jobs.claimNext(kind: MediaIndex.jobKind) ??
        jobs.claimNext(kind: MediaStorage.jobKind) ??
        jobs.claimNext(kind: MediaMatching.jobKind);
    if (job == null) return false;
    try {
      switch (job.kind) {
        case MediaIndex.jobKind:
          index.executeScan(job);
        case MediaStorage.jobKind:
          storage.executeCopy(job);
        case MediaMatching.jobKind:
          matching.executeMatch(job);
      }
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
