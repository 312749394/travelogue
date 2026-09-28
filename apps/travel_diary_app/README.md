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
