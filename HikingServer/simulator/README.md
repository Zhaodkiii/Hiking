# 本地现场模拟器

在 HikingServer 下运行 `.venv/bin/python manage.py migrate` 和 `bash scripts/start.sh`。启动脚本会同时启动独立的 field_simulator 进程。已运行 API 时也可使用 `.venv/bin/python manage.py field_simulator --port 18286`，端口要与本地 API 一致。只允许同一工作目录运行一个实例。

在后台「目的地管理」搜索已发布且边界已核验的地点，打开「现场模拟」。默认生成 10 名现场访客、12 名独行者、3 支各 3 至 6 人的队伍和 20 名匿名访客。队长每 10 秒查看并批准入队申请。地图范围、关注、可见性、热度阈值、位置有效期和实时通知均沿用原接口。用 iOS 连接同一开发环境，选择匹配的 GPX 定位，在地图上点选小人查看其公开的队伍信息。

- 仅开发配置下本机 hiking_local、回环 Redis、dev 文件空间和沙盒 APNs 组合可用。设置 HIKING_ISOLATED_SIMULATOR=0 可禁用，禁用前先关闭场景并等待清理。模拟数据对该环境的所有有权用户可见，可能影响本地统计并触发正常沙盒通知。禁止与生产数据共用。
- 模拟器只为 FieldActor 关联的专用账号签发 JWT。账号、计划和初始成员用 Django 模型创建，保留正常的房间和成员同步信号。后续通过 HTTP 上报，头像、轨迹使用服务端签发的 OSS 上传凭据。每个地点独立运行。无足够长的公开线路时沿边界内短线往返，后台会提示。
- 关闭或修改人数后，进程撤销位置、停止直播并结束队伍。保留测试账号、头像、关注关系和已结束的历史记录。崩溃后下次启动根据数据库中的会话清单重试撤销。失联时短期位置按原租约到期。匿名热度按原接口最多缓存一个批次。
- 状态长时间停在等待时，用 `.venv/bin/python scripts/runtime.py status` 和 `logs/field_simulator.stderr.log` 检查进程。检查 IM_ENABLED、IM_PRESENCE、IM_AVATARS、IM_TEAM_LIVE、IM_TRAIL_TEAMS、头像上传和开发 OSS 配置。启用期间会持续产生开发 OSS 请求。
- 隔离验收可运行 `.venv/bin/python manage.py test hiking_routes.test_simulator --settings=hiking_server.test_settings`。测试启动真实 HTTP 监听，使用隔离数据库和缓存，模拟 OSS 签名和文件传输。

## 给自己创建的队伍增加模拟队员

在「同行管理 → 队伍管理」搜索队名、队长昵称、地点、线路或队伍 ID。需要同行查看和地点编辑权限，沿用地区授权。仅在本地开发环境开放，支持邀请制队伍，地点模拟器创建的队伍不在此列。

先在客户端发布队伍线路，再打开「模拟队员」。如果尚未发布，模拟器等待线路就绪后再加入。默认 6 人，按实际空位加入，可设置 1 至 20 人、0.3 至 3 米/秒和掉队模拟。多段轨迹使用最长连续段。每个队伍使用独立的持久化账号，头像和轨迹沿用开发 OSS，位置只在队内共享。

- 跟随队长时，在起点等待队长的队内位置。收到有效坐标后，沿线路按前后间距分布，队长停下后落后成员会逐渐追上。无新位置时保留最后的参考进度。
- 自主徒步时，队员以不同步速沿线路往返，不依赖队长定位。开启掉队后第 5 名队员可能停留，第 6 名队员会间歇停止上报并恢复。
- 模拟器沿用位置接口的上报周期。成员变化使旧位置失效，真实队员下次上传后重新显示。关闭开关只撤销本次模拟会话并退出模拟成员，不结束原队伍。队伍结束后自动停止。已移除的模拟成员在同一次运行中不会重新加入。
- 验收命令为 `.venv/bin/python manage.py test hiking_routes.test_team_simulator hiking_routes.test_simulator --settings=hiking_server.test_settings`。
