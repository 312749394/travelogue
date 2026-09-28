import 'package:flutter_test/flutter_test.dart';
import 'package:travel_diary_app/src/runtime/location_sampling.dart';

void main() {
  final start = DateTime.utc(2026, 1, 1);
  DateTime after(int minutes) => start.add(Duration(minutes: minutes));

  test('五分钟内不重复存储，30 米外在下个采样点保留', () {
    final sampler = SparseLocationSampler();
    expect(sampler.shouldStore(start, 0, 0), isTrue);
    sampler.markStored(start, 0, 0);

    expect(sampler.shouldStore(after(4), 0, 0.001), isFalse);
    expect(sampler.shouldStore(after(5), 0, 0.0001), isFalse);
    expect(sampler.shouldStore(after(5), 0, 0.001), isTrue);
  });

  test('近距离点合并，但每二十分钟保留停留时间锚点', () {
    final sampler = SparseLocationSampler();
    sampler.markStored(start, 0, 0);

    expect(sampler.shouldStore(after(15), 0, 0.0001), isFalse);
    expect(sampler.shouldStore(after(20), 0, 0.0001), isTrue);
    sampler.markStored(after(20), 0, 0.0001);
    expect(sampler.shouldStore(after(25), 0, 0.0001), isFalse);
  });

  test('写入失败不推进采样基准，暂停后可重置', () {
    final sampler = SparseLocationSampler();
    sampler.markStored(start, 0, 0);
    expect(sampler.shouldStore(after(5), 0, 0.001), isTrue);
    expect(sampler.shouldStore(after(6), 0, 0.001), isTrue);

    sampler.reset();
    expect(sampler.shouldStore(after(6), 0, 0), isTrue);
    expect(sampler.shouldStore(after(6), double.nan, 0), isFalse);
  });
}
