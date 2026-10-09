import 'photo_viewer_screen.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:td_m1_recording/td_m1_recording.dart';
import 'package:td_m4_journal/td_m4_journal.dart';
import 'package:td_m5_map/td_m5_map.dart';

import '../app.dart';
import '../runtime/app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/ui_components.dart';
import '../widgets/online_route_map.dart';
import '../widgets/media_thumbnail.dart';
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
                          child: Text('整理 3'),
                        ),
                        IconButton(
                          tooltip: '更多',
                          onPressed: () => AppSnack.show(context, '旅行操作菜单'),
                          icon: Icon(Icons.more_horiz_rounded),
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
                    // 静态演示同样走左侧纵轴:日期印章压轴,卡片在右,与运行时一致。
                    Stack(
                      children: [
                        const Positioned.fill(
                          child: CustomPaint(painter: _TimelineRailPainter()),
                        ),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(
                              width: 84,
                              child: Center(
                                child: StampDate(text: '9月22日', diameter: 60),
                              ),
                            ),
                            Expanded(
                              child: Column(
                                children: [
                                  _ConfirmedTimelineItem(
                                    onOpen: () => Navigator.pushNamed(
                                        context, AppRoutes.stepEditor),
                                  ),
                                  const _MoveRow(),
                                  _SuggestionTimelineItem(
                                    onReview: () => Navigator.pushNamed(
                                        context, AppRoutes.review),
                                  ),
                                ],
                              ),
                            ),
                          ],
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
                    // 设计稿：地图卡右上贴和纸胶带，下方路线统计行。
                    _MapCardWithStats(
                      trip: detail.trip,
                      scene: runtime.selectedMapScene,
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
                      _JournalTimeline(
                        timeline: timeline,
                        onOpenItem: (item) {
                          runtime.selectedStepId = item.step.id;
                          Navigator.pushNamed(context, AppRoutes.stepEditor);
                        },
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: detail.trip.phase == 'finished'
          ? Material(
              color: Theme.of(context).scaffoldBackgroundColor,
              elevation: 0,
              child: SafeArea(
                top: false,
                minimum: const EdgeInsets.all(AppSpace.md),
                child: JournalButton(
                  label: '添加足迹',
                  icon: Icon(Icons.add_rounded),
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
                active:
                    recording && hasFirstFix && runtime.locationWarning == null,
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

/// 设计稿地图卡：圆角地图右上贴和纸胶带，下方路线统计行
/// "行程路线 · 约12.5km · 2天"。
class _MapCardWithStats extends StatelessWidget {
  final Trip trip;
  final MapScene scene;
  const _MapCardWithStats({required this.trip, required this.scene});

  @override
  Widget build(BuildContext context) {
    double meters = 0;
    for (final route in scene.routes) {
      meters += route.distanceMeters;
    }
    final distance = meters < 1000
        ? '约${meters.round()}m'
        : '约${(meters / 1000).toStringAsFixed(1)}km';
    final days = _tripDays(trip);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Stack(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              child: OnlineRouteMap(scene: scene, height: 220),
            ),
            // 和纸胶带贴在地图卡右上角。
            const Positioned(
              top: 10,
              right: 14,
              child: WashiTape(dots: true),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.sm),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.route_rounded,
              size: 14,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 4),
            Text(
              '行程路线 · $distance · $days天',
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 旅行天数（起止日期差+1，不足1天按1天）。
int _tripDays(Trip trip) {
  final start = trip.actualStartUtc ?? trip.plannedStartUtc;
  if (start == null) return 1;
  final s = DateTime.fromMillisecondsSinceEpoch(start);
  final end = trip.actualEndUtc ?? trip.plannedEndUtc;
  final e =
      end == null ? DateTime.now() : DateTime.fromMillisecondsSinceEpoch(end);
  final days = e.difference(s).inDays + 1;
  return days < 1 ? 1 : days;
}

/// 手账时间线:左侧陶土金虚线纵轴,日期印章压在纵轴上,右侧足迹卡片。
/// 与组件指引 5.2 一致:StampDate 属于纵轴,而不是卡片上方的居中标题。
class _JournalTimeline extends StatelessWidget {
  static const double railWidth = 84;

  final List<TimelineItem> timeline;
  final ValueChanged<TimelineItem> onOpenItem;

  const _JournalTimeline({required this.timeline, required this.onOpenItem});

  @override
  Widget build(BuildContext context) {
    // timeline 已按 localDate 排序,保持插入顺序即为日期分组。
    final dates = <String>[];
    final groups = <String, List<TimelineItem>>{};
    for (final item in timeline) {
      final date = item.step.localDate;
      if (!groups.containsKey(date)) {
        groups[date] = [];
        dates.add(date);
      }
      groups[date]!.add(item);
    }
    return Stack(
      children: [
        const Positioned.fill(
          child: CustomPaint(painter: _TimelineRailPainter()),
        ),
        Column(
          children: [
            for (final date in dates) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: railWidth,
                    child: Center(
                      child: StampDate(
                        text: _readableDate(date),
                        diameter: 60,
                        seed: date.hashCode,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        for (final item in groups[date]!)
                          Padding(
                            padding: const EdgeInsets.only(bottom: AppSpace.md),
                            child: _RuntimeTimelineItem(
                              item: item,
                              onOpen: () => onOpenItem(item),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.sm),
            ],
          ],
        ),
      ],
    );
  }
}

/// 左侧纵轴:陶土金色虚线,印章中心线 x = 42。
class _TimelineRailPainter extends CustomPainter {
  static const double railCenterX = _JournalTimeline.railWidth / 2;

  const _TimelineRailPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.gold.withValues(alpha: .8)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    const dash = 5.0;
    const gap = 6.0;
    // 从首个印章中心开始,避免顶部露出一截孤线。
    var y = 30.0;
    final endY = size.height - 4;
    while (y < endY) {
      canvas.drawLine(
        Offset(railCenterX, y),
        Offset(railCenterX, math.min(y + dash, endY)),
        paint,
      );
      y += dash + gap;
    }
    // 末端顿笔点。
    canvas.drawCircle(
      Offset(railCenterX, endY),
      3,
      Paint()..color = AppColors.gold.withValues(alpha: .8),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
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
              Icon(
                Icons.auto_stories_outlined,
                size: 44,
                color: AppColors.primary,
              ),
              const SizedBox(height: AppSpace.sm),
              Text(
                '还没有足迹',
                style: TextStyle(
                  fontFamily: 'JournalSerif',
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: AppSpace.xs),
              Text(
                '添加此刻的地点和故事。',
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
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

/// 设计稿地点小标签："📍 嵊州·老街"式胶囊。
class _PlaceChip extends StatelessWidget {
  final String place;
  const _PlaceChip({required this.place});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.primarySoft,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.location_on_rounded,
            size: 14,
            color: AppColors.primary,
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              place,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: AppColors.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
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
    // 时间线纵轴已由 _JournalTimeline 绘制,条目不再自带圆点竖线;
    // 时间收进卡片底部元信息行,状态用小圆点保留。
    final confirmed = step.status == 'confirmed';
    final title = step.title?.isNotEmpty == true ? step.title! : '未命名足迹';
    final body = step.body?.isNotEmpty == true
        ? step.body!
        : (step.placeNameSnapshot ?? step.localDate);
    final place = step.placeNameSnapshot;
    return Semantics(
      button: true,
      label: '打开足迹：$title',
      child: JournalCard(
        onTap: onOpen,
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 设计稿：地点显示为"📍 嵊州·老街"式小标签。
            if (place != null && place.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpace.sm),
                child: _PlaceChip(place: place),
              ),
            if (imageId != null)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpace.sm),
                child: InkWell(
                  onTap: () => PhotoViewerScreen.open(
                      context,
                      AppScope.of(context)
                          .m4Module
                          .query
                          .getStep(step.id)
                          .media
                          .map((m) => m.mediaId)
                          .toList()),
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
              ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'JournalSerif',
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
                Icon(
                  Icons.arrow_outward_rounded,
                  size: 19,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
            Text(
              body,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                height: 1.4,
              ),
            ),
            const SizedBox(height: AppSpace.xs),
            Row(
              children: [
                Semantics(
                  label: confirmed ? '已确认' : '待整理',
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: confirmed ? AppColors.primary : AppColors.gold,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpace.xs),
                Text(
                  time,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                if (item.mediaCount > 1)
                  Text(
                    ' · ${item.mediaCount} 张照片',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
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
          icon: Icon(Icons.chevron_left_rounded),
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
          icon: Icon(Icons.chevron_right_rounded),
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
    // 静态演示也走左侧纵轴布局:时间轴与日期印章由外层统一绘制,这里只出卡片。
    return Semantics(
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
                Row(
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
                Text('沿着湖边走，风里都是桂花香。'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MoveRow extends StatelessWidget {
  const _MoveRow();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
      child: Row(
        children: [
          Icon(
            Icons.directions_walk_rounded,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpace.xs),
          Text('步行 · 2.6 km'),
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
    // 静态演示也走左侧纵轴布局:时间轴与日期印章由外层统一绘制,这里只出卡片。
    return Container(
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
          Text('北山街'),
          Text('停留 35 分钟'),
          const SizedBox(height: AppSpace.sm),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: onReview,
              child: Text('查看并确认'),
            ),
          ),
        ],
      ),
    );
  }
}
