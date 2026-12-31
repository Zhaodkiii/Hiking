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

1. 队长在队内发布线路。模拟器使用队伍地图显示的当前线路，支持公开线路和队内私有线路。未单独指定时沿用计划线路，清除线路后停止行走并等待下一次发布。换线后重新从起点出发。
2. 在后台队伍列表选择「跟随队长」或「自主徒步」，打开「模拟队员」。每队最多加入 6 个独立测试账号，实际数量取决于空位。请在集合时间前确认成行，否则原计划会过期。
3. 跟随模式在起点等待队长开启队内共享。iOS Debug 记录页的「模拟」可直接选 1、5、10、30、60 倍速沿队伍线路前进。队长和队员都使用现有队内位置接口。暂停或失联时队员等待，保存结束后归档。自主模式按各自步速走到终点后归档，无需队长移动。
4. 多段线路按顺序行走。队员会临时休息、断联恢复，在沿途发布照片和标记。默认使用项目内 ridge.jpg，可将有权使用且已去除敏感信息的 JPG 放在 HikingServer/simulator/photos/ 下。照片会上传开发 OSS，测试账号保留真实活动记录。
5. 查看同行回放前，队长需在队伍面板打开「允许本次同行回放」。等后台显示已归档后正常结束队伍，沿用原有成员权限和七天有效期。手动关闭模拟会移除本次模拟队员，不结束真人队伍。

验收命令为 `.venv/bin/python manage.py test hiking_routes.test_team_simulator hiking_routes.test_simulator --settings=hiking_server.test_settings`。
