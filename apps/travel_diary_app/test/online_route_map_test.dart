import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:td_m5_map/td_m5_map.dart';
import 'package:travel_diary_app/src/widgets/online_route_map.dart';
import 'package:travel_diary_app/src/widgets/runtime_route_map.dart';

void main() {
  const channel = MethodChannel('travel_diary/amap');
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform_views, null);
  });

  MapScene markerScene(String revision) => MapScene(
        tripId: 'trip',
        revision: revision,
        routes: const [],
        gaps: const [],
        markers: [
          MapMarker(
            featureId: 'test-marker',
            kind: MapFeatureKind.step,
            entityId: 'test-step',
            coordinate: const Coordinate(0, 0),
            label: 'test-$revision',
          ),
        ],
        baseMapState: 'online',
        updating: false,
      );

  Widget mapWidget(MapScene scene) => MaterialApp(
        home: Scaffold(body: OnlineRouteMap(scene: scene, height: 220)),
      );

  Future<void> sendLoaded(WidgetTester tester, int id) async {
    final done = Completer<void>();
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'travel_diary/amap_route_map_$id',
      const StandardMethodCodec().encodeMethodCall(const MethodCall('loaded')),
      (_) => done.complete(),
    );
    await done.future;
    await tester.pumpAndSettle();
  }

  group('地图视图创建与加载时序', () {
    final viewIds = <int>[];
    final scenes = <int, List<Map<dynamic, dynamic>>>{};
    Completer<int>? createGate;
    bool statusLoaded = false;

    setUp(() {
      viewIds.clear();
      scenes.clear();
      createGate = null;
      statusLoaded = false;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
          channel,
          (call) async => {
                'configured': true,
                'consent': true,
              });
      messenger.setMockMethodCallHandler(SystemChannels.platform_views,
          (call) async {
        final args = call.arguments as Map<dynamic, dynamic>?;
        if (call.method == 'create') {
          final id = args!['id'] as int;
          viewIds.add(id);
          scenes[id] = [];
          messenger.setMockMethodCallHandler(
              MethodChannel('travel_diary/amap_route_map_$id'), (call) async {
            if (call.method == 'status') return statusLoaded;
            if (call.method == 'setScene') {
              scenes[id]!.add(call.arguments as Map<dynamic, dynamic>);
            }
            return null;
          });
          return createGate == null ? 0 : await createGate!.future;
        }
        if (call.method == 'resize') {
          return {'width': args!['width'], 'height': args['height']};
        }
        return null;
      });
    });

    tearDown(() {
      for (final id in viewIds) {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
                MethodChannel('travel_diary/amap_route_map_$id'), null);
      }
    });

    testWidgets('创建期间场景变化，就绪后发送最新数据', (tester) async {
      createGate = Completer<int>();
      statusLoaded = true;
      await tester.pumpWidget(mapWidget(markerScene('1')));
      await tester.pumpAndSettle();
      expect(viewIds, hasLength(1));
      final id = viewIds.single;
      expect(scenes[id], isEmpty);

      await tester.pumpWidget(mapWidget(markerScene('2')));
      await tester.pumpAndSettle();
      createGate!.complete(0);
      await tester.pumpAndSettle();

      expect(scenes[id], hasLength(2));
      for (final payload in scenes[id]!) {
        expect((payload['markers'] as List).single['label'], 'test-2');
      }
      expect(find.byType(RuntimeRouteMap), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('加载通知补画，同一场景重新进入也发送数据', (tester) async {
      final unchangedScene = markerScene('1');
      await tester.pumpWidget(mapWidget(unchangedScene));
      await tester.pumpAndSettle();
      final firstId = viewIds.single;
      expect(scenes[firstId], hasLength(1));
      expect(find.byType(RuntimeRouteMap), findsOneWidget);
      await sendLoaded(tester, firstId);
      expect(scenes[firstId], hasLength(2));
      expect(find.byType(RuntimeRouteMap), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await tester.pumpWidget(mapWidget(unchangedScene));
      await tester.pumpAndSettle();
      final secondId = viewIds.last;
      expect(secondId, isNot(firstId));
      expect(scenes[secondId], hasLength(1));
      await sendLoaded(tester, secondId);
      expect(scenes[secondId], hasLength(2));
      expect((scenes[secondId]!.last['markers'] as List).single['label'],
          'test-1');
      expect(find.byType(RuntimeRouteMap), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });

}
