import 'dart:io';

import 'package:td_core/td_core.dart';
import 'package:test/test.dart';

void main() {
  group('ids', () {
    test('唯一且带前缀', () {
      final a = newId('trip');
      final b = newId('trip');
      expect(a, startsWith('trip_'));
      expect(a, isNot(equals(b)));
      expect(newRequestId(), isNot(equals(newRequestId())));
    });
  });

  group('cursor', () {
    test('往返编解码', () {
      final c = CursorCodec.encode({'offset': 10, 'id': 'x'});
      expect(CursorCodec.decode(c), {'offset': 10, 'id': 'x'});
    });
  });

  group('AppDatabase', () {
    test('迁移按版本应用且幂等', () {
      final db = AppDatabase.memory();
      db.registerMigrations('m_demo', [
        const Migration(
            1, 'init', ['CREATE TABLE demo (id TEXT PRIMARY KEY, v INTEGER)']),
        const Migration(
            2, 'add_col', ['ALTER TABLE demo ADD COLUMN note TEXT']),
      ]);
      db.migrate();
      expect(db.appliedVersion('m_demo'), 2);
      db.migrate(); // 重复调用不报错
      expect(db.appliedVersion('m_demo'), 2);
      db.rows("INSERT INTO demo (id, v, note) VALUES ('a', 1, 'ok')");
      expect(db.rows('SELECT * FROM demo').first['note'], 'ok');
      db.close();
    });

    test('事务回滚', () {
      final db = AppDatabase.memory();
      db.db.execute('CREATE TABLE t (id TEXT PRIMARY KEY)');
      expect(
        () => db.transaction(() {
          db.db.execute("INSERT INTO t VALUES ('1')");
          throw StateError('boom');
        }),
        throwsStateError,
      );
      expect(db.rows('SELECT * FROM t'), isEmpty);
      db.close();
    });

    test('嵌套事务共享外层事务', () {
      final db = AppDatabase.memory();
      db.db.execute('CREATE TABLE t (id TEXT PRIMARY KEY)');
      db.transaction(() {
        db.transaction(() => db.db.execute("INSERT INTO t VALUES ('a')"));
        expect(db.inTransaction, isTrue);
      });
      expect(db.rows('SELECT * FROM t').length, 1);
      // 内层抛错被外层捕获时,外层事务仍可提交
      db.transaction(() {
        try {
          db.transaction(() => throw StateError('inner'));
        } catch (_) {}
        db.db.execute("INSERT INTO t VALUES ('b')");
      });
      expect(db.rows('SELECT * FROM t').length, 2);
      db.close();
    });

    test('文件数据库启用 WAL 与 NORMAL 同步模式', () {
      final tmpDir = Directory.systemTemp.createTempSync('td_core_test_');
      final path = '${tmpDir.path}/test.sqlite';
      try {
        final db = AppDatabase.file(path);
        final journal = db.db.select('PRAGMA journal_mode');
        expect(journal.first.values.first.toString().toLowerCase(), 'wal');
        final syncMode = db.db.select('PRAGMA synchronous');
        expect(syncMode.first.values.first, 1); // 1 = NORMAL
        db.close();
      } finally {
        tmpDir.deleteSync(recursive: true);
      }
    });
  });

  group('JobQueue', () {
    late AppDatabase db;
    late JobQueue q;
    var nowMs = 1000;

    setUp(() {
      db = AppDatabase.memory();
      q = JobQueue(db, clock: () => nowMs);
    });

    test('dedupe:同键活动任务不重复入队', () {
      final j1 = q.enqueue(kind: 'analyze', dedupeKey: 'a:1:full');
      final j2 = q.enqueue(kind: 'analyze', dedupeKey: 'a:1:full');
      expect(j1.jobId, equals(j2.jobId));
      expect(q.listByTrip('a', activeOnly: true), isEmpty); // 未绑定 trip
    });

    test('完成后同键可再次入队', () {
      final j1 = q.enqueue(kind: 'k', dedupeKey: 'd', tripId: 't1');
      final c = q.claimNext()!;
      expect(c.jobId, j1.jobId);
      expect(c.attempts, 1);
      q.complete(j1.jobId);
      final j2 = q.enqueue(kind: 'k', dedupeKey: 'd', tripId: 't1');
      expect(j2.jobId, isNot(equals(j1.jobId)));
    });

    test('失败重试转 waiting,超次数转 failed', () {
      final j = q.enqueue(kind: 'k', dedupeKey: 'd');
      for (var i = 0; i < 5; i++) {
        nowMs += 3000; // 越过重试等待时间
        final c = q.claimNext()!;
        expect(c.state, JobState.running);
        q.fail(c.jobId, 'err$i');
      }
      // 第 5 次尝试失败后 attempts=5,达到上限
      expect(q.byId(j.jobId)!.state, JobState.failed);
      expect(q.byId(j.jobId)!.lastError, 'err4');
    });

    test('retryNow 让延迟等待任务立即可执行,不复活终态任务', () {
      final j = q.enqueue(kind: 'k', dedupeKey: 'd');
      q.claimNext();
      q.fail(j.jobId, 'temporary');
      expect(q.byId(j.jobId)!.state, JobState.waiting);
      expect(q.claimNext(), isNull, reason: '退避时间尚未到达');

      expect(q.retryNow(j.jobId), isTrue);
      expect(q.byId(j.jobId)!.state, JobState.queued);
      expect(q.claimNext()!.jobId, j.jobId);
      q.complete(j.jobId);
      expect(q.retryNow(j.jobId), isFalse);
      expect(q.byId(j.jobId)!.state, JobState.succeeded);
    });

    test('取消:排队任务直接取消,运行中标记请求', () {
      final j = q.enqueue(kind: 'k', dedupeKey: 'd', tripId: 't1');
      q.requestCancel(j.jobId);
      expect(q.byId(j.jobId)!.state, JobState.cancelled);

      final j2 = q.enqueue(kind: 'k2', dedupeKey: 'd2', tripId: 't1');
      q.claimNext();
      q.requestCancel(j2.jobId);
      expect(q.byId(j2.jobId)!.state, JobState.running);
      expect(q.byId(j2.jobId)!.cancelRequested, isTrue);
      expect(q.isCancelRequested(j2.jobId), isTrue);
    });

    test('cancelTripPending 批量取消并标记运行中', () {
      final running = q.enqueue(kind: 'k4', dedupeKey: 'd4', tripId: 't1');
      q.claimNext(); // 此时唯一任务,领取的是 d4
      q.enqueue(kind: 'k1', dedupeKey: 'd1', tripId: 't1');
      q.enqueue(kind: 'k2', dedupeKey: 'd2', tripId: 't1');
      q.enqueue(kind: 'k3', dedupeKey: 'd3', tripId: 't2');

      final n = q.cancelTripPending('t1');
      expect(n, 2);
      expect(q.byId(running.jobId)!.state, JobState.running);
      expect(q.byId(running.jobId)!.cancelRequested, isTrue);
      // 排队任务已被取消;运行中的任务仍列为活动,但带取消标记,
      // 执行器提交前必须复核(A14)。
      expect(q.listByTrip('t1', activeOnly: true).map((j) => j.jobId),
          [running.jobId]);
      expect(q.listByTrip('t2', activeOnly: true).length, 1);
    });

    test('recoverStaleRunning 复位超龄运行任务', () {
      final j = q.enqueue(kind: 'k', dedupeKey: 'd');
      q.claimNext();
      nowMs += 11 * 60 * 1000; // 10 分钟后
      final stale = q.recoverStaleRunning();
      expect(stale.map((s) => s.jobId), contains(j.jobId));
      expect(q.byId(j.jobId)!.state, JobState.queued);
    });

    test('单进程重启恢复全部 running 任务', () {
      final j = q.enqueue(kind: 'k', dedupeKey: 'restart');
      q.claimNext();
      final cancelled = q.enqueue(kind: 'k', dedupeKey: 'cancelled');
      q.claimNext();
      q.requestCancel(cancelled.jobId);
      final restored = q.recoverStaleRunning(maxAge: null);
      expect(restored.map((s) => s.jobId), contains(j.jobId));
      expect(q.byId(j.jobId)!.state, JobState.queued);
      expect(q.byId(cancelled.jobId)!.state, JobState.cancelled);
      expect(q.claimNext()!.jobId, j.jobId);
    });

    test('checkpoint 与 result 保存', () {
      final j = q.enqueue(kind: 'k', dedupeKey: 'd');
      q.claimNext();
      q.checkpoint(j.jobId, '{"last":5}');
      q.complete(j.jobId, resultJson: '{"ok":true}');
      final done = q.byId(j.jobId)!;
      expect(done.checkpoint, '{"last":5}');
      expect(done.result, '{"ok":true}');
      expect(done.isTerminal, isTrue);
    });

    test('complete 只对 running 任务生效,不覆盖其他状态', () {
      final done = q.enqueue(kind: 'k1', dedupeKey: 'd1');
      q.claimNext();
      q.complete(done.jobId);
      // 迟到的再次提交不得改写已成功任务。
      q.complete(done.jobId, resultJson: '{"late":1}');
      expect(q.byId(done.jobId)!.result, isNull);
      expect(q.byId(done.jobId)!.state, JobState.succeeded);

      final queued = q.enqueue(kind: 'k2', dedupeKey: 'd2');
      q.complete(queued.jobId, resultJson: '{"ghost":1}');
      expect(q.byId(queued.jobId)!.state, JobState.queued,
          reason: '排队任务不能被 complete 直接标成成功');

      final failed = q.enqueue(kind: 'k3', dedupeKey: 'd3');
      // 第二部分遗留的 d2 仍为 queued 且创建更早,按 kind 领取目标任务。
      q.claimNext(kind: 'k3');
      q.fail(failed.jobId, 'boom', maxAttempts: 1);
      q.complete(failed.jobId, resultJson: '{"ghost":2}');
      expect(q.byId(failed.jobId)!.state, JobState.failed,
          reason: '失败任务不能被 complete 复活');
    });

    test('waitFor 对已请求取消的运行任务直接终结为 failed', () {
      final j = q.enqueue(kind: 'k', dedupeKey: 'd');
      q.claimNext();
      q.requestCancel(j.jobId);
      q.waitFor(j.jobId, nowMs + 60 * 1000);
      final done = q.byId(j.jobId)!;
      expect(done.state, JobState.failed,
          reason: '已请求取消的任务进入 waiting 会成为永远无法领取的僵尸');
      expect(done.lastError, 'cancelled while waiting');

      // 未请求取消的等待行为不变。
      final j2 = q.enqueue(kind: 'k2', dedupeKey: 'd2');
      q.claimNext();
      q.waitFor(j2.jobId, nowMs + 60 * 1000);
      expect(q.byId(j2.jobId)!.state, JobState.waiting);
    });

    test('terminateCancelled 把运行中任务终结为 cancelled 且不可被覆盖', () {
      final j = q.enqueue(kind: 'k', dedupeKey: 'd');
      q.claimNext();
      q.requestCancel(j.jobId); // 运行中:仅置位取消标志。
      expect(q.byId(j.jobId)!.state, JobState.running);

      q.terminateCancelled(j.jobId);
      final done = q.byId(j.jobId)!;
      expect(done.state, JobState.cancelled);
      expect(done.isTerminal, isTrue);

      // 迟到的提交不得改写终态。
      q.complete(j.jobId, resultJson: '{"late":1}');
      expect(q.byId(j.jobId)!.state, JobState.cancelled);
      expect(q.byId(j.jobId)!.result, isNull);
    });
  });

  group('EventBus', () {
    test('按 kind 与全部两种订阅', () {
      final bus = EventBus(clock: () => 42);
      final seen = <String>[];
      bus.subscribe((e) => seen.add('all:${e.kind}'));
      bus.subscribe((e) => seen.add('kind:${e.entityId}'),
          kind: AppEvent.journalChanged);
      bus.emit(AppEvent.tripFinished, tripId: 't1');
      bus.emit(AppEvent.journalChanged, tripId: 't1', entityId: 's1');
      expect(seen, ['all:TripFinished', 'all:JournalChanged', 'kind:s1']);
      // clock 注入生效
      bus.subscribe((e) => expect(e.atUtcMs, 42), kind: AppEvent.tripTrashed);
      bus.emit(AppEvent.tripTrashed);
    });

    test('监听者异常被隔离,其他监听者仍收到事件且 publish 不抛', () {
      final bus = EventBus(clock: () => 42);
      final seen = <String>[];
      bus.subscribe((e) => throw StateError('boom'));
      bus.subscribe((e) => seen.add('after:${e.kind}'));
      bus.subscribe((e) => seen.add('kind:${e.entityId}'),
          kind: AppEvent.journalChanged);
      expect(
        () => bus.emit(AppEvent.journalChanged, tripId: 't1', entityId: 's1'),
        returnsNormally,
        reason: '事件在事务提交后发布,监听者异常不得让提交方表现为失败',
      );
      expect(seen, ['after:JournalChanged', 'kind:s1'],
          reason: '抛错监听者之后的订阅者仍收到事件');
    });

    test('unsubscribe 后不再收到事件', () {
      final bus = EventBus(clock: () => 42);
      final seen = <String>[];
      void all(AppEvent e) => seen.add('all:${e.kind}');
      void kind(AppEvent e) => seen.add('kind:${e.kind}');
      bus.subscribe(all);
      bus.subscribe(kind, kind: AppEvent.tripFinished);
      bus.emit(AppEvent.tripFinished);
      expect(seen, ['all:TripFinished', 'kind:TripFinished']);

      bus.unsubscribe(all);
      bus.unsubscribe(kind, kind: AppEvent.tripFinished);
      bus.emit(AppEvent.tripFinished);
      expect(seen, ['all:TripFinished', 'kind:TripFinished'],
          reason: '退订后事件不再派发');
    });
  });
}
