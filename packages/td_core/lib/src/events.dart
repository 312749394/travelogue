/// 事件目录(架构总览 §5.3)。
/// 事件总线不是数据事实来源,只用于加快响应;关键后续任务已在数据事务中落盘。
library;

import 'ids.dart';
import 'time.dart';

class AppEvent {
  final String eventId;
  final String kind;
  final String? tripId;
  final String? entityId;
  final int? revision;
  final int atUtcMs;
  final int payloadVersion;
  final Map<String, Object?> payload;

  const AppEvent({
    required this.eventId,
    required this.kind,
    this.tripId,
    this.entityId,
    this.revision,
    required this.atUtcMs,
    this.payloadVersion = 1,
    this.payload = const {},
  });

  // ---- 事件目录(架构总览 §5.3)----
  /// M1:记录状态在实际状态持久化后发布。
  static const recordingStateChanged = 'RecordingStateChanged';
  /// M1:一批轨迹点已提交入库。
  static const trackBatchCommitted = 'TrackBatchCommitted';
  /// M2:新的当前分析版本已切换。
  static const analysisPublished = 'AnalysisPublished';
  /// M3:媒体索引或托管复制状态变化。
  static const mediaIndexed = 'MediaIndexed';
  static const mediaCopyStateChanged = 'MediaCopyStateChanged';
  /// M4:足迹/建议内容变化。
  static const journalChanged = 'JournalChanged';
  /// M1:旅行已结束(经 RecordingFlow 确认停止后)。
  static const tripFinished = 'TripFinished';
  /// M6:设置变化,应用新策略快照。
  static const settingsChanged = 'SettingsChanged';
  /// 删除流程:旅行已进入回收站。
  static const tripTrashed = 'TripTrashed';

  factory AppEvent.emit(String kind,
      {String? tripId, String? entityId, int? revision, int? payloadVersion,
      Map<String, Object?> payload = const {}, NowMs? clock}) {
    return AppEvent(
      eventId: newEventId(),
      kind: kind,
      tripId: tripId,
      entityId: entityId,
      revision: revision,
      atUtcMs: (clock ?? systemNowMs)(),
      payloadVersion: payloadVersion ?? 1,
      payload: payload,
    );
  }

  @override
  String toString() => 'AppEvent($kind, trip=$tripId, entity=$entityId)';
}

/// 进程内事件总线。原生采集进程无法依赖它,一致性以数据库为准。
class EventBus {
  final NowMs _clock;
  final _listeners = <String, List<void Function(AppEvent)>>{};
  final _allListeners = <void Function(AppEvent)>[];

  EventBus({NowMs? clock}) : _clock = clock ?? systemNowMs;

  void subscribe(void Function(AppEvent) handler, {String? kind}) {
    if (kind == null) {
      _allListeners.add(handler);
    } else {
      _listeners.putIfAbsent(kind, () => []).add(handler);
    }
  }

  /// 移除订阅;不存在时静默返回。
  void unsubscribe(void Function(AppEvent) handler, {String? kind}) {
    if (kind == null) {
      _allListeners.remove(handler);
    } else {
      _listeners[kind]?.remove(handler);
    }
  }

  void publish(AppEvent event) {
    // 修复:单个监听者异常被隔离,不中断其他监听者。事件在事务提交之后
    // 发布,监听者抛错不得让已成功提交的写入对调用方表现为失败。
    for (final h in _allListeners.toList()) {
      try {
        h(event);
      } catch (_) {
        // 隔离;监听者自行记录诊断。
      }
    }
    for (final h in (_listeners[event.kind] ?? const []).toList()) {
      try {
        h(event);
      } catch (_) {
        // 隔离;监听者自行记录诊断。
      }
    }
  }

  /// 便捷发布。
  void emit(String kind,
      {String? tripId, String? entityId, int? revision,
      Map<String, Object?> payload = const {}}) {
    publish(AppEvent.emit(kind,
        tripId: tripId,
        entityId: entityId,
        revision: revision,
        payload: payload,
        clock: _clock));
  }
}
