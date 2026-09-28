import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import 'launch_status.dart';

/// Ask for AMap consent before exposing the main app on the first launch.
class MapStartupGate extends StatefulWidget {
  final Widget child;

  const MapStartupGate({super.key, required this.child});

  @override
  State<MapStartupGate> createState() => _MapStartupGateState();
}

class _MapStartupGateState extends State<MapStartupGate> {
  static const _channel = MethodChannel('travel_diary/amap');
  bool _checking = true;
  bool _showChoice = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _checkConsent();
  }

  Future<void> _checkConsent() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      if (mounted) setState(() => _checking = false);
      return;
    }
    try {
      final status =
          await _channel.invokeMethod<Map<dynamic, dynamic>>('status');
      if (!mounted) return;
      setState(() {
        _showChoice = status?['configured'] == true &&
            status?['consent'] != true &&
            status?['asked'] != true;
        _checking = false;
      });
    } catch (_) {
      // A missing Android bridge must not lock the user out of local data.
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _choose(bool agree) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _channel.invokeMethod<void>(
        agree ? 'grantConsent' : 'declineConsent',
      );
      if (mounted) setState(() => _showChoice = false);
    } catch (_) {
      if (mounted) setState(() => _error = '保存选择失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openPolicy() async {
    try {
      await _channel.invokeMethod<void>('openPrivacyPolicy');
    } catch (_) {
      if (mounted) setState(() => _error = '无法打开隐私政策，请检查浏览器');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_checking && !_showChoice) return widget.child;
    return MaterialApp(
      title: '旅行日记',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.system,
      home: _checking
          ? const LaunchStatus(message: '正在检查地图设置')
          : Builder(
              builder: (gateContext) => Scaffold(
                    body: SafeArea(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 460),
                          child: Padding(
                            padding: const EdgeInsets.all(AppSpace.xl),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Icon(
                                  Icons.map_outlined,
                                  size: 52,
                                  color:
                                      Theme.of(gateContext).colorScheme.primary,
                                ),
                                const SizedBox(height: AppSpace.lg),
                                Text(
                                  '启用高德地图',
                                  textAlign: TextAlign.center,
                                  style: Theme.of(gateContext)
                                      .textTheme
                                      .headlineMedium,
                                ),
                                const SizedBox(height: AppSpace.md),
                                const Text(
                                  '同意后，旅行页将默认联网加载高德底图，并显示本机保存的路线与足迹。'
                                  '你可以先阅读高德开放平台隐私权政策；不同意也能继续使用游记和本地路线图。',
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: AppSpace.md),
                                TextButton(
                                  onPressed: _busy ? null : _openPolicy,
                                  child: const Text('查看高德隐私政策'),
                                ),
                                if (_error != null)
                                  Text(
                                    _error!,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: Theme.of(gateContext)
                                          .colorScheme
                                          .error,
                                    ),
                                  ),
                                const SizedBox(height: AppSpace.md),
                                FilledButton(
                                  onPressed: _busy ? null : () => _choose(true),
                                  child: const Text('同意并进入应用'),
                                ),
                                const SizedBox(height: AppSpace.sm),
                                OutlinedButton(
                                  onPressed:
                                      _busy ? null : () => _choose(false),
                                  child: const Text('暂不启用，继续使用'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  )),
    );
  }
}
