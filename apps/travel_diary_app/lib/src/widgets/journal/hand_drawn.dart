import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 手绘抖动工具：确定性伪随机（按 seed），保证 rebuild 时不抖动。
///
/// 用于印章毛边、胶带撕边、笔触线条等"手绘质感"绘制。
class HandDrawn {
  HandDrawn([this.seed = 0]);

  final int seed;

  /// 返回 [0, 1) 的确定性随机数。
  double r(int i) {
    var h = (seed * 2654435761 + i * 40503 + 0x9E3779B9) & 0xFFFFFFFF;
    h ^= h >> 13;
    h = (h * 1274126177) & 0xFFFFFFFF;
    h ^= h >> 16;
    return (h & 0xFFFF) / 0x10000;
  }

  /// 抖动圆路径（印章毛边）。[wobble] 为半径相对抖动比例。
  Path wobblyCircle(Offset c, double radius, {double wobble = 0.035}) {
    const points = 72;
    final path = Path();
    for (var i = 0; i <= points; i++) {
      final a = i / points * math.pi * 2;
      final rr = radius *
          (1 +
              (r(i) - 0.5) * 2 * wobble +
              math.sin(a * 3 + seed * 0.7) * wobble * 0.4);
      final p = Offset(c.dx + math.cos(a) * rr, c.dy + math.sin(a) * rr);
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    path.close();
    return path;
  }

  /// 抖动圆角矩形路径（印章标签毛边）。[wobble] 为边缘法向抖动像素。
  Path wobblyRRect(Rect rect, double radius, {double wobble = 1.4}) {
    final path = Path();
    var idx = 0;
    void pt(double x, double y, double nx, double ny) {
      final j = (r(idx) - 0.5) * 2 * wobble;
      idx++;
      final px = x + nx * j;
      final py = y + ny * j;
      if (idx == 1) {
        path.moveTo(px, py);
      } else {
        path.lineTo(px, py);
      }
    }

    final l = rect.left;
    final t = rect.top;
    final rr = rect.right;
    final b = rect.bottom;
    final rad = radius.clamp(0.0, math.min(rect.width, rect.height) / 2);
    const edge = 8; // 每条直边采样数
    const arc = 7; // 每个圆角采样数

    // 上边：左 → 右（法线朝上）
    for (var i = 0; i <= edge; i++) {
      pt(l + rad + (rr - l - 2 * rad) * i / edge, t, 0, -1);
    }
    // 右上圆角：-90° → 0°
    for (var i = 1; i <= arc; i++) {
      final a = -math.pi / 2 + (i / arc) * math.pi / 2;
      pt(rr - rad + math.cos(a) * rad, t + rad + math.sin(a) * rad,
          math.cos(a), math.sin(a));
    }
    // 右边：上 → 下（法线朝右）
    for (var i = 1; i <= edge; i++) {
      pt(rr, t + rad + (b - t - 2 * rad) * i / edge, 1, 0);
    }
    // 右下圆角：0° → 90°
    for (var i = 1; i <= arc; i++) {
      final a = (i / arc) * math.pi / 2;
      pt(rr - rad + math.cos(a) * rad, b - rad + math.sin(a) * rad,
          math.cos(a), math.sin(a));
    }
    // 下边：右 → 左（法线朝下）
    for (var i = 1; i <= edge; i++) {
      pt(rr - rad - (rr - l - 2 * rad) * i / edge, b, 0, 1);
    }
    // 左下圆角：90° → 180°
    for (var i = 1; i <= arc; i++) {
      final a = math.pi / 2 + (i / arc) * math.pi / 2;
      pt(l + rad + math.cos(a) * rad, b - rad + math.sin(a) * rad,
          math.cos(a), math.sin(a));
    }
    // 左边：下 → 上（法线朝左）
    for (var i = 1; i <= edge; i++) {
      pt(l, b - rad - (b - t - 2 * rad) * i / edge, -1, 0);
    }
    // 左上圆角：180° → 270°
    for (var i = 1; i <= arc; i++) {
      final a = math.pi + (i / arc) * math.pi / 2;
      pt(l + rad + math.cos(a) * rad, t + rad + math.sin(a) * rad,
          math.cos(a), math.sin(a));
    }
    path.close();
    return path;
  }

  /// 在 [bounds] 内生成 [count] 个磨损斑点（印章做旧用）。
  List<Speckle> speckles(Rect bounds, int count, {int salt = 0}) {
    final list = <Speckle>[];
    for (var i = 0; i < count; i++) {
      final x = bounds.left + r(salt * 1000 + i * 2) * bounds.width;
      final y = bounds.top + r(salt * 1000 + i * 2 + 1) * bounds.height;
      // 只保留落在圆内的点
      if ((Offset(x, y) - bounds.center).distance > bounds.shortestSide / 2) {
        continue;
      }
      list.add(Speckle(
        Offset(x, y),
        0.8 + r(salt * 1000 + i * 2 + 2) * 1.8,
      ));
    }
    return list;
  }
}

class Speckle {
  Speckle(this.center, this.radius);
  final Offset center;
  final double radius;
}
