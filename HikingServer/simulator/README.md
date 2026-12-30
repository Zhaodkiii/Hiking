# 本地现场模拟器

在 HikingServer 下运行 `.venv/bin/python manage.py migrate` 和 `bash scripts/start.sh`。启动脚本会同时启动独立的 field_simulator 进程。已运行 API 时也可使用 `.venv/bin/python manage.py field_simulator --port 18286`，端口要与本地 API 一致。只允许同一工作目录运行一个实例。

在后台「目的地管理」搜索已发布且边界已核验的地点，打开「现场模拟」。默认生成 10 名现场访客、12 名独行者、3 支各 3 至 6 人的队伍和 20 名匿名访客。队长每 10 秒查看并批准入队申请。地图范围、关注、可见性、热度阈值、位置有效期和实时通知均沿用原接口。用 iOS 连接同一开发环境，选择匹配的 GPX 定位，在地图上点选小人查看其公开的队伍信息。

- 仅开发配置下本机 hiking_local、回环 Redis、dev 文件空间和沙盒 APNs 组合可用。设置 HIKING_ISOLATED_SIMULATOR=0 可禁用，禁用前先关闭场景并等待清理。模拟数据对该环境的所有有权用户可见，可能影响本地统计并触发正常沙盒通知。禁止与生产数据共用。
- 模拟器只为 FieldActor 关联的专用账号签发 JWT。账号、计划和初始成员用 Django 模型创建，保留正常的房间和成员同步信号。后续通过 HTTP 上报，头像、轨迹使用服务端签发的 OSS 上传凭据。每个地点独立运行。无足够长的公开线路时沿边界内短线往返，后台会提示。
- 关闭或修改人数后，进程撤销位置、停止直播并结束队伍。保留测试账号、头像、关注关系和已结束的历史记录。崩溃后下次启动根据数据库中的会话清单重试撤销。失联时短期位置按原租约到期。匿名热度按原接口最多缓存一个批次。
- 状态长时间停在等待时，用 `.venv/bin/python scripts/runtime.py status` 和 `logs/field_simulator.stderr.log` 检查进程。检查 IM_ENABLED、IM_PRESENCE、IM_AVATARS、IM_TEAM_LIVE、IM_TRAIL_TEAMS、头像上传和开发 OSS 配置。启用期间会持续产生开发 OSS 请求。
- 隔离验收可运行 `.venv/bin/python manage.py test hiking_routes.test_simulator --settings=hiking_server.test_settings`。测试启动真实 HTTP 监听，使用隔离数据库和缓存，模拟 OSS 签名和文件传输。
