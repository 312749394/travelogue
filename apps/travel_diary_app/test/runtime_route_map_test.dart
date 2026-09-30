import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:td_m5_map/td_m5_map.dart';
import 'package:travel_diary_app/src/widgets/runtime_route_map.dart';

/// B01 回归:空态文案必须按是否有定位数据区分。
MapScene _scene({int rawPointCount = 0, List<MapMarker> markers = const []}) =>
    MapScene(
      tripId: 'trip-1',
      revision: 'rev',
      routes: const [],
      gaps: const [],
      markers: markers,
      baseMapState: 'available',
      updating: false,
      rawPointCount: rawPointCount,
    );

void main() {
  testWidgets('无定位点时显示等待文案', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: RuntimeRouteMap(scene: _scene()))),
    );
    expect(find.text('记录位置后，这里会显示真实路线'), findsOneWidget);
    expect(find.text('已记录定位点，路线生成中'), findsNothing);
  });

  testWidgets('有定位点但无路线/标记时显示路线生成中文案', (tester) async {
    // 边界:rawPointCount>0 但 markers 为空(如视口过滤掉)时也不误导。
    await tester.pumpWidget(
      MaterialApp(
          home: Scaffold(body: RuntimeRouteMap(scene: _scene(rawPointCount: 3)))),
    );
    expect(find.text('已记录定位点，路线生成中'), findsOneWidget);
    expect(find.text('记录位置后，这里会显示真实路线'), findsNothing);
  });

  testWidgets('有 livePoint 标记时不显示空态卡片', (tester) async {
    final scene = _scene(
      rawPointCount: 1,
      markers: const [
        MapMarker(
          featureId: 'livepoint:pt-1',
          kind: MapFeatureKind.livePoint,
          entityId: 'pt-1',
          coordinate: Coordinate(30.26, 120.16),
          label: '当前位置',
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: RuntimeRouteMap(scene: scene))),
    );
    expect(find.text('记录位置后，这里会显示真实路线'), findsNothing);
    expect(find.text('已记录定位点，路线生成中'), findsNothing);
  });
}
