import 'package:flutter/material.dart';
import 'package:td_m4_journal/td_m4_journal.dart';

import '../runtime/app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/media_thumbnail.dart';
import '../widgets/ui_components.dart';

enum _Filter { all, places, photos, route }

class RuntimeReviewScreen extends StatefulWidget {
  const RuntimeReviewScreen({super.key});

  @override
  State<RuntimeReviewScreen> createState() => _RuntimeReviewScreenState();
}

class _RuntimeReviewScreenState extends State<RuntimeReviewScreen> {
  _Filter _filter = _Filter.all;

  @override
  Widget build(BuildContext context) {
    final runtime = AppScope.of(context);
    final items = runtime.reviewItems;
    final filtered = items.where((item) => switch (_filter) {
          _Filter.all => true,
          _Filter.places => item.type == 'suggestion',
          _Filter.photos => item.type == 'media_match',
          _Filter.route => item.type == 'track_issue',
        });
    final trip = runtime.selectedTripDetail;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: PageFrame(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              0,
              AppSpace.lg,
              0,
              AppSpace.xxl,
            ),
            children: [
              ScreenHeader(
                title: '整理',
                subtitle: '${trip?.trip.title ?? '旅行'} · ${items.length} 项待处理',
              ),
              const SizedBox(height: AppSpace.lg),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _chip(_Filter.all, '全部 ${items.length}'),
                    const SizedBox(width: AppSpace.xs),
                    _chip(
                      _Filter.places,
                      '地点建议 ${items.where((i) => i.type == 'suggestion').length}',
                    ),
                    const SizedBox(width: AppSpace.xs),
                    _chip(
                      _Filter.photos,
                      '照片 ${items.where((i) => i.type == 'media_match').length}',
                    ),
                    const SizedBox(width: AppSpace.xs),
                    _chip(
                      _Filter.route,
                      '路线 ${items.where((i) => i.type == 'track_issue').length}',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpace.lg),
              if (filtered.isEmpty)
                const _EmptyReview()
              else
                for (final item in filtered) ...[
                  _ReviewCard(item: item),
                  const SizedBox(height: AppSpace.md),
                ],
              const SizedBox(height: AppSpace.lg),
              const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline_rounded, size: 20),
                  SizedBox(width: AppSpace.xs),
                  Expanded(child: Text('稍后整理也可以，不会影响继续记录或结束旅行。')),
                ],
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: trip?.trip.phase == 'finished'
          ? null
          : Material(
              color: Theme.of(context).colorScheme.surface,
              elevation: 8,
              child: RecordingBar(
                showAdd: false,
                active: trip?.openSession?.state == 'recording',
                statusText: trip?.openSession?.state == 'recording'
                    ? '正在记录位置'
                    : (trip?.openSession?.state == 'paused'
                        ? '记录已暂停'
                        : (trip?.openSession?.state == 'blocked'
                            ? '定位已中断，请重试'
                            : '尚未开始位置记录')),
                actionIcon: trip?.openSession?.state == 'recording'
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                actionTooltip: trip?.openSession?.state == 'recording'
                    ? '暂停记录'
                    : (trip?.openSession?.state == 'blocked' ? '重试记录' : '继续记录'),
                onPause: runtime.busy
                    ? null
                    : () async {
                        try {
                          await runtime.toggleRecording();
                        } catch (_) {
                          if (context.mounted) {
                            AppSnack.show(context, runtime.lastError ?? '操作失败');
                          }
                        }
                      },
              ),
            ),
    );
  }

  Widget _chip(_Filter value, String label) => ChoiceChip(
        label: Text(label),
        selected: _filter == value,
        onSelected: (_) => setState(() => _filter = value),
        showCheckmark: false,
      );
}

class _EmptyReview extends StatelessWidget {
  const _EmptyReview();

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xxl),
          child: Column(
            children: [
              const Icon(Icons.task_alt_rounded,
                  color: AppColors.green, size: 48),
              const SizedBox(height: AppSpace.sm),
              Text('都整理好了', style: Theme.of(context).textTheme.titleLarge),
              const Text('暂无整理建议'),
            ],
          ),
        ),
      );
}

/// "10月3日 15:56" 式时间。
String _mdHm(int utcMs) {
  final d = DateTime.fromMillisecondsSinceEpoch(utcMs).toLocal();
  final hm =
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  return '${d.month}月${d.day}日 $hm';
}

/// 时间区间："10月3日 15:56–16:40"；跨天则两端都带日期。
String _rangeLabel(int? startUtc, int? endUtc) {
  if (startUtc == null && endUtc == null) return '';
  if (startUtc == null) return _mdHm(endUtc!);
  if (endUtc == null) return '${_mdHm(startUtc)}开始';
  final s = DateTime.fromMillisecondsSinceEpoch(startUtc).toLocal();
  final e = DateTime.fromMillisecondsSinceEpoch(endUtc).toLocal();
  final sameDay = s.year == e.year && s.month == e.month && s.day == e.day;
  final endHm =
      '${e.hour.toString().padLeft(2, '0')}:${e.minute.toString().padLeft(2, '0')}';
  return sameDay
      ? '${_mdHm(startUtc)}–$endHm'
      : '${_mdHm(startUtc)}–${_mdHm(endUtc)}';
}

/// 停留上下文："10月3日 15:56–16:40 · 停留约44分钟"。
String _stayContext(StepSuggestion? sg) {
  if (sg == null) return '';
  final when = _rangeLabel(sg.suggestedStartUtc, sg.suggestedEndUtc);
  final parts = <String>[];
  if (when.isNotEmpty) parts.add(when);
  final start = sg.suggestedStartUtc;
  final end = sg.suggestedEndUtc;
  if (start != null && end != null) {
    final mins = (end - start) ~/ 60000;
    if (mins >= 1) {
      parts.add(mins < 60
          ? '停留约$mins分钟'
          : (mins % 60 == 0
              ? '停留约${mins ~/ 60}小时'
              : '停留约${mins ~/ 60}小时${mins % 60}分钟'));
    }
  }
  return parts.join(' · ');
}

class _ReviewCard extends StatelessWidget {
  final ReviewQueueItem item;
  const _ReviewCard({required this.item});
  @override
  Widget build(BuildContext context) {
    final runtime = AppScope.of(context);
    final sourceId = item.id.substring(item.id.indexOf(':') + 1);
    final suggestion = item.type == 'suggestion'
        ? runtime.database.rows(
            'SELECT * FROM step_suggestion WHERE id = ?',
            [sourceId],
          )
        : const <Map<String, Object?>>[];
    final sg =
        suggestion.isEmpty ? null : StepSuggestion.fromRow(suggestion.first);
    final suggestedPlace = sg?.suggestedPlace;
    final title = switch (item.type) {
      'suggestion' => suggestedPlace ?? '在这儿停过一会儿',
      'media_match' => '照片地点待确认',
      _ => '路线有点问题',
    };
    final icon = switch (item.type) {
      'suggestion' => Icons.location_on_rounded,
      'media_match' => Icons.photo_outlined,
      _ => Icons.route_rounded,
    };
    // 上下文行：让用户一眼知道这条在说哪件事（何时/哪张照片/哪段时间）。
    final String? contextLine = switch (item.type) {
      'suggestion' => _stayContext(sg),
      'media_match' => null,
      _ => _rangeLabel(
          item.payload['rangeStartUtc'] as int?,
          item.payload['rangeEndUtc'] as int?,
        ),
    };
    final contextLineText =
        (contextLine == null || contextLine.isEmpty) ? null : contextLine;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: AppColors.amber),
                const SizedBox(width: AppSpace.xs),
                Expanded(
                  child: Text(title,
                      style: Theme.of(context).textTheme.titleLarge),
                ),
                const StatusPill('待处理', tone: StatusTone.pending),
              ],
            ),
            const SizedBox(height: AppSpace.sm),
            if (contextLineText != null) ...[
              Text(
                contextLineText,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
              const SizedBox(height: AppSpace.xs),
            ],
            if (item.type == 'media_match') ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.sm),
                child: SizedBox(
                  height: 140,
                  width: double.infinity,
                  child: MediaThumbnail(
                    mediaId: sourceId,
                    fit: BoxFit.cover,
                    cacheWidth: 480,
                  ),
                ),
              ),
              const SizedBox(height: AppSpace.sm),
            ],
            Text(item.reason),
            const SizedBox(height: AppSpace.md),
            if (item.type == 'suggestion')
              Wrap(
                spacing: AppSpace.sm,
                children: [
                  FilledButton(
                    onPressed: () => _perform(
                      context,
                      () => runtime.confirmSuggestion(sourceId),
                      '已确认足迹',
                    ),
                    child: const Text('确认足迹'),
                  ),
                  TextButton(
                    onPressed: () => _perform(
                      context,
                      () => runtime.dismissSuggestion(sourceId),
                      '已忽略建议',
                    ),
                    child: const Text('忽略'),
                  ),
                ],
              )
            else if (item.type == 'media_match')
              Wrap(
                spacing: AppSpace.sm,
                children: [
                  OutlinedButton(
                    onPressed: () => _choosePlace(context, sourceId),
                    child: const Text('填写地点'),
                  ),
                  TextButton(
                    onPressed: () => _perform(
                      context,
                      () => runtime.decideMedia(sourceId),
                      '已标记暂不关联',
                    ),
                    child: const Text('暂不关联'),
                  ),
                ],
              )
            else
              const Text('原始记录都还在，可以在地图上看。'),
          ],
        ),
      ),
    );
  }

  Future<void> _choosePlace(BuildContext context, String mediaId) async {
    final place = await showDialog<String>(
      context: context,
      builder: (_) => const _PlaceInputDialog(),
    );
    if (place == null || place.isEmpty || !context.mounted) return;
    final runtime = AppScope.of(context);
    await _perform(
      context,
      () => runtime.decideMedia(mediaId, place: place),
      '照片地点已保存',
    );
  }

  Future<void> _perform(
    BuildContext context,
    Future<void> Function() operation,
    String success,
  ) async {
    final runtime = AppScope.of(context);
    try {
      await operation();
      if (context.mounted) AppSnack.show(context, success);
    } catch (_) {
      if (context.mounted) AppSnack.show(context, runtime.lastError ?? '操作失败');
    }
  }
}

/// 照片地点录入弹窗:输入框的 [TextEditingController] 由弹窗自身的 State 持有,
/// 随弹窗子树卸载时释放。
///
/// 之前 controller 建在 [_ReviewCard] 里、`await showDialog` 返回后立即 dispose,
/// 但 showDialog 的 Future 在路由 pop 时就完成,此时弹窗还在播退出动画、子树仍挂载,
/// 提前 dispose 会让挂载中的 TextField/EditableText 触到已释放的 controller,
/// 卸载流程被打断后触发 framework.dart `_dependents.isEmpty` 断言红屏。
class _PlaceInputDialog extends StatefulWidget {
  const _PlaceInputDialog();

  @override
  State<_PlaceInputDialog> createState() => _PlaceInputDialogState();
}

class _PlaceInputDialogState extends State<_PlaceInputDialog> {
  late final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('照片拍摄地点'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(hintText: '输入地点名称'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
