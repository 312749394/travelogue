/// M2 测试:覆盖 M2 文档与架构总览验收场景 A03/A04/A14 中归属 M2 的部分——
/// 停留判定与参数注入、交通方式、跨午夜/跨批次停留、缺口截断、
/// 迟到点重处理、批次边界开放停留、重算保护、修正(预览/应用/撤销/冲突)、
/// 分页、取消与调度合并。
library;

import 'package:td_core/td_core.dart';
import 'package:td_m2_track/td_m2_track.dart';
import 'package:test/test.dart';

import 'test_helper.dart';

const int minute = 60 * 1000;
final int day = DateTime.utc(2024, 9, 21).millisecondsSinceEpoch;

void main() {
  group('停留判定', () {
    test('默认参数:半径内持续 25 分钟为停留,末尾开放', () {
      final h = Harness();
      final trip = h.newTrip('杭州慢游');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(6 * i), 120);
      }
      h.scheduleAndDrain(trip);

      final snap = h.m2.query.getCurrent(trip);
      expect(snap.hasCurrent, isTrue);
      expect(snap.stays.length, 1, reason: '25 分钟群聚应识别为一个停留');
      final stay = snap.stays.first;
      expect(stay.arrivalUtc, t0);
      expect(stay.isOpen, isTrue, reason: '区间末尾未离开为开放停留');
      expect(stay.departureUtc, isNull);
      expect(stay.confidence, greaterThan(0.5));
      expect(snap.segments, isEmpty);
      expect(snap.observedDistanceM, 0);
      expect(snap.inputHighWatermark, h.watermark(trip));
      expect(snap.updating, isFalse);
      expect(snap.pendingRanges, isEmpty);
      expect(stay.sourceAnchorJson['startUtc'], t0);
    });

    test('同位置相隔 6 小时的两点不整体判停留', () {
      final h = Harness();
      final trip = h.newTrip('故地重游');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      h.pt(trip, s, t0, 30, 120);
      h.pt(trip, s, t0 + 6 * 60 * minute, 30, 120);
      h.scheduleAndDrain(trip);

      final snap = h.m2.query.getCurrent(trip);
      expect(snap.stays, isEmpty, reason: '采样间隔超过阈值的同位置点不能合并为停留');
      expect(snap.segments.first.mode, 'unknown', reason: '零距离移动段数据不足');
      expect(
        snap.issues.where((i) => i.kind == IssueKind.gapSuspect).length,
        1,
        reason: '无缺口记录的长间隔应被标记为疑似缺口',
      );
    });

    test('参数注入:改小停留半径后同一群聚不再停留', () {
      final h = Harness();
      final trip = h.newTrip('参数实验');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(11 * i), 120);
      }
      h.scheduleAndDrain(trip);
      expect(h.m2.query.getCurrent(trip).stays.length, 1,
          reason: '默认 200m 半径下漂移 264m 的群聚仍是停留');

      h.m2.analysis.rebuild(trip,
          config: const TrackAnalysisConfig(stayRadiusM: 50), ctx: h.ctx());
      h.m2.engine.drain();

      final snap = h.m2.query.getCurrent(trip);
      expect(snap.stays, isEmpty, reason: '50m 半径下群聚被拆散,无停留');
      final runs = h.adb.rows('SELECT * FROM analysis_run');
      expect(runs.length, 2);
      expect(runs.map((r) => r['state']).toSet(), {'superseded', 'ready'});
      expect(runs.first['config_hash'], isNot(equals(runs.last['config_hash'])),
          reason: '参数变化应体现在 config_hash');
    });

    test('参数注入:提高最短停留时长后 24 分钟群聚不成停留', () {
      final h = Harness();
      final trip = h.newTrip('参数实验');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(6 * i), 120);
      }
      h.scheduleAndDrain(trip);
      h.m2.analysis.rebuild(trip,
          config: const TrackAnalysisConfig(stayMinMs: 40 * minute), ctx: h.ctx());
      h.m2.engine.drain();
      expect(h.m2.query.getCurrent(trip).stays, isEmpty,
          reason: '40 分钟阈值下 24 分钟群聚不成停留');
    });

    test('低精度点不参与几何并记异常', () {
      final h = Harness();
      final trip = h.newTrip('精度过滤');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      final p0 = h.pt(trip, s, t0, 30, 120);
      final bad = h.pt(trip, s, t0 + 10 * minute, 30 + degForM(200), 120,
          accuracy: 300);
      h.pt(trip, s, t0 + 20 * minute, 30 + degForM(400), 120);
      h.scheduleAndDrain(trip);

      final snap = h.m2.query.getCurrent(trip);
      final issues = snap.issues
          .where((i) => i.kind == IssueKind.lowAccuracy)
          .toList();
      expect(issues.length, 1);
      expect(issues.first.evidenceJson['pointId'], bad);
      expect(issues.first.rangeStartUtc, t0 + 10 * minute);
      expect(snap.segments.length, 1);
      expect(snap.segments.first.geometry.length, 2,
          reason: '低精度点不进入几何');
      expect(snap.observedDistanceM, closeTo(400, 2));
      expect(p0, isNotNull);
    });

    test('重复点与跳点被如实记录,观测不被剔除', () {
      final h = Harness();
      final trip = h.newTrip('异常检测');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      h.pt(trip, s, t0, 30, 120);
      h.pt(trip, s, t0 + 500, 30, 120); // 重复点
      h.pt(trip, s, t0 + 1500, 30 + degForM(5000), 120); // 跳点
      h.pt(trip, s, t0 + 2500, 30, 120); // 跳回
      h.scheduleAndDrain(trip);

      final snap = h.m2.query.getCurrent(trip);
      expect(
          snap.issues.where((i) => i.kind == IssueKind.duplicate).length, 1);
      expect(snap.issues.where((i) => i.kind == IssueKind.teleport).length, 2);
      // 跳点是真实观测:不擅自过滤,距离如实累加,交由用户决定忽略。
      expect(snap.observedDistanceM, closeTo(10000, 30));
    });
  });

  group('交通方式', () {
    test('速度阈值分类:步行/骑行/机动车', () {
      final h = Harness();
      final trip = h.newTrip('通勤混跑');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      var offset = 0.0;
      // 步行:1.11 m/s
      for (var i = 0; i < 10; i++) {
        h.pt(trip, s, t0 + i * 10 * 1000, 30 + degForM(offset += 11.1), 120);
      }
      h.gap(trip, s, t0 + 91 * 1000, t0 + 40 * minute - 1);
      final t1 = t0 + 40 * minute;
      // 骑行:2.22 m/s
      for (var i = 0; i < 10; i++) {
        h.pt(trip, s, t1 + i * 10 * 1000, 30 + degForM(offset += 22.2), 120);
      }
      h.gap(trip, s, t1 + 91 * 1000, t0 + 80 * minute - 1);
      final t2 = t0 + 80 * minute;
      // 机动车:8.89 m/s
      for (var i = 0; i < 10; i++) {
        h.pt(trip, s, t2 + i * 10 * 1000, 30 + degForM(offset += 88.9), 120);
      }
      h.scheduleAndDrain(trip);

      final snap = h.m2.query.getCurrent(trip);
      expect(snap.segments.length, 3);
      expect(snap.segments.map((seg) => seg.mode).toList(),
          ['walk', 'bike', 'motor']);
      expect(snap.segments.every((seg) => seg.modeSource == 'algorithm'),
          isTrue);
      expect(snap.segments.first.fromStayId, isNull);
      expect(snap.segments.last.toStayId, isNull);
    });

    test('数据不足:两停留间的单点段为 unknown 并双向关联', () {
      final h = Harness();
      final trip = h.newTrip('孤点');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(6 * i), 120);
      }
      // 与后续停留同位置但相隔 35 分钟:不并入停留。
      h.pt(trip, s, t0 + 25 * minute, 30 + degForM(5000), 120);
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + (60 + i) * minute,
            30 + degForM(5000 + 6 * i), 120);
      }
      h.scheduleAndDrain(trip);

      final snap = h.m2.query.getCurrent(trip);
      expect(snap.stays.length, 2);
      expect(snap.segments.length, 1);
      final seg = snap.segments.first;
      expect(seg.mode, 'unknown');
      expect(seg.confidence, lessThanOrEqualTo(0.3));
      expect(seg.geometry.length, 1);
      expect(seg.fromStayId, snap.stays.first.id);
      expect(seg.toStayId, snap.stays.last.id);
    });
  });

  group('A03 跨午夜与缺口', () {
    test('跨午夜停留不被截断', () {
      final h = Harness();
      final trip = h.newTrip('夜行');
      final s = h.newSession(trip);
      final t0 = day + 23 * 60 * minute + 40 * minute; // 23:40
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(6 * i), 120);
      }
      h.scheduleAndDrain(trip);

      final snap = h.m2.query.getCurrent(trip);
      expect(snap.stays.length, 1, reason: '跨午夜的真实停留不按日期截断');
      final midnight = day + 24 * 60 * minute;
      expect(snap.stays.first.arrivalUtc, lessThan(midnight));
      expect(snap.stays.first.endUtc, greaterThan(midnight));
    });

    test('跨批次的跨午夜停留不拆成两份', () {
      final h = Harness();
      final trip = h.newTrip('夜行');
      final s = h.newSession(trip);
      final t0 = day + 23 * 60 * minute + 30 * minute; // 23:30
      // 批次 1:23:30-23:54,停留尚未结束。
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(6 * i), 120);
      }
      h.scheduleAndDrain(trip);
      var snap = h.m2.query.getCurrent(trip);
      expect(snap.stays.length, 1);
      expect(snap.stays.first.isOpen, isTrue, reason: '批次末尾未离开为开放停留');
      expect(snap.stays.first.departureUtc, isNull);

      // 批次 2:00:02-00:26 继续同一停留(漂移延续)。
      final day2 = day + 24 * 60 * minute;
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, day2 + 2 * minute + i * minute,
            30 + degForM(6 * (24 + i)), 120);
      }
      h.scheduleAndDrain(trip);

      snap = h.m2.query.getCurrent(trip);
      expect(snap.stays.length, 1, reason: '跨批次边界的一个停留不变成两份');
      expect(snap.stays.first.arrivalUtc, t0);
      expect(snap.stays.first.sourceAnchorJson['startUtc'], t0);
      expect(snap.stays.first.endUtc, day2 + 26 * minute);
      expect(snap.stays.first.isOpen, isTrue);
      final runs = h.adb.rows('SELECT * FROM analysis_run');
      expect(runs.map((r) => r['state']).toSet(), {'superseded', 'ready'});
    });

    test('缺口两侧不连线:段在缺口处截断', () {
      final h = Harness();
      final trip = h.newTrip('暂停继续');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 5; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(50 * i), 120);
      }
      h.gap(trip, s, t0 + 5 * minute, t0 + 30 * minute);
      for (var i = 0; i < 5; i++) {
        h.pt(trip, s, t0 + (35 + i) * minute, 30 + degForM(50 * (5 + i)), 120);
      }
      h.scheduleAndDrain(trip);

      final snap = h.m2.query.getCurrent(trip);
      expect(snap.segments.length, 2, reason: '缺口处段截断,不跨缺口补线');
      expect(snap.segments.first.endUtc, t0 + 4 * minute);
      expect(snap.segments.last.startUtc, t0 + 35 * minute);
      // 两侧各 4 条 50m 腿,跨缺口的一腿不计入。
      expect(snap.observedDistanceM, closeTo(400, 3));
      expect(
        snap.issues.where((i) => i.kind == IssueKind.gapSuspect),
        isEmpty,
        reason: '已知缺口不再报疑似缺口',
      );
    });

    test('批次边界:开放停留被下一批关闭', () {
      final h = Harness();
      final trip = h.newTrip('离开酒店');
      final s = h.newSession(trip);
      final t0 = day + 8 * 60 * minute;
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(6 * i), 120);
      }
      h.scheduleAndDrain(trip);
      expect(h.m2.query.getCurrent(trip).stays.first.isOpen, isTrue);

      for (var i = 0; i < 10; i++) {
        h.pt(trip, s, t0 + (32 + i) * minute, 30 + degForM(6 * (24 + i)), 120);
      }
      for (var i = 0; i < 5; i++) {
        h.pt(trip, s, t0 + (43 + i) * minute, 30 + degForM(400 + 80 * i), 120);
      }
      h.scheduleAndDrain(trip);

      final snap = h.m2.query.getCurrent(trip);
      expect(snap.stays.length, 1);
      expect(snap.stays.first.arrivalUtc, t0);
      expect(snap.stays.first.departureUtc, t0 + 41 * minute);
      expect(snap.stays.first.isOpen, isFalse, reason: '离开后停留关闭');
      expect(snap.segments.length, 1);
      expect(snap.segments.first.fromStayId, snap.stays.first.id);
    });

    test('修正触发的历史重算不丢失缺口之后的尾部开放停留', () {
      final h = Harness();
      final trip = h.newTrip('缺口后尾部停留');
      final s = h.newSession(trip);
      final t0 = day + 8 * 60 * minute;

      // 聚簇一:闭合停留(离开后结束)。
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(6 * i), 120);
      }
      // 长缺口:两簇之间无任何点、无段桥接。
      h.gap(trip, s, t0 + 26 * minute, t0 + 299 * minute);
      // 聚簇二:旅行末尾的开放停留(最后一个点 == 旅行最大采集时间)。
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + (300 + i) * minute, 31 + degForM(6 * i), 120);
      }
      h.scheduleAndDrain(trip);

      final before = h.m2.query.getCurrent(trip);
      final tailOpen = before.stays.where((s) => s.isOpen).toList();
      expect(tailOpen, hasLength(1), reason: '前提:尾部聚簇是开放停留');
      expect(tailOpen.single.arrivalUtc, t0 + 300 * minute);

      // 对聚簇一的过去区间应用修正(忽略其最后一个点),触发纯历史重算;
      // 重算窗口远离尾部,且尾部与窗口之间隔着缺口。
      h.m2.corrections.apply(
          trip,
          CorrectionInput.ignorePoints(
            startUtc: t0 + 24 * minute,
            endUtc: t0 + 26 * minute,
          ),
          h.ctx());
      h.m2.engine.drain();

      final after = h.m2.query.getCurrent(trip);
      expect(after.run!.id, isNot(before.run!.id),
          reason: '前提:修正确实触发了新版本发布');
      final open = after.stays.where((s) => s.isOpen).toList();
      expect(open, hasLength(1),
          reason: '既不在保留窗口、也不会被重算重建的尾部开放停留不得被删除');
      expect(open.single.id, tailOpen.single.id,
          reason: '沿用原 ID 迁移,不是重建');
      expect(open.single.arrivalUtc, t0 + 300 * minute);
    });
  });

  group('A04 迟到点', () {
    Harness lateStayHarness() {
      final h = Harness();
      final trip = h.newTrip('迟到点');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(6 * i), 120);
      }
      for (var i = 0; i < 5; i++) {
        h.pt(trip, s, t0 + (25 + i) * minute, 30 + degForM(400 + 80 * i), 120);
      }
      h.scheduleAndDrain(trip);
      return h;
    }

    test('迟到点在已处理窗口内:历史区间重处理,停留更新不重复', () {
      final h = lateStayHarness();
      final trip = h.adb.rows('SELECT id FROM trip').first['id'] as String;
      final t0 = day + 10 * 60 * minute;
      final before = h.m2.query.getCurrent(trip);
      expect(before.stays.length, 1);
      final oldCenter = before.stays.first.centerLat;
      final oldRunId = before.run!.id;

      // 晚到位置:采集时间早于已入库点,但 ingest_seq 最大。
      h.pt(trip, h.adb.rows('SELECT session_id FROM raw_track_point').first
          ['session_id'] as String, t0 + 10 * minute, 30 + degForM(180), 120);
      h.scheduleAndDrain(trip,
          dirtyRange: UtcRange(t0 + 10 * minute - 1, t0 + 10 * minute + 1),
          reason: PendingReason.latePoints);

      final after = h.m2.query.getCurrent(trip);
      expect(after.stays.length, 1, reason: '迟到点重处理不产生重复停留');
      expect(after.run!.id, isNot(equals(oldRunId)));
      expect(after.stays.first.centerLat, greaterThan(oldCenter),
          reason: '停留中心吸收迟到点后更新');
      expect(after.inputHighWatermark, h.watermark(trip));
      expect(after.pendingRanges, isEmpty);
      final states = h.adb
          .rows('SELECT state FROM analysis_run')
          .map((r) => r['state'])
          .toSet();
      expect(states, containsAll(['superseded', 'ready']));
    });

    test('不传区间时由水位自动发现迟到点', () {
      final h = lateStayHarness();
      final trip = h.adb.rows('SELECT id FROM trip').first['id'] as String;
      final t0 = day + 10 * 60 * minute;
      final before = h.m2.query.getCurrent(trip);

      h.pt(trip, h.adb.rows('SELECT session_id FROM raw_track_point').first
          ['session_id'] as String, t0 + 10 * minute, 30 + degForM(180), 120);
      h.scheduleAndDrain(trip); // 无 dirtyRange:水位差驱动

      final after = h.m2.query.getCurrent(trip);
      expect(after.run!.id, isNot(equals(before.run!.id)));
      expect(after.stays.length, 1);
      expect(after.stays.first.centerLat,
          greaterThan(before.stays.first.centerLat));
    });
  });

  group('重算保护', () {
    test('计算中窗口内入库新点:发布时检测并重试该区间', () {
      var hooked = false;
      late final Harness h;
      h = Harness(onPhase: (phase, info) {
        if (phase == 'computed' && !hooked) {
          hooked = true;
          // 模拟计算期间晚到数据落入本次窗口。
          final trip = h.adb.rows('SELECT id FROM trip').first['id'] as String;
          h.pt(trip, h.adb.rows('SELECT session_id FROM raw_track_point').first
              ['session_id'] as String, (info['startUtc'] as int) + 2 * minute,
              30 + degForM(200), 120);
        }
      });
      final trip = h.newTrip('晚到窗口');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 5; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(80 * i), 120);
      }
      final exec = h.scheduleAndDrain(trip);

      expect(exec.outcome, 'completed');
      expect(exec.publishedRuns, greaterThanOrEqualTo(1));
      final failed = h.adb
          .rows("SELECT COUNT(*) AS c FROM analysis_run WHERE state = 'failed'")
          .first['c'] as int;
      expect(failed, 1, reason: '首次计算因窗口内新点被作废重试');
      final snap = h.m2.query.getCurrent(trip);
      expect(snap.segments.first.geometry.length, 6, reason: '重试后包含晚到点');
      // 0→80→160→200→240→320:晚到点按采集时间插入序列,总腿长 320。
      expect(snap.observedDistanceM, closeTo(320, 3));
      expect(
        h.events.where((e) => e.kind == AppEvent.analysisPublished).length,
        greaterThanOrEqualTo(1),
      );
    });

    test('计算中应用修正:correction_revision 变化则不覆盖并重试', () {
      var hooked = false;
      late final Harness h;
      final t0 = day + 10 * 60 * minute;
      h = Harness(onPhase: (phase, info) {
        if (phase == 'computed' && !hooked) {
          hooked = true;
          final trip = h.adb.rows('SELECT id FROM trip').first['id'] as String;
          h.m2.corrections.apply(
            trip,
            CorrectionInput.setMode(
                startUtc: t0, endUtc: t0 + 2 * minute, mode: SegmentMode.walk),
            h.ctx(),
          );
        }
      });
      final trip = h.newTrip('修正竞态');
      final s = h.newSession(trip);
      for (var i = 0; i < 10; i++) {
        h.pt(trip, s, t0 + i * 10 * 1000, 30 + degForM(88.9 * i), 120);
      }
      final exec = h.scheduleAndDrain(trip);

      expect(exec.outcome, 'completed');
      expect(
        h.adb.rows(
            "SELECT COUNT(*) AS c FROM analysis_run WHERE state = 'failed'"),
        isNotEmpty,
        reason: '修正版本变化导致首轮作废',
      );
      final snap = h.m2.query.getCurrent(trip);
      expect(snap.segments.first.mode, SegmentMode.walk);
      expect(snap.segments.first.modeSource, 'user');
      expect(snap.correctionRevision, 1);
    });

    test('getCurrent 在重算期间返回上一个完整结果并标记 updating', () {
      AnalysisSnapshot? mid;
      var firstDrainDone = false;
      var hooked = false;
      late final Harness h;
      h = Harness(onPhase: (phase, info) {
        // 只在第二个批次的计算阶段采样:此时已存在已发布的上一版本。
        if (phase == 'computed' && firstDrainDone && !hooked) {
          hooked = true;
          final trip = h.adb.rows('SELECT id FROM trip').first['id'] as String;
          mid = h.m2.query.getCurrent(trip);
        }
      });
      final trip = h.newTrip('快照切换');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(6 * i), 120);
      }
      h.scheduleAndDrain(trip);
      firstDrainDone = true;
      final first = h.m2.query.getCurrent(trip);
      expect(first.updating, isFalse);

      for (var i = 0; i < 5; i++) {
        h.pt(trip, s, t0 + (25 + i) * minute, 30 + degForM(6 * (24 + i)), 120);
      }
      h.scheduleAndDrain(trip);

      expect(mid, isNotNull, reason: '计算阶段钩子应被触发');
      expect(mid!.updating, isTrue, reason: '计算期间标记正在更新');
      expect(mid!.run!.id, first.run!.id, reason: '计算期间仍展示上一个完整结果');
      expect(mid!.hasCurrent, isTrue);

      final after = h.m2.query.getCurrent(trip);
      expect(after.updating, isFalse);
      expect(after.run!.id, isNot(equals(first.run!.id)));
      expect(after.stays.first.arrivalUtc, t0);
      expect(
        h.events.where((e) => e.kind == AppEvent.analysisPublished).length,
        2,
      );
    });

    test('窗口外新点留待下一轮,不阻塞本轮发布', () {
      var firstDrainDone = false;
      var hooked = false;
      late final Harness h;
      h = Harness(onPhase: (phase, info) {
        // 只在第二个批次的计算阶段触发:该点采集时间在本轮窗口之外。
        if (phase == 'computed' && firstDrainDone && !hooked) {
          hooked = true;
          final trip = h.adb.rows('SELECT id FROM trip').first['id'] as String;
          // 计算期间入库,但采集时间在窗口之外:本轮照常发布,下一轮处理。
          h.pt(trip, h.adb.rows('SELECT session_id FROM raw_track_point').first
              ['session_id'] as String, day + 14 * 60 * minute,
              30 + degForM(800), 120);
        }
      });
      final trip = h.newTrip('窗口外');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 5; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(80 * i), 120);
      }
      h.scheduleAndDrain(trip);
      firstDrainDone = true;
      h.pt(trip, s, day + 12 * 60 * minute, 30 + degForM(480), 120);
      final exec = h.scheduleAndDrain(trip);

      expect(exec.outcome, 'completed');
      expect(exec.publishedRuns, 2, reason: '窗口外新点由同任务下一轮处理');
      expect(exec.computeRounds, 2);
      final snap = h.m2.query.getCurrent(trip);
      expect(snap.inputHighWatermark, h.watermark(trip));
      expect(snap.segments.length, 3,
          reason: '原段 + 窗口外续段 + 计算期间新点段');
    });
  });

  group('修正:忽略与恢复', () {
    (Harness, String, int) zigzagHarness() {
      final h = Harness();
      final trip = h.newTrip('折返跑');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      h.pt(trip, s, t0, 30, 120);
      h.pt(trip, s, t0 + 5 * minute, 30 + degForM(445), 120);
      h.pt(trip, s, t0 + 10 * minute, 30, 120);
      h.pt(trip, s, t0 + 15 * minute, 30 + degForM(445), 120);
      h.scheduleAndDrain(trip);
      return (h, trip, t0);
    }

    test('preview:距离差与基准正确,且不写任何正式修正', () {
      final (h, trip, t0) = zigzagHarness();
      final before = h.m2.query.getCurrent(trip);
      expect(before.observedDistanceM, closeTo(1335, 3));

      final input = CorrectionInput.ignorePoints(
          startUtc: t0 + 4 * minute, endUtc: t0 + 11 * minute);
      final ref = h.m2.corrections.preview(trip, input, h.ctx());
      expect(ref.state, 'succeeded');
      final pv = h.m2.correctionsQuery.previewResult(ref.jobId);

      expect(pv.baseCorrectionRevision, 0);
      expect(pv.baseWatermark, h.watermark(trip));
      expect(pv.affectedRanges, isNotEmpty);
      expect(pv.affectedSegmentRanges.length, 1);
      expect(pv.distanceBeforeM, closeTo(1335, 3));
      expect(pv.distanceAfterM, closeTo(445, 3));
      expect(pv.distanceDeltaM, closeTo(890, 5));
      expect(pv.triggersReanalysis, isTrue);
      // 预览不写库。
      expect(h.adb.rows('SELECT * FROM track_correction'), isEmpty);
      expect(h.adb.rows('SELECT * FROM pending_range'), isEmpty);
      expect(
        h.m2.query.getCurrent(trip).observedDistanceM,
        closeTo(1335, 3),
        reason: '预览不改变当前结果',
      );
    });

    test('apply:距离不含被忽略点;同请求幂等', () {
      final (h, trip, t0) = zigzagHarness();
      final ctx = h.ctx();
      final input = CorrectionInput.ignorePoints(
          startUtc: t0 + 4 * minute, endUtc: t0 + 11 * minute);
      final result = h.m2.corrections.apply(trip, input, ctx);
      expect(result.correction.revision, 1);
      expect(result.correction.kind, CorrectionKind.ignorePoints);
      expect(result.job, isNotNull);

      h.m2.engine.executeJob(result.job!.jobId);
      final snap = h.m2.query.getCurrent(trip);
      expect(snap.observedDistanceM, closeTo(445, 3), reason: '被忽略点不参与距离');
      expect(snap.segments.first.geometry.length, 2);
      expect(snap.correctionRevision, 1);

      // 同 requestId 同输入幂等:返回同一修正,不重复插入。
      final again = h.m2.corrections.apply(trip, input, ctx);
      expect(again.correction.id, result.correction.id);
      expect(h.adb.rows('SELECT * FROM track_correction').length, 1);
      // 同 requestId 不同输入拒绝。
      expect(
        () => h.m2.corrections.apply(
            trip,
            CorrectionInput.ignorePoints(
                startUtc: t0, endUtc: t0 + minute),
            ctx),
        throwsA(isA<InvalidInput>()),
      );
    });

    test('undo:恢复被忽略点;重复撤销被拒', () {
      final (h, trip, t0) = zigzagHarness();
      final applied = h.m2.corrections.apply(
          trip,
          CorrectionInput.ignorePoints(
              startUtc: t0 + 4 * minute, endUtc: t0 + 11 * minute),
          h.ctx());
      h.m2.engine.drain();
      expect(h.m2.query.getCurrent(trip).observedDistanceM, closeTo(445, 3));

      final undone = h.m2.corrections.undo(applied.correction.id, h.ctx());
      expect(undone.correction.supersededId, applied.correction.id);
      expect(undone.correction.revision, 2);
      h.m2.engine.drain();

      final snap = h.m2.query.getCurrent(trip);
      expect(snap.observedDistanceM, closeTo(1335, 3), reason: '撤销后距离恢复');
      expect(snap.correctionRevision, 2);
      expect(
        () => h.m2.corrections.undo(applied.correction.id, h.ctx()),
        throwsA(isA<InvalidStateError>()),
        reason: '同一修正不能被撤销两次',
      );
    });

    test('restore_points:按范围恢复被忽略的点', () {
      final (h, trip, t0) = zigzagHarness();
      h.m2.corrections.apply(
          trip,
          CorrectionInput.ignorePoints(
              startUtc: t0 + 4 * minute, endUtc: t0 + 11 * minute),
          h.ctx());
      h.m2.engine.drain();
      expect(h.m2.query.getCurrent(trip).observedDistanceM, closeTo(445, 3));

      final result = h.m2.corrections.apply(
          trip,
          CorrectionInput.restorePoints(
              startUtc: t0 + 4 * minute, endUtc: t0 + 11 * minute),
          h.ctx());
      expect(result.correction.revision, 2);
      h.m2.engine.drain();
      expect(h.m2.query.getCurrent(trip).observedDistanceM, closeTo(1335, 3),
          reason: '恢复点重新参与距离');
    });

    test('基准冲突:过期预览与过期 expectedRevision 都抛 ConflictError', () {
      final (h, trip, t0) = zigzagHarness();
      final previewRef = h.m2.corrections.preview(
          trip,
          CorrectionInput.ignorePoints(
              startUtc: t0 + 4 * minute, endUtc: t0 + 11 * minute),
          h.ctx());
      // 先应用另一个修正,使基准前进。
      h.m2.corrections.apply(
          trip,
          CorrectionInput.setMode(
              startUtc: t0, endUtc: t0 + 15 * minute, mode: SegmentMode.walk),
          h.ctx());

      expect(
        () => h.m2.corrections.apply(
              trip,
              CorrectionInput.ignorePoints(
                  startUtc: t0 + 4 * minute, endUtc: t0 + 11 * minute),
              h.ctx(),
              previewId: previewRef.jobId),
        throwsA(isA<ConflictError>()),
        reason: '预览基准已变,不套用过期影响说明',
      );
      expect(
        () => h.m2.corrections.apply(
              trip,
              CorrectionInput.markGap(
                  startUtc: t0, endUtc: t0 + 15 * minute),
              h.ctx(expectedRevision: 0)),
        throwsA(isA<ConflictError>()),
        reason: 'expectedRevision 过期返回冲突,不覆盖新数据',
      );
    });
  });

  group('修正:缺口与人工指定', () {
    test('mark_gap:段在人工缺口处截断', () {
      final h = Harness();
      final trip = h.newTrip('手动断线');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 6; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(80 * i), 120);
      }
      h.scheduleAndDrain(trip);
      expect(h.m2.query.getCurrent(trip).segments.length, 1);

      h.m2.corrections.apply(
          trip,
          CorrectionInput.markGap(
              startUtc: t0 + 2 * minute + 30 * 1000,
              endUtc: t0 + 3 * minute + 30 * 1000),
          h.ctx());
      h.m2.engine.drain();

      final snap = h.m2.query.getCurrent(trip);
      expect(snap.segments.length, 2, reason: '人工标记缺口截断移动段');
      expect(snap.observedDistanceM, closeTo(320, 3), reason: '跨人工缺口的腿不计入');
    });

    test('set_mode:人工指定优先于算法建议', () {
      final h = Harness();
      final trip = h.newTrip('我在开车');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 10; i++) {
        h.pt(trip, s, t0 + i * 10 * 1000, 30 + degForM(88.9 * i), 120);
      }
      h.scheduleAndDrain(trip);
      expect(h.m2.query.getCurrent(trip).segments.first.mode, SegmentMode.motor);

      h.m2.corrections.apply(
          trip,
          CorrectionInput.setMode(
              startUtc: t0, endUtc: t0 + 2 * minute, mode: SegmentMode.walk),
          h.ctx());
      h.m2.engine.drain();

      final seg = h.m2.query.getCurrent(trip).segments.first;
      expect(seg.mode, SegmentMode.walk);
      expect(seg.modeSource, 'user');
      expect(seg.confidence, 1.0);
    });

    test('set_stay_center:人工中心覆盖算法中心', () {
      final h = Harness();
      final trip = h.newTrip('定位偏了');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(6 * i), 120);
      }
      h.scheduleAndDrain(trip);
      expect(h.m2.query.getCurrent(trip).stays.first.centerLat, closeTo(30, 0.01));

      h.m2.corrections.apply(
          trip,
          CorrectionInput.setStayCenter(
              startUtc: t0, endUtc: t0 + 30 * minute, lat: 31.0, lng: 121.0),
          h.ctx());
      h.m2.engine.drain();

      final stay = h.m2.query.getCurrent(trip).stays.single;
      expect(stay.centerLat, 31.0);
      expect(stay.centerLng, 121.0);
      expect(stay.confidence, 1.0);
    });

    test('无效输入被拒', () {
      final h = Harness();
      final trip = h.newTrip('校验');
      final s = h.newSession(trip);
      h.pt(trip, s, day + 10 * 60 * minute, 30, 120);
      h.scheduleAndDrain(trip);

      expect(
        () => h.m2.corrections.apply(
            trip,
            const CorrectionInput('set_mode', {
              'startUtc': 1,
              'endUtc': 2,
              'mode': 'car',
            }),
            h.ctx()),
        throwsA(isA<InvalidInput>()),
      );
      expect(
        () => h.m2.corrections.apply(
            trip,
            const CorrectionInput('set_stay_center', {
              'startUtc': 1,
              'endUtc': 2,
              'lat': 123.0,
              'lng': 0.0,
            }),
            h.ctx()),
        throwsA(isA<InvalidInput>()),
      );
      expect(
        () => h.m2.corrections.apply(
            trip,
            const CorrectionInput('mark_gap', {
              'startUtc': 1,
            }),
            h.ctx()),
        throwsA(isA<InvalidInput>()),
      );
      expect(
        () => h.m2.corrections.apply(
            trip, const CorrectionInput('magic', {}), h.ctx()),
        throwsA(isA<InvalidInput>()),
      );
    });
  });

  group('查询与分页', () {
    test('listIssues 分页无重无漏', () {
      final h = Harness();
      final trip = h.newTrip('很多异常');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 12; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(30 * i), 120,
            accuracy: 300);
      }
      h.scheduleAndDrain(trip);

      final seen = <String>[];
      var page = h.m2.query.listIssues(trip, limit: 5);
      seen.addAll(page.items.map((i) => i.id));
      while (page.hasMore) {
        page = h.m2.query.listIssues(trip, cursor: page.nextCursor, limit: 5);
        seen.addAll(page.items.map((i) => i.id));
      }
      expect(seen.length, 12);
      expect(seen.toSet().length, 12);
      expect(page.items.first.kind, IssueKind.lowAccuracy);
    });

    test('无分析结果时快照如实为空;排队任务反映 updating', () {
      final h = Harness();
      final trip = h.newTrip('空旅行');
      final s = h.newSession(trip);
      h.pt(trip, s, day + 10 * 60 * minute, 30, 120);

      final ref = h.m2.analysis.schedule(trip,
          dirtyRange: UtcRange(day + 10 * 60 * minute, day + 10 * 60 * minute),
          ctx: h.ctx());
      final snap = h.m2.query.getCurrent(trip);
      expect(snap.hasCurrent, isFalse);
      expect(snap.updating, isTrue, reason: '任务排队中即视为待更新');
      expect(snap.pendingRanges.length, 1);

      h.m2.engine.executeJob(ref.jobId);
      final done = h.m2.query.getCurrent(trip);
      expect(done.hasCurrent, isTrue);
      expect(done.updating, isFalse);
    });

    test('无待处理且无新点时任务空转成功', () {
      final h = Harness();
      final trip = h.newTrip('空跑');
      final exec = h.scheduleAndDrain(trip);
      expect(exec.outcome, 'completed');
      expect(exec.publishedRuns, 0);
      expect(h.adb.rows('SELECT * FROM analysis_run'), isEmpty);
      final job = h.m2.jobs.byId(
          h.m2.jobs.listByTrip(trip).first.jobId);
      expect(job!.state, JobState.succeeded);
    });

    test('不存在的旅行被拒', () {
      final h = Harness();
      expect(
        () => h.m2.query.getCurrent('trip_missing'),
        throwsA(isA<InvalidInput>()),
      );
      expect(
        () => h.m2.analysis.schedule('trip_missing', ctx: h.ctx()),
        throwsA(isA<InvalidInput>()),
      );
    });
  });

  group('调度与取消', () {
    test('同旅行任务去重合并;原因与区间被校验', () {
      final h = Harness();
      final trip = h.newTrip('合并');
      final s = h.newSession(trip);
      h.pt(trip, s, day + 10 * 60 * minute, 30, 120);
      final t = day + 10 * 60 * minute;

      final r1 = h.m2.analysis.schedule(trip,
          dirtyRange: UtcRange(t, t), ctx: h.ctx());
      final r2 = h.m2.analysis.schedule(trip,
          dirtyRange: UtcRange(t, t + minute),
          reason: PendingReason.import,
          ctx: h.ctx());
      expect(r2.jobId, r1.jobId, reason: '同旅行任务合并串行');
      expect(h.m2.jobs.listByTrip(trip, activeOnly: true).length, 1);
      expect(
        h.adb.rows('SELECT reason FROM pending_range').map((r) => r['reason']),
        contains(PendingReason.import),
      );
      expect(
        () => h.m2.analysis.schedule(trip,
            dirtyRange: UtcRange(t, t),
            reason: 'whatever',
            ctx: h.ctx()),
        throwsA(isA<InvalidInput>()),
      );
      expect(
        () => h.m2.analysis.schedule(trip,
            dirtyRange: UtcRange(t + minute, t), ctx: h.ctx()),
        throwsA(isA<InvalidInput>()),
      );
    });

    test('执行前取消:不产生任何分析结果', () {
      final h = Harness();
      final trip = h.newTrip('取消排队');
      final s = h.newSession(trip);
      h.pt(trip, s, day + 10 * 60 * minute, 30, 120);
      final ref = h.m2.analysis.schedule(trip,
          dirtyRange: UtcRange(day + 10 * 60 * minute, day + 10 * 60 * minute),
          ctx: h.ctx());
      h.m2.jobs.requestCancel(ref.jobId);

      expect(h.m2.engine.executeNext(), isNull, reason: '已取消任务不可领取');
      expect(h.adb.rows('SELECT * FROM analysis_run'), isEmpty);
      final snap = h.m2.query.getCurrent(trip);
      expect(snap.hasCurrent, isFalse);
      expect(snap.updating, isFalse);
      expect(
        h.events.where((e) => e.kind == AppEvent.analysisPublished),
        isEmpty,
      );
    });

    test('A14 执行中取消:提交前复核,不发布旧结果', () {
      String? jobId;
      late final Harness h;
      h = Harness(onPhase: (phase, info) {
        if (phase == 'computed' && jobId != null) {
          h.m2.jobs.requestCancel(jobId);
        }
      });
      final trip = h.newTrip('删除竞态');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 5; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(80 * i), 120);
      }
      final ref = h.m2.analysis.schedule(trip, ctx: h.ctx());
      jobId = ref.jobId;
      final exec = h.m2.engine.executeJob(ref.jobId);

      expect(exec.outcome, 'cancelled');
      expect(h.m2.jobs.byId(ref.jobId)!.state, JobState.cancelled);
      expect(h.adb.rows("SELECT * FROM current_analysis"), isEmpty,
          reason: '取消后不得切换当前版本');
      expect(
        h.adb
            .rows("SELECT state FROM analysis_run")
            .map((r) => r['state'])
            .toSet(),
        {'failed'},
        reason: '计算中的版本被作废',
      );
      expect(
        h.events.where((e) => e.kind == AppEvent.analysisPublished),
        isEmpty,
        reason: '取消后不发布',
      );
      expect(
        () => h.m2.engine.executeJob(ref.jobId),
        throwsA(isA<InvalidStateError>()),
        reason: '已取消任务不能重复执行',
      );
    });

    test('cancelTripPending 清空该旅行排队任务', () {
      final h = Harness();
      final trip = h.newTrip('批量取消');
      final s = h.newSession(trip);
      h.pt(trip, s, day + 10 * 60 * minute, 30, 120);
      final other = h.newTrip('别的旅行');
      final so = h.newSession(other);
      h.pt(other, so, day + 10 * 60 * minute, 30, 120);

      final ref = h.m2.analysis.schedule(trip, ctx: h.ctx());
      final refOther = h.m2.analysis.schedule(other, ctx: h.ctx());
      final n = h.m2.jobs.cancelTripPending(trip);
      expect(n, 1);
      expect(h.m2.jobs.byId(ref.jobId)!.state, JobState.cancelled);
      expect(h.m2.jobs.byId(refOther.jobId)!.state, JobState.queued,
          reason: '其他旅行任务不受影响');
      expect(h.m2.engine.executeNext()?.jobId, refOther.jobId);
    });
  });

  group('rebuild 全量重算', () {
    test('覆盖全旅行区间并消费待处理区间', () {
      final h = Harness();
      final trip = h.newTrip('全量');
      final s = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 25; i++) {
        h.pt(trip, s, t0 + i * minute, 30 + degForM(6 * i), 120);
      }
      h.scheduleAndDrain(trip);
      h.m2.analysis.rebuild(trip, ctx: h.ctx());
      h.m2.engine.drain();

      final snap = h.m2.query.getCurrent(trip);
      expect(snap.stays.length, 1, reason: '全量重算得到相同结论');
      expect(snap.run!.rangeStartUtc, lessThanOrEqualTo(t0));
      expect(snap.run!.rangeEndUtc,
          greaterThanOrEqualTo(t0 + 24 * minute));
      expect(snap.pendingRanges, isEmpty);
      expect(snap.updating, isFalse);
    });
  });
}
