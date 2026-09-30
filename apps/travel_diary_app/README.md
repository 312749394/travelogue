# 旅行日记 Android 应用

基于 Flutter 的本地优先旅行日记。界面参照 [`docs/02-UI与交互设计.md`](../../docs/02-UI与交互设计.md) 与 [`docs/mockups/`](../../docs/mockups/)，由应用协调层连接 M1–M6；旅行、轨迹、照片索引、足迹和设置保存到本机 SQLite，不再依赖演示数据。

## 目前可用的流程

- 创建旅行并申请定位权限；开始、暂停、继续、结束记录。位置以 Android 前台通知低频采集：约每 5 分钟请求一次，30 米内的近邻点合并，静止约 20 分钟保留时间锚点；临时定位流错误自动重连，启动时核对异常中断的会话。系统杀掉进程后不会自动继续采集。
- 导入 GPX；按轨迹分析停留，扫描旅行时间范围内的本机照片并生成匹配建议。
- 在整理页确认或忽略建议；创建、编辑足迹并关联照片，保存所选照片的托管副本。
- 查看真实时间线；经用户同意后在高德在线底图上叠加本地轨迹，地图不可用时仍显示离线路线图；导出 GPX 和 SVG 游记摘要，并通过系统分享面板发送文件。
- 调整单位、清理缩略图缓存、生成本机备份；缺失原图时须明确选择是否生成不完整备份。

## 开发与验证

需要 Flutter、JDK 17 和 Android SDK（含对应的平台与构建工具），并由使用者自行接受 Android SDK 许可。平台工程已经生成，无须再次运行 `flutter create`。

```text
flutter pub get
flutter analyze
flutter test
flutter run
flutter build apk --debug
flutter build apk --debug --target-platform android-arm64
```

最后一条命令生成仅含 arm64 Flutter 引擎的调试 APK，适合先在 arm64 真机验证；需要覆盖其他 CPU 架构时，应使用上一条通用构建命令，并确保对应的 Flutter Android 引擎依赖可下载。

在线地图使用高德 Android 地图 SDK。先在高德开放平台申请 Android Key，绑定 `com.localfirst.traveldiary` 和 APK 的签名 SHA1，再在 `android/local.properties` 中添加 `amap.android.key=你的Key`。该文件已被 Android 工程忽略，不要把 Key 写进源码。首次启动进入应用前会显示高德隐私说明；同意后地图默认启用，拒绝、无网络或 SDK 加载失败时继续显示本地路线。正式发布应替换调试签名并在高德控制台登记正式 SHA1。

在本项目根目录可分别进入 `packages/td_core` 与 `packages/td_m1_recording` 至 `packages/td_m6_data` 运行 `dart test`，验证各模块。

## 当前边界

- 在线底图需要网络和高德 Key；当前不提供离线地图包、地点搜索或导航。SVG 是文字与路线摘要，不是包含照片的拼图长图。
- Android 前台定位适用于应用仍在运行时的后台场景；进程被系统终止后不会自动持续采集。重开应用会标明中断，需用户重试。
- 当前只扫描照片；图库中的视频尚未接入界面。部分相册权限、系统电池限制和定位行为需在真机上验证。
- 目前 `release` 构建沿用调试签名，仅供本地验证；正式发布需配置私有签名、版本信息并完成真机回归。

根目录的 [功能与模块设计](../../docs/01-功能模块与接口设计.md) 记录了领域层契约与验收范围。
接手开发时还应阅读 [当前实现与依赖关系](../../docs/03-开发交接与依赖关系.md)、[源码索引](../../docs/04-源码索引.md)和[开发工作记录](../../docs/05-开发工作记录.md)；后续改动按根目录 `AGENTS.md` 同步记录。


## 测试版本自动日志

Debug/Profile 构建在启动时自动记录应用诊断日志，Release 构建关闭。无需打开日志页面、导出或清空操作，也不新增存储权限。安卓使用应用专属外部文件目录，主存储上的固定路径为：

```text
/sdcard/Android/data/com.localfirst.traveldiary/files/diagnostics/
  app.jsonl
  app.previous.jsonl
```

`app.jsonl` 是当前日志，达到 1 MiB 自动轮转为 `app.previous.jsonl`，总共保留最近两段（约 2 MiB）。已写入记录在重启及覆盖安装后保留；卸载或清除应用数据会删除它们。每条记录为 JSON，含 UTC 时间、事件和有限的诊断字段；测试包工作流通过 `APP_BUILD_REVISION` 写入构建提交号，手动构建未传入时显示 `unknown`。

记录范围：启动/前后台状态、框架和根 isolate 异常、定位权限、采集启动/暂停/恢复/停止、首点请求及失败、定位流回调计数、采样过滤原因、入库接受/拒绝/重复数量、看门狗与重连、后台任务和刷新失败。只保存错误类型和项目包内源码行号，不记录原始错误消息、坐标、会话 token、设备标识、照片信息或密钥。

日志异步串行写入并刷新到文件；写入失败不会阻断应用或定位，后续写入可恢复，重启时修复末尾未完整写入的记录。待写队列最多 256 条，超出时丢弃并在后续记录里标明累计丢弃数量。强制终止进程时仍可能丢失尚未完成写入的记录；本日志不涵盖原生崩溃、子 isolate 和未接入的插件内部输出，必要时仍需 logcat。

开发环境连接并授权手机后直接读取目录，例如：

```text
adb pull /sdcard/Android/data/com.localfirst.traveldiary/files/diagnostics ./device-diagnostics
```

独立日志与采样回归可在应用目录运行 `dart --disable-dart-dev tool/check_diagnostic_log.dart`。定位日志集成用例运行 `flutter test test/location_diagnostics_test.dart`；完整 Flutter/真机验证状态见工作记录。
