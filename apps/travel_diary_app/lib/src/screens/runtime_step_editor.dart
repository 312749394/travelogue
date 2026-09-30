import 'package:flutter/material.dart';
import 'package:td_m3_media/td_m3_media.dart' show MediaSummary;

import '../runtime/app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/ui_components.dart';
import '../widgets/media_thumbnail.dart';
import '../widgets/journal/journal.dart';

class RuntimeStepEditor extends StatefulWidget {
  const RuntimeStepEditor({super.key});

  @override
  State<RuntimeStepEditor> createState() => _RuntimeStepEditorState();
}

class _RuntimeStepEditorState extends State<RuntimeStepEditor> {
  final _title = TextEditingController();
  final _body = TextEditingController();
  final _place = TextEditingController();
  final _selectedMediaIds = <String>[];
  bool _initialized = false;
  bool _saving = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    final detail = AppScope.of(context).selectedStep;
    if (detail == null) return;
    _title.text = detail.step.title ?? '';
    _body.text = detail.step.body ?? '';
    _place.text = detail.step.placeNameSnapshot ?? '';
    _selectedMediaIds.addAll(detail.media.map((item) => item.mediaId));
  }

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    _place.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final runtime = AppScope.of(context);
    final detail = runtime.selectedStep;
    final media = runtime.selectedTripMedia;
    final byId = {for (final item in media) item.id: item};
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: PageFrame(
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(
              0,
              AppSpace.md,
              0,
              AppSpace.xxl,
            ),
            children: [
              ScreenHeader(
                title: detail == null ? '添加足迹' : '编辑足迹',
                actions: [
                  TextButton(
                    onPressed: _saving ? null : _save,
                    child: const Text('完成'),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.lg),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.md),
                  child: Column(
                    children: [
                      TextField(
                        controller: _place,
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.location_on_outlined),
                          labelText: '地点名称（可选）',
                          hintText: '例如：西湖 · 断桥',
                          border: InputBorder.none,
                        ),
                      ),
                      const Divider(),
                      Row(
                        children: [
                          const Icon(Icons.schedule_rounded),
                          const SizedBox(width: AppSpace.md),
                          Text(detail == null
                              ? '时间：现在'
                              : '日期：${detail.step.localDate}'),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: AppSpace.lg),
              Text('照片', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: AppSpace.sm),
              if (_selectedMediaIds.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpace.lg),
                    child: Column(
                      children: [
                        const Icon(Icons.photo_library_outlined, size: 42),
                        const SizedBox(height: AppSpace.xs),
                        const Text('还没有关联照片'),
                        const SizedBox(height: AppSpace.sm),
                        OutlinedButton.icon(
                          onPressed: _choosePhotos,
                          icon: const Icon(Icons.add_rounded),
                          label: const Text('从本次旅行照片中选择'),
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                SizedBox(
                  height: 120,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _selectedMediaIds.length,
                    separatorBuilder: (context, index) =>
                        const SizedBox(width: AppSpace.sm),
                    itemBuilder: (context, index) {
                      final item = byId[_selectedMediaIds[index]];
                      return SizedBox(
                        width: 120,
                        child: _PhotoTile(
                          item: item,
                          onTap: () => setState(() {
                            _selectedMediaIds.removeAt(index);
                          }),
                        ),
                      );
                    },
                  ),
                ),
                TextButton.icon(
                  onPressed: _choosePhotos,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('添加或调整照片'),
                ),
              ],
              const SizedBox(height: AppSpace.lg),
              TextField(
                controller: _title,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                decoration: const InputDecoration(
                  hintText: '足迹标题',
                  border: InputBorder.none,
                ),
              ),
              TextField(
                controller: _body,
                minLines: 5,
                maxLines: null,
                style: Theme.of(context).textTheme.bodyLarge,
                decoration: const InputDecoration(
                  hintText: '写下这里发生的故事…',
                  border: InputBorder.none,
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: Material(
        color: AppColors.canvas,
        elevation: 0,
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(
            AppSpace.lg,
            AppSpace.sm,
            AppSpace.lg,
            AppSpace.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              JournalButton(
                label: _saving ? '保存中…' : '保存足迹',
                onPressed: _saving ? null : _save,
              ),
              const SizedBox(height: AppSpace.xs),
              const Text(
                '移除关联不会删除手机相册原图',
                style: TextStyle(fontSize: 12, color: AppColors.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _choosePhotos() async {
    final runtime = AppScope.of(context);
    try {
      if (runtime.selectedTripMedia.isEmpty) await runtime.scanPhotos();
      if (!mounted) return;
      final items = runtime.selectedTripMedia;
      if (items.isEmpty) {
        AppSnack.show(context, '本次旅行时间范围内没有可读取的照片');
        return;
      }
      final selected = _selectedMediaIds.toSet();
      final result = await showModalBottomSheet<List<String>>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (sheetContext) => StatefulBuilder(
          builder: (sheetContext, update) => SafeArea(
            child: SizedBox(
              height: MediaQuery.sizeOf(sheetContext).height * .7,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(AppSpace.md),
                    child: Text(
                      '选择照片',
                      style: Theme.of(sheetContext).textTheme.titleLarge,
                    ),
                  ),
                  Expanded(
                    child: GridView.builder(
                      padding: const EdgeInsets.all(AppSpace.md),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 3,
                        mainAxisSpacing: AppSpace.xs,
                        crossAxisSpacing: AppSpace.xs,
                      ),
                      itemCount: items.length,
                      itemBuilder: (_, index) {
                        final item = items[index];
                        return _PhotoTile(
                          item: item,
                          selected: selected.contains(item.id),
                          onTap: () => update(() {
                            if (!selected.add(item.id)) {
                              selected.remove(item.id);
                            }
                          }),
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(AppSpace.md),
                    child: FilledButton(
                      onPressed: () =>
                          Navigator.pop(sheetContext, selected.toList()),
                      child: Text('使用 ${selected.length} 张照片'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      if (result != null) {
        // 底部弹窗关闭期间页面可能已被释放:先判 mounted 再 setState。
        if (!mounted) return;
        setState(() {
          _selectedMediaIds
            ..clear()
            ..addAll(result);
        });
      }
    } catch (_) {
      if (mounted) AppSnack.show(context, runtime.lastError ?? '读取照片失败');
    }
  }

  Future<void> _save() async {
    final runtime = AppScope.of(context);
    setState(() => _saving = true);
    try {
      if (runtime.selectedStep == null) {
        await runtime.createStep(
          title: _title.text,
          body: _body.text,
          place: _place.text,
          mediaIds: _selectedMediaIds,
        );
      } else {
        await runtime.saveStep(
          title: _title.text,
          body: _body.text,
          place: _place.text,
          mediaIds: _selectedMediaIds,
        );
      }
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) AppSnack.show(context, runtime.lastError ?? '足迹保存失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}

class _PhotoTile extends StatelessWidget {
  final MediaSummary? item;
  final bool selected;
  final VoidCallback onTap;

  const _PhotoTile({
    required this.item,
    required this.onTap,
    this.selected = false,
  });

  @override
  Widget build(BuildContext context) {
    // B02:缩略图缺失时经 MediaThumbnail 降级重建,不再直接读盘显示破图。
    return Semantics(
      button: true,
      label: selected ? '已选择照片，点击取消选择' : '选择照片',
      child: GestureDetector(
        onTap: onTap,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            PolaroidPhoto(
              seed: (item?.id ?? '').hashCode,
              width: 120,
              showTape: false,
              caption: null,
              image: item != null
                  ? MediaThumbnail(
                      mediaId: item!.id,
                      cacheWidth: 240,
                    )
                  : const Center(child: Icon(Icons.broken_image_outlined)),
            ),
            if (selected)
              Positioned(
                top: -8,
                right: -8,
                child: Container(
                  decoration: const BoxDecoration(
                    color: AppColors.primary,
                    shape: BoxShape.circle,
                  ),
                  padding: const EdgeInsets.all(4),
                  child: const Icon(
                    Icons.check_rounded,
                    color: Colors.white,
                    size: 18,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
