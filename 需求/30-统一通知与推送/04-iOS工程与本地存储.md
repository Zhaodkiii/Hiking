# 04　iOS 工程、离线数据与生命周期

[总纲](README.md)　·　[工程台账](台账/工程改造.csv)　·　以下为目标实现。当前配置进度以 00 为准。

## 4.1 文件级工作包

|编号|阶段|归属及路径（相对 HikingAppClient）|动作与职责|关键验收|
|---|---|---|---|---|
|I01|1|HikingApp.entitlements、../HikingApp.xcodeproj|配置主应用签名，持续集成提取实际 aps-environment|开发/生产不串用|
|I02|1|App/Sources/HikingAppApp.swift、Features/HikingRecording/Infrastructure/HikingBackgroundPhotos.swift|沿用现有代理，启动阶段注册通知委托及类别，桥接回调|照片后台完成回调仍执行一次|
|I03|1|App/Sources/App/AppContainer.swift、Architecture/AssemblyProducts.swift（同级 Architecture 子目录）|通知装配拆为本机权限、传输、展示、路由服务，依赖可注入|进程内仅一个代理和注册协调器|
|I04|1|App/Sources/App/DeviceRegistrationCoordinator.swift、Core/Networking/SupportAPIs.swift|删除普通设备登记中的推送字段，保留设备画像|游客登记不覆盖用户端点|
|I05|1|Core/Device/Application/DeviceRegistrationSubmittedSnapshot.swift|去掉凭据摘要对普通画像的影响，新增独立 push snapshot|重试不丢令牌更新|
|I06|1|Core/Notification/Application/PushRegistration.swift（新）|权限读取、token 回调、重试、环境核对|回调早于登录也能绑定|
|I07|1|App/Sources/App/AppSessionStore.swift、Core/Networking/AuthTokenProvider.swift|动作绑定会话代，明确登录会话失效立即清退，断网或超时保留本机登录态|同账号重登旧请求仍作废|
|I08|1|Core/Networking/Logging、Foundation/Logger.swift|端点及动作请求禁正文、URL 参数、原始令牌|控制台和崩溃报告都不得含凭据|
|I09|2|Core/Notification/Application/PresentationArbiter.swift（新）|统一前台 WS、APNs、HTTP 展示判定和去重|同 ID 乱序三路只显示一次|
|I10|2|Features/MapChat/Application/ChatRuntime.swift|处理变更序号、单飞同步、可见回执、撤权|后台停止原长连，前台补差|
|I11|2|Features/MapChat/Infrastructure/ChatSocket.swift、ChatAPI.swift|新增变更提示及通知同步 API，媒体和历史仍经原接口|断线不丢数据，未知帧可恢复|
|I12|2|Features/MapChat/Infrastructure/ChatDatabase.swift、ChatStore.swift|存储系统通知映射、已读边界、撤权标志|事务回滚游标不前进|
|I13|2|Features/MapChat/Presentation/HikingChatConversation.swift|会话可见判断、提及结构化输入与只读限制|图片遮挡时不推进已读|
|I14|3|Features/HikePlanning/Presentation/MyPlans/HikingPlanNoticesView.swift|通知中心与行程共用读状态，改期对比和重确认入口|标读后两处同步|
|I15|3|Features/HikePlanning/Presentation/Outings/OutingInboxView.swift|邀请定位、刷新终态、操作幂等|竞态显示最新结果|
|I16|3|Features/MapChat/Application/TrailTeamSession.swift|申请、队长交接、改线和结束按最新权限恢复|不得自动接管队伍或变更导航|
|I17|3|Core/Notification/Application/LocalReminderScheduler.swift（新）|闹点重建、移除、时区变更，维护请求镜像|时间变化后旧闹点不可继续执行|
|I18|4|App/Sources/ContentView.swift、App/Sources/App/Architecture/RouteCoordinator.swift|清除任意 URL 提示，解析通知路由并与 GPX、队伍链接及实时活动协调|非法链接不打开，导入流程保留|
|I19|4|App/Sources/App/AppCoordinatorView.swift|登录门禁、原生栈、消息 Tab 与桌面角标统一管理|普通聊天冷暖启动均到消息列表，其他业务最多打开一层目标页|
|I20|4|Core/Notification/Infrastructure/NotificationDatabase.swift（新）|账号分区服务通知、增量、待提交、版本和过期清理|重启从本地恢复|
|I21|5|Features/MapChat/Presentation/HikingMessagesView.swift|统一通知入口、分类未读、部分失败提示|R/N/P 不重复并入 M|
|I22|5|Features/Profile/HikingProfileHome.swift、Features/Notifications（新）|设置、分类偏好、隐私、时段、自检、中心与详情|系统设置返回重查，离线可恢复|
|I23|5|Core/Notification/Infrastructure/NotificationInboxStore.swift、NotificationQueue.swift|本机反馈与业务收件分离，废弃无账号 JSON 收件作为业务来源|队列溢出只影响提示，不丢事实|
|I24|5|App/Sources/App/Notification/NotificationHostView.swift|多个全屏容器共用展示权，声音和触感统一裁决|不会出现两张相同横幅|
|I25|6|Core/Notification/Application/NotificationActionHandler.swift（新）|动作验证、回复持久化、失败呈现和幂等恢复|离线/超时不显示假成功|
|I26|6|Features/MapChat/Application、Core/Device|跨端清理 delivered 卡片、读取设备会话列表|退出一端不清另一端数据|
|I27|7|Features/Notifications、Core/Notification/Infrastructure/NotificationMetricsStore.swift|运营同意、互动入口、脱敏统计|拒绝营销不记录营销行为|
|I28|1|../HikingAppTests 与独立 UI 测试目标|权限代理桩、故障注入、真机白名单脚本、快照和无障碍检查|开发包与分发包分别签收|

## 4.2 端点登记状态机

权限、设备 Token、账号会话、服务端登记是四条独立状态。任何一项变化触发同一个 actor 重算，持有不可变 accountID/sessionGeneration/environment/installID 快照。只有状态发生变化才提交。系统授权有 notDetermined、denied、authorized、provisional、ephemeral、unknown，逐项保存 alert、sound、badge 是否可用。unknown 保守停外发并记录 SDK 版本。游客不弹权限框。登录后按真实授权刷新远程注册，用户主动请求与系统回调顺序无关。

|事件|状态迁移及写入|不得发生|
|---|---|---|
|启动、回前台|委托提前装配，读取 settings；启动按系统建议重新注册，返回前台仅在权限变化、缺令牌或失败时重试|依靠上次缓存 Token 作为本次系统注册成功证明|
|收到 APNs Data|每个字节转两位小写十六进制，保留前导 0，不假定固定长度。Token 只保留在当前内存，持久化本次已确认指纹和版本|打印完整回调、写 UserDefaults 或把 Token 用作用户身份|
|登录先完成|无令牌可先报告授权状态，不写空串，等回调后提交完整绑定|把授权成功显示成推送已连接|
|同令牌重复回调|同安装、账号代、环境和授权摘要一致时合并，按服务端租约到期前刷新|每次打开页面重传|
|令牌轮换或账号切换|新代次 upsert，撤销旧绑定及其待发任务，丢弃迟到结果|旧 410 覆盖新令牌|
|注册失败|网络失败在 5、30、120、600 秒带抖动重试，最长 1 小时一次，回到前台或网络恢复可提前单飞重试|签名失败无限轮询、阻塞登录、偷偷请求新授权|
|用户关闭系统提醒|立即同步 disabled，暂停新调度并移除本机未触发提醒；重新开启重新注册|删除聊天、私自修改账号主题|
|退出或强制失效|先使本机 generation 失效，在线退出在服务端事务撤销端点；离线本机拒绝后续路由，恢复后按解绑专用凭据提交撤销|保留旧内容等待下一账号查看|

## 4.3 本地数据具体设计

复用 ChatDatabase 的账号目录、加密与数据库串行访问方式。通知中心独立存储服务数据，不复制聊天正文、语音图片、用户头像 URL、坐标或签到信息。使用 Application Support 下按服务域、环境、账号隔离的数据库，排除备份，文件保护与现有聊天一致。页内明文模型在锁屏、退登和权限失效时销毁。写失败必须回滚并提示，禁止把受保护文件打不开解释成数据库损坏。

|表|主键与字段|更新与清理|
|---|---|---|
|notice|notice_id；group、source_ref、entity_rev、sort_time、read_at、hidden_at、visible_until、sealed_summary、route_ref、change_seq|按 group + sort_time + id 倒序索引；版本只能前进，撤权立刻删载荷|
|notice_sync|scope；cursor、snapshot、next_page、verified_at、server_offset、counter_rev、M/R/N/P|和本次变更同事务提交；不同域 cursor 独立，较低计数版本拒绝覆盖|
|notice_pending|op_id；kind、target、upper_bound、expected_rev、sealed_body、session_epoch、attempt、next_at、expiry|已读向上合并，偏好按字段合并，动作不写明文。成功删，终态转失败展示|
|notice_presented|event_ref + endpoint_generation；presentation、claimed_at、system_request_id、source_ref、read_upper、expires_at|应用内唯一插入裁决；至少覆盖最大重放窗口，7 天清理。对照系统已投递列表修正|
|notice_reminder|account_scope + plan_ref + slot；time_rev、scheduled_at、zone、request_id、state|系统已排请求和本机表双向核对，改期先撤旧再建新，不丢失败态|
|notice_prefs|scope + key；local_override、server_rev、sync_state、updated_at|离线收紧即时，放宽待确认。继承是独立值，不能等同于开|
|pending_route|安装内单条受保护记录；opaque_ref、account_scope、created_at、expiry|仅需解析的目标保留至 10 分钟或更早业务截止，消费或换号清除，不保存任意 URL；普通聊天不暂存会话目标|

- 首屏读取 30 条，滚动距末端 6 条预取；一次只允许一个相同游标请求。列表刷新用稳定 ID 和增量 Diff，以首个可见行及偏移为锚。快速切 Tab 3 秒内已核验无脏标记不重复加载；收到真实新版本绕过短缓存。内存只留最近 3 页展示对象，图片沿用受权缓存。
- 首次 bootstrap 固定快照上界。已有本地数据先显示，再增量。拉取期间收到新帧设置 dirty，提交后再追一轮。游标 410 触发一次重建，临时表完成再替换，不清未提交动作或聊天历史。令牌相同且无变更不重写整页。重复 next_cursor 停止并告警。
- 未读保存按账号版本单调。未分页完用服务端全量 M；完整后对账。缺口先补差，再至多一次重建，60 秒内限制自修复。客观撤权优先于视觉连续性。已读回执更新会话与计数在同一事务，不以推送 seq 替代 HTTP 扫描水位。
- 服务摘要本机默认留 90 天或最近 2,000 条，先淘汰已读，超限未读可分页找回。业务保留更短时跟随业务，聊天保持 30 天现状。磁盘紧张先清图片与已读摘要，不丢草稿或待提交项。退出销毁账号缓存密钥，卸载重装凭新安装 nonce 重新核验。
- 本地闹点取已确认的 UTC 时刻减提前量；夏令时重复按实际时间点只排一次。仅排未来最近 32 项，其余每次前台补排并显示“未排入本机提醒”。用户撤销、改期、取消、离队、退出需按 ID 移除。离线可能无法及时撤销，文案不含地点，打开必须重新确认。T−24h 归远端，T−2h 归本机，禁止同档两端重复提醒。

## 4.4 通知回调与动作

1. `willPresent` 先判断账号与时效，分派到展示裁决器；由 App 接管时返回空展示选项，系统展示和应用 Banner 二选一。代理完成回调每次恰好执行一次，不能等待耗时历史下载。场景不活跃用系统策略。
2. `didReceive response` 只解析已登记的类别、动作和引用；拒绝畸形或未知 payload。普通聊天默认打开与前台横幅共用主线程入口。解锁并读取本机当前账号后直接选中消息 Tab、退回列表根页，取消旧详情跳转，不等 U08、登录联网复核或地图初始化，不提交已读。用户手动选中会话后才允许按权限定位。其他业务照常解析，后台动作先安全持久化，再尝试有限耗时处理。结束回调之前确保命令可恢复，进程被回收不生成新命令 ID。
3. 回复仅文字，去空白后至少一字，取现有消息上限与 500 字素较小值。每次动作生成并持久化 client_message_id，按动作令牌加动作实例去重，转现有 ChatSend / outbox。超时先查回执，不私自转换成新消息；禁发时展示失败，退出后不再发送。
4. 显式标已读最多推进到 token 关联的可见 publish_seq，严禁直接读到服务端当前末尾。旧通知到达时若已读则静默清理。取系统 delivered 请求，按本地映射及 payload 引用匹配，再删除已确认失效卡片，不假定 apns-id 即系统 request identifier。
5. 端点申请、消息下载、点击追踪分别失败互不阻塞。禁止要求用户保持 App 常驻。锁屏、后台挂起、被杀时系统是否呈现不可保证，重开后以增量同步恢复。
