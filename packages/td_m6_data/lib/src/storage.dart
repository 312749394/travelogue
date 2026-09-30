library;

import 'dart:io';

import 'package:td_core/td_core.dart';

import 'models.dart';

class StorageQuery {
  final String? databasePath;
  final Directory mediaRoot;
  final Directory thumbnailRoot;
  final Directory exportRoot;
  final Directory mapCacheRoot;
  const StorageQuery(
      {required this.databasePath,
      required this.mediaRoot,
      required this.thumbnailRoot,
      required this.exportRoot,
      required this.mapCacheRoot});

  StorageBreakdown usage() => StorageBreakdown(
      // B03:SQLite 强制 WAL 模式,录制期间数据大量在 -wal/-shm。
      // 只统计主库会显示 4KB 级别的误导数字,必须三者合计。
      databaseBytes:
          databasePath == null ? 0 : _databaseBytes(databasePath!),
      managedMediaBytes: _dirSize(mediaRoot),
      thumbnailBytes: _dirSize(thumbnailRoot),
      exportBytes: _dirSize(exportRoot),
      mapCacheBytes: _dirSize(mapCacheRoot));
}

class StorageCommands {
  final Directory thumbnailRoot;
  final Directory exportRoot;
  final Directory mapCacheRoot;
  const StorageCommands(
      {required this.thumbnailRoot,
      required this.exportRoot,
      required this.mapCacheRoot});

  CleanupResult clearRebuildableCache(CacheScope scope, CommandContext ctx) {
    final roots = switch (scope) {
      CacheScope.thumbnails => [thumbnailRoot],
      CacheScope.exports => [exportRoot],
      CacheScope.map => [mapCacheRoot],
      CacheScope.all => [thumbnailRoot, exportRoot, mapCacheRoot],
    };
    var files = 0, bytes = 0;
    for (final root in roots) {
      if (!root.existsSync()) continue;
      for (final entity in root.listSync(recursive: true).whereType<File>()) {
        bytes += entity.lengthSync();
        entity.deleteSync();
        files++;
      }
    }
    return CleanupResult(files, bytes);
  }
}

int _fileSize(File file) => file.existsSync() ? file.lengthSync() : 0;

/// B03:数据库磁盘占用 = 主库 + WAL + SHM。不存在的文件按 0 计。
int _databaseBytes(String path) =>
    _fileSize(File(path)) +
    _fileSize(File('$path-wal')) +
    _fileSize(File('$path-shm'));
int _dirSize(Directory dir) => !dir.existsSync()
    ? 0
    : dir
        .listSync(recursive: true)
        .whereType<File>()
        .fold(0, (n, f) => n + f.lengthSync());
