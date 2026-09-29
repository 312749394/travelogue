import 'package:flutter_test/flutter_test.dart';
import 'package:travel_diary_app/src/runtime/location_sampling.dart';

/// SparseLocationSampler 边界用例:非法坐标、精确边界、心跳语义。
void main() {
  final start = DateTime.utc(2026, 1, 1);
  DateTime afterMinutes(int m) => start.add(Duration(minutes: m));

  test('非法坐标一律拒绝存储', () {
    final sampler = SparseLocationSampler();
    expect(sampler.shouldStore(start, double.nan, 0), isFalse);
    expect(sampler.shouldStore(start, 0, double.nan), isFalse);
    expect(sampler.shouldStore(start, 91, 0), isFalse);
    expect(sampler.shouldStore(start, -91, 0), isFalse);
    expect(sampler.shouldStore(start, 0, 181), isFalse);
    expect(sampler.shouldStore(start, 0, -181), isFalse);
    // 边界合法值通过(首个点)。
    expect(sampler.shouldStore(start, 90, 180), isTrue);
    expect(sampler.shouldStore(start, -90, -180), isTrue);
  });

  test('恰好达到最小间隔时存储,差 1 毫秒则不存', () {
    final sampler = SparseLocationSampler(
      minimumInterval: const Duration(minutes: 5),
      mergeRadiusM: 0,
    );
    sampler.markStored(start, 0, 0);
    final justBefore = start.add(const Duration(minutes: 5) -
        const Duration(milliseconds: 1));
    final exact = start.add(const Duration(minutes: 5));
    expect(sampler.shouldStore(justBefore, 0.001, 0.001), isFalse);
    expect(sampler.shouldStore(exact, 0.001, 0.001), isTrue);
  });

  test('静止心跳:19 分钟不存,20 分钟存一个时间锚点', () {
    final sampler = SparseLocationSampler(); // 默认 20 分钟心跳
    sampler.markStored(start, 0, 0);
    expect(sampler.shouldStore(afterMinutes(19), 0, 0), isFalse);
    expect(sampler.shouldStore(afterMinutes(20), 0, 0), isTrue);
  });

  test('未 markStored 时采样器不推进,重复询问结果一致', () {
    final sampler = SparseLocationSampler();
    // 首个点:shouldStore 为 true,但不调用 markStored 时,采样器状态不推进。
    expect(sampler.shouldStore(start, 0, 0), isTrue);
    expect(sampler.shouldStore(start, 0, 0), isTrue);
    // markStored 后,5 分钟内同位置不再存储。
    sampler.markStored(start, 0, 0);
    expect(sampler.shouldStore(afterMinutes(1), 0, 0), isFalse);
  });

  test('reset 后恢复到初始状态,首个点必存', () {
    final sampler = SparseLocationSampler();
    sampler.markStored(start, 0, 0);
    expect(sampler.shouldStore(afterMinutes(1), 0, 0), isFalse);
    sampler.reset();
    expect(sampler.shouldStore(afterMinutes(1), 0, 0), isTrue);
  });

  test('BVT-02 距离边界:恰好 30 米存,29.9 米不存(时间已够)', () {
    // haversine:在纬度 31° 处,经度差换算米 ≈ R·cos(lat)·Δlng(rad)。
    double lngForMeters(double meters) =>
        meters / (6371000.0 * 0.857167 * 3.141592653589793 / 180);
    final sampler = SparseLocationSampler(
      minimumInterval: const Duration(minutes: 5),
      mergeRadiusM: 30,
    );
    sampler.markStored(start, 31.0, 0);
    final t = afterMinutes(6);
    expect(
        sampler.shouldStore(t, 31.0, lngForMeters(29.9)), isFalse);
    expect(sampler.shouldStore(t, 31.0, lngForMeters(30.0)), isTrue);
  });
}
