/// 时间约定:持久化一律使用 UTC 毫秒整数(架构总览 §3.1)。
/// 服务端逻辑不直接调用 DateTime.now(),通过可注入的 [NowMs] 便于测试。
typedef NowMs = int Function();

int systemNowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

/// 从 UTC 毫秒构造 UTC DateTime。
DateTime utcDateTime(int ms) =>
    DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
