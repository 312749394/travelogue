import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:td_m5_map/td_m5_map.dart';

import '../theme/app_theme.dart';
import 'runtime_route_map.dart';

enum _MapState { checking, needsConsent, online, unavailable }

/// Android's AMap SDK supplies the basemap; M5 remains the source of routes.
class OnlineRouteMap extends StatefulWidget {
  final MapScene scene;
  final double height;

  const OnlineRouteMap({super.key, required this.scene, required this.height});

  @override
  State<OnlineRouteMap> createState() => _OnlineRouteMapState();
}

class _OnlineRouteMapState extends State<OnlineRouteMap> {
  static const _amap = MethodChannel('travel_diary/amap');
  _MapState _state = _MapState.checking;
  MethodChannel? _viewChannel;
  Timer? _loadTimer;
  bool _loaded = false;
  Brightness? _brightness;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Theme.of(context).brightness;
    if (_brightness != next) {
      _brightness = next;
      unawaited(_updateScene());
    }
  }

  @override
  void initState() {
    super.initState();
    _checkStatus();
  }

  @override
  void didUpdateWidget(covariant OnlineRouteMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scene.tripId != widget.scene.tripId ||
        oldWidget.scene.revision != widget.scene.revision) {
      unawaited(_updateScene());
    }
  }

  Future<void> _updateScene() async {
    final channel = _viewChannel;
    if (_state != _MapState.online || channel == null) return;
    try {
      await channel.invokeMethod<void>('setScene', _scenePayload());
    } catch (_) {
      if (!mounted || _viewChannel != channel) return;
      _loadTimer?.cancel();
      setState(() => _state = _MapState.unavailable);
    }
  }

  @override
  void dispose() {
    _loadTimer?.cancel();
    _viewChannel?.setMethodCallHandler(null);
    super.dispose();
  }

  Future<void> _checkStatus() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      if (mounted) setState(() => _state = _MapState.unavailable);
      return;
    }
    try {
      final status = await _amap.invokeMethod<Map<dynamic, dynamic>>('status');
      if (!mounted) return;
      setState(() {
        _state = status?['configured'] != true
            ? _MapState.unavailable
            : (status?['consent'] == true
                ? _MapState.online
                : _MapState.needsConsent);
      });
    } catch (_) {
      if (mounted) setState(() => _state = _MapState.unavailable);
    }
  }

  Future<void> _requestConsent() async {
    final agreed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('启用高德在线地图'),
        content: const Text(
          '地图将联网加载底图，并在地图上展示本机保存的旅行轨迹和足迹。'
          '请先阅读高德开放平台隐私权政策，再决定是否启用。',
        ),
        actions: [
          TextButton(
            // 打开外部浏览器查看隐私政策:失败只丢弃,不让未处理的异步异常红屏。
            onPressed: () => unawaited(
              _amap
                  .invokeMethod<void>('openPrivacyPolicy')
                  .then<void>((_) {}, onError: (_) {}),
            ),
            child: const Text('查看高德隐私政策'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('暂不启用'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('同意并启用'),
          ),
        ],
      ),
    );
    if (agreed != true || !mounted) return;
    try {
      await _amap.invokeMethod<void>('grantConsent');
      if (mounted) setState(() => _state = _MapState.online);
    } catch (_) {
      if (mounted) setState(() => _state = _MapState.unavailable);
    }
  }

  Map<String, Object?> _scenePayload() => {
        'dark': Theme.of(context).brightness == Brightness.dark,
        'routes': [
          for (final route in widget.scene.routes)
            {
              'estimated': route.estimated,
              'points': [
                for (final point in route.points) [point.lat, point.lng],
              ],
            },
        ],
        'markers': [
          for (final marker in widget.scene.markers)
            {
              'point': [marker.coordinate.lat, marker.coordinate.lng],
              'label': marker.label,
              'kind': marker.kind.name,
            },
        ],
      };

  Future<void> _onViewCreated(int id) async {
    if (!mounted || _state != _MapState.online) return;
    _viewChannel?.setMethodCallHandler(null);
    final channel = MethodChannel('travel_diary/amap_route_map_$id');
    _viewChannel = channel;
    setState(() => _loaded = false);
    channel.setMethodCallHandler((call) async {
      if (call.method == 'loaded') {
        await _onMapLoaded(channel);
      }
    });
    _loadTimer?.cancel();
    _loadTimer = Timer(const Duration(seconds: 20), () {
      if (mounted && _viewChannel == channel && !_loaded) {
        setState(() => _state = _MapState.unavailable);
      }
    });
    try {
      // Widget data may change while the native view is being created.
      await _updateScene();
      if (!mounted || _viewChannel != channel || _state != _MapState.online) {
        return;
      }
      if (await channel.invokeMethod<bool>('status') == true) {
        await _onMapLoaded(channel);
      }
    } catch (_) {
      if (mounted && _viewChannel == channel) {
        _loadTimer?.cancel();
        setState(() => _state = _MapState.unavailable);
      }
    }
  }

  Future<void> _onMapLoaded(MethodChannel channel) async {
    if (!mounted || _viewChannel != channel || _state != _MapState.online) {
      return;
    }
    await _updateScene();
    if (!mounted || _viewChannel != channel || _state != _MapState.online) {
      return;
    }
    _loadTimer?.cancel();
    setState(() => _loaded = true);
  }

  @override
  Widget build(BuildContext context) {
    final fallback =
        RuntimeRouteMap(scene: widget.scene, height: widget.height);
    if (_state != _MapState.online) {
      return Stack(
        children: [
          fallback,
          if (_state == _MapState.needsConsent)
            Positioned(
              left: AppSpace.sm,
              right: AppSpace.sm,
              bottom: AppSpace.sm,
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.sm),
                  child: Row(children: [
                    const Expanded(child: Text('启用高德在线底图，查看路线周边')),
                    TextButton(
                      onPressed: _requestConsent,
                      child: const Text('查看并启用'),
                    ),
                  ]),
                ),
              ),
            ),
          if (_state == _MapState.unavailable)
            Positioned(
              right: AppSpace.sm,
              bottom: AppSpace.sm,
              child: Chip(
                label: const Text('在线地图不可用，已显示离线路线'),
                onDeleted: () {
                  setState(() {
                    _state = _MapState.checking;
                    _loaded = false;
                  });
                  _checkStatus();
                },
                deleteIcon: const Icon(Icons.refresh_rounded),
              ),
            ),
          if (_state == _MapState.checking)
            const Positioned(
              right: AppSpace.sm,
              top: AppSpace.sm,
              child: Chip(label: Text('正在检查在线地图')),
            ),
        ],
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: SizedBox(
        height: widget.height,
        width: double.infinity,
        child: Stack(children: [
          Positioned.fill(
            child: AndroidView(
              viewType: 'travel_diary/amap_route_map',
              creationParams: _scenePayload(),
              creationParamsCodec: const StandardMessageCodec(),
              gestureRecognizers: {
                Factory<OneSequenceGestureRecognizer>(
                  () => EagerGestureRecognizer(),
                ),
              },
              onPlatformViewCreated: _onViewCreated,
            ),
          ),
          if (!_loaded) Positioned.fill(child: fallback),
          if (_loaded &&
              widget.scene.routes.isEmpty &&
              widget.scene.markers.isEmpty)
            Positioned(
              right: AppSpace.sm,
              top: AppSpace.sm,
              // B01:有定位点但路线未生成时不显示误导的"暂无旅行轨迹"。
              child: Chip(
                  label: Text(widget.scene.rawPointCount > 0
                      ? '已记录定位点，路线生成中'
                      : '暂无旅行轨迹')),
            ),
        ]),
      ),
    );
  }
}
