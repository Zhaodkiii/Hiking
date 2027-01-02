# iOS 与 Android 对照

本轮在 iOS 与 Android 模拟器连接同一套本地 Django 测试服务，并对照 HikingApp 的 Swift 源码。以下分别列出已写入客户端的行为与待验收项。界面按 Android 系统字体、状态栏、系统返回和手势区域布局，尚未完成全量逐页视觉验收。

| iOS 功能目录 | Android 入口 | 已实现的主要行为 | 差异及待验证项 |
| --- | --- | --- | --- |
| HikingHome | explore/ExploreScreen、HomePanel、TrailMap | 可拖面板、搜索、地区、聚合避让、位置、地图图层、快捷入口 | 可切换高德和原有底图。仅原有 NASA GIBS 卫星概览最大 8 级。中文标注、道路细节、手势阻尼和地图覆盖不同 |
| HikingRoutes | explore/PlaceDetails、RouteDetails、RouteStore、SavedRoutes | 热门线路、点位、收藏、版本对比、离线包校验与恢复、栅格 MBTiles、参考线 | 接入逐时天气与分线路底图，支持中断后重新校验并续传。依赖本地后端启用天气服务，数据源与 Apple 不同。真实大文件下载待验 |
| DestinationManagement | explore/DestinationManagement | 按后台权限显示地点管理 | 未用正式管理员执行变更，完整管理权限组合待测 |
| HikingRecording | recording/RecordingScreen、HikingRecordingService、TrackEngine、Store | 定位前台服务、草稿、暂停分段、统计、跟线、偏航、标记、历史、评价、导入导出、活动回放 | 真机长时间锁屏、厂商省电、计步与高度误差、复杂路线、录制中聊天浮层、回放镜头仍需对照 |
| SecondCamera、HikingLockCamera | recording/WaypointCamera、MarkerComposer、PhotoEdit | CameraX、多张拍摄、相册、单张时间与轨迹偏移、裁剪、绘图、箭头、文字、马赛克、撤销与还原 | 专业控制受硬件限制。已增加锁屏拍摄磁贴、手动曝光、对焦、贴纸和时钟，尚需真机验证相机能力及编辑手势 |
| HikingRecording 云同步与发布 | recording/CloudActions、PublishRoute | 单条备份、按账号选择自动备份、修订检查、文件校验、云端恢复、照片相册、Wi-Fi 上传、轨迹首尾独立裁剪和可见性 | 正式 OSS 上传、跨端恢复与公开发布尚未实测。恢复的记录保留云端原版，公开轨迹未带出全部照片、路点及高程资料 |
| Auth、AccountManagement | Account、IdentityPage、core/Api | 设备、手机号、邮箱、可选 Google、绑定与更换、注销申请、会话刷新 | Apple 登录缺少 Android 网页回调，Google 缺少客户端配置。未发真实短信和邮件。测试凭据仅在本地测试库内使用 |
| MapChat | social/Inbox、Conversation、Realtime、Live、RecentChats | 消息列表、地点和队伍聊天室、私聊、草稿、重试、图片审核、搜索、收藏、撤回、位置、举报和屏蔽 | 最近聊天缓存限每个会话第一页的文字，读取有效期 24 小时，排除位置卡片和媒体链接。未完全复刻离线数据库、媒体队列、陌生人所有状态及弱网恢复 |
| HikePlanning | social/PlanEditor、Teams、TeamCards | 队伍、计划、邀请、审批、队伍卡片和位置共享 | 多设备同时编辑、成员退出、定位撤回和邀请过期的完整状态组合仍需验收 |
| Profile、Plaza | Profile、Avatar、social/Community、Plaza | 年度统计、月度趋势、勋章、个人页、公开资料、关注、同行展示、七套装扮、旋转和姿态动画、资料头像编辑与相册选择 | 复用原始网格与美术资源，3D 光照、动作和广场场景未完全一致。跨端历史统计和全部资料编辑未逐项比对 |
| Settings、Notifications、HikingLiveWidget | SettingsPage、Account、social/NoticeSettings | 定位权限、缓存管理、通知中心、通知偏好、前台记录通知 | 已接入可选 FCM 传输，未配置真实项目凭据，外发与到达率未测。无 iOS 实时活动和锁屏组件同等体验，部分英文文案待补 |

## 安卓底图切换

在 Hiking_API35 的本地调试包上实测“图层 → 在线地图”，接受高德单独授权后，验证[高德首页](build/parity/amap/home.png)、聚合点缩放、贡湖湾的[三条线路](build/parity/amap/routes.png)、[卫星](build/parity/amap/satellite.png)和[混合图层](build/parity/amap/hybrid.png)，在混合图层点选[贡湖湾湿地公园线路](build/parity/amap/selected-amap.png)并切回[原生地图](build/parity/amap/selected-original.png)，核对相机和选中线路保持不变。测试中只浏览既有数据。未开始、结束或修改本机正在保留的徒步草稿。单测验证反向坐标迭代、跨日界线及不同屏幕密度下的缩放校准。还需实地验证轨迹偏移、持续录制跟随、旋转、断网、长时间多地图内存消耗及正式签名授权。

## 现场地图和录制联动

对照 iOS 提交 `c13c923` 和 `1fc358e`。首页、地点现场、队伍地图和录制共用安卓地图图层。进入录制页时保留来源页，暂停被覆盖页面的前台订阅。显式频道和弹幕偏好只交给同一账号的新录制，进入地图不自动开启定位共享。参考线路保留分段和版本信息。

本地 MySQL 联调使用单独的调试包，已验证缩放、[现场切换线路](build/parity/live-update/mysql-selected.png)、[带参考线路进入录制](build/parity/live-update/mysql-prepare.png)、[返回原地图](build/parity/live-update/mysql-return.png)、[地点群聊](build/parity/live-update/mysql-chat.png)及[附近队伍面板](build/parity/live-update/nearby.png)。导入的库没有队伍计划。隔离的 SQLite 场景另行运行，未在导入库里创建模拟队伍。

iOS 对照版使用原项目的 [现场测试页](build/parity/live-update/ios-live.png) 与 [录制测试页](build/parity/live-update/ios-rec.png)。两端测试数据不同。Android 的混合底图使用 OpenTopoMap，无法复现 MapKit 的三维地形、道路样式和系统玻璃效果。尚需多设备实测队伍位置租约撤销、跨端照片与现场轨迹。

## 前一轮本地同账号复核

- [39 组界面](build/parity/index.html) 可并排或叠加。双端均为 1206 × 2622，中文、浅色、竖屏。iOS 使用临时副本、模拟器本地签名与本地接口地址。仓库未提供调试专用 UpCast.meshdata，本轮排除了该资源引用，未修改原 iOS 工程。常规角色沿用 TrailPlaza 网格。
- 登录走真实 Django 请求和验证码核验，测试手机号由临时服务接受，不向短信平台发请求。比较游客和登录态、私聊和附件、我的计划、队伍、武功山、路线、编辑资料、形象和设置。不同轮次的账号登录时间、消息已读状态、设备缓存与动画帧可能不同。两端日志显示正式 OSS 外部依赖被隔离，演示线路完整几何加载返回 503，预览保留，禁用导航。
- [形象录屏](build/parity/wardrobe.mp4) 包含旋转和持相机动作。已核对 7 组姿态数据及头部、装备和眨眼的部分动作，尚未完成全动画逐帧验收。
- 页面实现及剩余事项分别见[地图与地点](qa/explore.md)、[录制与照片](qa/recording.md)、[消息与队伍](qa/social.md)。服务端保留 MySQL 正式配置，本轮运行的是独立临时 SQLite 数据库。未部署、未发送真实短信或推送。
- 安卓 101 项单元测试通过。4 项设备用例在指定模拟器运行。Django 332 项测试，326 项通过、6 项跳过。

## 早期实测范围

- Android API 35 模拟器，简体中文，竖屏 1080 × 2400。公开请求验证了正式首页、武功山四条线路、地点详情、线路预览与详情。未在正式服务执行建号、发消息、上传或发布测试。
- 模拟 GPS 徒步，在熄屏期间持续注入定位点，唤醒后观察里程、暂停、长按结束、回放与历史详情。另测强制中断、重进恢复、相机拍照、箭头标注和返回地图。模拟器不能替代真实山地长测。
- Android 单元测试覆盖地图聚合、离线数据、分段、偏航、图片操作、请求格式、快照和聊天事件。设备用例覆盖 SQLite 隔离、分段压缩恢复、拍照来源文件解码、GPS 元数据剥离、游客会话、快照幂等、两个测试身份登录、WebSocket 订阅及收到事件、另一账号读取、聊天缓存隔离和重复提交去重。
- 服务端使用独立测试设置执行以下测试，324 项中 318 项通过、6 项跳过。未登录生产账号或部署 Django 改动。

```sh
cd ../HikingServer
.venv/bin/python manage.py test accounts.tests_trail_login hiking_records.test_activity_api hiking_routes.test_home hiking_routes.test_community hiking_routes.test_profiles hiking_routes.test_s4_publication hiking_routes.test_weather hiking_plans map_chat notification_center push_core push_mobile --settings=hiking_server.settings.testing --noinput
```

## 发布前验收

1. 在有正式签名和独立测试环境的设备上复测第三方登录、推送、云端附件、账号切换和多设备同步。
2. 在多款真机上连续录制，比较运动时间与暂停时长、漂移、累计爬升、步数、轨迹分段、照片时序。验证锁屏、断网、进程回收和电量限制。
3. 使用同一账号、语言、数据和字体大小对照页面。按首页、地点、线路、录制、相机、队伍、消息、我的与设置分别核验浅色、深色、空数据、失败和恢复状态。
4. 完成地图服务覆盖、上线授权、签名、隐私说明、真实设备性能与分发渠道检查后再准备正式分发。
