# Hiking iOS 本地徒步记录 · 产品与技术设计 v1

**交付目标**：在从未登录、飞行模式冷启动的 iPhone 上，用户可以导入武功山线路、开始自由或跟随记录、锁屏行走、暂停、拍照标记、恢复、结束并从历史中再次打开。地图表现与操作顺序以给定 AllTrails 录屏为视觉验收基准。本期交付设计；后续实现不调用 HikingServer、MySQL、OSS 或账号接口。用户文案用中文，品牌与系统授权提示使用 Hiking 自己的身份。

本次实施选定 Apple MapKit 原生底图、Core Location 实际采样与系统三档 sheet。离线指业务端无需联网即可采样和保存。无覆盖地区的底图下载仍属于独立后续能力。授权文案与真机验收见[原生定位与隐私配置](08-iOS原生地图定位与隐私.md)。

## 1. 范围与可复现程度

| 交付层次 | 范围 |
|---|---|
| P0 可独立使用 | 本地记录会话、定位权限、分段采样、计时、里程、升降、状态抽屉、暂停和结束确认、本地历史、恢复、标记与照片、GPX 导入导出、参考线与实走线、无底图降级 |
| P1 对齐录屏体验 | 锁屏实时活动、Dynamic Island、活动中换线预览、离线地形底图、图层面板、偏离提醒、手动回中、日落指标、经验证的自动暂停 |
| 保留产品差异 | 视频中的好友实时共享、社区报告、天气热力图、订阅、在线路线库需要外部数据或服务。本地版不放置会打开空页面的入口。活动选择器首版提供已支持的徒步／步行；为其他运动留类型字段 |

视觉对齐以导航准备、活动记录、暂停、结束确认和图层五条路径为主。录屏可以确认地图有 Mapbox 署名、系统实时活动授权及系统展示卡；按钮样式不能证明 AllTrails 使用了 SwiftUI、UIKit 或某个私有类。以下原生组件是 Hiking 的实现选型。未观测页面（历史详情、拍照表单、文件导出）按本项目需求补齐，验收时单独标识。

## 2. 屏幕规格与逐屏验收

以录屏 1206×2622 像素为参照。以 3× 换算的设计参考画布为 402×874 pt；实际布局读取 safeAreaInsets。下面数值为首轮设计值，须用截图叠图校准。参照帧保存在[原录屏分析目录](参考分析/AllTrails徒步记录/录屏分析.md)。

| 界面／参考时间 | 布局与内容 | 操作与状态 |
|---|---|---|
| 准备地图 00:04–09 | 全屏地图；顶部状态栏保留。左上关闭／收起和比例尺，右上图层缩略卡；右侧竖排工具。底部悬浮白卡，上方短把手，下方左侧 0:00、0.00，右侧亮绿开始 | 浏览地图不采集活动。点开始才创建活动。启动失败保留此页与可处理原因 |
| 准备详情 00:14–23 | 抽屉展开：上方两行三列读数，中部活动类型、线路状况、分享状态，下方导航设置，底部固定开始键。适配时只展示可用项 | 类型选择为圆角面板、滚动单选列表、右上关闭、底部保存。未改变选项时保存禁用，关闭不应用未保存更改 |
| 记录地图 00:34–45 | 蓝色位置箭头与精度圈；顶部弱 GPS 标签和比例尺；底卡小档横排时间、里程、爬升。中档显示三项指标、海拔剖面、更多和深色暂停键。大档追加配速、速度、下降、日落 | 拖把手升降，地图仍可拖动。无海拔显示“暂无海拔数据”；无参考线时剩余距离显示横杠。数字用等宽数字排版，避免秒数跳动挤压布局 |
| 暂停 00:45–57 | 地图顶部横向琥珀色“已暂停”，底部计时冻结。恢复用亮绿，结束用深色。系统卡同色徽标 | 地图依然可操作。恢复另开轨迹段；切后台、关闭面板和锁屏均不隐式恢复 |
| 结束确认 00:58–01:04 | 居中完成图标、提问、里程／爬升／时长三列、活动类型行、深色完成主按钮和恢复次按钮 | 从确认页可以进类型选择再返回。确认结束才冻结落盘；点恢复回地图继续同一 UUID。误触关闭回到进入确认前的暂停态 |
| 更多与换线 01:10–22 | 更多菜单锚定底部省略号。本地项含导航设置、更改类型、添加路线、添加标记、GPS 详情、最小化。选线页展示已导入线路与收藏；预览页框住候选线，下方剖面和取消／添加 | 原参考线保持到确认。候选请求按 routeVersionID 取消或丢弃过期结果。取消恢复进入前相机和面板高度；后台采样不停 |
| 地图面板 01:28–49 | 顶部把手和“图层／细节”分段控件；底图用缩略图网格，细节用带开关的行。覆盖区提示靠近地图下缘，带回中动作 | 每层独立控制；变更底图保留位置、轨迹和活动状态。无覆盖时显示原因。图层徽标只统计当前已打开的可选叠加层 |
| 本地补充页 | 标记编辑：地图选点、类别、说明、缩略图列、保存。历史：日期、距离、时长、同步无关的本地保存状态；详情可看轨迹、相册、导出 | 未授权相机可选已有照片；无点位照片留在相册。确认删除仅作用于本人选中活动，进行中活动不可从历史列表误删 |

**视觉交付**：首轮取样色建议深墨色正文、白色面板、亮绿主操作、琥珀暂停、蓝色定位。精确色值应从原始帧非阴影区域采样。圆形工具视觉直径 36–40 pt，触控区至少 44×44 pt；面板水平边距 8–16 pt、圆角约 24 pt、底部按钮高约 50 pt，间距按 4/8 pt 网格。常规内容使用系统字体，标签约 12–14 pt、按钮约 16 pt、主指标 24–36 pt。地图和面板各占独立安全区；地图署名始终可见。大字体时指标可换行、附加设置可滚动，暂停按钮保持可及。弱 GPS、暂停、候选线同时用文字／图形区分。VoiceOver 将“时间 12 分钟”作整体读出，无须每秒播报。

**对图方法**：保存准备小卡、记录中卡、统计大卡、暂停、结束确认、路线预览、图层七态基准截图。对齐相同单位、屏幕尺寸、面板档位、地图相机和空数据；分别比较把手、读数基线、按钮边界、地图可见区域、动画终态。系统时钟、卫星影像和中英文文案另作遮罩比较。录屏没有给出字体文件、源设计参数或隐藏状态；“完全一致”以双方确认的对照截图和交互回放验收。

## 3. iOS 组件映射与边界

| 体验 | 推荐组件 | 实施细节 |
|---|---|---|
| 地图与业务覆盖物 | SwiftUI 包装地图视图；本地可控栅格底图采用 MKMapView、MKTileOverlayRenderer、MKPolylineRenderer、MKAnnotationView | map view 持久复用，控制器订阅小批增量。每段一条折线；实走、参考、候选用不同 ID。不要随每个 GPS 点重建整个地图。自有瓦片需常驻显示来源署名 |
| 抽屉 | SwiftUI 原生 sheet、presentationDetents、presentationDragIndicator 和 presentationBackgroundInteraction | 记录 tab 通过 fullScreenCover 打开地图，主抽屉的拖拽吸附和滚动交接由 iOS 管理。中档默认约 35–45% 可用高度，小档按内容测量，大档到顶部安全区。过渡约 0.25 秒为起点，Reduce Motion 下减少位移动画 |
| 数字、菜单和图表 | TimelineView 或限频计时刷新、monospacedDigit、Menu、Toggle、Picker、Swift Charts | 展示层每秒只更新文字；图表每段独立绘制，相邻缺测不连线，绘图数据可降采样。结束确认用定制 sheet 以容纳指标和类型编辑 |
| 采样与方向 | Core Location，CLLocationManager、CLLocation、授权变化回调；CLHeading 仅在可用时启用 | 轻触开始后请求使用期间权限。配置用途说明及 Background Modes → Location updates；在活动开始于前台且授权满足时启用后台定位。精确定位关闭、定位服务关闭和当前无 fix 分开提示 |
| 锁屏卡 | ActivityKit + WidgetKit 的 ActivityConfiguration、DynamicIsland | 主 App 维护事实，扩展只读取摘要。Attributes 存稳定活动标识，ContentState 存状态、计时基准、累积有效时间、距离、爬升；使用系统计时文本避免每秒唤醒。暂停推送冻结摘要，结束后结束实时活动。尊重授权关闭及不支持灵动岛的机型 |
| 拍照与选图 | PhotosPicker、Transferable；相机可用 UIKit 封装或 AVFoundation；Image I/O 取元数据及缩略图 | 选中后复制到沙盒，仅保存相册引用会因用户删除或权限变化而失效。后台解码缩略图；授权被拒时保留无照片标记。私有原图与公开导出副本隔离 |
| 文件导入导出 | fileImporter、UTType、security-scoped URL、XMLParser、FileManager、系统分享面板 | 取得外部文件访问权后复制到 staging 再释放；XML 解析禁用外部实体，设解压上限及点数上限。用户取消分享是正常返回。只导出选中的线路和点位 |
| 系统设置与反馈 | UIApplication 的屏幕常亮选项、系统触觉、系统权限设置入口 | 常亮只在选择开启且前台记录时生效，退出恢复。手动开始／暂停可有一次轻触反馈。后台不依赖无限时长任务或常驻普通 Timer |

Apple 明确将徒步精确记录列为后台定位使用场景；后台运行仍受系统调度。选择传统 CLLocationManager 链路时统一由同一对象管理 allowsBackgroundLocationUpdates、activityType 和生命周期；若采用新式异步定位，则以整条 CLBackgroundActivitySession／授权会话链路替代，避免双套订阅重复记点。强制退出、权限撤回、重启和锁屏是不同测试场景。[Apple 后台定位](https://developer.apple.com/documentation/corelocation/handling-location-updates-in-the-background) · [Apple 实时活动](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities) · [Apple 离线瓦片覆盖物](https://developer.apple.com/documentation/mapkit/mktileoverlay)

## 4. 工程接入与模块边界

现有工程是 HikingApp/HikingApp.xcodeproj，源码位于 HikingApp/HikingAppClient。AppCoordinatorView 当前会展示 NetworkGateView，并在网络评估后启动账号流程；默认标签是 photoEditor。第一项改造是让“记录／本地线路／历史”从根导航直接进入。录屏入口可以保留底部 Navigate 的视觉位置，本地记录容器必须在账号引导之前创建。联网状态只影响可选底图下载，启动时不触发 token 刷新、设备注册、OSS 预取。用抓包验证零后端调用。

建议新增目录（相对于 HikingApp）：

    HikingAppClient/Features/HikeRecording/
      Domain/          Activity、Segment、Sample、Event、Waypoint、状态机、统计策略
      Application/     RecordingCoordinator、开始/暂停/继续/结束、恢复、路线选择
      Infrastructure/  LocationRecorder、SQLiteStore、FileStore、GPXCodec、MapPackReader
      Presentation/    RecordMapScreen、MetricsSheet、FinishSheet、LayersSheet、WaypointEditor
    HikingAppClient/Features/LocalRoutes/    导入、路线版本、本地收藏、候选线预览
    HikingAppClient/Features/HikeHistory/    活动列表、详情、相册、导出
    HikingActivityWidget/                   Widget Extension 独立 target
    Shared/HikeActivityAttributes.swift     主 App 与扩展共享的小型数据结构
    HikingAppTests/HikeRecording/           状态机、统计、文件往返、数据库恢复测试

数据流：系统定位回调 → 规范化、质量标识 → 串行写入器 → 提交 SQLite 事务 → 发布轻量快照 → 主线程视图／锁屏摘要。UI 仅发送命令，不能直接开关定位。主会话生命周期属于 App，不绑在地图 onAppear/onDisappear。后台线程负责磁盘与轨迹计算；界面可观测状态在 MainActor 更新。地图、相册、实时活动订阅同一个状态来源，避免三个计时器各算自己的时间。

## 5. 本地数据库模型

采用系统 SQLite3，开启 foreign_keys、WAL、事务和有序迁移。一个独立写入 actor 串行处理批次，读取使用快照。UUID 为端上生成，时间 UTC，长度米、持续时长秒、坐标 WGS84。以下是端上逻辑表，独立于规划中的服务端 8 张表。

| 表 | 关键字段与索引 | 不变量 |
|---|---|---|
| activity | id、state、activity_type、started_at、ended_at、reference_version_id 可空、destination_id 可空、revision、elapsed_s、active_s、moving_s、distance_m、ascent_m、descent_m、stats_version、last_checkpoint | 部分唯一索引保证最多一个 recording/paused 会话；摘要可由有效样本与事件重算 |
| activity_event | activity_id、event_seq、time、kind、reason、command_id UNIQUE | 命令 UUID 重放返回原结果；开始/暂停/恢复/完成、权限变化和记录中断留痕 |
| segment | id、activity_id、ordinal、start_reason、start_at、end_at | UNIQUE(activity_id,ordinal)；暂停或长断档后开新段 |
| sample | segment_id、seq、time、lon、lat、altitude、horizontal_accuracy、vertical_accuracy、quality、distance_from_segment_start | PK(segment_id,seq)，按时间索引；无效海拔为空，异常点不得污染有效统计 |
| waypoint | id、activity_id 或 route_version_id、kind、title、note、lon、lat、source、observed_at、segment_id、from_m、to_m | 两个归属恰一；危险段限同一连续段；位置来源含 GPS、相册、时间匹配、手选 |
| media_asset / attachment | asset_id、relative_path、mime、bytes、sha256、captured_at；attachment_id、asset_id、owner、sort_order、role | 文件与关联拆开；一处多图；无坐标照片归活动。删除对象先核引用 |
| destination / route / route_version | 目的地名称与范围、路线 UUID、版本号、完整/部分、起终点、摘要、包围框、轨迹文件 ID | 本地目录也支持武功山多条线路；参考线固定到版本。自动匹配可改、可跳过；新导入版本不替换进行中活动 |
| map_pack | id、source、attribution、bounds、min_z、max_z、format、size、checksum、state、relative_path、last_used | 资源校验成功才 ready；活动持有的包在活动结束前禁止自动清退 |

建议为 sample 采用复合主键和批量插入，避免每点一份 JSON 或每次重写整条轨迹。每个定位回调批次尽快提交，状态命令不等待下次采样。先提交数据再显示“已保存”。磁盘满或事务失败在 UI 明示最后成功的时间，保留旧数据。

## 6. 沙盒、文件模型与原子落盘

    Library/Application Support/Hiking/
      database/hiking.sqlite                活动事实与索引（含 SQLite 管理的 WAL/SHM）
      activities/{uuid}/originals/          私人照片原件、导入原件
      activities/{uuid}/exports/r{n}/       私有 track.json.gz 与按需 GPX
      routes/{uuid}/v{n}/                   manifest.json、track.geojson、waypoints.json、缩略图
      maps/{packID}/                        授权离线包与许可信息
      staging/{operationID}/                导入、解压、缩略图、下载中间文件
    Library/Caches/Hiking/                  可重建的预览图、渲染缓存

**主副本**：进行中活动以 SQLite 为准，结束后按冻结修订生成完整轨迹文件。文件生成失败时活动仍可从 SQLite 打开并重试导出。采用相对路径；照片先写 staging、校验可解码与大小、原子移入最终位置，再事务绑定附件。启动清理无引用临时文件；缺图标记可恢复，轨迹仍可读。避免用 Caches 存唯一照片。原始活动按用户备份策略保留，能重新获取的地图包排除系统备份。锁屏写入需验证数据库、WAL、照片目录的数据保护等级，建议使用首次解锁后可用的保护策略；设备重启未首次解锁时显示等待恢复。导出 SQLite 备份使用一致性备份 API，勿单独复制正在写入的主文件。

**轨迹契约**：沿用[05 文件模型](05-徒步轨迹文件模型.md)。track.json.gz 有 schema_version、activity_id、revision、source、segments、events；每段有 id、start_reason、points；每点含 seq、UTC time、lon、lat、可空海拔与精度。GPX 1.1 导出每连续段一个 trkseg，点位为 wpt；GeoJSON 以独立 LineString 表达连续段，坐标经度在前。无时间的导入路线不推算移动时间，未知垂直基准不强行写入 GeoJSON 第三维。预览简化线只供绘制。公开分享始终另生成裁剪后的导出副本，清除私人时间和位置元数据，用户预览后调用系统分享面板。无服务器阶段的“发布”可保存为本地线路版本或导出给别人，界面使用“存为线路／分享文件”。

## 7. 记录状态、计算与恢复

| 命令 | 事务和副作用 | 恢复原则 |
|---|---|---|
| start | 预检授权、数据库可写和空间；创建 UUID、开始事件与会话，启动定位；尚无首点显示等待定位 | 双点或再次进入已有活动只打开原会话 |
| pause | 串行提交待写批次，关闭段，写暂停事件；停止接收活动有效点，更新系统卡 | 再次打开仍暂停；可继续浏览地图 |
| resume | 写恢复事件，重启定位，下一有效样本开启新段 | 不将暂停前最后一点与恢复后的首点连线 |
| finish | 先弹确认；确认后串行写最后批次、结束事件和摘要；释放后台定位与常亮；结束系统活动 | 结束成功再进详情，导出可异步。回执丢失按 command_id 检查已有结果 |
| 意外退出 | 依赖已提交事务找回会话；展示最后成功采样时间；用户选继续或截至最后记录时间结束 | 不自动填补失联区间；恢复时新段。执行中的相机、抽屉或试图导出的临时视图都不代表活动状态 |

**指标契约**：为了复现视频暂停时 0:11 冻结，主卡显示 active_s（已开始且未手动／自动暂停的累计时间）；详情另列 elapsed_s（开始到结束的墙钟总时长）和 moving_s（有有效运动证据的时长）。使用单调时钟计算同一进程内间隔，UTC 时间作为持久事件标记；跨重启遇手调系统时间、负间隔或超长断档需标记并允许复核。有效点段内用地理距离累加，海拔按平滑后的同段差值累加，缺海拔给空值。配速用 moving_s / distance_km，速度用 distance_m / moving_s，零分母显示横杠。剩余距离仅在已绑定参考线且匹配可信时显示；环线和折返须结合上一可信进度、方向和候选段，不能只取全局最近点。

**可调参数起点（非 AllTrails 参数）**：首轮步行采样拟用 best 精度、约 5 米距离过滤，接受系统批量回调。精度为负、坐标越界直接弃用；超过约 50 米水平不确定度进入低质量标记。较长无有效点（例如 60 秒）恢复后开新段。偏离提示需持续多个可信样本，门限至少覆盖当前位置误差；重新靠近用较小阈值解除。自动暂停默认关，开启后结合速度、短窗位移和精度，分别设置进入／退出阈值，手动暂停优先。山谷、遮挡、折返和原地静止真机数据用于调参；distanceFilter 不能当作固定采样周期。录屏中的 GPS 状态、扇形朝向、海拔和日落均不可当作精度保证。

## 8. 离线地图的两条实施路径

**本地优先方案**：在许可允许的前提下准备一个武功山示例栅格 MBTiles 包，可预置或通过 Files 导入。读取 metadata 和 tiles，验证 bounds、格式、zoom、体积、许可及归属文字。MKTileOverlay 自定义读取数据，按实际存储 scheme 转换：TMS 行号 = 2^z − 1 − XYZ.y；校验 PNG/JPEG，纯矢量 PBF 包需要专用矢量渲染器。离线工作区用本地瓦片覆盖底图；显式离线且缺瓦片时绘制中性背景，不能意外回退请求网络瓦片。为实现严格无网络测试，可使用独立本地栅格画布／离线渲染引擎，验证网络请求；MKTileOverlay 本身不提供底图数据和许可。

**若以录屏地图质感为首要指标**：采用 Mapbox Maps SDK 作为地图适配器，可同时配置相机俯仰、卫星样式与离线区域。用户在有网时直接向地图供应商下载 style pack 和 tile region，后续无网渲染；这条路径需要供应商账户、移动端受限令牌、授权、配额和网络。卫星、3D 地形、字体、图标是否离线完整取决于所选样式及许可，不能用单一“下载完成”标志概括。首版仅做一种渲染实现，业务层将地图依赖收敛在一个适配入口。[Mapbox iOS 离线地图](https://docs.mapbox.com/ios/maps/guides/offline/)

**下载与管理**：根据线段计算走廊范围，给起终点额外余量；设计起点为线路两侧各 1 km，允许选择更宽范围。先列缩放范围、估算字节数和可用空间。下载 staging 包、校验后原子切换，失败保留旧版。把“轨迹已就绪”“照片缩略图已就绪”“底图已就绪／部分覆盖”分开显示。覆盖区以外保持蓝点和参考线，提供回中。投影和 WGS84 转换只在渲染边界做一次；用已知点回放验证 GPS、导入 GPX、手动标记和离线瓦片坐标一致。不得以第三方地图 App 的离线缓存作为本 App 的可分发资源。

## 9. 性能、隐私、故障与验证

- **山地与长记录**：回放 8–12 小时轨迹，包含静止、重复、乱序、隧道和折返。地图按缩放层级简化渲染几何，增量维护最后一段；数据库保存完整有效样本。用 Instruments 记录内存峰值、UI 卡顿、后台唤醒和能耗。先测目标真机基线，再设电量预算。
- **资源竞争**：拍照、读离线包、轨迹写入使用独立队列和有界缓存。大照片用目标像素缩略解码。用模仿系统回收进程、剩余空间不足和写入失败的测试，验证用户永远知道“最后保存到何时”。
- **定位与权限**：首次拒绝、仅大致位置、途中撤回、系统关闭、进入低电量模式分别测试；能记录时间和查看已有线路。记录结束后检查定位指示与资源释放。日志只留质量和错误类别，避免输出完整原始坐标、住址或照片 EXIF。
- **隐私与数据寿命**：无账号时用本地设备档案，清楚提示卸载影响；允许用户导出私有备份。删除活动时按引用回收文件，已另存线路独立存在；离线底图删除不会删除活动。锁屏不显示家庭起点或精确坐标。
- **自动化**：LocationSource 可用 GPX 回放替身，Clock 和 ID 生成可注入。断言暂停无位移、采样乱序不倒退、重复结束幂等、恢复同 UUID、删除正在使用的包受阻；导入武功山示例后显示两段一标记且无跨段连接。
- **真机矩阵**：至少一台有灵动岛和一台无灵动岛或对应布局设备；测试飞行模式冷启、锁屏行走、相机中断、来电／前后台、改变单位与大字体。模拟器和 Mac Catalyst 只能验证部分界面，不能代替后台定位、能耗和锁屏体验实测。

## 10. 分步交付与放行标准

1. **本地入口和 UI 原型**：断网直达记录地图，用固定数据复现七个基准状态；验收导航返回、层级、截图和单手操作。完成后确认中文文案、色值、手势、底图方案。
2. **真实记录闭环**：SQLite 持久化、定位、状态机、统计、历史和恢复。飞行模式真机开始 → 锁屏 → 暂停 → 强退 → 重开恢复 → 结束；能看详情，数据库只有一条活动。
3. **路线与附件**：导入示例 GPX、途中预览和换线、拍照及危险段标记、另存本地线路、隐私裁剪与导出。用第二个离线安装导入导出文件核对几何和隐私。
4. **离线底图与系统卡**：实测包覆盖边界、过期／损坏／空间不足、锁屏授权拒绝以及图层切换。检查录制全程没有向 HikingServer 发请求。
5. **发布前验收**：长时间山地回放、真机徒步、无障碍、数据迁移及存储故障测试。记录设备、系统、距离偏差、最大有效采样间隔和单位小时电耗；参数和底图许可未确认前不承诺实际野外指标。

本稿与[徒步记录需求](04-徒步记录功能需求.md)、[轨迹文件模型](05-徒步轨迹文件模型.md)配套；[服务端接口](06-徒步服务端接口与离线调用.md)作为后续可选同步阶段，本地闭环的验收不依赖它。
