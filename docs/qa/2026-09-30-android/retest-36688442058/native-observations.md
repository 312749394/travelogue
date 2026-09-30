# 原生诊断摘录（脱敏）

日志时区：本地 Asia/Shanghai；应用事件文件为 UTC。

- 16:44:40：Start service in foreground mode.
- 16:47:45.182：电源历史 REL GeolocatorLocationService:Wakelock。后续电源转储将其列为 Force Released WakeLocks；服务仍 isForeground=true。
- 17:00:51：watchdogTimeout intervalMs=971314；原生 Stop service in foreground.
- 17:01:26：retryStarted intervalMs=34964，此前计划 delay=5000。原生 Start service in foreground mode. 紧接 Android 抛出 android.app.ForegroundServiceStartNotAllowedException: Service.startForeground() not allowed due to mAllowStartForeground false。应用事件为 frameworkError / PlatformException，没有 streamRecovered。
- 17:09:06：用户界面手动继续后，原生 Service already in foreground mode. 应用 positionReceived、ingestAcknowledged accepted=1；新旅行原始点从 2 增为 3。同期系统没有 isForeground=true，采集恢复不等于前台服务状态正确。
- 17:11:50：结束旅行触发 collectorStop；原生 Geolocator position updates stopped，随后 There is still another flutter engine connected, not stopping location service。17:13:56 仍存在定位电源锁和定位请求。结束旅行数据库已 stopped，未证明原生完全停止。
- 17:14:44：强制停止并重启应用后定位电源锁消失；全部旅行 finished、会话 stopped，列表正常。

后台停滞区间没有 Destroying location service，进程 PID 保持。上述摘录描述观察结果，不断言引擎数、系统强制释放策略或异常因果链已查明。
