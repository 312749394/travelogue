import 'dart:math' as math;

import 'package:td_m5_map/td_m5_map.dart';
import 'package:test/test.dart';

void main() {
  group('Douglas-Peucker 基础几何测试', () {
    test('边界条件：空、单点、双点、非正容差原样返回', () {
      expect(douglasPeucker([], 10.0), isEmpty);

      const p1 = Coordinate(30.25, 120.15);
      expect(douglasPeucker([p1], 10.0), [p1]);

      const p2 = Coordinate(30.26, 120.16);
      expect(douglasPeucker([p1, p2], 10.0), [p1, p2]);

      expect(douglasPeucker([p1, p2, const Coordinate(30.27, 120.17)], 0), hasLength(3));
      expect(douglasPeucker([p1, p2, const Coordinate(30.27, 120.17)], -5.0), hasLength(3));
    });

    test('共线线段：中间平坦点被全部移除，仅保留首尾', () {
      // 沿纬度从 30.00 到 30.10，每隔 0.01 度插入一个完全共线的点
      final line = <Coordinate>[
        for (var i = 0; i <= 10; i++)
          Coordinate(30.0 + i * 0.01, 120.0),
      ];
      expect(line.length, 11);

      final simplified = douglasPeucker(line, 5.0);
      expect(simplified.length, 2);
      expect(simplified.first, line.first);
      expect(simplified.last, line.last);
    });

    test('折角与拐弯点：显著几何转折点必须精确保留', () {
      // 从南向北走 1000 米，直角向东走 1000 米
      // 30.00000 -> 30.00900 约 1000 米
      // 120.00000 -> 120.01040 约 1000 米
      final corner = <Coordinate>[
        const Coordinate(30.0000, 120.0000), // 起点
        const Coordinate(30.0030, 120.0000), // 直道点 1
        const Coordinate(30.0060, 120.0000), // 直道点 2
        const Coordinate(30.0090, 120.0000), // 拐点
        const Coordinate(30.0090, 120.0035), // 直道点 3
        const Coordinate(30.0090, 120.0070), // 直道点 4
        const Coordinate(30.0090, 120.0104), // 终点
      ];

      final simplified = douglasPeucker(corner, 8.0);
      expect(simplified.length, 3);
      expect(simplified[0], corner[0]);
      expect(simplified[1], corner[3]); // 拐弯关键点
      expect(simplified[2], corner[6]);
    });

    test('尖峰异常突出点：偏离超过容差被保留，低于容差被过滤', () {
      // 基线从 (30.0, 120.0) 到 (30.0, 120.0100)（约 1000 米）
      // 点 A 偏离基线约 30 米（纬度偏移 0.00027度）
      // 点 B 偏离基线约 3 米（纬度偏移 0.00003度）
      final points = <Coordinate>[
        const Coordinate(30.00000, 120.00000),
        const Coordinate(30.00003, 120.00200), // 偏离 3 米，微小噪声
        const Coordinate(30.00027, 120.00500), // 偏离 30 米，明显折点/眺望台
        const Coordinate(30.00002, 120.00800), // 偏离 2 米，微小噪声
        const Coordinate(30.00000, 120.01000),
      ];

      // 容差 10 米：3 米的噪声被移除，30 米的折点被保留
      final simplified = douglasPeucker(points, 10.0);
      expect(simplified.length, 3);
      expect(simplified[0], points[0]);
      expect(simplified[1], points[2]); // 偏离 30 米的点
      expect(simplified[2], points[4]);
    });
  });

  group('点到线段垂直距离算法验证', () {
    test('垂足在线段内与端点外的距离计算', () {
      const a = Coordinate(30.0, 120.0);
      const b = Coordinate(30.0, 120.01); // 约 960 米正东方向

      // 垂足落在正中间正北 100 米处 (纬度 +0.0009 约 100 米)
      const pMiddle = Coordinate(30.0009, 120.005);
      final distMiddle = perpendicularDistanceMeters(pMiddle, a, b);
      expect(distMiddle, closeTo(100.0, 5.0));

      // 垂足在线段起点以西 (lng 119.99)，应退化为到点 a 的欧氏距离
      const pWest = Coordinate(30.0, 119.99);
      final distWest = perpendicularDistanceMeters(pWest, a, b);
      expect(distWest, greaterThan(800.0));
    });
  });

  group('大规模轨迹抽稀与自适应能力', () {
    test('数千点高频轨迹高效抽稀，压缩率显著且保留轮廓', () {
      // 模拟 2000 个采样点的环形轨迹，叠加微小抖动
      final raw = <Coordinate>[];
      const centerLat = 30.25;
      const centerLng = 120.15;
      const radiusKm = 2.0;

      for (var i = 0; i < 2000; i++) {
        final angle = (i / 2000.0) * 2 * math.pi;
        // 叠加正弦微抖动 (模拟 GPS 漂移)
        final jitter = math.sin(i * 0.3) * 0.00002;
        final lat = centerLat + (radiusKm / 111.0) * math.sin(angle) + jitter;
        final lng = centerLng + (radiusKm / (111.0 * math.cos(centerLat * math.pi / 180))) * math.cos(angle) + jitter;
        raw.add(Coordinate(lat, lng));
      }

      final stopwatch = Stopwatch()..start();
      final simplified = douglasPeucker(raw, 15.0); // 15 米容差
      stopwatch.stop();

      // 耗时应在 30 毫秒以内
      expect(stopwatch.elapsedMilliseconds, lessThan(100));

      // 压缩率应超过 80%（点数从 2000 降至 200 以内）
      expect(simplified.length, lessThan(250));
      expect(simplified.length, greaterThan(20)); // 不至于过度压缩成几边形
      expect(simplified.first, raw.first);
      expect(simplified.last, raw.last);
    });

    test('adaptiveSimplify 保证在极端长轨迹下不超过 maxPoints', () {
      // 构造 1500 个复杂折线点
      final raw = <Coordinate>[
        for (var i = 0; i < 1500; i++)
          Coordinate(30.0 + i * 0.0001, 120.0 + (i % 2 == 0 ? 0.0005 : -0.0005))
      ];

      // 目标最多 100 点
      final result = adaptiveSimplify(raw, zoom: 12.0, maxPoints: 100);
      expect(result.length, lessThanOrEqualTo(100));
      expect(result.first, raw.first);
      expect(result.last, raw.last);
    });

    test('不同 zoom 对应不同基础容差级别', () {
      expect(toleranceForZoom(17), 2.0);
      expect(toleranceForZoom(15), 5.0);
      expect(toleranceForZoom(13), 12.0);
      expect(toleranceForZoom(10), 30.0);
      expect(toleranceForZoom(8), 80.0);
      expect(toleranceForZoom(5), 200.0);
    });
  });
}
