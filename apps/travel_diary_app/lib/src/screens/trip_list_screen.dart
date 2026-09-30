import 'package:flutter/material.dart';
import 'package:td_m1_recording/td_m1_recording.dart';

import '../app.dart';
import '../runtime/app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/ui_components.dart';
import '../widgets/media_thumbnail.dart';

class TripListScreen extends StatelessWidget {
  const TripListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final runtime = AppScope.maybeOf(context);
    if (runtime != null) {
      return _RuntimeTripList(
        trips: runtime.trips,
        busy: runtime.busy,
        onCreate: () => _showCreateSheet(context),
        onOpen: (tripId) async {
          await runtime.selectTrip(tripId);
          if (context.mounted) {
            Navigator.pushNamed(context, AppRoutes.tripDetail);
          }
        },
      );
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
                  bottom: AppSpace.xxl * 3,
                ),
                sliver: SliverList.list(
                  children: [
                    ScreenHeader(
                      title: '旅行',
                      subtitle: '把走过的地方，慢慢写成故事。',
                      showBack: false,
                      actions: [
                        IconButton(
                          tooltip: '设置',
                          onPressed: () =>
                              AppSnack.show(context, '设置页将在下一批界面中接入'),
                          icon: const Icon(Icons.settings_outlined, size: 28),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.xxl),
                    const SectionLabel('正在进行'),
                    const SizedBox(height: AppSpace.sm),
                    _ActiveTripCard(
                      onOpen: () =>
                          Navigator.pushNamed(context, AppRoutes.tripDetail),
                    ),
                    const SizedBox(height: AppSpace.xxl),
                    Row(
                      children: [
                        const Expanded(child: SectionLabel('过往旅行')),
                        TextButton.icon(
                          onPressed: () => AppSnack.show(context, '已显示全部过往旅行'),
                          iconAlignment: IconAlignment.end,
                          icon:
                              const Icon(Icons.chevron_right_rounded, size: 20),
                          label: const Text('全部'),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.sm),
                    const _HistoryTripCard(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: _CreateTripBar(
        onCreate: () => _showCreateSheet(context),
      ),
    );
  }

  void _showCreateSheet(BuildContext context) {
    var titleInput = '';
    final runtime = AppScope.maybeOf(context);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            AppSpace.lg,
            AppSpace.sm,
            AppSpace.lg,
            MediaQuery.viewInsetsOf(sheetContext).bottom + AppSpace.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('开始一次旅行',
                  style: Theme.of(sheetContext).textTheme.headlineSmall),
              const SizedBox(height: AppSpace.md),
              TextField(
                onChanged: (value) => titleInput = value,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: '旅行名称',
                  hintText: '例如：杭州慢游',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: AppSpace.md),
              FilledButton(
                onPressed: () async {
                  final title = titleInput.trim();
                  if (title.isEmpty) {
                    AppSnack.show(sheetContext, '请输入旅行名称');
                    return;
                  }
                  if (runtime == null) {
                    Navigator.pop(sheetContext);
                    if (context.mounted) AppSnack.show(context, '旅行已保存');
                    return;
                  }
                  try {
                    await runtime.createTrip(title);
                    if (!sheetContext.mounted) return;
                    Navigator.pop(sheetContext);
                    if (!context.mounted) return;
                    Navigator.pushNamed(context, AppRoutes.tripDetail);
                    if (runtime.lastError != null) {
                      AppSnack.show(context, '旅行已创建；${runtime.lastError}');
                    }
                  } catch (_) {
                    if (sheetContext.mounted) {
                      AppSnack.show(sheetContext, runtime.lastError ?? '创建失败');
                    }
                  }
                },
                child: const Text('开始记录'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RuntimeTripList extends StatefulWidget {
  final List<TripSummary> trips;
  final bool busy;
  final VoidCallback onCreate;
  final ValueChanged<String> onOpen;

  const _RuntimeTripList({
    required this.trips,
    required this.busy,
    required this.onCreate,
    required this.onOpen,
  });

  @override
  State<_RuntimeTripList> createState() => _RuntimeTripListState();
}

class _RuntimeTripListState extends State<_RuntimeTripList> {
  bool _showAllHistory = false;

  @override
  Widget build(BuildContext context) {
    final runtime = AppScope.of(context);
    final active =
        widget.trips.where((trip) => trip.phase != 'finished').toList();
    final history =
        widget.trips.where((trip) => trip.phase == 'finished').toList();
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: PageFrame(
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.only(
                  top: AppSpace.lg,
                  bottom: AppSpace.xxl * 3,
                ),
                sliver: SliverList.list(
                  children: [
                    ScreenHeader(
                      title: '旅行',
                      subtitle: '把走过的地方，慢慢写成故事。',
                      showBack: false,
                      actions: [
                        IconButton(
                          tooltip: '设置与数据',
                          onPressed: () =>
                              Navigator.pushNamed(context, AppRoutes.settings),
                          icon: const Icon(Icons.settings_outlined, size: 28),
                        ),
                      ],
                    ),
                    if (widget.busy) ...[
                      const SizedBox(height: AppSpace.sm),
                      const LinearProgressIndicator(),
                    ],
                    const SizedBox(height: AppSpace.xxl),
                    if (widget.trips.isEmpty)
                      const _EmptyTrips()
                    else ...[
                      if (active.isNotEmpty) ...[
                        const SectionLabel('正在进行'),
                        const SizedBox(height: AppSpace.sm),
                        for (final trip in active) ...[
                          _LiveTripCard(
                            trip: trip,
                            hasFirstFix: trip.recordingState == 'recording' &&
                                runtime.hasFirstFixForTrip(trip.id),
                            locationWarning: runtime.locationWarning,
                            onOpen: () => widget.onOpen(trip.id),
                          ),
                          const SizedBox(height: AppSpace.md),
                        ],
                      ],
                      if (history.isNotEmpty) ...[
                        const SizedBox(height: AppSpace.lg),
                        Row(
                          children: [
                            const Expanded(child: SectionLabel('过往旅行')),
                            if (history.length > 2 && !_showAllHistory)
                              Padding(
                                padding:
                                    const EdgeInsets.only(right: AppSpace.md),
                                child: TextButton.icon(
                                  onPressed: () =>
                                      setState(() => _showAllHistory = true),
                                  style: TextButton.styleFrom(
                                    padding: EdgeInsets.zero,
                                  ),
                                  iconAlignment: IconAlignment.end,
                                  icon: const Icon(Icons.chevron_right_rounded,
                                      size: 20),
                                  label: const Text('全部'),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpace.sm),
                        for (final trip
                            in _showAllHistory ? history : history.take(2)) ...[
                          _HistoryLiveCard(
                            trip: trip,
                            onOpen: () => widget.onOpen(trip.id),
                          ),
                          const SizedBox(height: AppSpace.sm),
                        ],
                      ],
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: _CreateTripBar(
        onCreate: widget.busy ? null : widget.onCreate,
      ),
    );
  }
}

class _EmptyTrips extends StatelessWidget {
  const _EmptyTrips();

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xxl),
        child: Column(
          children: [
            Icon(
              Icons.route_rounded,
              size: 54,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: AppSpace.md),
            Text('记住一段旅程', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: AppSpace.xs),
            const Text('位置、照片和故事只保存在你的设备上。'),
          ],
        ),
      ),
    );
  }
}

class _CreateTripBar extends StatelessWidget {
  final VoidCallback? onCreate;
  const _CreateTripBar({required this.onCreate});

  @override
  Widget build(BuildContext context) => Material(
        color: Theme.of(context).colorScheme.surface,
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(
            AppSpace.lg,
            AppSpace.sm,
            AppSpace.lg,
            AppSpace.md,
          ),
          child: FilledButton.icon(
            onPressed: onCreate,
            icon: const Icon(Icons.add_rounded),
            label: const Text('新建旅行'),
          ),
        ),
      );
}

class _LiveTripCard extends StatelessWidget {
  final TripSummary trip;
  final bool hasFirstFix;
  final String? locationWarning;
  final VoidCallback onOpen;
  const _LiveTripCard({
    required this.trip,
    required this.hasFirstFix,
    required this.locationWarning,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final state = trip.recordingState;
    final (status, tone, icon) = switch (state) {
      'recording' when locationWarning != null =>
        (locationWarning!, StatusTone.error, Icons.error_outline),
      'recording' when !hasFirstFix =>
        ('等待首个定位点', StatusTone.pending, Icons.location_searching),
      'recording' => ('正在记录位置', StatusTone.success, Icons.circle),
      'paused' => ('记录已暂停', StatusTone.pending, Icons.pause_circle_outline),
      'blocked' => ('定位已中断，请重试', StatusTone.error, Icons.error_outline),
      _ => ('尚未开始位置记录', StatusTone.neutral, Icons.location_off_outlined),
    };
    return Semantics(
      button: true,
      label: '打开旅行：${trip.title}',
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _TripCover(
              coverMediaId: trip.coverMediaId,
              height: responsivePhotoHeight(context, 230),
              overlay: Align(
                alignment: Alignment.topLeft,
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.md),
                  child: StatusPill(status, tone: tone, icon: icon),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(AppSpace.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              trip.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .headlineSmall
                                  ?.copyWith(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                            const SizedBox(height: AppSpace.xs),
                            Text(
                              _tripDates(trip),
                              maxLines: 2,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: AppSpace.xs),
                      TextButton.icon(
                        onPressed: onOpen,
                        style: TextButton.styleFrom(
                          backgroundColor:
                              Theme.of(context).colorScheme.primaryContainer,
                          foregroundColor:
                              Theme.of(context).colorScheme.onPrimaryContainer,
                          shape: const StadiumBorder(),
                          padding: const EdgeInsets.symmetric(
                              horizontal: AppSpace.md),
                        ),
                        iconAlignment: IconAlignment.end,
                        icon: const Icon(Icons.chevron_right_rounded, size: 18),
                        label: const Text('查看旅行'),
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
    );
  }
}

class _HistoryLiveCard extends StatelessWidget {
  final TripSummary trip;
  final VoidCallback onOpen;
  const _HistoryLiveCard({required this.trip, required this.onOpen});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: '打开旅行：${trip.title}',
        child: Card(
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onOpen,
          child: Row(
            children: [
              SizedBox(
                width: 110,
                child: _TripCover(
                  coverMediaId: trip.coverMediaId,
                  height: 104,
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              trip.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: AppSpace.xxs),
                            Text(
                              _tripDates(trip),
                              maxLines: 2,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded, size: 20),
                    ],
                  ),
                ),
              ),
            ],
            ),
          ),
        ),
      );
}

class _TripCover extends StatelessWidget {
  final String? coverMediaId;
  final double height;
  final Widget? overlay;

  const _TripCover({
    required this.coverMediaId,
    required this.height,
    this.overlay,
  });

  @override
  Widget build(BuildContext context) {
    final id = coverMediaId;
    // B02:无封面时显示风景占位；有封面时经 MediaThumbnail 降级重建，
    // 缩略图缓存被清也不再直接回退到占位图。
    if (id == null) {
      return ScenicPhoto(
        mood: ScenicMood.willow,
        height: height,
        borderRadius: BorderRadius.zero,
        overlay: overlay,
      );
    }
    return SizedBox(
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          MediaThumbnail(
            mediaId: id,
            cacheWidth: 600,
            placeholder: ScenicPhoto(
              mood: ScenicMood.willow,
              height: height,
              borderRadius: BorderRadius.zero,
              overlay: overlay,
            ),
            errorPlaceholder: ScenicPhoto(
              mood: ScenicMood.willow,
              height: height,
              borderRadius: BorderRadius.zero,
              overlay: overlay,
            ),
          ),
          if (overlay != null) overlay!,
        ],
      ),
    );
  }
}

class _ActiveTripCard extends StatelessWidget {
  final VoidCallback onOpen;
  const _ActiveTripCard({required this.onOpen});

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const ScenicPhoto(
              mood: ScenicMood.willow,
              height: 236,
              borderRadius: BorderRadius.zero,
              overlay: Align(
                alignment: Alignment.topLeft,
                child: Padding(
                  padding: EdgeInsets.all(AppSpace.md),
                  child: StatusPill(
                    '正在记录位置',
                    tone: StatusTone.success,
                    icon: Icons.circle,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(AppSpace.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '杭州慢游',
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontSize: 22,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const SizedBox(height: AppSpace.xs),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '9月21日—9月23日',
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                      ),
                      TextButton.icon(
                        onPressed: onOpen,
                        style: TextButton.styleFrom(
                          backgroundColor:
                              Theme.of(context).colorScheme.primaryContainer,
                          foregroundColor:
                              Theme.of(context).colorScheme.onPrimaryContainer,
                          shape: const StadiumBorder(),
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpace.md,
                          ),
                        ),
                        iconAlignment: IconAlignment.end,
                        icon: const Icon(Icons.chevron_right_rounded, size: 18),
                        label: const Text('查看旅行'),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpace.xs),
                  Text(
                    '西湖 · 灵隐 · 北山街',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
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

class _HistoryTripCard extends StatelessWidget {
  const _HistoryTripCard();

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => AppSnack.show(context, '打开历史旅行：大理的风'),
        child: Row(
          children: [
            const SizedBox(
              width: 142,
              child: ScenicPhoto(
                mood: ScenicMood.dali,
                height: 116,
                borderRadius: BorderRadius.zero,
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.md),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('大理的风',
                              style: Theme.of(context).textTheme.titleLarge),
                          const SizedBox(height: AppSpace.xs),
                          Text(
                            '8月14日—8月18日 · 12 个足迹',
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded, size: 20),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _tripDates(TripSummary trip) {
  final start = trip.actualStartUtc ?? trip.plannedStartUtc;
  if (start == null) return '尚未记录日期';
  final first = DateTime.fromMillisecondsSinceEpoch(start).toLocal();
  final end = trip.actualEndUtc ?? trip.plannedEndUtc;
  if (end == null) return '${first.year}年${first.month}月${first.day}日开始';
  final last = DateTime.fromMillisecondsSinceEpoch(end).toLocal();
  if (first.year == last.year &&
      first.month == last.month &&
      first.day == last.day) {
    return '${first.year}年${first.month}月${first.day}日';
  }
  final endLabel = first.year == last.year
      ? '${last.month}月${last.day}日'
      : '${last.year}年${last.month}月${last.day}日';
  return '${first.year}年${first.month}月${first.day}日—$endLabel';
}
