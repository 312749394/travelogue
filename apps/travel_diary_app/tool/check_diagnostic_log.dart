import 'dart:convert';
import 'dart:io';

import '../lib/src/runtime/diagnostic_log.dart';
import '../lib/src/runtime/location_sampling.dart';

// Dependency-free file-system regression checks, also usable without Flutter.
// Run from the app directory: dart --disable-dart-dev tool/check_diagnostic_log.dart
void check(bool value, String message) {
  if (!value) throw StateError(message);
}

Future<List<Map<String, dynamic>>> readRecords(Directory root) async {
  final records = <Map<String, dynamic>>[];
  for (final name in ['app.previous.jsonl', 'app.jsonl']) {
    final file = File('${root.path}/$name');
    if (await file.exists()) {
      for (final line in await file.readAsLines()) {
        records.add(jsonDecode(line) as Map<String, dynamic>);
      }
    }
  }
  return records;
}

Future<void> main() async {
  final root = await Directory.systemTemp.createTemp('travel-diagnostics-');
  var passed = 0;
  Future<void> run(String name, Future<void> Function() test) async {
    await test();
    passed++;
    stdout.writeln('PASS $name');
  }

  try {
    await run('disabled logger does not create files', () async {
      final dir = Directory('${root.path}/disabled');
      final log = DiagnosticLog(enabled: false);
      await log.initialize(dir);
      log.record(DiagnosticEvent.appStarted);
      await log.flush();
      check(!await dir.exists(), 'Disabled build wrote diagnostics');
    });
    await run(
      'records survive logger restart and exclude exception data',
      () async {
        final dir = Directory('${root.path}/restart');
        final log = DiagnosticLog(enabled: true);
        await log.initialize(dir);
        log.record(
          DiagnosticEvent.ingestFailed,
          error: StateError('PRIVATE_COORDINATES_AND_KEY'),
          reason: DiagnosticReason.unknownSession,
        );
        await log.flush();
        final restarted = DiagnosticLog(enabled: true);
        await restarted.initialize(dir);
        restarted.record(DiagnosticEvent.appStarted);
        await restarted.flush();
        final records = await readRecords(dir);
        check(records.length == 2, 'Restart erased earlier evidence');
        check(
          records.first['reason'] == 'unknownSession',
          'Failure reason missing',
        );
        check(
          !jsonEncode(records).contains('PRIVATE_'),
          'Private error message leaked',
        );
      },
    );
    await run(
      'concurrent writes produce complete ordered JSON lines',
      () async {
        final dir = Directory('${root.path}/ordered');
        final log = DiagnosticLog(enabled: true);
        await log.initialize(dir);
        for (var i = 0; i < 100; i++) {
          log.record(DiagnosticEvent.positionReceived, callbackCount: i);
        }
        await log.flush();
        final records = await readRecords(dir);
        check(records.length == 100, 'Writes lost');
        for (var i = 0; i < 100; i++) {
          check(records[i]['callbackCount'] == i, 'Order corrupted');
        }
      },
    );
    await run('rotation caps two files and retains newest events', () async {
      final dir = Directory('${root.path}/rotation');
      final log = DiagnosticLog(enabled: true, maxFileBytes: 512);
      await log.initialize(dir);
      for (var i = 0; i < 30; i++) {
        log.record(DiagnosticEvent.positionReceived, callbackCount: i);
        await log.flush();
      }
      final files = await dir.list().toList();
      check(files.length == 2, 'Unexpected archive count');
      for (final file in files.whereType<File>()) {
        check(await file.length() <= 512, 'File exceeded cap');
      }
      final records = await readRecords(dir);
      check(records.last['callbackCount'] == 29, 'Newest event lost');
    });
    await run(
      'full queue reports drops without stopping later writes',
      () async {
        final dir = Directory('${root.path}/queue');
        final log = DiagnosticLog(enabled: true, maxPendingRecords: 2);
        await log.initialize(dir);
        for (var i = 0; i < 10; i++) {
          log.record(DiagnosticEvent.positionReceived);
        }
        await log.flush();
        log.record(
          DiagnosticEvent.appLifecycle,
          reason: DiagnosticReason.paused,
        );
        await log.flush();
        final records = await readRecords(dir);
        check(
          records.length == 3 && log.droppedRecords == 8,
          'Queue cap failed',
        );
        check(records.last['droppedRecords'] == 8, 'Drop counter absent');
      },
    );
    await run(
      'write failure is isolated and the next write recovers',
      () async {
        final dir = Directory('${root.path}/failure');
        final log = DiagnosticLog(enabled: true);
        await log.initialize(dir);
        final obstruction = Directory('${dir.path}/app.jsonl');
        await obstruction.create();
        log.record(DiagnosticEvent.appStarted);
        await log.flush();
        check(log.writeFailures == 1, 'I/O error not counted');
        await obstruction.delete();
        log.record(DiagnosticEvent.collectorStarted);
        await log.flush();
        check(
          (await readRecords(dir)).single['writeFailures'] == 1,
          'Writer did not recover',
        );
      },
    );
    await run(
      'initialization failure does not throw or poison recovery',
      () async {
        final obstruction = File('${root.path}/not-directory');
        await obstruction.writeAsString('test');
        final log = DiagnosticLog(enabled: true);
        await log.initialize(Directory('${obstruction.path}/diagnostics'));
        log.record(DiagnosticEvent.appStarted);
        await log.flush();
        check(
          log.writeFailures == 1 && log.droppedRecords == 1,
          'Failure counters missing',
        );
        final dir = Directory('${root.path}/recovered');
        await log.initialize(dir);
        log.record(DiagnosticEvent.collectorStarted);
        await log.flush();
        check((await readRecords(dir)).length == 1, 'Reinitialization failed');
      },
    );
    await run(
      'sample decisions preserve first point, interval and merge rules',
      () async {
        final sampler = SparseLocationSampler();
        final at = DateTime.utc(2026, 9, 30);
        check(
          sampler.decide(at, double.nan, 0) ==
              LocationSampleDecision.invalidCoordinates,
          'Invalid coordinates allowed',
        );
        check(sampler.shouldStore(at, 0, 0), 'First point blocked');
        sampler.markStored(at, 0, 0);
        check(
          sampler.decide(at.add(const Duration(minutes: 1)), 1, 1) ==
              LocationSampleDecision.minimumInterval,
          'Interval changed',
        );
        check(
          sampler.decide(at.add(const Duration(minutes: 5)), 0, 0) ==
              LocationSampleDecision.nearbyMerge,
          'Merge changed',
        );
        check(
          sampler.shouldStore(at.add(const Duration(minutes: 5)), 1, 1),
          'Movement blocked',
        );
        check(
          sampler.shouldStore(at.add(const Duration(minutes: 20)), 0, 0),
          'Heartbeat blocked',
        );
      },
    );
    await run('repairs interrupted tail and retains only safe source frames',
        () async {
      final dir = Directory('${root.path}/interrupted');
      final log = DiagnosticLog(enabled: true);
      await log.initialize(dir);
      log.record(DiagnosticEvent.appStarted);
      await log.flush();
      await File('${dir.path}/app.jsonl')
          .writeAsString('{"partial":', mode: FileMode.append);
      final restarted = DiagnosticLog(enabled: true);
      await restarted.initialize(dir);
      restarted.record(DiagnosticEvent.ingestFailed,
          error: StateError('PRIVATE_MESSAGE'),
          stack: StackTrace.fromString(
              'PRIVATE_STACK_PATH\n#0 f (package:travel_diary_app/src/runtime/app_runtime.dart:42:3)'));
      await restarted.flush();
      final rows = await readRecords(dir);
      check(rows.length == 2 && rows.last['event'] == 'ingestFailed',
          'Interrupted tail corrupted later records');
      check(
          (rows.last['stackFrames'] as List).single ==
              'package:travel_diary_app/src/runtime/app_runtime.dart:42:3',
          'Source location lost');
      check(!jsonEncode(rows).contains('PRIVATE_'),
          'Unsafe stack/message retained');
    });
    stdout.writeln('$passed checks passed');
  } finally {
    await root.delete(recursive: true);
  }
}
