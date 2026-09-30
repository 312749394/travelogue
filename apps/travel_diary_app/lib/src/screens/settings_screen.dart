import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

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
                    const _DashedDivider(),
                    ListTile(
                      leading: Icon(Icons.map_outlined,
                          color: Theme.of(context).colorScheme.primary),
                      title: Text('地图与路线'),
                      subtitle: Text('同意后加载高德在线底图；断网时仍可查看本地路线'),
                    ),
                    const _DashedDivider(),
                    ListTile(
                      leading: Icon(Icons.shield_outlined,
                          color: Theme.of(context).colorScheme.primary),
                      title: Text('关闭高德在线地图'),
                      subtitle: Text('撤回同意；再次进入旅行时可重新启用'),
                      onTap: () async {
                        try {
                          await const MethodChannel('travel_diary/amap')
                              .invokeMethod<void>('revokeConsent');
                          if (context.mounted) {
                            AppSnack.show(context, '已关闭高德在线地图');
                          }
                        } catch (_) {
                          if (context.mounted) {
                            AppSnack.show(context, '关闭失败，请重试');
                          }
                        }
                      },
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
              const SizedBox(height: AppSpace.lg),
              const StampLabel(text: '数据备份'),
              const SizedBox(height: AppSpace.sm),
              JournalCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(Icons.backup_outlined,
                          color: Theme.of(context).colorScheme.primary),
                      title: Text('生成完整备份'),
                      subtitle: Text('包括旅行、路线、日记和已托管的照片'),
                      trailing: Icon(Icons.chevron_right_rounded,
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant),
                      onTap: runtime.busy ? null : () => _backup(context),
                    ),
                    const _DashedDivider(),
                    ListTile(
                      leading: Icon(Icons.lock_outline_rounded,
                          color: Theme.of(context).colorScheme.primary),
                      title: Text('本地优先'),
                      subtitle: Text('备份由你选择保存位置或分享方式'),
                    ),
                  ],
                ),
              ),
              if (runtime.busy) ...[
                const SizedBox(height: AppSpace.md),
                const LinearProgressIndicator(),
              ],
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

  Future<void> _backup(BuildContext context,
      {bool allowIncomplete = false}) async {
    final runtime = AppScope.of(context);
    try {
      final path = await runtime.createBackup(
        allowIncomplete: allowIncomplete,
      );
      if (!context.mounted) return;
      await SharePlus.instance.share(
        ShareParams(files: [XFile(path)], text: '旅行日记完整备份'),
      );
    } catch (_) {
      if (!context.mounted) return;
      final message = runtime.lastError ?? '备份失败';
      if (!allowIncomplete && message.contains('尚未完整保存')) {
        final accepted = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text('备份不包含部分原图'),
            content: Text('$message。可继续生成不完整备份，恢复后照片可能缺失。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text('继续备份'),
              ),
            ],
          ),
        );
        if (accepted == true && context.mounted) {
          await _backup(context, allowIncomplete: true);
        }
      } else {
        AppSnack.show(context, message);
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
