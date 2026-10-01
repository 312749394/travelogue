import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:td_core/td_core.dart';
import 'package:td_m2_track/td_m2_track.dart' as m2;
import 'package:travel_diary_app/src/app.dart';
import 'package:travel_diary_app/src/runtime/app_runtime.dart';
import 'package:travel_diary_app/src/runtime/app_scope.dart';
import 'package:travel_diary_app/src/screens/settings_screen.dart';

void main() {
  testWidgets('关闭创建旅行弹窗后页面保持正常', (tester) async {
    final directory =
        Directory.systemTemp.createTempSync('travel-diary-sheet-');
    final runtime = await AppRuntime.bootstrap(dataRootPath: directory.path);
    try {
      await tester.pumpWidget(
        AppScope(runtime: runtime, child: const TravelDiaryApp()),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('新建旅行'));
      await tester.pumpAndSettle();
      expect(find.text('开始一次旅行'), findsOneWidget);

      await tester.tapAt(const Offset(20, 100));
      await tester.pumpAndSettle();
      expect(find.text('开始一次旅行'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      runtime.dispose();
      directory.deleteSync(recursive: true);
    }
  });

  testWidgets('创建旅行弹窗可提交输入的名称', (tester) async {
    await tester.pumpWidget(const TravelDiaryApp());
    await tester.pumpAndSettle();

    await tester.tap(find.text('新建旅行'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '周末散步');
    await tester.tap(find.text('开始记录'));
    await tester.pumpAndSettle();

    expect(find.text('开始一次旅行'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实数据可从旅行列表进入时间线并保存足迹', (tester) async {
    final directory = Directory.systemTemp.createTempSync('travel-diary-app-');
    final runtime = await AppRuntime.bootstrap(dataRootPath: directory.path);
    try {
      await runtime.createTrip('杭州慢游', startRecording: false);
      await tester.pumpWidget(
        AppScope(runtime: runtime, child: const TravelDiaryApp()),
      );
      await tester.pumpAndSettle();

      expect(find.text('杭州慢游'), findsOneWidget);
      expect(find.text('新建旅行'), findsOneWidget);
      expect(find.text('导入已有轨迹'), findsNothing);
      expect(find.byTooltip('创建旅行'), findsNothing);
      await tester.tap(find.text('杭州慢游'));
      await tester.pumpAndSettle();
      expect(find.text('时间线'), findsNothing);
      expect(find.text('地图'), findsNothing);
      expect(find.text('还没有足迹'), findsOneWidget);

      await runtime.createStep(title: '西湖', body: '沿湖散步');
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('西湖'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('西湖'), findsOneWidget);
      expect(find.text('沿湖散步'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      runtime.dispose();
      directory.deleteSync(recursive: true);
    }
  });

  testWidgets('整理页在没有待办时显示真实空状态', (tester) async {
    final directory =
        Directory.systemTemp.createTempSync('travel-diary-review-');
    final runtime = await AppRuntime.bootstrap(dataRootPath: directory.path);
    try {
      await runtime.createTrip('海边旅行', startRecording: false);
      await tester.pumpWidget(
        AppScope(runtime: runtime, child: const TravelDiaryApp()),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('海边旅行'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('整理 0'));
      await tester.pumpAndSettle();

      expect(find.text('都整理好了'), findsOneWidget);
      expect(find.textContaining('稍后整理也可以'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      runtime.dispose();
      directory.deleteSync(recursive: true);
    }
  });

  testWidgets('设置页无备份入口，显示本机数据说明', (tester) async {
    final directory =
        Directory.systemTemp.createTempSync('travel-diary-settings-');
    final runtime = await AppRuntime.bootstrap(dataRootPath: directory.path);
    try {
      await tester.pumpWidget(
        AppScope(
          runtime: runtime,
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('生成完整备份'), findsNothing);
      expect(find.text('数据备份'), findsNothing);
      final notice =
          find.textContaining('当前不提供备份与整体恢复');
      await tester.scrollUntilVisible(notice, 300);
      await tester.pumpAndSettle();
      expect(
        notice,
        findsOneWidget,
        reason: '设置页必须以常规文案说明本机保存与无备份',
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      runtime.dispose();
      directory.deleteSync(recursive: true);
    }
  });

  test('延迟分析任务到期后自动执行', () async {
    final directory = Directory.systemTemp.createTempSync('travel-diary-delay-');
    final runtime = await AppRuntime.bootstrap(dataRootPath: directory.path);
    try {
      final trip = await runtime.createTrip('延迟任务', startRecording: false);
      final job = runtime.m2Module.jobs.enqueue(
        kind: m2.AnalysisEngine.jobKind,
        dedupeKey: '${m2.AnalysisEngine.jobKind}|${trip!.id}',
        tripId: trip.id,
      );
      runtime.m2Module.jobs.waitFor(
        job.jobId,
        DateTime.now().millisecondsSinceEpoch + 100,
      );
      expect(runtime.m2Module.jobs.byId(job.jobId)?.state, JobState.waiting);
      runtime.bus.emit(AppEvent.trackBatchCommitted, tripId: trip.id);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(runtime.m2Module.jobs.byId(job.jobId)?.state, JobState.succeeded);
    } finally {
      runtime.dispose();
      directory.deleteSync(recursive: true);
    }
  });

  test('执行器抛异常后任务不会卡在 running', () async {
    final directory = Directory.systemTemp.createTempSync('travel-diary-error-');
    final runtime = await AppRuntime.bootstrap(dataRootPath: directory.path);
    try {
      final job = runtime.m2Module.jobs.enqueue(
        kind: m2.AnalysisEngine.jobKind,
        dedupeKey: 'invalid-m2-job',
      );
      runtime.bus.emit(AppEvent.tripFinished);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(runtime.m2Module.jobs.byId(job.jobId)?.state, JobState.waiting);
    } finally {
      runtime.dispose();
      directory.deleteSync(recursive: true);
    }
  });

  test('重启时回收上次进程留下的 running 任务', () async {
    final directory = Directory.systemTemp.createTempSync('travel-diary-restart-');
    var runtime = await AppRuntime.bootstrap(dataRootPath: directory.path);
    try {
      final job = runtime.m2Module.jobs.enqueue(
        kind: m2.AnalysisEngine.jobKind,
        dedupeKey: 'interrupted-m2-job',
      );
      expect(runtime.m2Module.jobs.claimNext(kind: m2.AnalysisEngine.jobKind)?.jobId,
          job.jobId);
      runtime.dispose();
      runtime = await AppRuntime.bootstrap(dataRootPath: directory.path);
      expect(runtime.m2Module.jobs.byId(job.jobId)?.state, isNot(JobState.running));
    } finally {
      runtime.dispose();
      directory.deleteSync(recursive: true);
    }
  });
}
