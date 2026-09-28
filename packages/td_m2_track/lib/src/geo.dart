/// 地理计算:WGS84 球面距离与分析用的小型几何工具(单位:米、毫秒、米/秒)。
library;

import 'dart:math' as math;

/// 地球平均半径(米)。
const double earthRadiusM = 6371000;

const double _degToRad = math.pi / 180;

/// 球面大圆距离(米)。纬度/经度为 WGS84 十进制度。
double haversineM(double lat1, double lng1, double lat2, double lng2) {
  final phi1 = lat1 * _degToRad;
  final phi2 = lat2 * _degToRad;
  final dPhi = (lat2 - lat1) * _degToRad;
  final dLambda = (lng2 - lng1) * _degToRad;
  final a = math.sin(dPhi / 2) * math.sin(dPhi / 2) +
      math.cos(phi1) * math.cos(phi2) *
          math.sin(dLambda / 2) *
          math.sin(dLambda / 2);
  return earthRadiusM * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
}

/// 一段记录缺口(M1 recording_gap 或 mark_gap 修正);endUtc 为 NULL 表示未结束。
class GapSpan {
  final int startUtc;
  final int? endUtc;

  const GapSpan(this.startUtc, this.endUtc);
}

/// 相邻两次观测 (aUtc, bUtc](aUtc < bUtc)之间是否被任一缺口断开:
/// 以腿的中点时刻为准,缺口按半开区间 [start, end) 覆盖中点即断线。
/// —— 缺口起止恰好落在观测点上时,起点一侧断开、终点一侧保留,
/// 被缺口包住的观测点仍与其后的观测相连,不产生孤立单点段;
/// 开放缺口(end 为 NULL)覆盖起点之后的一切中点。
bool gapBetweenSpans(List<GapSpan> gaps, int aUtc, int bUtc) {
  if (bUtc <= aUtc) return false;
  final mid = aUtc + (bUtc - aUtc) ~/ 2;
  for (final g in gaps) {
    final end = g.endUtc;
    if (mid >= g.startUtc && (end == null || mid < end)) {
      return true;
    }
  }
  return false;
}
