import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../widgets/ui_components.dart';
import '../widgets/journal/journal.dart';
import '../runtime/app_scope.dart';
import 'runtime_step_editor.dart';

class StepEditorScreen extends StatefulWidget {
  const StepEditorScreen({super.key});

  @override
  State<StepEditorScreen> createState() => _StepEditorScreenState();
}

class _StepEditorScreenState extends State<StepEditorScreen> {
  final _title = TextEditingController(text: '在西湖边慢下来');
  final _body = TextEditingController(
    text: '沿着湖边走，风里都是桂花香。\n在断桥停了一会儿，拍下今天最喜欢的光。',
  );

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (AppScope.maybeOf(context) != null) {
      return const RuntimeStepEditor();
    }
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: PageFrame(
          child: CustomScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.only(
                  top: AppSpace.md,
                  bottom: AppSpace.xxl,
                ),
                sliver: SliverList.list(
                  children: [
                    ScreenHeader(
                      title: '编辑足迹',
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('完成'),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.lg),
                    const _DetailFields(),
                    const SizedBox(height: AppSpace.lg),
                    ScenicPhoto(
                      mood: ScenicMood.westLake,
                      height: responsivePhotoHeight(context, 258),
                      overlay: const Align(
                        alignment: Alignment.topLeft,
                        child: Padding(
                          padding: EdgeInsets.all(AppSpace.sm),
                          child: StatusPill('封面'),
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpace.sm),
                    const Row(
                      children: [
                        Expanded(
                          child: ScenicPhoto(
                            mood: ScenicMood.willow,
                            height: 92,
                          ),
                        ),
                        SizedBox(width: AppSpace.xs),
                        Expanded(
                          child: ScenicPhoto(
                            mood: ScenicMood.sunset,
                            height: 92,
                          ),
                        ),
                        SizedBox(width: AppSpace.xs),
                        Expanded(child: _AddPhotoTile()),
                      ],
                    ),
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
                            style: Theme.of(context)
                                .textTheme
                                .headlineSmall
                                ?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -.3,
                                ),
                            decoration: const InputDecoration(
                              hintText: '足迹标题',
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
                            minLines: 4,
                            maxLines: null,
                            style: Theme.of(context).textTheme.bodyLarge,
                            decoration: const InputDecoration(
                              hintText: '写下这一刻…',
                              border: InputBorder.none,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpace.md),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: () => AppSnack.show(context, '打开标签选择'),
                        icon: const Icon(Icons.add_rounded),
                        label: const Text('添加标签'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: _SavePanel(
        onSave: () => AppSnack.show(context, '文字已保存，照片仍在后台保存'),
      ),
    );
  }
}

class _DetailFields extends StatelessWidget {
  const _DetailFields();

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Column(
        children: [
          _FieldRow(
            icon: Icons.location_on_outlined,
            label: '地点',
            value: '西湖 · 断桥',
            onTap: () => AppSnack.show(context, '打开地点选择'),
          ),
          const Divider(height: 1, indent: 56),
          _FieldRow(
            icon: Icons.schedule_rounded,
            label: '时间',
            value: '9月22日 09:40—10:25',
            onTap: () => AppSnack.show(context, '打开时间选择'),
          ),
        ],
      ),
    );
  }
}

class _FieldRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final VoidCallback onTap;
  const _FieldRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 64),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
          child: Row(
            children: [
              Icon(icon),
              const SizedBox(width: AppSpace.sm),
              Text(label, style: Theme.of(context).textTheme.titleMedium),
              const Spacer(),
              Flexible(
                flex: 3,
                child: Text(
                  value,
                  textAlign: TextAlign.right,
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
              ),
              const SizedBox(width: AppSpace.xs),
              const Icon(Icons.chevron_right_rounded, color: AppColors.muted),
            ],
          ),
        ),
        ),
      ),
    );
  }
}

class _AddPhotoTile extends StatelessWidget {
  const _AddPhotoTile();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '添加照片',
      child: InkWell(
        onTap: () => AppSnack.show(context, '打开照片选择'),
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Container(
          height: 92,
          decoration: BoxDecoration(
            border: Border.all(color: AppColors.muted),
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          child: const Icon(Icons.add_rounded, size: 34),
        ),
      ),
    );
  }
}

class _SavePanel extends StatelessWidget {
  final VoidCallback onSave;
  const _SavePanel({required this.onSave});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      elevation: 8,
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
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Wrap(
              alignment: WrapAlignment.center,
              spacing: AppSpace.lg,
              runSpacing: AppSpace.xs,
              children: [
                StatusPill(
                  '文字已保存',
                  tone: StatusTone.success,
                  icon: Icons.check_rounded,
                ),
                StatusPill(
                  '2 张照片保存中',
                  tone: StatusTone.pending,
                  icon: Icons.sync_rounded,
                ),
              ],
            ),
            const SizedBox(height: AppSpace.sm),
            FilledButton(onPressed: onSave, child: const Text('保存修改')),
            const SizedBox(height: AppSpace.xs),
            Text(
              '移除照片不会删除手机相册原图',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}
