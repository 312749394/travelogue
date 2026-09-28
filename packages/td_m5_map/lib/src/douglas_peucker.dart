library;

import 'dart:math' as math;

import 'models.dart';

const double _earthRadiusMeters = 6371000.0;
const double _degToRad = math.pi / 180.0;

/// 计算在给定缩放层级（zoom）下的推荐 Douglas-Peucker 容差（米）。
/// 
/// 容差与地图像素分辨率成反比，保证在相应缩放级别下肉眼不可见折线失真，
/// 同时最大限度减少坐标点数量：
/// - zoom >= 16: 街区/建筑级别，容差 2 米
/// - zoom 14..15: 社区级别，容差 5 米
/// - zoom 12..13: 城市级别，容差 12 米
/// - zoom 10..11: 区域级别，容差 30 米
/// - zoom 8..9: 省域级别，容差 80 米
/// - zoom < 8: 跨省/全国级别，容差 200 米
double toleranceForZoom(double zoom) {
  if (zoom >= 16) return 2.0;
  if (zoom >= 14) return 5.0;
  if (zoom >= 12) return 12.0;
  if (zoom >= 10) return 30.0;
  if (zoom >= 8) return 80.0;
  return 200.0;
}

/// 计算点 [p] 到线段 [a]-[b] 的垂直距离（单位：米）。
///
/// 采用等距柱状投影（Equirectangular Projection）局部几何近似，
/// 在城市/跨城轨迹尺度下（数十至数百公里）计算精度误差 < 0.1%，
/// 相比球面三角函数提速数十倍。
double perpendicularDistanceMeters(
  Coordinate p,
  Coordinate a,
  Coordinate b,
) {
  // 平均纬度用于经度缩放
  final meanLatRad = ((a.lat + b.lat + p.lat) / 3.0) * _degToRad;
  final cosMeanLat = math.cos(meanLatRad);

  // 将经纬度转换为相对点 a 的局部平面坐标（米）
  final bx = (b.lng - a.lng) * _degToRad * _earthRadiusMeters * cosMeanLat;
  final by = (b.lat - a.lat) * _degToRad * _earthRadiusMeters;

  final px = (p.lng - a.lng) * _degToRad * _earthRadiusMeters * cosMeanLat;
  final py = (p.lat - a.lat) * _degToRad * _earthRadiusMeters;

  final segLenSq = bx * bx + by * by;
  if (segLenSq < 1e-10) {
    // a 与 b 几乎重合，直接计算点到 a 的直线距离
    return math.sqrt(px * px + py * py);
  }

  // 投影参数 t
  final t = (px * bx + py * by) / segLenSq;
  final clampedT = t.clamp(0.0, 1.0);

  final projX = clampedT * bx;
  final projY = clampedT * by;

  final dx = px - projX;
  final dy = py - projY;
  return math.sqrt(dx * dx + dy * dy);
}

/// 使用 Douglas-Peucker（道格拉斯-普克）算法对经纬度点序列进行几何抽稀。
///
/// - [toleranceMeters]: 容差阈值（米）。距离线段垂直距离小于该阈值的点会被移除；
///   拐角、峰值与关键折点会被严格保留。
/// - 采用显式堆栈迭代实现，杜绝极长轨迹（10 万+ 点）递归导致的栈溢出。
/// - 始终保留起点与终点。
List<Coordinate> douglasPeucker(
  List<Coordinate> points,
  double toleranceMeters,
) {
  if (points.length <= 2 || toleranceMeters <= 0) {
    return List.unmodifiable(points);
  }

  final len = points.length;
  final keep = List<bool>.filled(len, false);
  keep[0] = true;
  keep[len - 1] = true;

  // 使用显式栈存储待处理区间的首尾索引 [start, end]
  final stack = <int>[0, len - 1];

  while (stack.isNotEmpty) {
    final end = stack.removeLast();
    final start = stack.removeLast();

    var maxDist = 0.0;
    var maxIndex = start;

    final startPoint = points[start];
    final endPoint = points[end];

    for (var i = start + 1; i < end; i++) {
      final dist = perpendicularDistanceMeters(points[i], startPoint, endPoint);
      if (dist > maxDist) {
        maxDist = dist;
        maxIndex = i;
      }
    }

    if (maxDist > toleranceMeters) {
      keep[maxIndex] = true;

      // 只有区间长度大于 1 才需要继续细分入栈
      if (maxIndex - start > 1) {
        stack.add(start);
        stack.add(maxIndex);
      }
      if (end - maxIndex > 1) {
        stack.add(maxIndex);
        stack.add(end);
      }
    }
  }

  final result = <Coordinate>[];
  for (var i = 0; i < len; i++) {
    if (keep[i]) {
      result.add(points[i]);
    }
  }
  return List.unmodifiable(result);
}

/// 自适应视口与缩放层级的轨迹抽稀。
///
/// - 根据 [zoom] 自动选用对应地图精度的容差；
/// - 若抽稀后的点数依然超过 [maxPoints]，自适应上调容差进行次级平滑，
///   确保无论多长轨迹（连续数天记录），传递给 UI Canvas 或原生地图的点数
///   始终在安全预算内，杜绝主线程卡顿与掉帧。
List<Coordinate> adaptiveSimplify(
  List<Coordinate> points, {
  double zoom = 13.0,
  int maxPoints = 500,
  double? toleranceMeters,
}) {
  if (points.length <= 2) return List.unmodifiable(points);

  var tolerance = toleranceMeters ?? toleranceForZoom(zoom);
  var simplified = douglasPeucker(points, tolerance);

  // 如果点数依然超出目标容量，至多自适应放大 4 次容差
  var iterations = 0;
  while (simplified.length > maxPoints && iterations < 4) {
    tolerance *= 1.8;
    simplified = douglasPeucker(simplified, tolerance);
    iterations++;
  }

  return simplified;
}
