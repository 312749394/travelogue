import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:travel_diary_app/src/runtime/diagnostic_log.dart';
import 'package:travel_diary_app/src/runtime/platform_adapters.dart';

Position fix(int minute, {double longitude = 0}) => Position(
      longitude: longitude,
      latitude: 0,
      timestamp: DateTime.utc(2026, 1, 1).add(Duration(minutes: minute)),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );

Future<void> eventually(bool Function() condition) async {
  final limit = DateTime.now().add(const Duration(seconds: 2));
  while (!condition()) {
    if (DateTime.now().isAfter(limit)) throw StateError('Timed out');
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

Future<List<Map<String, dynamic>>> records(
    Directory root, DiagnosticLog log) async {
  await log.flush();
  return [
    for (final line in await File('${root.path}/app.jsonl').readAsLines())
      jsonDecode(line) as Map<String, dynamic>
  ];
}

void main() {
  test('logs failed delivery and filtering without poisoning subsequent fixes',
      () async {
    final root = await Directory.systemTemp.createTemp('location-log-');
    final log = DiagnosticLog(enabled: true);
    await log.initialize(root);
    final source = StreamController<Position>();
    var deliveries = 0;
    var errors = 0;
    final collector = FlutterNativeCollector(
      positionStream: (_) => source.stream,
      diagnosticLog: log,
    );
    collector.onPosition = (_, position) async {
      if (++deliveries == 1) throw StateError('PRIVATE_POSITION_OR_TOKEN');
    };
    collector.onError = (_) {
      errors++;
      throw StateError('PRIVATE_OBSERVER_DATA');
    };
    try {
      await collector.start('synthetic-operation', const CollectorConfig());
      source.add(fix(0));
      await eventually(() => errors == 1);
      source.add(fix(1));
      await eventually(() => deliveries == 2);
      source.add(fix(2)); // Too soon after the successfully stored fix.
      source.add(fix(6)); // Near the stored point, no heartbeat due.
      source.add(fix(7, longitude: double.nan));
      await Future<void>.delayed(Duration.zero);
      final rows = await records(root, log);
      final events = rows.map((r) => r['event']).toList();
      for (final event in [
        'collectorStarted',
        'positionReceived',
        'deliveryFailed',
        'observerFailed',
        'deliverySucceeded'
      ]) {
        expect(events.contains(event), true);
      }
      final reasons = rows
          .where((r) => r['event'] == 'sampleSkipped')
          .map((r) => r['reason'])
          .toList();
      for (final reason in [
        'minimumInterval',
        'nearbyMerge',
        'invalidCoordinates'
      ]) {
        expect(reasons.contains(reason), true);
      }
      expect(jsonEncode(rows).contains('PRIVATE_'), false);
      expect(deliveries, 2);
    } finally {
      await collector.dispose();
      await source.close();
      await log.flush();
      await root.delete(recursive: true);
    }
  });

  test('logs reconnect even when the error observer throws', () async {
    final root = await Directory.systemTemp.createTemp('reconnect-log-');
    final log = DiagnosticLog(enabled: true);
    await log.initialize(root);
    final sources = <StreamController<Position>>[];
    var delivered = false;
    final collector = FlutterNativeCollector(
      positionStream: (_) {
        final source = StreamController<Position>();
        sources.add(source);
        return source.stream;
      },
      retryDelay: (_) => const Duration(milliseconds: 1),
      diagnosticLog: log,
    );
    collector.onTemporaryError = (_) => throw StateError('PRIVATE_ERROR');
    collector.onPosition = (_, position) async {
      delivered = true;
    };
    try {
      await collector.start('synthetic-reconnect', const CollectorConfig());
      sources.single.addError(StateError('PRIVATE_PROVIDER_MESSAGE'));
      await eventually(() => sources.length == 2);
      sources.last.add(fix(0));
      await eventually(() => delivered);
      final rows = await records(root, log);
      final events = rows.map((r) => r['event']).toList();
      for (final event in [
        'streamFailed',
        'observerFailed',
        'retryScheduled',
        'retryStarted',
        'streamRecovered',
        'deliverySucceeded'
      ]) {
        expect(events.contains(event), true);
      }
      expect(jsonEncode(rows).contains('PRIVATE_'), false);
    } finally {
      await collector.dispose();
      for (final source in sources) {
        await source.close();
      }
      await log.flush();
      await root.delete(recursive: true);
    }
  });
}
