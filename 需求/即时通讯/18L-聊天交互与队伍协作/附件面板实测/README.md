# 附件面板交互复测

2026-12-23 · 对照 09:28 录屏 · Hiking V1.4.1 后续优化

本记录针对附件打开和关闭、同面板切换、网络失败及资源选择。此前的 72 屏与 56 个专项继续独立跟踪。

**后续真机复测**　[相册相机关闭卡顿修复](相机卡顿复测.md) · [测试耗时与结果](相机测试结果.json)。本页其他内容保留此前模拟器验收时的状态。

## 实测画面

- 初测的底图曾只显示网格，3.5 公里固定视野没有覆盖测试地点的边界。改为按边界、中心与地点标记取景。最终录屏约第 5 秒先出现标记和边界，第 7 秒显示系统地形。测试夹具使用矩形范围，不能作为实际登山导航依据。
- 第 8 至 11 秒可看见「金顶完整环线」的轨迹、距离和爬升，「金顶云海徒步」的时间和人数，以及回到原位置的照片网格。最后一段关闭动画中，灰色遮罩保持全屏并淡出。
- 新增地图状态测试覆盖等待超时、恢复、重试和旧回调乱序。未通过人为屏蔽系统地图服务验证重试按钮点击后的完整网络过程。

## 验收证据

[逐屏查看与播放](index.html) · [分类切换录屏](分类切换.mp4) · [XCTest 摘要](XCTest.json) · [逐项用例与耗时](测试明细.csv)

[相册](attach-gallery.png) · [提到地点](attach-place.png) · [大致位置](attach-area.png) · [路线](attach-routes.png) · [行程](attach-plans.png) · [返回相册](attach-return.png)

iPhone 17 Pro 模拟器，iOS 27.2。脚本指定的 130 项用例通过，失败 0，跳过 0。核验基线为 e53a37a，单独叠加附件相关的 18 份 iOS 源码、配置和测试文件，避免同时进行的头像与缓存改动影响构建。测试关闭签名，账号由本地夹具提供，未验证签名环境的钥匙串权限。录屏验证操作与页面变化，程序化点击不等于真机触摸性能测试。

Django 附件、地点管理、位置共享 19 项复测通过。四域联合 270 项，269 通过，1 项依赖 MySQL 的行锁测试在 SQLite 下跳过。两组有重叠，不累计计数。

## 操作与预期

从地点群进入附件，依次点击相册、提到地点、大致位置、路线、行程，再返回相册并点左上角关闭。测试夹具单独开启图片能力，不使用生产账号、真实相册或云端对象存储。地点群保留本群地点列表为空的场景，另行提供收藏路线和公开行程。测试代码通过无障碍激活调用聊天输入栏相同的打开方法，之后触发实际 UIKit 分类按钮。

|检查项|实现和验证方式|
|---|---|
|面板切换|[统一容器](../../../../HikingApp/HikingAppClient/Features/MapChat/Presentation/ChatAttachmentPanel.swift) 用一个 UIKit 呈现控制器管理子视图。逐次比对面板、网格实例、面板顶部和底栏可见性。地图离开即卸载，已授权资源列表按分类保留。收藏重新核权|
|遮罩|根视图固定覆盖聊天，只对面板施加位移动画，遮罩只改变透明度。检查退出中间帧根视图纵向变换为零，遮罩边界等于视图边界。减少动态效果开启时改为淡出|
|照片和取景|[相册](../../../../HikingApp/HikingAppClient/Features/MapChat/Presentation/ChatAlbumPicker.swift) 延续三列和跨两行首格。取景使用 SecondCamera，短暂滑过不启动采集，预览层报告可预览后才隐藏占位。离开分类、退后台和相机全屏接管时停止首格采集|
|地图|[地点地图](../../../../HikingApp/HikingAppClient/Features/MapChat/Presentation/ChatAttachmentMap.swift) 打开后先取公开范围。主动选择位置时才请求采样，粗位置经过范围、时效及权限检查。确认后先进入草稿。队伍位置独立走[队伍共享](../../../../HikingApp/HikingAppClient/Features/MapChat/Presentation/ChatTeamLocation.swift)，支持停止与接管|
|网络和缓存|[资源目录](../../../../HikingApp/HikingAppClient/Features/MapChat/Presentation/ChatAttachmentCatalog.swift) 复用公开路线、地点的发现缓存。会话资源摘要按账号运行期、房间、可见版本、查询和页游标隔离，同键合并，摘要有效期 30 秒，最多 20 页。私有收藏正文不进入摘要缓存。失败保留可用内容，显示当前分类的重试入口。公开地点、路线支持远端搜索，个人资源和行程按已加载分页筛选|
|详情与分享|[卡片](../../../../HikingApp/HikingAppClient/Features/MapChat/Presentation/ChatAttachmentResources.swift) 显示可用的距离、爬升、轨迹概览或出发时间、组织者、人数。展开后确认目标会话，提交前复查资源状态与版本。空列表和请求失败分开显示|
|接口问题|[附件接口复核](../附件接口复核.md) 记录修复的地点引用 404 和历史 502、-1009 的排查边界。无法从录屏定位实际生产网关请求|

## 性能与交互边界

- 相册半屏上推，展开后剩余位移交给照片网格。网格回到顶部才下拉收起。资源列表保留自身滚动和下拉刷新，地图保留平移与缩放，非相册分类从顶部标题区拖动面板。进入搜索自动展开，中文组词完成后再更新查询。
- 遮罩固定在聊天上方，拖动时变更明暗。展开停稳时使用系统材质，避免每个滚动帧重建特效。开启减少透明度或减少动态效果时取消背景模糊。分类切换及面板档位变化触发系统选择反馈。
- 低电量、物理内存不超过 4 GiB、严重或危急热状态下只预热可见照片，关闭展开背景模糊和内容横移动画。严重或危急热状态还会暂停首格取景，保留拍摄入口。内存警告释放非当前分类的缓存控制器及照片预热，保留选图和分类搜索词。
- [地点地图实现](../../../../HikingApp/HikingAppClient/Features/HikingRoutes/Presentation/HikingDestinationMap.swift) 按完整边界缩放，收到加载失败回调或 3 秒内未收到完整渲染回调时提供底图重试。标记与边界仍可查看，重试不触发定位，不发送消息。第三方底图能否完整加载取决于设备网络与地图服务。
- 手动选点时从显示坐标转换到项目存储坐标，收到静态位置、集合点及队员位置时转换回显示坐标。测试覆盖武功山与海外坐标往返。队伍精确定位需用户主动选择，大致位置不会自动升级为精确位置。

## 复跑

从 Hiking 工程根目录运行以下命令，使用已启动、允许读取测试照片的专用模拟器。脚本创建独立本地夹具。使用端口 18947，运行结束后清理夹具。

```sh
bash HikingServer/scripts/verify_18k_simulator.sh "$TEST_SIMULATOR_UDID"
```

[双账号联调](../../../../HikingApp/HikingAppTests/Features/MapChat/ChatLocalIntegrationTests.swift) · [面板和相册](../../../../HikingApp/HikingAppTests/Features/MapChat/ChatAlbumTests.swift) · [资源缓存](../../../../HikingApp/HikingAppTests/Features/MapChat/ChatAttachmentResourceTests.swift) · [地图权限](../../../../HikingApp/HikingAppTests/Features/MapChat/ChatAttachmentMapTests.swift)

真机待验收项目包括镜头冷启动、取景恢复、权限弹窗与来电打断、连续快速拖动、键盘与地图手势、低电量与高刷新率设备的帧间隔和内存峰值。模拟器不能证明这些项目达标。
