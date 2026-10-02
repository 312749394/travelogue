# 2026-10-03 正式版高德 JNI 崩溃修复

- 用户目标：修复正式包进入旅行地图闪退。基于远端 main 4aeb49b8739edfacd5a0808f5fc4dfec2b241b6f 的完整源码快照实施，未从本机根目录旧业务源码构建。
- 已确认问题：新旧正式包均在 GetStaticMethodID 发生 java_class == null 原生 SIGABRT；debug 可进入地图，release 未配置 SDK 保留规则。
- 实际修复：release 接入 proguard-rules.pro，按高德 SDK 的 JNI/反射使用方式保留相关 SDK 类及成员，保持 R8、权限、数据库、依赖、单架构与签名配置原状。APK 检查器验证 DEX 中五个关键地图/定位类定义原名，缺失则失败、不上传；CI 包括 proguard 修改触发和检查摘要。同步交接、索引。本机 docs/05 另按时间追加，完整历史不上传。
- 已完成构建：Flutter 3.47.5/JDK 17 本机 arm64 release 56,222,679 字节（56.22 MB / 53.62 MiB），单架构、release 结构及关键类检查通过；99 项地图字体资源、高德/SQLite/Flutter 引擎库与瘦身包相同。跨平台重建的 Dart AOT 字节不同，不作为业务变更证据，业务源码未改。
- 已完成检查：verify_guard.py 拒绝真实崩溃 release，识别工作 debug 的桥类，单架构 x86_64 debug 及坏 DEX 负向检查通过。工作流 YAML 与内嵌 Python 语法通过。
- 已完成真机项目：本机修复 release 保留数据安装、列表、设置保存及恢复原值、新建取消、离线详情进入、升级后重试界面、暂停/继续、足迹编辑取消、既有照片查看及返回通过。五次离线详情重进通过；本机初包私有 Key 未配置，不能视为在线地图崩溃修复证据。已复用既有 Key 到忽略的 local.properties 重建，在线地图及后续生命周期/导出检查正在执行，尚未写成完成。正式版不可调试，不能直接读取私有数据库或使用关闭的 debug 日志作为本轮证据。
- 过程更正：初次桥类候选包名经实际 SDK DEX 核对后更正为 com.autonavi.base.ae.gmap；旧 debug 混合 ABI 不适合作整包单架构正例，改用已有 x86_64 单架构包。首次资源比较错误要求跨平台 AOT 字节相同，更正为稳定资源/库比较；未误报为应用缺陷。Gradle 修改保留原混合换行。
- 当前状态：本机修复和上述验证完成，准备 PR；完整真机检查、GitHub release 构建及其产物验收、用户确认合并尚未完成。Dart/Flutter 单元测试未运行，长期后台/Doze/移动未运行；稳定私有签名和原始 GitHub 签名升级另行验收。
- 参考：高德官方 https://developer.amap.com/faq/1000077887/1000077888/1060856466 ，Android JNI https://developer.android.com/topic/performance/app-optimization/keep-rule-examples 。
