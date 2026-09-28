import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travel_diary_app/src/theme/app_theme.dart';
import 'package:travel_diary_app/src/widgets/launch_status.dart';
import 'package:travel_diary_app/src/widgets/ui_components.dart';

void main() {
  testWidgets('等待页立即显示品牌与明确状态', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      home: const LaunchStatus(message: '正在准备旅行记录'),
    ));

    expect(find.text('旅行'), findsOneWidget);
    expect(find.text('正在准备旅行记录'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      Theme.of(tester.element(find.byType(Scaffold))).scaffoldBackgroundColor,
      AppColors.canvas,
    );
  });

  testWidgets('等待页跟随深色主题', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.dark,
      home: const LaunchStatus(message: '正在检查地图设置'),
    ));

    expect(find.text('正在检查地图设置'), findsOneWidget);
    expect(
      Theme.of(tester.element(find.byType(Scaffold))).scaffoldBackgroundColor,
      AppColors.darkCanvas,
    );
  });

  testWidgets('记录状态切换保留即时文字和操作，无动画设置下不等待', (tester) async {
    Widget frame({required bool active}) => MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: RecordingBar(
                active: active,
                statusText: active ? '正在记录位置' : '记录已暂停',
                actionIcon:
                    active ? Icons.pause_rounded : Icons.play_arrow_rounded,
                showAdd: false,
              ),
            ),
          ),
        );

    await tester.pumpWidget(frame(active: true));
    expect(find.text('正在记录位置'), findsOneWidget);

    await tester.pumpWidget(frame(active: false));
    await tester.pump();
    expect(find.text('记录已暂停'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
  });
}
