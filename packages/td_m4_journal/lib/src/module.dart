/// M4 模块装配:注册迁移、注入时钟与阈值参数,组装全部公开服务。
/// 上游数据(M1 trip、M2 current_analysis/analysis_run/stay/track_issue、
/// M3 media_asset/match_candidate/match_decision)按 SCHEMA.md 契约列名
/// 直接 SQL 只读;不 import 并行收尾中的上游包,不写任何上游表。
library;

import 'package:td_core/td_core.dart';

import 'dedupe.dart';
import 'journal_commands.dart';
import 'journal_query.dart';
import 'journal_store.dart';
import 'migrations.dart';
import 'models.dart';
import 'organizer.dart';
import 'suggestions.dart';

class M4JournalModule {
  final AppDatabase adb;
  final EventBus bus;
  final NowMs now;

  /// 建议阈值(默认 20 分钟 / 置信度 0.5,实验初值)。
  final SuggestionConfig suggestConfig;

  /// 当地日期推定(默认按固定偏移或 UTC,应用壳可注入 IANA 实现)。
  final LocalDateResolver localDateResolver;

  late final JobQueue jobs;
  late final DedupeStore dedupe;
  late final JournalStore store;
  late final Suggestions suggestions;
  late final SuggestionEngine engine;
  late final SuggestionsQuery suggestionsQuery;
  late final Organizer organizer;
  late final OrganizerQuery organizerQuery;
  late final JournalCommands commands;
  late final JournalQuery query;

  M4JournalModule({
    required this.adb,
    required this.bus,
    NowMs? clock,
    SuggestionConfig? suggestConfig,
    LocalDateResolver? localDate,
  })  : now = clock ?? systemNowMs,
        suggestConfig = suggestConfig ?? const SuggestionConfig(),
        localDateResolver = localDate ?? utcLocalDate {
    adb.registerMigrations('m4', m4Migrations);
    jobs = JobQueue(adb, clock: now);
    dedupe = DedupeStore(adb, clock: now);
    store = JournalStore(adb, now: now, resolver: localDateResolver);
    suggestions = Suggestions(adb: adb, jobs: jobs, now: now);
    engine = SuggestionEngine(
        adb: adb, jobs: jobs, bus: bus, now: now, config: this.suggestConfig);
    suggestionsQuery = SuggestionsQuery(adb);
    organizer = Organizer(
        adb: adb, store: store, dedupe: dedupe, bus: bus, now: now);
    organizerQuery = OrganizerQuery(adb);
    commands = JournalCommands(
        adb: adb, store: store, dedupe: dedupe, bus: bus, now: now);
    query = JournalQuery(adb: adb, store: store);
  }

  /// 应用所有未执行迁移(启动时调用一次)。
  void migrate({void Function(String owner, int version)? onApplied}) =>
      adb.migrate(onApplied: onApplied);

  /// 领取并执行一个待处理的 M4 任务(m4_suggest)。
  /// 返回是否执行了任务;供应用层任务运行器循环调用。
  /// 提交前执行器自行复核取消标记(A14)。
  /// 执行器抛错时先把本轮领取的任务转为失败重试(仍在 running 才处理,
  /// 执行器内部已自行 fail 的不重复),再原样上抛——否则按文档循环调用
  /// 的嵌入方会把任务永久卡在 running。
  bool runOnePendingJob() {
    final job = jobs.claimNext(kind: m4SuggestJobKind);
    if (job == null) return false;
    try {
      engine.executeJob(job.jobId);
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
