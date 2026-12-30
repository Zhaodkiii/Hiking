# 首页、目的地与线路复核

本轮读取仓库内的 Swift 源码、iOS 历史截图及 Android 上轮实测图。两端图中目的地、线路和账号不同，按控件、信息顺序和交互逐项对照。历史截图与当前 Swift 冲突时以当前源码为准。

| 页面 | 核对依据 | 本轮修正与验收点 |
| --- | --- | --- |
| 首页地图 | `HikingHomeMap.swift`、`HomeMapBrowse.swift`、`HikingHomeSearchHeader.swift`，`build/evidence/ios-home28.png` 和 `home28.png` | 保留新版胶囊聚合标记和收起态单行搜索。旧图含地区、距离、收藏和列表一排按钮，当前 Swift 隐藏该行。Android 通过图层与面板进入这些功能。 |
| 地点现场 | `HikingHomeMap.swift`、`captures/ios/legacy/地点详情与现场地图/13-横滑选线.png`，`build/evidence/ios-place28.png` 和 `place28.png` | 点击地点直接进入现场，顶部关闭、地点详情、更多，底部横滑选线、跟线录制、弹幕和输入栏。点“全部线路”恢复所有轨迹。使用现有聊天和位置会话，按账号与授权读取，过滤失效位置。精确位置共享需用户确认 15、30 或 60 分钟，退出、后台和离开边界停止。 |
| 地点详情 | `HikingDestinationDetailContent.swift`、`HikingDestinationTrails.swift`、`captures/ios/legacy/地点详情-当前版/地点详情长图.png`，`build/evidence/dest28.png` | 地图上叠加分享与收藏，地名区独立圆角底，行政区名称、导航、约伴和同行场景，下方按三条一页横滑。修正旧图紫色导航、标题压在地图上、单条大轨迹卡的问题。 |
| 线路详情 | `HikingPublishedRouteView.swift`、`HikingRouteDetailContent.swift`，`captures/ios/legacy/线路详情-模拟器演示/01-线路详情.png` 和 `02-沿途与天气.png`，`build/evidence/realroute28.png` | 有同行内容时使用顶部通栏场景与悬浮工具组，数值在上、名称在下，地图高 236 dp，8 米内合并起终点，渐变海拔图，说明与沿途标记可折叠。底栏包含离线、去起点和参考线，示意线路禁止用于跟线。 |
| 天气 | `HikingRouteWeather.swift` 和 `HikingServer/apps/hiking_routes/weather.py` | 按日期显示七天、日出日落和高低温。请求可选 `hourly=1`，有数据时显示实况、风速、小时天气与降水概率。旧服务只返回日预报时不虚构小时数据。服务端只以公开地点中心查询，使用原有 Open-Meteo 配置，保留关闭开关，未部署到生产。 |
| 离线 | `HikingOfflineRouteStore.swift`、`HikingOfflineRoute.swift` | WorkManager 按服务和版本去重，可选择仅非计费网络。断网自动等待，临时错误退避重试，手动暂停保留已完成分块。每次恢复重新获取授权、验证 SHA-256 和范围。栅格底图由用户导入。 |

## 测试与待核验事项

- 本地 Django 测试设置下执行 `hiking_routes.test_weather`，5 项通过。包含模拟的旧客户端、缓存隔离、重复小时、缺字段、禁用及上游超时，未调用真实气象服务。
- Android 新增 `ExploreParityTest`，覆盖天气兼容、过期位置、起终点 8 米边界及用时格式。与 `ExploreContractTest`、`ExploreMapTest` 一并由主工程构建验证。
- Android 采用 osmdroid 和 OSM，NASA 卫星概览最高 8 级。与 MapKit 的地名密度、地形、卫星细节及立体模式存在差异。气象来源与 WeatherKit 不同，预报位置取地点中心。地图按当前共享会话绘制头像，头像无效时回退昵称首字。聊天图片经完整聊天室发送。
- 待双账号真机核对位置共享超时、权限变化、断线恢复、现场头像和背景切换。OSS 大文件中断、跨进程恢复、不同图源和正式管理员权限组合仍待独立环境验收。本文不代表全部页面已达到像素一致。


## 同分辨率复查

本轮重新打开 `build/parity/ios/ontrail-home.png`、`build/parity/ios/ontrail-preview.png`、`build/parity/before/home.png`、`build/parity/android/home.png`，两端截图均为 1206 × 2622。以下以 3 倍屏换算逻辑尺寸，状态栏和系统导航区按平台避让。

| 控件 | 观察结果和本次调整 |
| --- | --- |
| 首页账户、图层、定位 | Compose Canvas 分别绘制 24 dp 画布上的账户、双图层和空心定位箭头，圆形玻璃按钮为 54、54、50 dp。实测新版顶部两按钮中心分别在横向 43 和 359 dp。复核后统一接入系统状态栏安全区函数。 |
| 首页聚合和当前位置 | iOS 胶囊为 76 × 32 dp。Android 检查图约 70 × 32 dp，已调整字侧内边距、层叠图形、点击区及 22 dp 上移。首页定位点改为 22 dp 白边深绿点。按 Swift 的 50 公里启动视野和 8 公里手动定位视野换算缩放与留白。保留正常的 OSM 地图和署名，iOS 截图本次未载入瓦片。 |
| 拖动面板 | 两端均为 36 × 5 dp 拖柄和 370 × 46 dp 搜索胶囊。修正旧版错误的“当前地图范围”初始提示，用户拖动后才显示该文案。再次调整按钮定位和搜索框至导航间距，系统手势区导致的纵向位置差仍需复核。 |
| 地点详情 | 按 Swift 地图高为宽度的 0.67 倍且封顶 340 dp。标题白底向上重叠 20 dp，圆角 24 dp，导航按钮右对齐，地名、行政区、找同行、约伴、同行时间线和徒步线路顺排。3 条一页，每条 52 dp 方形预览，16 dp 行距，橙、绿、蓝、靛、粉、青轮替，2.25 dp 圆头线和白底起点圆。标题随滚动吸顶。 |
| 现场卡片 | `HikingLiveRouteCards.swift` 规定第一页为汇总，横向边距至少 27 dp，页距 10 dp，卡片 108 dp 高，封面 84 × 88 dp。Android 使用 HorizontalPager、拖柄和 ModalBottomSheet，滑动选中、点选中卡进入详情、上划展开全部，选回汇总恢复全部轨迹。 |
| 离线维护 | 按 `HikingRasterTiles.swift` 用独立墨卡托线段检查瓦片，跨日期线走短弧，逐层去重，超过 2,048 张返回未知。提供按版本导入、替换和移除 MBTiles。当前草稿在使用时保护相关文件。启动与打开下载列表时向公开版本查询接口复核，断网保留上次确认结果。 |

主工程第 40 轮 Android 构建成功，explore 包共 21 项单元测试通过（ExploreContractTest 7、ExploreMapTest 5、ExploreParityTest 4、CoverageTest 4、VisibilityTest 1）。截图核对仅覆盖上表列出的页面和状态。首页第 40 轮细调、现场头像和线路卡片尚需逐控件实测，不应从构建与单测推断联机功能均已通过。
