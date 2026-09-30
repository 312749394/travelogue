import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:td_core/td_core.dart';
import 'package:td_m3_media/td_m3_media.dart';

import '../runtime/app_scope.dart';

/// 统一缩略图入口。B02 回归：清理缩略图缓存后，UI 不能直接读盘判破图，
/// 必须经 MediaReader.thumbnail() 按"现有 thumb → 托管原图 → 平台相册"降级重建。
///
/// - 缓存存在时直接读文件（同步，快路径）；
/// - 缓存缺失时异步重建，重建成功回写缓存文件；
/// - 同一 mediaId 并发请求共享同一个 Future，避免多个 tile 同时重建；
/// - 所有来源均缺失时显示 [errorPlaceholder]（默认破图图标）。
class MediaThumbnail extends StatefulWidget {
  final String mediaId;
  final BoxFit fit;
  final int? cacheWidth;
  final Widget? placeholder;
  final Widget errorPlaceholder;

  const MediaThumbnail({
    super.key,
    required this.mediaId,
    this.fit = BoxFit.cover,
    this.cacheWidth,
    this.placeholder,
    this.errorPlaceholder = const Center(child: Icon(Icons.broken_image_outlined)),
  });

  /// 同一 mediaId 的在途重建去重。完成后从 map 移除，避免长期持有。
  static final Map<String, Future<Uint8List?>> _inflight = {};

  @override
  State<MediaThumbnail> createState() => _MediaThumbnailState();
}

class _MediaThumbnailState extends State<MediaThumbnail> {
  File? _cachedFile;
  Future<Uint8List?>? _rebuildFuture;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant MediaThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mediaId != widget.mediaId) {
      _cachedFile = null;
      _rebuildFuture = null;
      _resolve();
    }
  }

  void _resolve() {
    final files = AppScope.of(context).m3Module.files;
    final file = File(files.thumbPath(widget.mediaId));
    if (file.existsSync()) {
      _cachedFile = file;
      _rebuildFuture = null;
      return;
    }
    _cachedFile = null;
    _rebuildFuture = MediaThumbnail._inflight.putIfAbsent(widget.mediaId, () {
      final reader = AppScope.of(context).m3Module.reader;
      return _rebuild(reader, widget.mediaId).whenComplete(() {
        MediaThumbnail._inflight.remove(widget.mediaId);
      });
    });
  }

  static Future<Uint8List?> _rebuild(MediaReader reader, String mediaId) async {
    try {
      final result = reader.thumbnail(mediaId);
      final bytes = result.bytes;
      if (bytes.isEmpty) return null;
      return bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    } on SourceUnavailable {
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cached = _cachedFile;
    if (cached != null) {
      return Image.file(cached, fit: widget.fit, cacheWidth: widget.cacheWidth);
    }
    final future = _rebuildFuture;
    if (future == null) return widget.errorPlaceholder;
    return FutureBuilder<Uint8List?>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return widget.placeholder ?? const SizedBox.shrink();
        }
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) return widget.errorPlaceholder;
        return Image.memory(bytes, fit: widget.fit, cacheWidth: widget.cacheWidth);
      },
    );
  }
}
