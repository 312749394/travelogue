/// 平台能力适配接口。纯 Dart 环境不存在平台通道与后台定位,
/// 生产实现由应用壳(Flutter/原生)注入;测试注入可控假实现。
/// 本包不实现任何平台通道代码。
library;

/// 定位权限状态。
enum LocationPermissionStatus { granted, denied, restricted }

/// 定位权限与系统能力查询(M1 文档 §5:开始前校验权限)。
abstract class LocationAdapter {
  Future<LocationPermissionStatus> permissionStatus();

  /// 分步申请后台定位权限,返回是否获得。仅在已拿到前台权限后调用
  /// (Android 11+/iOS 要求第二次请求才出现"始终允许"选项)。
  /// 默认实现表示该平台不支持后台权限,始终返回 false;
  /// 调用方不得用返回值阻断前台记录,仅影响息屏/后台期间的取点。
  Future<bool> requestBackgroundPermission() async => false;
}

/// 采样配置。mode 为采样策略标识(如 'balanced'),随会话落盘。
class CollectorConfig {
  final String mode;
  final int? intervalMs;
  final double? distanceFilterM;

  const CollectorConfig({
    this.mode = 'balanced',
    this.intervalMs,
    this.distanceFilterM,
  });

  Map<String, Object?> toJson() => {
        'mode': mode,
        'intervalMs': intervalMs,
        'distanceFilterM': distanceFilterM,
      };

  static CollectorConfig fromJson(Map<String, Object?> j) => CollectorConfig(
        mode: (j['mode'] as String?) ?? 'balanced',
        intervalMs: j['intervalMs'] as int?,
        distanceFilterM: (j['distanceFilterM'] as num?)?.toDouble(),
      );
}

/// 原生启动结果:确认 / 拒绝 / 请求已发出但未收到确认(保持 starting)。
sealed class CollectorStartOutcome {
  const CollectorStartOutcome();
}

class CollectorStarted extends CollectorStartOutcome {
  final String nativeSessionToken;

  const CollectorStarted(this.nativeSessionToken);
}

class CollectorStartRejected extends CollectorStartOutcome {
  final String reason;
  final bool permissionRelated;

  const CollectorStartRejected(this.reason, {this.permissionRelated = false});
}

/// 启动确认丢失/超时:不改变持久化意图,状态保持 starting,可重试。
class CollectorStartUnconfirmed extends CollectorStartOutcome {
  const CollectorStartUnconfirmed();
}

/// 暂停/恢复/停止的结果:确认或失败(失败如实上报,可重试)。
sealed class CollectorOpOutcome {
  const CollectorOpOutcome();
}

class CollectorOpConfirmed extends CollectorOpOutcome {
  const CollectorOpConfirmed();
}

class CollectorOpFailed extends CollectorOpOutcome {
  final String reason;

  const CollectorOpFailed(this.reason);
}

/// 原生采集器对某操作 ID 的实际状态(恢复检查用)。
class CollectorNativeStatus {
  final String operationId;
  final String? nativeSessionToken;
  final bool running;
  final bool paused;

  const CollectorNativeStatus({
    required this.operationId,
    this.nativeSessionToken,
    required this.running,
    required this.paused,
  });
}

/// 原生采集适配。start/stop 以 operationId 幂等:同一 operationId 重复调用
/// 不得产生第二个原生会话。停止对未知 token 也确认成功(无会话可停)。
abstract class NativeCollector {
  Future<CollectorStartOutcome> start(String operationId, CollectorConfig config);
  Future<CollectorOpOutcome> pause(String nativeSessionToken);
  Future<CollectorOpOutcome> resume(String nativeSessionToken);
  Future<CollectorOpOutcome> stop(String nativeSessionToken, String operationId);

  /// 恢复检查:该操作 ID 在原生侧是否有会话、是否在采集。
  CollectorNativeStatus? statusOf(String operationId);
}

/// 文件读取适配(GPX 导入等)。fileRef 为调用方提供的引用
 /// (路径、内容 URI 等),由平台实现解释;测试注入内存实现。
abstract class FileAdapter {
  Future<List<int>> readAsBytes(String fileRef);
}
