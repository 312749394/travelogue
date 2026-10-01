/// v2 迁移回归:入库水位全局 MAX(ingest_seq) 查询必须走 idx_point_ingest_seq。
///
/// 背景:SCHEMA.md v2 修复——track_service 入库时每次批量都执行
/// `SELECT COALESCE(MAX(ingest_seq), 0) FROM raw_track_point` 取全局水位,
/// 旧索引没有以 ingest_seq 为首列的,只能全索引扫描。本测试锁定:
/// migrate 后该索引存在,且水位查询的执行计划使用它。
library;

import 'package:td_core/td_core.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:test/test.dart';

void main() {
  AppDatabase openMigrated() {
    final adb = AppDatabase.memory();
    adb.registerMigrations('m1', m1Migrations);
    adb.migrate();
    return adb;
  }

  test('migrate 后存在 idx_point_ingest_seq', () {
    final adb = openMigrated();
    addTearDown(adb.close);
    final rows = adb.db.select(
      "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'idx_point_ingest_seq'",
    );
    expect(rows, isNotEmpty);
    expect(adb.appliedVersion('m1'), 2);
  });

  test('水位查询执行计划使用 idx_point_ingest_seq', () {
    final adb = openMigrated();
    addTearDown(adb.close);
    // 与 track_service.dart 取全局水位同一 SQL。
    final plan = adb.db.select(
      'EXPLAIN QUERY PLAN SELECT COALESCE(MAX(ingest_seq), 0) AS m FROM raw_track_point',
    );
    final detail = plan.map((r) => r['detail'] as String).join(' ');
    expect(detail, contains('idx_point_ingest_seq'));
  });

  test('重复 migrate 幂等,已应用版本不再执行', () {
    final adb = openMigrated();
    addTearDown(adb.close);
    expect(() => adb.migrate(), returnsNormally);
    expect(adb.appliedVersion('m1'), 2);
  });
}
