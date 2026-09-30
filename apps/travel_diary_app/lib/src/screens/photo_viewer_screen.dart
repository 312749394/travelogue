import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:td_m3_media/td_m3_media.dart';

import '../runtime/app_scope.dart';

/// Read-only photo viewing; opening or closing never changes step associations.
class PhotoViewerScreen extends StatefulWidget {
  const PhotoViewerScreen(
      {super.key, required this.mediaIds, this.initialIndex = 0});
  final List<String> mediaIds;
  final int initialIndex;

  static Future<void> open(BuildContext context, List<String> ids,
      {int index = 0}) {
    if (ids.isEmpty) return Future.value();
    return Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => PhotoViewerScreen(
          mediaIds: List.unmodifiable(ids), initialIndex: index),
    ));
  }

  @override
  State<PhotoViewerScreen> createState() => _PhotoViewerScreenState();
}

class _PhotoViewerScreenState extends State<PhotoViewerScreen> {
  late final PageController _pages =
      PageController(initialPage: widget.initialIndex);
  late int _index = widget.initialIndex;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: const Color(0xFF111415),
        appBar: AppBar(
          backgroundColor: const Color(0xFF111415),
          foregroundColor: const Color(0xFFF2EFE9),
          leading: IconButton(
              tooltip: '关闭照片',
              icon: const Icon(Icons.close_rounded),
              onPressed: () => Navigator.pop(context)),
          title: Text('${_index + 1} / ${widget.mediaIds.length}'),
          centerTitle: true,
        ),
        body: SafeArea(
            child: PageView.builder(
          controller: _pages,
          itemCount: widget.mediaIds.length,
          onPageChanged: (value) => setState(() => _index = value),
          itemBuilder: (_, index) => _PhotoPage(
              key: ValueKey(widget.mediaIds[index]),
              mediaId: widget.mediaIds[index]),
        )),
      );
}

class _PhotoPage extends StatefulWidget {
  const _PhotoPage({super.key, required this.mediaId});
  final String mediaId;
  @override
  State<_PhotoPage> createState() => _PhotoPageState();
}

class _PhotoPageState extends State<_PhotoPage> {
  Future<MediaReadResult?>? _photo;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _photo ??= _read(AppScope.of(context).m3Module.reader);
  }

  Future<MediaReadResult?> _read(MediaReader reader) async {
    // Defer I/O until the loading state is ready. Network access stays disabled.
    await Future<void>.delayed(Duration.zero);
    try {
      return reader.original(widget.mediaId, allowThumbnailFallback: true);
    } catch (_) {
      try {
        return reader.thumbnail(widget.mediaId);
      } catch (_) {
        return null;
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<MediaReadResult?>(
        future: _photo,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final photo = snapshot.data;
          if (photo == null || photo.bytes.isEmpty) {
            return const _PhotoUnavailable();
          }
          return Column(children: [
            Expanded(
                child: InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              child: SizedBox.expand(
                  child: Image.memory(
                Uint8List.fromList(photo.bytes),
                fit: BoxFit.contain,
                cacheWidth: 2048,
                semanticLabel: '足迹照片',
                errorBuilder: (context, error, stack) =>
                    const _PhotoUnavailable(),
              )),
            )),
            Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  photo.isOriginal ? '双指缩放 · 左右滑动查看' : '原图暂不可用，当前显示预览图',
                  style:
                      const TextStyle(color: Color(0xFFB9B5AE), fontSize: 13),
                )),
          ]);
        },
      );
}

class _PhotoUnavailable extends StatelessWidget {
  const _PhotoUnavailable();
  @override
  Widget build(BuildContext context) => const Center(
          child: Padding(
        padding: EdgeInsets.all(24),
        child: Text('照片暂时无法读取\n请检查相册权限或原文件是否仍在手机中',
            textAlign: TextAlign.center,
            style: TextStyle(color: Color(0xFFB9B5AE))),
      ));
}
