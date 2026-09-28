import 'dart:math' as math;

/// Limits stored fixes without changing the photo-location matching pipeline.
/// A nearby fix is represented by the previous stored point; a periodic
/// stationary heartbeat preserves the duration needed for stay analysis.
class SparseLocationSampler {
  final Duration minimumInterval;
  final Duration stationaryHeartbeat;
  final double mergeRadiusM;

  int? _lastTimeMs;
  double? _lastLat;
  double? _lastLng;

  SparseLocationSampler({
    this.minimumInterval = const Duration(minutes: 5),
    this.stationaryHeartbeat = const Duration(minutes: 20),
    this.mergeRadiusM = 30,
  });

  void reset() {
    _lastTimeMs = null;
    _lastLat = null;
    _lastLng = null;
  }

  bool shouldStore(DateTime capturedAt, double lat, double lng) {
    if (!lat.isFinite || !lng.isFinite || lat.abs() > 90 || lng.abs() > 180) {
      return false;
    }
    final lastTime = _lastTimeMs;
    if (lastTime == null) return true;
    final elapsedMs = capturedAt.millisecondsSinceEpoch - lastTime;
    if (elapsedMs < minimumInterval.inMilliseconds) return false;
    final distance = _distanceM(_lastLat!, _lastLng!, lat, lng);
    return distance >= mergeRadiusM ||
        elapsedMs >= stationaryHeartbeat.inMilliseconds;
  }

  /// Call only after the database acknowledges the point.
  void markStored(DateTime capturedAt, double lat, double lng) {
    _lastTimeMs = capturedAt.millisecondsSinceEpoch;
    _lastLat = lat;
    _lastLng = lng;
  }

  static double _distanceM(double lat1, double lng1, double lat2, double lng2) {
    const earthRadiusM = 6371000.0;
    final latitudeDelta = (lat2 - lat1) * math.pi / 180;
    final longitudeDelta = (lng2 - lng1) * math.pi / 180;
    final a = math.pow(math.sin(latitudeDelta / 2), 2) +
        math.cos(lat1 * math.pi / 180) *
            math.cos(lat2 * math.pi / 180) *
            math.pow(math.sin(longitudeDelta / 2), 2);
    return 2 * earthRadiusM * math.asin(math.min(1, math.sqrt(a)));
  }
}
