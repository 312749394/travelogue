import 'package:flutter/material.dart';

import '../runtime/app_scope.dart';
import '../theme/app_theme.dart';
import '../widgets/ui_components.dart';
import '../widgets/journal/journal.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final runtime = AppScope.of(context);
    final settings = runtime.m6.settingsQuery.snapshot().values;
    final usage = runtime.m6.storageQuery.usage();
    final metric = settings['units'] != 'imperial';
    return Scaffold(
      body: SafeArea(
        child: PageFrame(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.lg),
            children: [
              const ScreenHeader(title: '设置与数据'),
              const SizedBox(height: AppSpace.lg),
              const StampLabel(text: '偏好'),
              const SizedBox(height: AppSpace.sm),
              JournalCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    SwitchListTile(
                      title: Text('使用公制单位'),
                      subtitle: Text('距离显示为公里'),
                      value: metric,
                      activeThumbColor: Theme.of(context).colorScheme.primary,
                      onChanged: (value) => _update(
                        context,
                        {'units': value ? 'metric' : 'imperial'},
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpace.lg),
              const StampLabel(text: '本机存储'),
              const SizedBox(height: AppSpace.sm),
              JournalCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(Icons.storage_outlined,
                          color: Theme.of(context).colorScheme.primary),
                      title: Text('已使用空间'),
                      subtitle: Text(
                        '数据库 ${_size(usage.databaseBytes)} · '
                        '照片 ${_size(usage.managedMediaBytes)} · '
                        '缓存 ${_size(usage.thumbnailBytes + usage.mapCacheBytes)}',
                      ),
                      trailing: Text(
                        _size(usage.totalBytes),
                        style: TextStyle(
                          fontFamily: 'JournalSerif',
                          fontWeight: FontWeight.w700,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                    ),
                    const _DashedDivider(),
                    ListTile(
                      leading: Icon(Icons.cleaning_services_outlined,
                          color: Theme.of(context).colorScheme.primary),
                      title: Text(
                        '清理可重建缓存',
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.primary),
                      ),
                      subtitle: Text('仅清理缩略图'),
                      onTap: () => _clearCache(context),
                    ),
                  ],
                ),
              ),
              if (runtime.busy) ...[
                const SizedBox(height: AppSpace.md),
                const LinearProgressIndicator(),
              ],
              // 设计稿：底部版本号 + 和纸胶带装饰。
              const SizedBox(height: AppSpace.xxl),
              Center(
                child: Column(
                  children: [
                    WashiTape(dots: true),
                    SizedBox(height: AppSpace.sm),
                    Text(
                      'v0.1.0',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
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

  Future<void> _update(BuildContext context, Map<String, Object?> patch) async {
    final runtime = AppScope.of(context);
    try {
      await runtime.updateSettings(patch);
    } catch (_) {
      if (context.mounted) {
        AppSnack.show(context, runtime.lastError ?? '保存设置失败');
      }
    }
  }

  Future<void> _clearCache(BuildContext context) async {
    final runtime = AppScope.of(context);
    try {
      final count = await runtime.clearThumbnailCache();
      if (context.mounted) AppSnack.show(context, '已清理 $count 个缩略图文件');
    } catch (_) {
      if (context.mounted) {
        AppSnack.show(context, runtime.lastError ?? '清理缓存失败');
      }
    }
  }

  String _size(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// 手账风虚线分隔线。
class _DashedDivider extends StatelessWidget {
  const _DashedDivider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
      child: CustomPaint(
        size: const Size(double.infinity, 1),
        painter: _DashedLinePainter(),
      ),
    );
  }
}

class _DashedLinePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.border
      ..strokeWidth = 1;
    const dash = 5.0;
    const gap = 4.0;
    var x = 0.0;
    while (x < size.width) {
      canvas.drawLine(Offset(x, 0), Offset(x + dash, 0), paint);
      x += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
