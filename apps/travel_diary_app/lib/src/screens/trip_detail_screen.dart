import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:td_m4_journal/td_m4_journal.dart';

import '../app.dart';
import '../runtime/app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/ui_components.dart';
import '../widgets/media_thumbnail.dart';
import '../widgets/online_route_map.dart';
import '../widgets/journal/journal.dart';

class TripDetailScreen extends StatelessWidget {
  const TripDetailScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final runtime = AppScope.maybeOf(context);
    if (runtime != null) {
      return const _RuntimeTripDetail();
    }
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: PageFrame(
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.only(
                  top: AppSpace.md,
                  bottom: AppSpace.xxl,
                ),
                sliver: SliverList.list(
                  children: [
                    ScreenHeader(
                      title: '杭州慢游',
                      subtitle: '9月21日—9月23日',
                      actions: [
                        TextButton(
                          onPressed: () =>
                              Navigator.pushNamed(context, AppRoutes.review),
                          child: const Text('整理 3'),
                        ),
                        IconButton(
                          tooltip: '更多',
                          onPressed: () => AppSnack.show(context, '旅行操作菜单'),
                          icon: const Icon(Icons.more_horiz_rounded),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.lg),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      child: const MapPreview(height: 220),
                    ),
                    const SizedBox(height: AppSpace.lg),
                    const _DateSelector(),
                    const SizedBox(height: AppSpace.md),
                    _ConfirmedTimelineItem(
                      onOpen: () =>
                          Navigator.pushNamed(context, AppRoutes.stepEditor),
                    ),
                    const _MoveRow(),
                    _SuggestionTimelineItem(
                      onReview: () =>
                          Navigator.pushNamed(context, AppRoutes.review),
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
        elevation: 0,
        child: RecordingBar(
          onPause: () => AppSnack.show(context, '已提交暂停记录请求'),
          onAdd: () => Navigator.pushNamed(context, AppRoutes.stepEditor),
        ),
      ),
    );
  }
}

class _RuntimeTripDetail extends StatelessWidget {
  const _RuntimeTripDetail();

  @override
  Widget build(BuildContext context) {
    final runtime = AppScope.of(context);
    final detail = runtime.selectedTripDetail;
    if (detail == null) {
      return const Scaffold(body: Center(child: Text('旅行不存在或已删除')));
    }
    final session = detail.openSession;
    final recording = session?.state == 'recording';
    final hasFirstFix = recording &&
        session != null &&
        runtime.hasFirstFixForSession(session.id);
    final paused = session?.state == 'paused';
    final reviewCount = runtime.reviewItems.length;
    final timeline = runtime.timeline;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: PageFrame(
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.only(
                  top: AppSpace.md,
                  bottom: AppSpace.xxl,
                ),
                sliver: SliverList.list(
                  children: [
                    ScreenHeader(
                      title: detail.trip.title,
                      subtitle: _tripSubtitle(detail.trip.actualStartUtc),
                      actions: [
                        TextButton(
                          onPressed: () =>
                              Navigator.pushNamed(context, AppRoutes.review),
                          child: Text('整理 $reviewCount'),
                        ),
                        PopupMenuButton<String>(
                          tooltip: '更多',
                          onSelected: (value) => _handleMenu(context, value),
                          itemBuilder: (_) => [
                            const PopupMenuItem(
                              value: 'photos',
                              child: Text('扫描本次旅行照片'),
                            ),
                            const PopupMenuItem(
                              value: 'export-gpx',
                              child: Text('导出 GPX 轨迹'),
                            ),
                            const PopupMenuItem(
                              value: 'export-story',
                              child: Text('导出游记摘要（SVG）'),
                            ),
                            if (detail.trip.phase != 'finished')
                              const PopupMenuItem(
                                value: 'finish',
                                child: Text('结束旅行'),
                              ),
                          ],
                        ),
                      ],
                    ),
                    if (runtime.busy) ...[
                      const SizedBox(height: AppSpace.sm),
                      const LinearProgressIndicator(),
                    ],
                    const SizedBox(height: AppSpace.lg),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      child: OnlineRouteMap(
                        scene: runtime.selectedMapScene,
                        height: 220,
                      ),
                    ),
                    const SizedBox(height: AppSpace.lg),
                    if (timeline.isEmpty)
                      _EmptyTimeline(
                        onAdd: () {
                          runtime.beginNewStep();
                          Navigator.pushNamed(context, AppRoutes.stepEditor);
                        },
                      )
                    else
                      for (var index = 0; index < timeline.length; index++) ...[
                        if (index == 0 ||
                            timeline[index].step.localDate !=
                                timeline[index - 1].step.localDate) ...[
                          Padding(
                            padding: const EdgeInsets.only(bottom: AppSpace.sm),
                            child: StampDate(
                              text: _readableDate(
                                  timeline[index].step.localDate),
                              diameter: 72,
                            ),
                          ),
                        ],
                        _RuntimeTimelineItem(
                          item: timeline[index],
                          onOpen: () {
                            runtime.selectedStepId = timeline[index].step.id;
                            Navigator.pushNamed(context, AppRoutes.stepEditor);
                          },
                        ),
                        const SizedBox(height: AppSpace.md),
                      ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: detail.trip.phase == 'finished'
          ? Material(
              color: AppColors.canvas,
              elevation: 0,
              child: SafeArea(
                top: false,
                minimum: const EdgeInsets.all(AppSpace.md),
                child: JournalButton(
                  label: '添加足迹',
                  icon: const Icon(Icons.add_rounded),
                  onPressed: () {
                    runtime.beginNewStep();
                    Navigator.pushNamed(context, AppRoutes.stepEditor);
                  },
                ),
              ),
            )
          : Material(
              color: Theme.of(context).colorScheme.surface,
              elevation: 0,
              child: RecordingBar(
                active: recording && hasFirstFix &&
                    runtime.locationWarning == null,
                statusText: recording
                    ? (runtime.locationWarning ??
                        (hasFirstFix ? '正在记录位置' : '等待首个定位点'))
                    : (paused
                        ? '记录已暂停'
                        : (session?.state == 'blocked'
                            ? '定位已中断，请重试'
                            : '尚未开始位置记录')),
                actionIcon:
                    recording ? Icons.pause_rounded : Icons.play_arrow_rounded,
                actionTooltip: recording
                    ? '暂停记录'
                    : (session?.state == 'blocked' ? '重试记录' : '继续记录'),
                onPause: runtime.busy
                    ? null
                    : () async {
                        try {
                          await runtime.toggleRecording();
                        } catch (_) {
                          if (context.mounted) {
                            AppSnack.show(
                              context,
                              runtime.lastError ?? '记录状态更新失败',
                            );
                          }
                        }
                      },
                onAdd: () {
                  runtime.beginNewStep();
                  Navigator.pushNamed(context, AppRoutes.stepEditor);
                },
              ),
            ),
    );
  }

  Future<void> _handleMenu(BuildContext context, String value) async {
    final runtime = AppScope.of(context);
    try {
      if (value == 'photos') {
        final count = await runtime.scanPhotos();
        if (context.mounted) AppSnack.show(context, '已索引 $count 张本次旅行照片');
      } else if (value == 'finish') {
        await runtime.finishSelectedTrip();
        if (context.mounted) AppSnack.show(context, '旅行已结束，内容仍可继续编辑');
      } else if (value == 'export-gpx' || value == 'export-story') {
        final path = value == 'export-gpx'
            ? await runtime.exportSelectedGpx()
            : await runtime.exportSelectedStory();
        if (!context.mounted) return;
        await SharePlus.instance.share(ShareParams(files: [XFile(path)]));
      }
    } catch (_) {
      if (context.mounted) {
        AppSnack.show(context, runtime.lastError ?? '操作失败');
      }
    }
  }

  String _tripSubtitle(int? startedAt) {
    if (startedAt == null) return '尚未记录时间';
    final date = DateTime.fromMillisecondsSinceEpoch(startedAt).toLocal();
    return '${date.year}年${date.month}月${date.day}日开始';
  }
}

class _EmptyTimeline extends StatelessWidget {
  final VoidCallback onAdd;
  const _EmptyTimeline({required this.onAdd});

  @override
  Widget build(BuildContext context) => JournalCard(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.lg),
          child: Column(
            children: [
              const Icon(
                Icons.auto_stories_outlined,
                size: 44,
                color: AppColors.primary,
              ),
              const SizedBox(height: AppSpace.sm),
              const Text(
                '还没有足迹',
                style: TextStyle(
                  fontFamily: 'JournalSerif',
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: AppSpace.xs),
              const Text(
                '添加此刻的地点和故事。',
                style: TextStyle(color: AppColors.muted),
              ),
              const SizedBox(height: AppSpace.md),
              JournalButton(
                label: '添加足迹',
                onPressed: onAdd,
                expanded: false,
              ),
            ],
          ),
        ),
      );
}

class _RuntimeTimelineItem extends StatelessWidget {
  final TimelineItem item;
  final VoidCallback onOpen;
  const _RuntimeTimelineItem({required this.item, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final step = item.step;
    final time = step.startUtc == null
        ? '待定'
        : _time(DateTime.fromMillisecondsSinceEpoch(step.startUtc!).toLocal());
    final imageId = item.coverMediaId;
    // B02:缩略图缺失时经 MediaThumbnail 降级重建,不再直接读盘判空。
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 52,
          child: Text(
            time,
            style: const TextStyle(
              fontSize: 14,
              color: AppColors.muted,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 5),
          child: Column(
            children: [
              Container(
                width: 11,
                height: 11,
                decoration: BoxDecoration(
                  color: step.status == 'confirmed'
                      ? AppColors.primary
                      : AppColors.gold,
                  shape: BoxShape.circle,
                ),
              ),
              Container(
                width: 1,
                height: 72,
                color: AppColors.border,
              ),
            ],
          ),
        ),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Semantics(
            button: true,
            label: '打开足迹：${step.title?.isNotEmpty == true ? step.title! : time}',
            child: JournalCard(
              onTap: onOpen,
              padding: const EdgeInsets.all(AppSpace.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (imageId != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpace.sm),
                      child: PolaroidPhoto(
                        seed: step.id.hashCode,
                        width: 140,
                        showTape: true,
                        image: MediaThumbnail(
                          mediaId: imageId,
                          cacheWidth: 600,
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          step.title?.isNotEmpty == true
                              ? step.title!
                              : '未命名足迹',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: 'JournalSerif',
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      const Icon(
                        Icons.arrow_outward_rounded,
                        size: 19,
                        color: AppColors.muted,
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpace.xs),
                  Text(
                    step.body?.isNotEmpty == true
                        ? step.body!
                        : (step.placeNameSnapshot ?? step.localDate),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      color: AppColors.muted,
                      height: 1.4,
                    ),
                  ),
                  if (item.mediaCount > 1) ...[
                    const SizedBox(height: AppSpace.xs),
                    Text(
                      '${item.mediaCount} 张照片',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.muted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  static String _time(DateTime value) =>
      '${value.hour.toString().padLeft(2, '0')}:'
      '${value.minute.toString().padLeft(2, '0')}';
}

String _readableDate(String localDate) {
  final value = DateTime.tryParse(localDate);
  if (value == null) return localDate;
  return '${value.month}月${value.day}日';
}

class _DateSelector extends StatelessWidget {
  const _DateSelector();

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: '前一天',
          onPressed: () {},
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        Column(
          children: [
            Text('9月22日', style: Theme.of(context).textTheme.titleLarge),
            Text(
              '第 2 天',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
        IconButton(
          tooltip: '后一天',
          onPressed: () {},
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }
}

class _ConfirmedTimelineItem extends StatelessWidget {
  final VoidCallback onOpen;
  const _ConfirmedTimelineItem({required this.onOpen});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(width: 54, child: Text('09:40')),
        const Padding(
          padding: EdgeInsets.only(top: 5),
          child: Icon(Icons.circle, color: AppColors.green, size: 14),
        ),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Semantics(
            button: true,
            label: '打开已确认足迹',
            child: Card(
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onOpen,
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '西湖',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                        const StatusPill(
                          '已确认',
                          tone: StatusTone.success,
                          icon: Icons.check_rounded,
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.sm),
                    const Row(
                      children: [
                        Expanded(
                          child: ScenicPhoto(
                            mood: ScenicMood.westLake,
                            height: 112,
                          ),
                        ),
                        SizedBox(width: AppSpace.xs),
                        Expanded(
                          child: ScenicPhoto(
                            mood: ScenicMood.willow,
                            height: 112,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.sm),
                    const Text('沿着湖边走，风里都是桂花香。'),
                  ],
                ),
              ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MoveRow extends StatelessWidget {
  const _MoveRow();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(72, AppSpace.sm, 0, AppSpace.sm),
      child: Row(
        children: [
          Icon(
            Icons.directions_walk_rounded,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpace.xs),
          const Text('步行 · 2.6 km'),
        ],
      ),
    );
  }
}

class _SuggestionTimelineItem extends StatelessWidget {
  final VoidCallback onReview;
  const _SuggestionTimelineItem({required this.onReview});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(width: 54, child: Text('12:10')),
        const Padding(
          padding: EdgeInsets.only(top: 5),
          child: Icon(Icons.circle, color: AppColors.amber, size: 14),
        ),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Container(
            padding: const EdgeInsets.all(AppSpace.md),
            decoration: BoxDecoration(
              color: Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF322914)
                  : AppColors.amberSoft.withValues(alpha: .58),
              border: Border.all(color: AppColors.amber, width: 1.3),
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '发现一处停留',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    const StatusPill('待确认', tone: StatusTone.pending),
                  ],
                ),
                const SizedBox(height: AppSpace.xs),
                const Text('北山街'),
                const Text('停留 35 分钟'),
                const SizedBox(height: AppSpace.sm),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: onReview,
                    child: const Text('查看并确认'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
