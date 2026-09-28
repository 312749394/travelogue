import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travel_diary_app/src/widgets/map_startup_gate.dart';

void main() {
  const channel = MethodChannel('travel_diary/amap');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('地图设置检查期间显示与启动页一致的状态', (tester) async {
    final status = Completer<Map<String, Object?>>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) => status.future,
    );

    await tester.pumpWidget(
      const MapStartupGate(child: MaterialApp(home: Text('应用首页'))),
    );
    expect(find.text('旅行'), findsOneWidget);
    expect(find.text('正在检查地图设置'), findsOneWidget);
    expect(find.text('应用首页'), findsNothing);

    status.complete({'configured': false});
    await tester.pumpAndSettle();
    expect(find.text('应用首页'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('首次启动先征求高德同意，同意后才进入应用', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        calls.add(call.method);
        if (call.method == 'status') {
          return {'configured': true, 'consent': false, 'asked': false};
        }
        return null;
      },
    );

    await tester.pumpWidget(
      const MapStartupGate(child: MaterialApp(home: Text('应用首页'))),
    );
    await tester.pumpAndSettle();
    expect(find.text('启用高德地图'), findsOneWidget);
    expect(find.text('应用首页'), findsNothing);

    await tester.tap(find.text('同意并进入应用'));
    await tester.pumpAndSettle();
    expect(calls, contains('grantConsent'));
    expect(find.text('应用首页'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('暂不启用时仍可进入应用，不授权高德', (tester) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        calls.add(call.method);
        if (call.method == 'status') {
          return {'configured': true, 'consent': false, 'asked': false};
        }
        return null;
      },
    );

    await tester.pumpWidget(
      const MapStartupGate(child: MaterialApp(home: Text('应用首页'))),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('暂不启用，继续使用'));
    await tester.pumpAndSettle();

    expect(calls, contains('declineConsent'));
    expect(calls, isNot(contains('grantConsent')));
    expect(find.text('应用首页'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
