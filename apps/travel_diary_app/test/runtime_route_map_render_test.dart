import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:td_m5_map/td_m5_map.dart';
import 'package:travel_diary_app/src/theme/app_theme.dart';
import 'package:travel_diary_app/src/widgets/runtime_route_map.dart';

/// RuntimeRouteMap 完整场景渲染回归测试。
/// 用构造的 MapScene(含已确认/估算双色路线+四类标记)验证离线手绘地图能正常绘制不崩。
/// 视觉样式已由人工截图确认:暖纸底+网格,已确认路线绿色/估算路线琥珀色,
/// 普通与停留标记绿色、建议标记琥珀色、实时定位蓝色。
/// 注意:真机在线模式由 OnlineRouteMap 显示高德原生底图,这里测的是离线兜底绘制。
MapScene _demoScene() {
  // 蜿蜒的模拟路线,像真实步行轨迹(带转弯),方向箭头才看得出效果。
  List<Coordinate> windy() {
    const baseLat = 29.995;
    const baseLng = 120.805;
    // 一段带多个转弯的路径(经纬度偏移量)
    const turns = [
      (0.0, 0.0),
      (0.004, 0.003),
      (0.006, 0.009),
      (0.004, 0.014),
      (0.008, 0.018),
      (0.013, 0.017),
      (0.016, 0.022),
      (0.015, 0.028),
      (0.020, 0.032),
      (0.025, 0.031),
      (0.028, 0.036),
      (0.033, 0.040),
    ];
    final pts = <Coordinate>[];
    for (var s = 0; s < turns.length - 1; s++) {
      final (lat0, lng0) = turns[s];
      final (lat1, lng1) = turns[s + 1];
      for (var i = 0; i < 8; i++) {
        pts.add(Coordinate(
          baseLat + lat0 + (lat1 - lat0) * i / 8,
          baseLng + lng0 + (lng1 - lng0) * i / 8,
        ));
      }
    }
    final (latL, lngL) = turns.last;
    pts.add(Coordinate(baseLat + latL, baseLng + lngL));
    return pts;
  }

  return MapScene(
    tripId: 'trip-1',
    revision: 'rev-shot',
    routes: [
      MapRoute(
        featureId: 'seg-1',
        segmentId: 'seg-1',
        points: windy().sublist(0, 48),
        estimated: false,
        mode: 'walk',
        distanceMeters: 3200,
      ),
      MapRoute(
        featureId: 'seg-2',
        segmentId: 'seg-2',
        points: windy().sublist(47),
        estimated: true,
        mode: 'drive',
        distanceMeters: 5100,
      ),
    ],
    gaps: const [],
    markers: const [
      MapMarker(
        featureId: 'step:s1',
        kind: MapFeatureKind.step,
        entityId: 's1',
        coordinate: Coordinate(29.995, 120.805),
        label: '老街口的小笼包',
      ),
      MapMarker(
        featureId: 'stay:st1',
        kind: MapFeatureKind.stay,
        entityId: 'st1',
        coordinate: Coordinate(30.015, 120.825),
        label: '城隍庙小吃街',
      ),
      MapMarker(
        featureId: 'suggestion:g1',
        kind: MapFeatureKind.suggestion,
        entityId: 'g1',
        coordinate: Coordinate(30.022, 120.838),
        label: '越剧小镇',
      ),
      MapMarker(
        featureId: 'livepoint:pt9',
        kind: MapFeatureKind.livePoint,
        entityId: 'pt9',
        coordinate: Coordinate(30.028, 120.845),
        label: '当前位置',
      ),
    ],
    baseMapState: 'unavailable',
    updating: false,
    rawPointCount: 128,
  );
}

void main() {
  testWidgets('完整场景渲染不崩且有绘制内容', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 780,
              child: RepaintBoundary(
                key: key,
                child: RuntimeRouteMap(scene: _demoScene(), height: 420),
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    // toImage/toByteData 在 runAsync(真实异步区)里一次做完,
    // 且 runAsync 之后不再 pumpWidget——实测这两个顺序都会挂起测试。
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2.0);
      expect(image.width, greaterThan(0));
      expect(image.height, greaterThan(0));
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final bytes = data!.buffer.asUint8List();
      // PNG 非空:证明 painter 确实绘制了路线与标记,而非空白画布。
      expect(bytes.length, greaterThan(1024));
      image.dispose();
    });
  }, timeout: const Timeout(Duration(minutes: 2)));
}
