import 'package:flutter/material.dart';
import 'package:td_m1_recording/td_m1_recording.dart';

import '../app.dart';
import '../runtime/app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/ui_components.dart';
import '../widgets/media_thumbnail.dart';
import '../widgets/journal/journal.dart';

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
                          icon: Icon(Icons.settings_outlined, size: 28),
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
                        Expanded(child: SectionLabel('过往旅行')),
                        TextButton.icon(
                          onPressed: () => AppSnack.show(context, '已显示全部过往旅行'),
                          iconAlignment: IconAlignment.end,
                          icon: Icon(Icons.chevron_right_rounded, size: 20),
                          label: Text('全部'),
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
                child: Text('开始记录'),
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

  /// 各旅行的足迹/照片计数（设计稿统计行"X天 · X足迹 · X照片"用）。
  /// 一次 GROUP BY 查全量，不逐旅行查询。
  Map<String, int> _stepCounts = const {};
  Map<String, int> _photoCounts = const {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final db = AppScope.of(context).database.db;
    _stepCounts = {
      for (final row in db.select(
          'SELECT trip_id AS t, COUNT(*) AS c FROM step GROUP BY trip_id'))
        (row['t'] as String): (row['c'] as int),
    };
    _photoCounts = {
      for (final row in db.select(
          'SELECT trip_id AS t, COUNT(*) AS c FROM media_asset GROUP BY trip_id'))
        (row['t'] as String): (row['c'] as int),
    };
  }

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
                    // 手账风顶部：衬线大标题"旅行手账"居中，右上陶土红圆形新建按钮。
                    // 设置入口保留在新建按钮左侧（B稿"右上角只保留设置"已由手账稿的新建按钮取代，
                    // 设置仍需可达，故并排放置）。
                    Stack(
                      alignment: Alignment.center,
                      children: [
                        Text(
                          '旅行手账',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: 'JournalSerif',
                            fontSize: 34,
                            fontWeight: FontWeight.w700,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            IconButton(
                              tooltip: '设置与数据',
                              onPressed: () => Navigator.pushNamed(
                                  context, AppRoutes.settings),
                              icon: Icon(Icons.settings_outlined, size: 26),
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                            const SizedBox(width: AppSpace.xs),
                            Material(
                              color:
                                  Theme.of(context).colorScheme.primary,
                              shape: const CircleBorder(),
                              child: InkWell(
                                customBorder: const CircleBorder(),
                                onTap: widget.busy ? null : widget.onCreate,
                                child: const SizedBox(
                                  width: 48,
                                  height: 48,
                                  child: Icon(
                                    Icons.add_rounded,
                                    color: Colors.white,
                                    size: 28,
                                  ),
                                ),
                              ),
                            ),
                          ],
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
                            stepCount: _stepCounts[trip.id] ?? 0,
                            photoCount: _photoCounts[trip.id] ?? 0,
                            onOpen: () => widget.onOpen(trip.id),
                          ),
                          // 设计稿：卡片之间用手绘波浪线分隔。
                          const WavyDivider(
                            margin: EdgeInsets.symmetric(
                                vertical: AppSpace.md),
                          ),
                        ],
                      ],
                      if (history.isNotEmpty) ...[
                        const SizedBox(height: AppSpace.lg),
                        Row(
                          children: [
                            Expanded(child: SectionLabel('过往旅行')),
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
                                  icon: Icon(Icons.chevron_right_rounded,
                                      size: 20),
                                  label: Text('全部'),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpace.sm),
                        for (final trip
                            in _showAllHistory ? history : history.take(2)) ...[
                          _HistoryLiveCard(
                            trip: trip,
                            stepCount: _stepCounts[trip.id] ?? 0,
                            photoCount: _photoCounts[trip.id] ?? 0,
                            onOpen: () => widget.onOpen(trip.id),
                          ),
                          const WavyDivider(
                            margin: EdgeInsets.symmetric(
                                vertical: AppSpace.sm),
                          ),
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
            Text('还没有旅行'),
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
        color: Theme.of(context).scaffoldBackgroundColor,
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(
            AppSpace.lg,
            AppSpace.sm,
            AppSpace.lg,
            AppSpace.md,
          ),
          child: JournalButton(
            label: '新建旅行',
            icon: Icon(Icons.add_rounded),
            onPressed: onCreate,
          ),
        ),
      );
}

class _LiveTripCard extends StatelessWidget {
  final TripSummary trip;
  final bool hasFirstFix;
  final String? locationWarning;
  final int stepCount;
  final int photoCount;
  final VoidCallback onOpen;
  const _LiveTripCard({
    required this.trip,
    required this.hasFirstFix,
    required this.locationWarning,
    required this.stepCount,
    required this.photoCount,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final state = trip.recordingState;
    final (status, tone, icon) = switch (state) {
      'recording' when locationWarning != null => (
          locationWarning!,
          StatusTone.error,
          Icons.error_outline
        ),
      'recording' when !hasFirstFix => (
          '等待首个定位点',
          StatusTone.pending,
          Icons.location_searching
        ),
      'recording' => ('正在记录位置', StatusTone.success, Icons.circle),
      'paused' => ('记录已暂停', StatusTone.pending, Icons.pause_circle_outline),
      'blocked' => ('定位已中断，请重试', StatusTone.error, Icons.error_outline),
      _ => ('尚未开始位置记录', StatusTone.neutral, Icons.location_off_outlined),
    };
    return Semantics(
      button: true,
      label: '打开旅行：${trip.title}',
      child: JournalCard(
        onTap: onOpen,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 拍立得封面
                PolaroidPhoto(
                  seed: trip.id.hashCode,
                  width: 110,
                  showTape: true,
                  image: _TripCoverImage(
                    coverMediaId: trip.coverMediaId,
                  ),
                ),
                const SizedBox(width: AppSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              trip.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: 'JournalSerif',
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                            ),
                          ),
                          // 设计稿：卡片右上圆形日期印章。
                          StampDate(
                            text: _sealDate(trip),
                            diameter: 56,
                            seed: trip.id.hashCode,
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpace.xs),
                      // 设计稿统计行：X天 · X足迹 · X照片。
                      _TripStatsRow(
                        days: _tripDays(trip),
                        steps: stepCount,
                        photos: photoCount,
                      ),
                      const SizedBox(height: AppSpace.sm),
                      StatusPill(status, tone: tone, icon: icon),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 设计稿统计行："🗓 2天 · 8足迹 · 📷 24照片"。
class _TripStatsRow extends StatelessWidget {
  final int days;
  final int steps;
  final int photos;
  const _TripStatsRow({
    required this.days,
    required this.steps,
    required this.photos,
  });

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 13,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final iconColor = Theme.of(context).colorScheme.primary;
    Widget item(IconData icon, String text) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: iconColor),
            const SizedBox(width: 4),
            Text(text, style: style, softWrap: false),
          ],
        );
    // 单行不折行：空间不足时整体等比缩小，保证设计稿"X天 · X足迹 · X照片"一行。
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          item(Icons.calendar_month_outlined, '$days天'),
          const SizedBox(width: AppSpace.sm),
          Text('·', style: style),
          const SizedBox(width: AppSpace.sm),
          item(Icons.route_rounded, '$steps足迹'),
          const SizedBox(width: AppSpace.sm),
          Text('·', style: style),
          const SizedBox(width: AppSpace.sm),
          item(Icons.photo_camera_outlined, '$photos照片'),
        ],
      ),
    );
  }
}

/// 印章日期文字："10月2日"。
String _sealDate(TripSummary trip) {
  final start = trip.actualStartUtc ?? trip.plannedStartUtc;
  if (start == null) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(start).toLocal();
  return '${d.month}月${d.day}日';
}

/// 旅行天数（起止日期差+1，不足1天按1天）。
int _tripDays(TripSummary trip) {
  final start = trip.actualStartUtc ?? trip.plannedStartUtc;
  if (start == null) return 1;
  final s = DateTime.fromMillisecondsSinceEpoch(start);
  final end = trip.actualEndUtc ?? trip.plannedEndUtc;
  final e = end == null
      ? DateTime.now()
      : DateTime.fromMillisecondsSinceEpoch(end);
  final days = e.difference(s).inDays + 1;
  return days < 1 ? 1 : days;
}

class _TripCoverImage extends StatelessWidget {
  final String? coverMediaId;
  const _TripCoverImage({required this.coverMediaId});

  @override
  Widget build(BuildContext context) {
    final id = coverMediaId;
    if (id == null) {
      return const ScenicPhoto(
        mood: ScenicMood.willow,
        borderRadius: BorderRadius.zero,
      );
    }
    return MediaThumbnail(
      mediaId: id,
      cacheWidth: 400,
      placeholder: const ScenicPhoto(
        mood: ScenicMood.willow,
        borderRadius: BorderRadius.zero,
      ),
      errorPlaceholder: const ScenicPhoto(
        mood: ScenicMood.willow,
        borderRadius: BorderRadius.zero,
      ),
    );
  }
}

class _HistoryLiveCard extends StatelessWidget {
  final TripSummary trip;
  final int stepCount;
  final int photoCount;
  final VoidCallback onOpen;
  const _HistoryLiveCard({
    required this.trip,
    required this.stepCount,
    required this.photoCount,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: '打开旅行：${trip.title}',
        child: JournalCard(
          onTap: onOpen,
          padding: const EdgeInsets.all(AppSpace.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PolaroidPhoto(
                seed: trip.id.hashCode,
                width: 84,
                showTape: false,
                image: _TripCoverImage(coverMediaId: trip.coverMediaId),
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            trip.title,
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
                        // 设计稿：卡片右上圆形日期印章。
                        StampDate(
                          text: _sealDate(trip),
                          diameter: 48,
                          seed: trip.id.hashCode,
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.xxs),
                    _TripStatsRow(
                      days: _tripDays(trip),
                      steps: stepCount,
                      photos: photoCount,
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      );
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
                        icon: Icon(Icons.chevron_right_rounded, size: 18),
                        label: Text('查看旅行'),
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
                    Icon(Icons.chevron_right_rounded, size: 20),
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
