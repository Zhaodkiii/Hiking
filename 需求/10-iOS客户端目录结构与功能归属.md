# Hiking 客户端目录结构与新增功能归属

适用工程为 HikingApp/HikingApp.xcodeproj。沿用客户端已有的按业务功能分组方式，徒步功能集中在 HikingAppClient/Features/HikingRecording。本次以[活动记录与评价 PRD](09-徒步活动记录评价与回看产品需求.md)中的结束保存、评价、照片及历史回看为交付范围。

## 目录与职责

    HikingApp/
      HikingAppClient/
        App/                         五标签导航、全屏入口和应用级依赖
        Core/                        多个功能共用的现有服务与 UI
        Foundation/                  通用工具
        Features/
          HikingRecording/
            Domain/                  活动、轨迹及评价值模型
            Application/             定位会话、结束保存、评价与草稿操作
            Infrastructure/          SQLite、迁移、照片原件和缩略图读写
            Presentation/
              Recording/             徒步标签入口、全屏 Apple 地图、系统 sheet、定位隐私
              Review/                评价编辑、星级选项、中文输入、系统选图和封面
              History/               完成后的页面流转、历史列表与活动详情
      HikingAppTests/
        Features/                    依照现有测试目录放置功能回归测试

## 新增功能如何放置

| 修改目的 | 归属与实例 | 检查方式 |
|---|---|---|
| 新增可保存字段 | Domain 定义值与默认值，Infrastructure 负责兼容已有本地数据；Application 向页面暴露操作 | 旧轨迹无评价也能正常打开，更新评价不会覆盖点表 |
| 新增一次用户操作 | Application 对活动 ID 执行操作；结束、保存评价、保留草稿、放弃修改各有明确的结果 | 确认结束只提交一次；关闭评价后仍可在历史找到同一活动 |
| 新增页面或局部控件 | 按入口放入 Recording、Review 或 History；跨入口的详情页由 History 维护 | 从结束流程和历史入口打开相同活动时，展示同一份照片、评分和统计 |
| 新增本地文件 | Infrastructure 决定路径与文件生命周期，页面仅持有附件 UUID，使用缩略图渲染列表 | 删除封面后能递补；取消编辑不会清掉正式评价引用的照片 |
| 新增应用级入口 | 在 App 注册 Tab 或全屏路由，将会话传入功能页面 | 收起地图并返回后保留会话；徒步记录无需触发登录 |

Xcode 的 HikingAppClient 文件夹同步到应用 target。新增 Swift 文件放入上述实际目录即可。某个录屏样式的控件只供评价使用时，先放 Review；出现跨功能的真实调用方，再考虑复用 Core。客户端模块内不引入服务端模型、上传队列或 OSS 凭据。

## 本次数据路径

1. Recording 的结束确认调用会话的 finish()。SQLite 成功写入结束时间后才返回已保存的活动，由 History 的完成流程打开评价。
2. Review 编辑 Domain 的评价值。照片从系统选择器读入，Infrastructure 保存在 Application Support/HikingTracks/Photos/<活动 ID>/<照片 UUID>/ 下。SQLite 保存附件顺序及封面 UUID。
3. 草稿与正式评价分开。用户保存正式评价后，详情按活动 ID 读取本地数据。旧活动没有评价或照片时，详情仍展示轨迹与统计。
4. 重启后通过历史列表或“上次活动”打开同一详情。更改评价沿用相同编辑页，删除活动清理其评价和所属附件。

## 本期边界

功能对齐 PRD 的 A09、R01–R09 及 D01–D04 的本地回看场景。年度汇总、分享、历史线路关联编辑和离线地图包等仍按 PRD 的独立条目安排。本期验收重点为保存活动后跳过或提交评价、添加与移除照片、设置封面、重新打开详情，以及删除和存储失败时的数据一致性。

## 记录地图与导航

| 文件 | 职责 |
| --- | --- |
| Domain/HikingElevationProfile.swift | 保存海拔剖面的距离、海拔与分段边界，供实时记录和恢复共用 |
| Domain/HikingRouteProximity.swift | 按有效线段估算当前位置到参考轨迹的最近距离 |
| Presentation/Recording/HikingMapSurface.swift | 原生 MapKit 地图、相机跟随、指南针、参考线与地点标记 |
| Presentation/Recording/HikingMapPlaces.swift | 地名搜索、搜索结果选择与 Apple 底图缩略图 |
| Presentation/Recording/HikingElevationChart.swift | 绘制海拔曲线和坐标轴，提供底卡预计日落指标 |
| Presentation/Recording/HikingRecordingView.swift | 管理系统 sheet 的高度、线路预览、活动指标和记录操作 |
