import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../widgets/ui_components.dart';
import '../runtime/app_scope.dart';
import 'runtime_review_screen.dart';

enum _ReviewFilter { all, places, photos }

class ReviewScreen extends StatefulWidget {
  const ReviewScreen({super.key});

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  var _filter = _ReviewFilter.all;

  @override
  Widget build(BuildContext context) {
    if (AppScope.maybeOf(context) != null) {
      return const RuntimeReviewScreen();
    }
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: PageFrame(
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.only(
                  top: AppSpace.lg,
                  bottom: AppSpace.xxl,
                ),
                sliver: SliverList.list(
                  children: [
                    const ScreenHeader(title: '整理', subtitle: '杭州慢游 · 3 项待处理'),
                    const SizedBox(height: AppSpace.lg),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _chip(_ReviewFilter.all, '全部 3'),
                          const SizedBox(width: AppSpace.xs),
                          _chip(_ReviewFilter.places, '地点建议 1'),
                          const SizedBox(width: AppSpace.xs),
                          _chip(_ReviewFilter.photos, '照片 2'),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpace.lg),
                    if (_filter != _ReviewFilter.photos)
                      const _PlaceSuggestion(),
                    if (_filter == _ReviewFilter.all)
                      const SizedBox(height: AppSpace.md),
                    if (_filter != _ReviewFilter.places)
                      const _PhotoSuggestion(),
                    const SizedBox(height: AppSpace.lg),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.info_outline_rounded, size: 20),
                        const SizedBox(width: AppSpace.xs),
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: '稍后整理也可以\n',
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodyMedium
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                                TextSpan(
                                  text: '不会影响继续记录或结束旅行',
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.onSurfaceVariant,
                                      ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: Material(
        color: Theme.of(context).colorScheme.surface,
        elevation: 8,
        child: RecordingBar(
          showAdd: false,
          onPause: () => AppSnack.show(context, '已提交暂停记录请求'),
        ),
      ),
    );
  }

  Widget _chip(_ReviewFilter value, String label) {
    return ChoiceChip(
      label: Text(label),
      selected: _filter == value,
      onSelected: (_) => setState(() => _filter = value),
      showCheckmark: false,
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: 8),
    );
  }
}

class _PlaceSuggestion extends StatelessWidget {
  const _PlaceSuggestion();

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.location_on_rounded, color: AppColors.amber),
                SizedBox(width: AppSpace.xs),
                Expanded(
                  child: Text(
                    '发现一处停留',
                    style: TextStyle(
                      color: AppColors.amber,
                      fontWeight: FontWeight.w800,
                      fontSize: 17,
                    ),
                  ),
                ),
                StatusPill('待确认', tone: StatusTone.pending),
              ],
            ),
            const SizedBox(height: AppSpace.md),
            Text('北山街', style: Theme.of(context).textTheme.headlineSmall),
            Text(
              '12:10—12:45 · 停留 35 分钟',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: AppSpace.md),
            const Row(
              children: [
                Expanded(child: MapPreview(height: 122, compact: true)),
                SizedBox(width: AppSpace.xs),
                Expanded(
                  child: ScenicPhoto(mood: ScenicMood.street, height: 122),
                ),
                SizedBox(width: AppSpace.xs),
                Expanded(
                  child: ScenicPhoto(mood: ScenicMood.cafe, height: 122),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.md),
            const Text('根据这段路线和 2 张照片推荐'),
            const SizedBox(height: AppSpace.md),
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.xs,
              children: [
                FilledButton(
                  onPressed: () => AppSnack.show(context, '已打开建议足迹确认页'),
                  child: const Text('查看并确认'),
                ),
                TextButton(
                  onPressed: () => AppSnack.show(context, '已忽略，可在页面内撤销'),
                  child: const Text('忽略'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PhotoSuggestion extends StatelessWidget {
  const _PhotoSuggestion();

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Row(
          children: [
            const SizedBox(
              width: 105,
              child: Column(
                children: [
                  ScenicPhoto(mood: ScenicMood.street, height: 62),
                  SizedBox(height: AppSpace.xxs),
                  ScenicPhoto(mood: ScenicMood.cafe, height: 62),
                ],
              ),
            ),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '2 张照片地点待确认',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: AppSpace.xxs),
                  Text(
                    '拍摄时间处于记录缺口',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                  const SizedBox(height: AppSpace.sm),
                  OutlinedButton(
                    onPressed: () => AppSnack.show(context, '打开地点选择'),
                    child: const Text('选择地点'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
