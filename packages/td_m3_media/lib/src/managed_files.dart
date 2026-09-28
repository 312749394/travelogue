/// 托管文件布局(架构总览 + SCHEMA):
/// - 媒体副本:`<root>/media/<mediaId>.<ext>`,`managed_media.relative_path` 存相对路径;
/// - 缩略图:`<root>/thumbs/<mediaId>.jpg`(可重建,不进完整备份必需集);
/// - 复制临时文件:`<root>/tmp/`,协议结束后不残留。
/// 所有文件 I/O 都经过注入的目录根,测试用临时目录。
library;

import 'dart:io';

class ManagedFiles {
  final String rootDir;

  ManagedFiles(this.rootDir);

  String get mediaDir => '$rootDir/media';
  String get thumbsDir => '$rootDir/thumbs';
  String get tmpDirPath => '$rootDir/tmp';

  /// 相对路径(如 `media/<id>.jpg`)→ 绝对路径。
  String mediaFilePath(String rel) => '$rootDir/$rel';

  String thumbPath(String mediaId) => '$thumbsDir/$mediaId.jpg';

  String tmpFilePath(String name) => '$tmpDirPath/$name';

  void ensureDirs() {
    Directory(mediaDir).createSync(recursive: true);
    Directory(thumbsDir).createSync(recursive: true);
    Directory(tmpDirPath).createSync(recursive: true);
  }

  /// 写入缩略图,返回相对路径 `thumbs/<mediaId>.jpg`。
  String writeThumbnail(String mediaId, List<int> bytes) {
    final rel = 'thumbs/$mediaId.jpg';
    writeBytes(mediaFilePath(rel), bytes);
    return rel;
  }

  void writeBytes(String path, List<int> bytes) {
    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes, flush: true);
  }

  bool exists(String path) => File(path).existsSync();

  void deleteIfExists(String path) {
    final f = File(path);
    if (f.existsSync()) f.deleteSync();
  }

  /// 移动到目标位置并覆盖(Windows 上 rename 不覆盖已存在文件,先删后移)。
  void moveOverwrite(String from, String to) {
    deleteIfExists(to);
    File(from).renameSync(to);
  }

  int fileSize(String path) => File(path).lengthSync();
}
