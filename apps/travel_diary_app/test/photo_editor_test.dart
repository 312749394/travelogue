import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travel_diary_app/src/runtime/app_runtime.dart';
import 'package:travel_diary_app/src/runtime/app_scope.dart';
import 'package:travel_diary_app/src/screens/runtime_step_editor.dart';
import 'package:travel_diary_app/src/screens/photo_viewer_screen.dart';
import 'package:travel_diary_app/src/theme/app_theme.dart';

/// Generated fixtures only; no device photos or positions.
Future<AppRuntime> createPhotoFixture(Directory directory) async {
  final runtime = await AppRuntime.bootstrap(dataRootPath: directory.path);
  await runtime.createTrip('周末山行', startRecording: false);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(const Rect.fromLTWH(0, 0, 240, 240),
      Paint()..color = const Color(0xFFC3D7CE));
  canvas.drawCircle(
      const Offset(175, 66), 28, Paint()..color = const Color(0xFFEAD5AE));
  canvas.drawPath(
      Path()
        ..moveTo(0, 240)
        ..lineTo(70, 90)
        ..lineTo(150, 190)
        ..lineTo(195, 120)
        ..lineTo(240, 190)
        ..lineTo(240, 240)
        ..close(),
      Paint()..color = const Color(0xFF52756A));
  final picture = recorder.endRecording();
  final image = await picture.toImage(240, 240);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!
      .buffer
      .asUint8List();
  image.dispose();
  picture.dispose();
  for (final id in ['fixture-photo-1', 'fixture-photo-2']) {
    runtime.database.db.execute('''INSERT INTO media_asset
      (id, trip_id, source_kind, source_ref, time_status, type, availability, created_at, updated_at)
      VALUES (?, ?, 'import', 'synthetic', 'known', 'photo', 'missing', 1, 1)''',
        [id, runtime.selectedTripId]);
    runtime.m3Module.storage.ingestManagedBytes(id, bytes);
  }
  await runtime.createStep(
      title: '山林小记',
      body: '沿着林间的小路，记下今天的风景。',
      mediaIds: ['fixture-photo-1', 'fixture-photo-2']);
  return runtime;
}

void main() {
  testWidgets(
      'photo tap opens viewer; closing and saving preserves associations',
      (tester) async {
    final directory = Directory.systemTemp.createTempSync('photo-editor-test-');
    late AppRuntime runtime;
    await tester.runAsync(() async {
      runtime = await createPhotoFixture(directory);
    });
    addTearDown(() {
      runtime.dispose();
      directory.deleteSync(recursive: true);
    });
    await tester.pumpWidget(AppScope(
        runtime: runtime,
        child: MaterialApp(
          theme: AppTheme.dark,
          home: Builder(
              builder: (context) => Scaffold(
                      body: TextButton(
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                            builder: (_) => const RuntimeStepEditor())),
                    child: const Text('编辑'),
                  ))),
        )));
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('photo-preview-fixture-photo-1')));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoViewerScreen), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(runtime.selectedStep!.media.length, 2);
    await tester.tap(find.byTooltip('关闭照片'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(runtime.selectedStep!.media.map((m) => m.mediaId),
        ['fixture-photo-1', 'fixture-photo-2']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'remove is explicit, reversible, and cancel leaves saved photos intact',
      (tester) async {
    final directory = Directory.systemTemp.createTempSync('photo-remove-test-');
    late AppRuntime runtime;
    await tester.runAsync(() async {
      runtime = await createPhotoFixture(directory);
    });
    addTearDown(() {
      runtime.dispose();
      directory.deleteSync(recursive: true);
    });
    await tester.pumpWidget(AppScope(
        runtime: runtime,
        child: MaterialApp(
            theme: AppTheme.dark, home: const RuntimeStepEditor())));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('photo-remove-fixture-photo-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('photo-preview-fixture-photo-1')),
        findsNothing);
    expect(runtime.selectedStep!.media.length, 2);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('photo-preview-fixture-photo-1')),
        findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey('photo-remove-fixture-photo-1')));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(runtime.selectedStep!.media.length, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'missing original uses a labelled thumbnail without deleting media',
      (tester) async {
    final directory =
        Directory.systemTemp.createTempSync('photo-fallback-test-');
    late AppRuntime runtime;
    await tester.runAsync(() async {
      runtime = await createPhotoFixture(directory);
    });
    addTearDown(() {
      runtime.dispose();
      directory.deleteSync(recursive: true);
    });
    runtime.m3Module.reader.thumbnail('fixture-photo-1');
    final managed = runtime.m3Module.storage.managedBy('fixture-photo-1')!;
    File(runtime.m3Module.files.mediaFilePath(managed.relativePath))
        .deleteSync();
    await tester.pumpWidget(AppScope(
        runtime: runtime,
        child: MaterialApp(
            theme: AppTheme.dark,
            home: const PhotoViewerScreen(mediaIds: ['fixture-photo-1']))));
    await tester.pumpAndSettle();
    expect(find.text('原图暂不可用，当前显示预览图'), findsOneWidget);
    expect(runtime.selectedStep!.media.length, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
