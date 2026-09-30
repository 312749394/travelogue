# 修复版真机复测交接

测试包：[run 36688442058](https://github.com/312749394/travelogue/actions/runs/36688442058)，提交 f9fc407a65c6f597d0679cec19a433aeb2ae2ff0，包含修复 PR #17—20。

先读 [修复版复测报告](修复版复测报告.md)，再核对 [原生诊断摘录](native-observations.md)、[系统状态采样](system-probes-sanitized.json) 和 [应用事件](events-sanitized.jsonl)。上一轮报告位于上一级目录。

B01 首点/停留地图显示、B02 托管原图缩略图重建、B03 数据库空间统计，在本机已执行场景通过。B04 仍失败：息屏 15 分钟无定位与 watchdog；锁被强制释放但进程/前台服务仍在；自动重试发生 ForegroundServiceStartNotAllowedException；解锁回前台没有恢复；手动暂停/继续恢复采集；结束旅行后原生定位锁残留。

修复 agent 从最新 main 创建独立分支，不从本证据分支开发。重点验收持续息屏、后台重试失败处理、前台恢复、结束旅行完整释放原生资源。详细时间线、复现步骤和调查边界见报告。系统 low_power=0，不能按“省电模式开启”解释本次复现。

共享事件采用字段白名单；系统文件只保留明确布尔状态、电源标志和时间；数据库仅 QA 计数和状态。实际坐标、原始数据库/GPX/备份、完整转储、在线底图和 ADB 地址均保留本地。截图为本地网格或人工棋盘图，已逐张视觉检查。

- [新旅行首点](fix-first-point.png)
- [旧旅行停留点](fixed-stay.png)
- [自动重建后的人工照片](editor-cache-rebuilt.png)
- [解锁回前台仍停留在恢复提示](recovery-stuck.png)

备份和导出校验见 artifact-validation.json；最终四条 QA 旅行均结束，全部会话 stopped；清理后定位锁消失。未覆盖真实移动、30 分钟/8 小时录制和所有功能分支，不能视为全功能通过。
