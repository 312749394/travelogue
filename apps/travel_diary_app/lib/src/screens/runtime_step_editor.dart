import 'package:flutter/material.dart';
import 'photo_viewer_screen.dart';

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
                    child: Text('完成'),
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
                          Icon(Icons.schedule_rounded),
                          const SizedBox(width: AppSpace.md),
                          Expanded(
                              child: Text(detail == null
                                  ? '时间：现在'
                                  : '日期：${detail.step.localDate}')),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: AppSpace.lg),
              Text('照片', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: AppSpace.sm),
              Text('点照片查看大图',
                  style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: AppSpace.sm),
              if (_selectedMediaIds.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpace.lg),
                    child: Column(
                      children: [
                        Icon(Icons.photo_library_outlined, size: 42),
                        const SizedBox(height: AppSpace.xs),
                        Text('还没有关联照片'),
                        const SizedBox(height: AppSpace.sm),
                        OutlinedButton.icon(
                          onPressed: _choosePhotos,
                          icon: Icon(Icons.add_rounded),
                          label: Text('从本次旅行照片中选择'),
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                SizedBox(
                  height: 146,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _selectedMediaIds.length,
                    separatorBuilder: (context, index) =>
                        const SizedBox(width: AppSpace.sm),
                    itemBuilder: (context, index) {
                      final mediaId = _selectedMediaIds[index];
                      return SizedBox(
                        width: 120,
                        child: _PhotoTile(
                          mediaId: mediaId,
                          onTap: () => PhotoViewerScreen.open(
                              context, _selectedMediaIds,
                              index: index),
                          onRemove:
                              _saving ? null : () => _removePhoto(mediaId),
                        ),
                      );
                    },
                  ),
                ),
                TextButton.icon(
                  onPressed: _choosePhotos,
                  icon: Icon(Icons.add_rounded),
                  label: Text('添加或调整照片'),
                ),
              ],
              const SizedBox(height: AppSpace.lg),
              // 设计稿：横线纸卡输入区，占位"写下这一刻…"。
              JournalCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpace.md,
                  vertical: AppSpace.sm,
                ),
                child: Column(
                  children: [
                    TextField(
                      controller: _title,
                      style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                      decoration: const InputDecoration(
                        hintText: '足迹标题',
                        filled: false,
                        border: InputBorder.none,
                      ),
                    ),
                    Divider(
                      height: 1,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                    TextField(
                      controller: _body,
                      minLines: 5,
                      maxLines: null,
                      style: Theme.of(context).textTheme.bodyLarge,
                      decoration: const InputDecoration(
                        hintText: '写下这一刻…',
                        filled: false,
                        border: InputBorder.none,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: Material(
        color: Theme.of(context).scaffoldBackgroundColor,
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
              Text(
                '移除关联不会删除手机相册原图',
                style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _removePhoto(String mediaId) {
    final index = _selectedMediaIds.indexOf(mediaId);
    if (index < 0) return;
    setState(() => _selectedMediaIds.removeAt(index));
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: const Text('已从此足迹移除，保存后生效'),
      action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            if (!mounted || _saving || _selectedMediaIds.contains(mediaId)) {
              return;
            }
            setState(() => _selectedMediaIds.insert(
                index.clamp(0, _selectedMediaIds.length), mediaId));
          }),
    ));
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
                          mediaId: item.id,
                          selectable: true,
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
  const _PhotoTile(
      {required this.mediaId,
      required this.onTap,
      this.onRemove,
      this.selected = false,
      this.selectable = false});
  final String mediaId;
  final VoidCallback onTap;
  final VoidCallback? onRemove;
  final bool selected;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Stack(children: [
      Positioned.fill(
          child: Semantics(
        button: true,
        label: selectable ? (selected ? '已选择照片，点击取消选择' : '选择照片') : '查看照片',
        child: InkWell(
          key: ValueKey('photo-preview-$mediaId'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: LayoutBuilder(
              builder: (context, constraints) => Padding(
                  padding: const EdgeInsets.all(4),
                  child: PolaroidPhoto(
                    seed: mediaId.hashCode,
                    width: (constraints.maxHeight - 28)
                        .clamp(48.0, constraints.maxWidth - 8),
                    showTape: false,
                    image: MediaThumbnail(mediaId: mediaId, cacheWidth: 320),
                  ))),
        ),
      )),
      if (onRemove != null)
        Positioned(
            top: 0,
            right: 0,
            child: IconButton.filledTonal(
              key: ValueKey('photo-remove-$mediaId'),
              tooltip: '移除照片关联',
              onPressed: onRemove,
              icon: const Icon(Icons.close_rounded, size: 18),
              style: IconButton.styleFrom(
                  backgroundColor: colors.surfaceContainerHighest,
                  foregroundColor: colors.onSurface,
                  minimumSize: const Size.square(48)),
            )),
      if (selected)
        Positioned(
            top: 8,
            right: 8,
            child: IgnorePointer(
                child: CircleAvatar(
              radius: 13,
              backgroundColor: colors.primary,
              child:
                  Icon(Icons.check_rounded, color: colors.onPrimary, size: 18),
            ))),
    ]);
  }
}
