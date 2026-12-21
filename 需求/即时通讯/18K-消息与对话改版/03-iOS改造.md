# 03　iOS 客户端完整改造范围

配套 [存储结构与读写约束](10-端侧存储与缓存设计.md) 和 [I21–I29 任务](12-本地体验验收与交付.md) 与本章一起交付。

[目录](README.md) · 路径从 HikingApp/HikingAppClient 起，除特别标记，以下文件位于 Features/MapChat。现有工程为 SwiftUI、iOS 26。直接重构现有入口，不并行维护旧页面。新增类型名称为建议。

## 1　逐模块工程清单

|ID|文件或模块|改造内容|完成判据|
|---|---|---|---|
|I01|App/Sources/App/AppCoordinatorView.swift|消息页 large 改 inline，取消 always 搜索抽屉。Toolbar 筛选、搜索、加号，导航注册详情及主页，Tab 绑定新 badge|应用切换标签不重复创建 runtime；登出清空路径、筛选、红点|
|I02|Presentation/HikingMessagesView.swift|提取 InboxViewModel、InboxRow、InboxFilter。拆开服务行和房间行。删除申请分页和每次更新扫描。支持首屏、分页、空态、部分失败、刷新、静音、移出与回滚|S01–28、73–76 无好友审批。搜索与筛选不混入服务行|
|I03|Presentation/HikingInboxStyle.swift|统一名称、时间、回退图、静音角标和草稿高亮。按环境/账号/头像版本隔离图片键|缓存失效不串图，时区跨天与字号变更刷新|
|I04|Application/ChatRuntime.swift|现有 loadThreads 拉完整主列表改为先发本地首屏，按需续页。收件箱摘要、聚合计数、当前房间读水位、过期重连分别维护|刷新并发只有最新代生效，断网不误清全部，不按页面未读数简单求和|
|I05|Presentation/HikingChatConversation.swift|抽离 ConversationRoute、TimelineState、ChatNavigationContext。群名详情、地图按钮、个人主页、菜单分离。移除 ChatMemberCard sheet 和申请额度条。处理首未读锚点、滚动与遮挡|同房间多入口只维护一个会话，会话详情覆盖时停止读回执|
|I06|Presentation/ChatBubble.swift、ChatPresentation.swift|布局统一，连续分组、引用占位、回应、长按、失败重试、撤回。替换 chatIsStranger 的多用途判断|好友标记来自 is_mutual，图片折叠来自 fold_media，输入与回应来自独立能力|
|I07|Presentation/ChatComposer.swift|加入明确图片意图、独立配文、输入法、引用、@、短期位置，统一能力判断。移除多余自绘表情栏|键盘提交与辅助功能动作走同一个 validateAndSend，图片待确认不触发自动发|
|I08|Application/ChatImageDraft.swift、ChatSendQueue.swift|分开本地未确认选择、已确认上传和已提交消息。selectImage 不能在预览态触发 prepareImage 的联网分支。重试前先认领原任务|断点恢复不自动提交未确认草稿，关闭页面不会导致同图两次投递|
|I09|Infrastructure/ChatMediaTransfer.swift、Application/ChatThumbnailBatch.swift、Presentation/ChatPublishedImage.swift、ChatAttachmentPreview.swift|按版本、变体、房间、折叠权限加载。大图预览中撤权即时关闭。过期重签一次，失败显示占位|折叠图无清晰文件预取；退队、换号、失效缓存即清|
|I10|Presentation/ChatArchive.swift|保留日期/作者/地点/仅图，新增正文与位置组合查询、关键词命中、上下文跳转和滚动恢复|查询代际隔离，回到旧查询保留条件。搜索不写 room 已读|
|I11|Presentation/ChatContacts.swift、ChatPrivacySettings.swift|删除申请列表、处理动作及删除好友。保留隐私、举报、黑名单、屏蔽与位置清理。好友行拆主页与消息动作。隐私设置只提交现存字段|交互不触发任何旧请求。陌生人关闭说明明确覆盖范围|
|I12|Features/Profile/HikingUserPage.swift、HikingProfile.swift、CommunityViews.swift、HikingProfileHome.swift|复用访客和本人页，注入可选 ChatContactContext。统一关注组件，展示关注/回关/已关注/互相关注，按授权提供私聊与关系管理|从发布者、社区、聊天回关均刷新同一状态。不可公开者无中间卡|
|I13|Presentation/Map/RecordingLiveControls.swift、HikingLivePeoplePanel.swift、HikingLiveMapChat.swift、HikingChatMap.swift、LiveAvatarLayer.swift|替换记录页 ChatMemberCard 和地图选人路径；地图匿名聚合、主动头像和命名用户分流|点击人物直达主页，聚合先选人。进入主页不停止记录、弹幕或共享|
|I14|新增 Presentation/DestinationChatDetails.swift，复用 Features/HikingRoutes/Presentation/HikingRouteDiscoveryView.swift 中 HikingDestinationDetailView、HikingDestinationDetailContent.swift、Map/HikingLiveDestination.swift|room.destination_id 映射地点，不依赖起始页面有 destination 对象。获取封面、可见头像、设置与记录|从消息、地图、深链进同一地点，失效时不跳到错误地点|
|I15|Presentation/Map/TeamPanel.swift、TeamEntranceView.swift、TeamInviteView.swift、TeamRouteView.swift、Application/TrailTeamSession.swift|把私有 TeamDetailsView 提炼成公共目的地，区分普通计划群、统一队伍、终态。保持邀请、管理、跟线、队长转让及权限|队长功能只在有效权限下出现，结束后不可写，旧成员快照不泄露|
|I16|LocationSharingService.swift、Map/ChatPublicShare.swift、RecordingLiveSession.swift、HikingLiveSharing.swift、NearbyTeamView.swift|每类共享独立 session，聊天 UI 只读服务状态。地图显隐与队内共享分开。结束/退出时撤销对应队内会话|切聊天不更改 GPS 采样；手动停止不因重连自动开启|
|I17|Presentation/OutingConversation.swift、Features/HikePlanning/Presentation/Outings/OutingAPI.swift、Infrastructure/HikingPlanMemberAPI.swift（HikePlanning 下）|复用同行和通知，改“两人约定”文案。服务摘要由 N1 获取，进详情仍用原业务接口，操作完成使摘要失效|拒绝、撤销、冲突与过期即时更新。无额外建队|
|I18|Domain/ChatModels.swift、Domain/TrailTeam.swift、Infrastructure/ChatAPI.swift、ChatSocket.swift|同步全新 schema 与事件，删好友申请 DTO 和幂等分支；增加 N1–N6 类型，明确映射 public_id、contact_id、author_id|与 OpenAPI 样例互解。未识别枚举收敛为不可操作，禁止默认授权|
|I19|Infrastructure/ChatSchema.swift、ChatDatabase.swift、ChatStore.swift|空库初始 schema、持久化摘要、可恢复任务、主动清理、不可见消息墓碑|不转换旧测试库。空库新装、杀进程、重开、注销、磁盘满均有用例|
|I20|HikingAppTests/Features/MapChat、ChatPresentationTests、OutingCalendarTests、UI 测试 target 和工程资源|删旧申请 fixture，补双人互关/回复、详情、可访问性、弱网、冷启动与接口快照|以本目录逐屏表为验收基线，记录模拟器与真机截图|

### 1.1　必须直接改写的判断

- ChatPresentation.chatAllowsSend 当前对非好友使用 remaining ?? 0 再判断大于零，会把已对话或普通回复入口误判成不可发送。改为 room 开放、send 能力、无 muted 且 peer.can_send 均满足时放行。remaining 只负责提示，null 不是 0。
- OutingAPI.outingError 当前在 STRANGER_LIMIT_REACHED 时仍提示加好友。统一替换“暂时不能再发邀请，请等待对方回复”。邀请被拒时仍允许符合条件的普通回复。ChatPrivacySettings.flag 构建请求时只提交 allow_stranger_dm 与 expected_revision。
- ChatContacts 的“删除好友”手势、申请空态和 ChatMemberCard.perform 分支整体移除。成员原有举报、屏蔽、拉黑及发起私聊能力迁移到主页上下文与原聊天菜单，禁止因删除中间卡丢失治理入口。
- 收到旧任务错误不弹出加好友提示。受限时文本保留可复制和编辑的本地版本，等待状态展示无发送按钮，解除限制后恢复。辅助功能提示、单测样例、所有本地化资源、调试菜单和预览数据同步清点。

## 2　单一状态来源

- App 级 ChatRuntime 持有登录代、连接、聚合计数、线程和当前活动房间。视图层不得另建 WebSocket。Presentation 状态仅保存筛选、查询词、锚点、焦点、展开项和来源路由。ChatStore actor 串行操作受保护文件。
- 提议 InBoxItem 使用 conversation(roomID)、planSummary、outingSummary 三个稳定主键。只在排序层合并，服务项不写入 room 表、不响应通用 swipe。第一页立即显示，后续页按键去重。服务摘要按实际时间推进到已加载的排序区间，加载结束再展示更早项。
- ChatPeer 分离 isMutual、hasDialogue、chatMode、remaining、reserved、canSend、reason、foldMedia、relationRevision。不得再用 relationship == friend 作为是否能发图、能否续聊或可读取主页的代理。当前读到的 Peer 权限低于房间 send/image/react 时取交集。
- ContactContext 仅保存 room+author 或 contactID 的来源，不持久化短期令牌。用户主页按来源请求 N2。本人走本人路由。回关后局部先显示忙碌，提交成功后更新共享关系并通知相关页面，仅补缺失字段。失败还原，禁止本地凭单向关注提前标成好友。
- 所有异步结果携带 accountGeneration、roomID、queryGeneration 或 selectionID。请求取消不能代替回调前检查。401 换证一次后仍失败回登录；切号清除导航、任务、订阅、图片、上下文令牌、缓存摘要与计数。

## 3　导航栈和阅读行为

1. 同房间地图与会话沿用 ConversationSession.visiblePages 和共享运行时。进入主页或详情标为遮挡，关闭键盘，不丢文本。切到新私聊前保存原 room、锚点 ID+偏移、首未读、筛选和草稿版本；返回先校验本地登录代和权限，有效则即时恢复，过期或高敏感内容需联网重验，不能假定 activeRoom 未变化。
2. 对话内点人物立即 push 单一主页容器，内部解析来源，禁止先走 sheet。已有 sheet 的地图名单优先在自身 NavigationStack push；若销毁面板，保存原高度和选区。主页私聊指向已有栈中的同一 room 时 pop。深链复用同一去重规则，循环跳转不无限堆叠。
3. 初次进入只建立一个加载任务。首锚点不在当前页时先查本地，确认缺失才通过 N4 加载 context，样式高亮一次，布局稳定后定位。加载更早前保存首个可见 ID 与偏移；图片异步完成、字号变化后保持视觉锚点。建议距离底部 ≤44 pt 视为跟随状态，手动翻阅立即解除。
4. 读取必须同时满足前台、当前 UI、房间匹配、无遮挡、无搜索定位预览、处于实时底部且最新消息可见。沿用 read() 前验证当前提交序列；未到底不提交全房最大值。pending_read 每房间取最大值，服务回执按 revision 单调应用，不因多设备倒退。查看大图和地图不清主列表未读。
5. 跨页实时消息与本地消息按 server_id 优先、client_message_id 次之关联。version 较低忽略。墓碑版本不低于到达内容时拒绝复活。断线重放先按 checkpoint 补事件，缺页仅补缺口，visibility_revision 改变时立即停显受影响内容并按 N6 核验。

## 4　存储与恢复设计

|存储|目标结构与用途|有效期或清理|
|---|---|---|
|thread、checkpoint|沿用 room 主键、水位和权限版本；增加摘要载荷、关系版本与有效性。敏感摘要密封，查询仅用不敏感排序键|首次未验权的受限房间只给通用占位。撤权删除关联行，不能只从数组删除|
|history_page、message、tombstone|分页区分房间、筛选摘要、可见性。消息唯一 server_id、(room,client_id)、(room,publish_seq)，正文及引用受保护|过期清理原文、引用摘录、搜索页、大图和缩略图；保留必要去重元数据|
|draft、image_draft|文字、引用 ID、编辑版本分房间。全屏未确认图仅存本地受保护临时区，不与已确认任务共用自动恢复入口|建议未确认图片退出明确放弃即删，异常终止下次打开只提示重选；不落位置原始采样|
|outbox、transfer|已确认任务以 client_id 唯一，保存不可变意图、来源、阶段、重试、租约、版本和媒体绑定。原请求体提交后保持不变|成功、拒绝、撤权和用户取消分别结算。未知结果只能按原 ID 查证|
|pending_read、media_cache|已读单调，媒体按房间+变体+对象版本+到期时间校验|签名 URL、联系 token 不入日志或持久化。登出销毁，授权变更使旧图失效|
|内存|服务条目、好友列表、关系视图、搜索结果、头像、公开位置|登出、切账号、撤权清理；恢复前台重新校验，离线不显示过期人员位置|

沿用 ChatDatabase 环境指纹+账号目录、Keychain、文件保护、备份排除和 SQL 绑定。重新生成干净的初始建库脚本，一次覆盖测试所需表。丢失数据库密钥时不得用空白内容冒充已发送。仅针对明确的开发沙盒提供重建说明。无自动清理任意用户文件的需求。

## 5　发送执行顺序

1. UI 检查权限和文本，锁住一次提交，复制不可变 payload 与草稿版本。离线允许普通文字排队，位置、过期授权及关系不确定时提示重新确认。未确认图不得申请 OSS 凭证。
2. D1 下明确发送前创建 localSelection，确认后一次持久化本地消息与上传意图。当前 sendPreparedImage 要求已有 mediaID，应拆为确认入队、完成上传后构造 ChatSend 两段，不能仅将 sendOnUpload 设为 false。地图即发沿用显式入口意图。
3. 队列执行前运行 verifyReplay，核验 room、membershipEpoch、itineraryRevision、visibilityRevision、边界和采样时间；再读取最新私聊模式和额度。当前相同任务重放需先查 receipt，不能因刚好用完第 3 条误判已成功任务。
4. 只有确认本地持久化成功才清对应版本草稿。网络超时保留原内容与键，建议退避 1/2/4/8/16/30 秒并加抖动，429 优先 retry_after。连续失败进入手动重试。403、不可恢复 4xx、已失效位置停止自动发送。额度拒绝只保留可编辑文本，解锁后用户主动重新发送。
5. 上传与取消并发先递增本地 generation；已提交则查回执，绑定消息后按消息撤回处理。不可因取消任务未收到回调就宣告远端删除成功。应用恢复时按账号重新认领已确认任务；系统锁屏导致文件不可读则等待解锁。
6. 事件到达时刷新受影响关系与 Inbox。若已从 requests 进入 main，当前聊天不中断，返回路径找不到原行时回主列表，避免重复显示。关注回执、Socket 与发送回执乱序按各自 revision 处理。

