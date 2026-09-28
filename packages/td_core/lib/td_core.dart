/// td_core:旅行日记共享基础设施(架构总览 §2.2)。
///
/// 提供:通用错误、命令与分页契约、ID 与时间约定、SQLite 数据库与迁移、
/// 持久化任务队列、进程内事件总线。模块业务模型不放在本包,
/// 各业务模块拥有各自的数据表与公开接口。
library;

export 'src/commands.dart';
export 'src/db.dart';
export 'src/errors.dart';
export 'src/events.dart';
export 'src/ids.dart';
export 'src/jobs.dart';
export 'src/time.dart';
