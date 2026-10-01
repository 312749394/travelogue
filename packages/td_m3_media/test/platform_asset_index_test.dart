/// v2 迁移回归:相册扫描逐张按 platform_asset_id 查找必须走 idx_asset_platform_id。
///
/// 背景:media_index._findByPlatformId 在相册扫描时对每张照片执行
/// `SELECT * FROM media_asset WHERE platform_asset_id = ? ORDER BY created_at LIMIT 1`,
/// 旧索引只有 (trip_id, normalized_time_utc),只能全表扫描。1 万行时 1000 次查找约 589ms,
/// 加索引后约 16ms。本测试锁定:migrate 后该索引存在,且该查询的执行计划使用它。
library;

import 'package:td_core/td_core.dart';
import 'package:td_m3_media/td_m3_media.dart';
import 'package:test/test.dart';

void main() {
  AppDatabase openMigrated() {
    final adb = AppDatabase.memory();
    adb.registerMigrations('m3', m3Migrations);
    adb.migrate();
    return adb;
  }

  test('migrate 后存在 idx_asset_platform_id', () {
    final adb = openMigrated();
    addTearDown(adb.close);
    final rows = adb.db.select(
      "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'idx_asset_platform_id'",
    );
    expect(rows, isNotEmpty);
    expect(adb.appliedVersion('m3'), 2);
  });

  test('_findByPlatformId 查询执行计划使用 idx_asset_platform_id', () {
    final adb = openMigrated();
    addTearDown(adb.close);
    // 与 media_index.dart _findByPlatformId 同一 SQL。
    final plan = adb.db.select(
      'EXPLAIN QUERY PLAN SELECT * FROM media_asset WHERE platform_asset_id = ? ORDER BY created_at LIMIT 1',
      ['pa_dummy'],
    );
    final detail = plan.map((r) => r['detail'] as String).join(' ');
    expect(detail, contains('idx_asset_platform_id'));
  });

  test('重复 migrate 幂等,已应用版本不再执行', () {
    final adb = openMigrated();
    addTearDown(adb.close);
    expect(() => adb.migrate(), returnsNormally);
    expect(adb.appliedVersion('m3'), 2);
  });
}
