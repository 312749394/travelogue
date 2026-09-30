import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travel_diary_app/src/app.dart';
import 'package:travel_diary_app/src/runtime/app_runtime.dart';
import 'package:travel_diary_app/src/runtime/app_scope.dart';
import 'package:travel_diary_app/src/screens/runtime_step_editor.dart';
import 'package:travel_diary_app/src/theme/app_theme.dart';
import 'package:travel_diary_app/src/widgets/journal/journal.dart';

import 'photo_editor_test.dart' show createPhotoFixture;

void main() {
  test('night surfaces are neutral and text/action contrast stays readable',
      () {
    final colors = AppTheme.dark.colorScheme;
    double contrast(Color a, Color b) {
      final x = a.computeLuminance(), y = b.computeLuminance();
      return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
    }

    expect(colors.surface.computeLuminance(), lessThan(.06));
    expect(contrast(colors.onSurface, colors.surface), greaterThan(7));
    expect(contrast(colors.onSurfaceVariant, colors.surface), greaterThan(4.5));
    expect(contrast(colors.primary, colors.onPrimary), greaterThan(4.5));
  });

  testWidgets('dark list and editor stay usable at large text sizes',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final directory = Directory.systemTemp.createTempSync('ui-large-test-');
    late AppRuntime runtime;
    await tester.runAsync(() async {
      runtime = await createPhotoFixture(directory);
    });
    addTearDown(() async {
      runtime.dispose();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      await tester.runAsync(() async {
        for (var attempt = 0; attempt < 10; attempt++) {
          try {
            directory.deleteSync(recursive: true);
            return;
          } on FileSystemException {
            if (attempt == 9) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
      });
    });
    await tester.pumpWidget(AppScope(
        runtime: runtime,
        child: MaterialApp(
          theme: AppTheme.dark,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.8),
                  disableAnimations: true),
              child: child!),
          home: const RuntimeStepEditor(),
        )));
    await tester.pumpAndSettle();
    expect(find.text('保存足迹'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final button = tester.widget<FilledButton>(find.descendant(
        of: find.byType(JournalButton), matching: find.byType(FilledButton)));
    expect(button.style!.backgroundColor!.resolve({}),
        AppTheme.dark.colorScheme.primary);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets(
        'actual ${brightness.name} pages render and share theme surfaces',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      addTearDown(() {
        tester.binding.setSurfaceSize(null);
        tester.platformDispatcher.clearPlatformBrightnessTestValue();
      });
      final directory = Directory.systemTemp.createTempSync('ui-pages-test-');
      late AppRuntime runtime;
      await tester.runAsync(() async {
        runtime = await createPhotoFixture(directory);
      });
      addTearDown(() async {
        runtime.dispose();
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          for (var attempt = 0; attempt < 10; attempt++) {
            try {
              directory.deleteSync(recursive: true);
              return;
            } on FileSystemException {
              if (attempt == 9) rethrow;
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
          }
        });
      });
      final boundary = GlobalKey();
      await tester.pumpWidget(RepaintBoundary(
          key: boundary,
          child: AppScope(runtime: runtime, child: const TravelDiaryApp())));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final theme =
          brightness == Brightness.dark ? AppTheme.dark : AppTheme.light;
      final cards = tester.widgetList<Material>(find.descendant(
          of: find.byType(JournalCard), matching: find.byType(Material)));
      expect(cards.any((m) => m.color == theme.colorScheme.surface), isTrue);

      await tester.tap(find.text('周末山行'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(find.text('山林小记'), 250,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.text('山林小记'));
      await tester.pumpAndSettle();
      expect(find.text('编辑足迹'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
