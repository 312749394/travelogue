import 'dart:io';

import 'package:td_core/td_core.dart';
import 'package:td_m5_map/td_m5_map.dart';
import 'package:test/test.dart';

import 'test_helper.dart';

void main() {
  group('地点服务', () {
    test('在线结果缓存;离线时回退缓存', () {
      final h = Harness();
      addTearDown(h.dispose);
      final online = h.m5.placeSearch.search('西湖');
      expect(online.fromCache, isFalse);
      expect(online.items.single.displayName, '西湖');
      h.provider.fail = true;
      final cached = h.m5.placeSearch.search('西湖');
      expect(cached.fromCache, isTrue);
      expect(cached.items.single.vendorPlaceId, 'west-lake');
    });

    test('人工命名优先于在线解析;重命名有修订冲突与幂等', () {
      final h = Harness();
      addTearDown(h.dispose);
      final place = h.m5.places.createCustom(
          const CustomPlaceInput(
              coordinate: Coordinate(30.25, 120.15), displayName: '我常坐的长椅'),
          h.ctx());
      final resolved =
          h.m5.placeResolver.resolve(const Coordinate(30.2501, 120.1501));
      expect(resolved.candidate!.displayName, '我常坐的长椅');
      expect(h.provider.resolveCalls, 0);
      final ctx = h.ctx(expectedRevision: 1);
      final renamed = h.m5.places.rename(place.id, '湖边长椅', ctx);
      expect(renamed.revision, 2);
      expect(h.m5.places.rename(place.id, '湖边长椅', ctx).revision, 2);
      expect(
          () => h.m5.places.rename(place.id, '新名字', h.ctx(expectedRevision: 1)),
          throwsA(isA<ConflictError>()));
    });
  });

  group('地图与统计', () {
    test('重复到访靠 featureId 区分;无底图仍返回路线和标记', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip);
      final a = h.step(trip, title: '上午西湖');
      final b = h.step(trip, title: '晚上西湖');
      final scene = h.m5.mapQuery.tripScene(trip, baseMapAvailable: false);
      expect(scene.baseMapState, 'unavailable');
      expect(scene.routes, hasLength(1));
      expect(scene.markers.map((m) => m.featureId).toSet(),
          {'step:$a', 'step:$b'});
      expect(h.m5.mapQuery.resolveFeature('step:$b').entityId, b);
      expect(h.m5.mapQuery.focusStep(a).featureId, 'step:$a');
    });

    test('隐藏足迹不改变里程;估计里程与媒体完整性单列', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip, distance: 1200);
      h.segment(run, trip, estimated: true, distance: 300);
      h.stay(run, trip);
      final visible = h.step(trip);
      h.step(trip, visibility: 'hidden');
      h.step(trip, status: 'draft');
      h.media(trip, visible, ready: false);
      final s = h.m5.stats.get(trip);
      expect(s.observedDistanceMeters, 1200);
      expect(s.estimatedDistanceMeters, 300);
      expect(s.visibleConfirmedSteps, 1);
      expect(s.hiddenSteps, 1);
      expect(s.draftSteps, 1);
      expect(s.uniqueMedia, 1);
      expect(s.incompleteMedia, 1);
    });

    group('B01 首点与停留可见性', () {
      test('单个原始点:场景含 livePoint 标记,rawPointCount=1', () {
        final h = Harness();
        addTearDown(h.dispose);
        final trip = h.trip();
        final ptId = h.rawPoint(trip, lat: 30.26, lng: 120.16);
        final scene = h.m5.mapQuery.tripScene(trip);
        // 无分析、无足迹时之前 routes/markers 全空(B01)。
        expect(scene.routes, isEmpty);
        expect(scene.rawPointCount, 1);
        final live = scene.markers
            .where((m) => m.kind == MapFeatureKind.livePoint)
            .toList();
        expect(live, hasLength(1));
        expect(live.first.featureId, 'livepoint:$ptId');
        expect(live.first.coordinate.lat, 30.26);
        expect(live.first.coordinate.lng, 120.16);
        expect(h.m5.mapQuery.resolveFeature('livepoint:$ptId').entityId, ptId);
      });

      test('停留:场景含 stay 标记,坐标取停留中心', () {
        final h = Harness();
        addTearDown(h.dispose);
        final trip = h.trip();
        final run = h.analysis(trip);
        final stayId = h.stay(run, trip);
        // 无 segment:之前地图 0 路线/0 标记(B01)。
        final scene = h.m5.mapQuery.tripScene(trip);
        expect(scene.routes, isEmpty);
        final stays = scene.markers
            .where((m) => m.kind == MapFeatureKind.stay)
            .toList();
        expect(stays, hasLength(1));
        expect(stays.first.featureId, 'stay:$stayId');
        expect(stays.first.coordinate.lat, 30.25);
        expect(stays.first.coordinate.lng, 120.15);
        expect(h.m5.mapQuery.resolveFeature('stay:$stayId').entityId, stayId);
      });

      test('无任何定位点:rawPointCount=0,供 UI 判空态', () {
        final h = Harness();
        addTearDown(h.dispose);
        final trip = h.trip();
        final scene = h.m5.mapQuery.tripScene(trip);
        expect(scene.routes, isEmpty);
        expect(scene.markers, isEmpty);
        expect(scene.rawPointCount, 0);
      });

      test('新增原始点改变 sceneRevision,UI 缓存失效', () {
        final h = Harness();
        addTearDown(h.dispose);
        final trip = h.trip();
        h.rawPoint(trip, seq: 1);
        final r1 = h.m5.mapQuery.tripScene(trip).revision;
        h.rawPoint(trip, seq: 2, lat: 30.27, lng: 120.17);
        final scene2 = h.m5.mapQuery.tripScene(trip);
        expect(scene2.revision, isNot(r1));
        expect(scene2.rawPointCount, 2);
        // 最新点优先展示。
        final live = scene2.markers
            .where((m) => m.kind == MapFeatureKind.livePoint)
            .toList();
        expect(live, hasLength(1));
        expect(live.first.coordinate.lat, 30.27);
      });
    });
  });

  group('回顾与导出', () {
    test('回顾顺序独立保存;命令幂等与乐观并发', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final a = h.step(trip, title: 'A');
      final b = h.step(trip, title: 'B');
      final ctx = h.ctx();
      final recap = h.m5.recaps.create(trip, const RecapOptions(), ctx,
          title: '杭州回顾', stepOrder: [b, a]);
      expect(recap.stepOrder, [b, a]);
      expect(
          h.m5.recaps.create(trip, const RecapOptions(), ctx,
              title: '杭州回顾', stepOrder: [b, a]).id,
          recap.id);
      final updated = h.m5.recaps.update(
          recap.id, RecapPatch(stepOrder: [a, b]), h.ctx(expectedRevision: 1));
      expect(updated.revision, 2);
      expect(
          () => h.m5.recaps.update(recap.id, const RecapPatch(title: '冲突'),
              h.ctx(expectedRevision: 1)),
          throwsA(isA<ConflictError>()));
    });

    test('SVG 成品使用预览快照并明确缺失媒体', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip);
      final step = h.step(trip, title: '断桥');
      final missing = h.media(trip, step, ready: false);
      final recap = h.m5.recaps.create(trip, const RecapOptions(), h.ctx());
      final preview = h.m5.exportFlow.preview(
          recap.id, ExportFormat.longImageSvg, const ExportPrivacyPolicy());
      expect(preview.missingMediaIds, [missing]);
      final ref = h.m5.exportFlow.start(preview.previewId, h.ctx());
      expect(h.m5.runOnePendingJob(), isTrue);
      final progress = h.m5.exportQuery.observe(ref.jobId);
      expect(progress.state, 'done');
      final svg = File(progress.fileName!).readAsStringSync();
      expect(svg, contains('断桥'));
      expect(svg, contains(preview.contentRevision));
      expect(svg, contains('缺失媒体 1 项'));
    });

    test('SVG 使用预览冻结的足迹文本:预览后的编辑不混入成品', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip);
      h.step(trip, title: '预览时的标题');
      final recap = h.m5.recaps.create(trip, const RecapOptions(), h.ctx());
      final preview = h.m5.exportFlow.preview(
          recap.id, ExportFormat.longImageSvg, const ExportPrivacyPolicy());
      expect(preview.steps.single.title, '预览时的标题');

      // 预览之后、生成之前用户编辑了足迹。
      h.adb.db.execute(
          "UPDATE step SET title = '生成前的改动', body = '新正文' WHERE id = ?",
          [preview.steps.single.stepId]);

      final ref = h.m5.exportFlow.start(preview.previewId, h.ctx());
      expect(h.m5.runOnePendingJob(), isTrue);
      final progress = h.m5.exportQuery.observe(ref.jobId);
      expect(progress.state, 'done');
      final svg = File(progress.fileName!).readAsStringSync();
      expect(svg, contains('预览时的标题'),
          reason: '成品使用预览快照文本');
      expect(svg, isNot(contains('生成前的改动')),
          reason: '生成期的实时编辑不得混进成品却沿用旧内容版本号');
    });

    test('卡在 generating 的导出可重新启动并完成', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip);
      h.step(trip, title: '桥');
      final recap = h.m5.recaps.create(trip, const RecapOptions(), h.ctx());
      final preview = h.m5.exportFlow.preview(
          recap.id, ExportFormat.longImageSvg, const ExportPrivacyPolicy());
      final ref = h.m5.exportFlow.start(preview.previewId, h.ctx());

      // 模拟进程在 generating 阶段被杀:任务已领取(状态 running、计入
      // attempts)后死掉,由任务恢复/执行器补记失败;记录停留 generating。
      h.adb.db.execute(
          "UPDATE job SET state = 'running', attempts = 1 WHERE job_id = ?",
          [ref.jobId]);
      h.m5.jobs.fail(ref.jobId, '进程被杀', maxAttempts: 1);
      expect(
          h.adb.rows('SELECT state FROM job WHERE job_id = ?',
              [ref.jobId]).first['state'],
          'failed');

      // 修复前:start() 对 generating 记录抛「导出预览不存在或不能启动」。
      final retry = h.m5.exportFlow.start(preview.previewId, h.ctx());
      expect(retry.jobId, isNot(ref.jobId), reason: '终态任务同键重新入队为新任务');
      expect(h.m5.runOnePendingJob(), isTrue);
      final progress = h.m5.exportQuery.observe(retry.jobId);
      expect(progress.state, 'done');
      expect(
          h.adb.rows('SELECT state FROM export_record WHERE id = ?',
              [preview.previewId]).first['state'],
          'done');
    });

    test('场景 revision 随缺口与 pending 建议变化', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip);
      final session = newId('sess');
      final base = h.m5.mapQuery.tripScene(trip);

      // 新增缺口:不碰旅行修订/水位/停留数,revision 必须变化。
      h.adb.db.execute('''
        INSERT INTO recording_gap (id, trip_id, session_id, start_utc, end_utc,
          reason, confirmed_by_user, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, 'user_pause', 0, ?, ?)
      ''', [newId('gap'), trip, session, day + 60 * minute, day + 90 * minute, h.nowMs, h.nowMs]);
      final afterGap = h.m5.mapQuery.tripScene(trip);
      expect(afterGap.revision, isNot(base.revision),
          reason: '缺口是场景输出的一部分,变化必须反映在 revision 上');

      // pending 建议 source_revision 递增:revision 必须变化。
      h.adb.db.execute('''
        INSERT INTO step_suggestion (id, trip_id, source_anchor, source_revision,
          suggested_lat, suggested_lng, suggested_place, media_candidates,
          reasons, status, created_at, updated_at)
        VALUES (?, ?, 'stay:x', 1, 30.25, 120.15, '某地', '[]', '{}', 'pending', ?, ?)
      ''', [newId('sug'), trip, h.nowMs, h.nowMs]);
      final afterSuggestion = h.m5.mapQuery.tripScene(trip);
      expect(afterSuggestion.revision, isNot(afterGap.revision));

      h.adb.db.execute(
          'UPDATE step_suggestion SET source_revision = 2 WHERE trip_id = ?',
          [trip]);
      final afterSuggestionRev = h.m5.mapQuery.tripScene(trip);
      expect(afterSuggestionRev.revision, isNot(afterSuggestion.revision),
          reason: '同一建议重算递增 source_revision 也必须反映在 revision 上');
    });

    test('GPX 按隐私区切断路线,取消排队导出不产生成品', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip);
      final preview = h.m5.trackExport.preview(
          trip,
          const TrackExportScope(),
          const ExportPrivacyPolicy(
              hiddenZones: [PrivacyCircle(Coordinate(30.0, 120.0025), 70)]));
      expect(preview.routeParts, hasLength(2));
      final ref = h.m5.exportFlow.start(preview.previewId, h.ctx());
      h.m5.runOnePendingJob();
      final gpx = File(h.m5.exportQuery.observe(ref.jobId).fileName!)
          .readAsStringSync();
      expect('<trkseg>'.allMatches(gpx).length, 2);

      final second = h.m5.trackExport
          .preview(trip, const TrackExportScope(), const ExportPrivacyPolicy());
      final cancelled = h.m5.exportFlow.start(second.previewId, h.ctx());
      h.m5.exportFlow.cancel(cancelled.jobId, h.ctx());
      expect(h.m5.exportQuery.observe(cancelled.jobId).state, 'cancelled');
    });

    test('执行器发现取消:任务终结为 cancelled,不残留 running', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip);
      final preview = h.m5.trackExport
          .preview(trip, const TrackExportScope(), const ExportPrivacyPolicy());
      final ref = h.m5.exportFlow.start(preview.previewId, h.ctx());

      // 模拟执行开始后、提交前的取消竞态:任务已 running,随后收到取消请求。
      h.adb.db.execute(
          "UPDATE job SET state = 'running' WHERE job_id = ?", [ref.jobId]);
      h.m5.exportFlow.cancel(ref.jobId, h.ctx());

      final progress = h.m5.exportFlow.execute(h.m5.jobs.byId(ref.jobId)!);
      expect(progress.state, 'cancelled');
      expect(h.m5.jobs.byId(ref.jobId)!.isTerminal, isTrue,
          reason: '执行器发现取消必须终结任务,不得永久停留在 running');
    });
  });

  group('M5 扩展边界与鲁棒性验证', () {
    test('地点搜索空串或越界坐标抛出 InvalidInput', () {
      final h = Harness();
      addTearDown(h.dispose);
      expect(() => h.m5.placeSearch.search('   '), throwsA(isA<InvalidInput>()));
      expect(() => h.m5.placeSearch.search(''), throwsA(isA<InvalidInput>()));

      expect(
          () => h.m5.places.createCustom(
              const CustomPlaceInput(
                  coordinate: Coordinate(95.0, 120.0), displayName: '北极以北'),
              h.ctx()),
          throwsA(isA<InvalidInput>()));

      expect(
          () => h.m5.places.createCustom(
              const CustomPlaceInput(
                  coordinate: Coordinate(30.0, 120.0), displayName: '  '),
              h.ctx()),
          throwsA(isA<InvalidInput>()));
    });

    test('离线仅缓存策略在无缓存时返回空，在线提供商不可用时返回降级', () {
      final h = Harness();
      addTearDown(h.dispose);
      final cacheOnly = h.m5.placeSearch.search('西湖', networkPolicy: PlaceNetworkPolicy.cacheOnly);
      expect(cacheOnly.items, isEmpty);
      expect(cacheOnly.fromCache, isTrue);

      h.provider.fail = true;
      final resolution = h.m5.placeResolver.resolve(const Coordinate(30.25, 120.15));
      expect(resolution.unavailable, isTrue);
      expect(resolution.candidate, isNull);
    });

    test('MapQuery 软删除过滤与草稿过滤', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);
      h.segment(run, trip);

      final liveStep = h.step(trip, title: '正常足迹');
      final draftStep = h.step(trip, status: 'draft', title: '草稿');
      final trashedStep = h.step(trip, title: '已删除足迹');
      h.adb.db.execute("UPDATE step SET deleted_at = ? WHERE id = ?", [h.nowMs, trashedStep]);

      final scene = h.m5.mapQuery.tripScene(trip);
      final markerEntities = scene.markers.map((m) => m.entityId).toSet();
      expect(markerEntities.contains(liveStep), isTrue);
      expect(markerEntities.contains(draftStep), isFalse);
      expect(markerEntities.contains(trashedStep), isFalse);
    });

    test('MapQuery 视口过滤与 Douglas-Peucker 抽稀协同', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.trip();
      final run = h.analysis(trip);

      // 创建一个包含共线点、折角与视野外点的 segment
      final points = [
        [30.000, 120.000],
        [30.001, 120.000],
        [30.002, 120.000],
        [30.003, 120.000], // 共线点
        [30.003, 120.005], // 拐角
        [30.080, 120.005], // 视野外的点 (lat > 30.05)
      ];
      h.segment(run, trip, geometry: points);

      // 设置 viewport 仅包含 lat <= 30.05 的区域
      final scene = h.m5.mapQuery.tripScene(
        trip,
        viewport: const GeoBounds(
          south: 29.9,
          west: 119.9,
          north: 30.05,
          east: 120.05,
        ),
      );

      expect(scene.routes, hasLength(1));
      final routePoints = scene.routes.first.points;
      expect(routePoints.any((p) => p.lat > 30.05), isFalse);
      // 共线点被抽稀，保留首尾与关键折点
      expect(routePoints.length, lessThan(6));
    });

    test('MapQuery 异常实体、不存在旅行或非法 featureId 抛出 InvalidInput', () {
      final h = Harness();
      addTearDown(h.dispose);
      expect(() => h.m5.mapQuery.tripScene('non-existent-trip'), throwsA(isA<InvalidInput>()));
      expect(() => h.m5.mapQuery.resolveFeature('invalid-format'), throwsA(isA<InvalidInput>()));
      expect(() => h.m5.mapQuery.resolveFeature('unknown:123'), throwsA(isA<InvalidInput>()));
      expect(() => h.m5.mapQuery.focusStep('non-existent-step'), throwsA(isA<InvalidInput>()));
    });

    test('TripStatsQuery 零移动空旅行与删除旅行边界', () {
      final h = Harness();
      addTearDown(h.dispose);
      final emptyTrip = h.trip(title: '空旅行');
      final s = h.m5.stats.get(emptyTrip);
      expect(s.observedDistanceMeters, 0.0);
      expect(s.estimatedDistanceMeters, 0.0);
      expect(s.visibleConfirmedSteps, 0);
      expect(s.draftSteps, 0);

      h.adb.db.execute("UPDATE trip SET deleted_at = ? WHERE id = ?", [h.nowMs, emptyTrip]);
      expect(() => h.m5.stats.get(emptyTrip), throwsA(isA<InvalidInput>()));
    });

    test('导出预览不存在或非法状态抛出异常', () {
      final h = Harness();
      addTearDown(h.dispose);
      expect(() => h.m5.exportFlow.start('non-existent-preview', h.ctx()),
          throwsA(isA<InvalidStateError>()));
    });
  });
}
