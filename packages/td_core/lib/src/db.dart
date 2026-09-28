/// 数据库基础设施(架构总览 §2.2):SQLite、按模块注册的迁移、短事务与忙重试。
/// 各模块拥有各自的表;跨模块表之间不建立 SQL 外键,引用完整性由模块公开接口保证。
library;

import 'package:sqlite3/sqlite3.dart';

/// 一次模块 schema 迁移。version 从 1 递增,升级只追加不回改。
class Migration {
  final int version;
  final String name;
  final List<String> statements;

  const Migration(this.version, this.name, this.statements);
}

/// 应用数据库。同步 API(sqlite3 Dart 绑定为同步),
/// 单线程使用;跨进程/原生服务的一致性按架构总览 §5 用持久化意图处理。
class AppDatabase {
  final Database db;

  AppDatabase.memory() : db = sqlite3.openInMemory() {
    try {
      _configure(isFile: false);
      _ensureMetaTables();
    } catch (_) {
      db.dispose();
      rethrow;
    }
  }

  AppDatabase.file(String path)
      : db = sqlite3.open(path, mode: OpenMode.readWriteCreate) {
    try {
      _configure(isFile: true);
      _ensureMetaTables();
    } catch (_) {
      db.dispose();
      rethrow;
    }
  }

  void _configure({required bool isFile}) {
    db.execute('PRAGMA foreign_keys = ON');
    db.execute('PRAGMA busy_timeout = 5000');
    db.execute('PRAGMA temp_store = MEMORY');
    if (isFile) {
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA synchronous = NORMAL');
      db.execute('PRAGMA cache_size = -16000');
    }
  }

  void _ensureMetaTables() {
    db.execute('''
      CREATE TABLE IF NOT EXISTS _schema_migrations (
        owner TEXT NOT NULL PRIMARY KEY,
        version INTEGER NOT NULL,
        name TEXT NOT NULL,
        applied_at INTEGER NOT NULL
      )
    ''');
  }

  final Map<String, List<Migration>> _migrations = {};

  /// 模块在打开数据库后注册自己的迁移,再统一调用 [migrate]。
  void registerMigrations(String owner, List<Migration> migrations) {
    final existing = _migrations[owner];
    if (existing != null) {
      // 已注册(例如测试重复装配),校验一致后忽略。
      if (existing.length != migrations.length) {
        throw StateError('模块 $owner 重复注册了不一致的迁移');
      }
      return;
    }
    final sorted = [...migrations]..sort((a, b) => a.version.compareTo(b.version));
    _migrations[owner] = sorted;
  }

  int appliedVersion(String owner) {
    final row =
        db.select('SELECT version FROM _schema_migrations WHERE owner = ?', [owner]);
    return row.isEmpty ? 0 : row.first['version'] as int;
  }

  /// 按注册顺序应用所有未执行的迁移。每个迁移独立事务。
  void migrate({void Function(String owner, int version)? onApplied}) {
    for (final owner in _migrations.keys.toList()..sort()) {
      final current = appliedVersion(owner);
      for (final m in _migrations[owner]!) {
        if (m.version <= current) continue;
        transaction(() {
          for (final s in m.statements) {
            db.execute(s);
          }
          db.execute(
              'INSERT OR REPLACE INTO _schema_migrations (owner, version, name, applied_at) VALUES (?, ?, ?, ?)',
              [owner, m.version, m.name, DateTime.now().millisecondsSinceEpoch]);
        });
        onApplied?.call(owner, m.version);
      }
    }
  }

  int _txDepth = 0;

  /// 短事务:BEGIN IMMEDIATE + 忙重试。事务内不做文件 I/O 与网络等待。
  /// 支持嵌套:已在事务中时直接执行 body(跨模块组合命令共享同一事务)。
  T transaction<T>(T Function() body) {
    if (_txDepth > 0) {
      return body();
    }
    _beginWithRetry();
    _txDepth++;
    try {
      final result = body();
      db.execute('COMMIT');
      return result;
    } catch (e) {
      try {
        db.execute('ROLLBACK');
      } catch (_) {}
      rethrow;
    } finally {
      _txDepth--;
    }
  }

  /// 当前是否处于事务中。
  bool get inTransaction => _txDepth > 0;

  void _beginWithRetry() {
    const maxAttempts = 20;
    for (var attempt = 0; ; attempt++) {
      try {
        db.execute('BEGIN IMMEDIATE');
        return;
      } on SqliteException catch (e) {
        if (e.resultCode == 5 /* SQLITE_BUSY */ && attempt < maxAttempts) {
          continue;
        }
        rethrow;
      }
    }
  }

  /// 便捷查询:返回 Map 列表,列名为键。同名列以后者为准,
  /// 调用方应在 SQL 中用别名避免歧义。
  List<Map<String, Object?>> rows(String sql,
      [List<Object?> params = const []]) {
    final rs = db.select(sql, params);
    final cols = rs.columnNames;
    final result = <Map<String, Object?>>[];
    for (final row in rs) {
      final values = row.values;
      result.add({
        for (var i = 0; i < cols.length; i++) cols[i]: values[i],
      });
    }
    return result;
  }

  void close() => db.dispose();
}
