# 01 iOS 应用架构与本地状态

[总入口](README.md) · [SQLite 初始结构](契约/ios.sqlite.sql) · [消息协议](03-通信协议与联调.md)

## 1. 本次需要改动哪些地方

现有 [AppContainer.swift](../../../HikingApp/HikingAppClient/App/Sources/App/AppContainer.swift) 通过 AppCoordinatorDependencies.makeDestinationAPI 和 makeHikingOSSContext 组装依赖。[AppCoordinatorView](../../../HikingApp/HikingAppClient/App/Sources/App/AppCoordinatorView.swift) 已有 .messages、各 Tab 独立 NavigationPath 和换号清栈逻辑。[HikingMessagesView](../../../HikingApp/HikingAppClient/Features/MapChat/Presentation/HikingMessagesView.swift) 目前只包含登录、行程通知和分类空态。以下均为新增设计。

| 文件（相对于 HikingAppClient） | 变更 | 责任与边界 |
|---|---|---|
| App/Sources/App/AppContainer.swift | 增 makeChatRuntime(accountID) | 注入 baseURL、现有 AuthTokenProvider、当前账号检查闭包、受保护目录与时钟。只给正式账号构造 |
| App/Sources/App/AppCoordinatorView.swift | 持有一个 ChatSessionHost，按账号和服务器身份启动 | 监听 scenePhase、登录态、网络和令牌失效；所有入口共享同一运行时，不能由每个 Tab 各建连接 |
| App/Sources/App/Architecture/ChatAssembly.swift | 组装工厂和依赖 | 注入 fake transport、测试时钟、内存存储，防止预览访问真实账号 |
| Features/MapChat/Domain | ChatRoom、Message、ChatEvent、MediaPhase、DeliveryState、AccessScope、PublicPresence | Swift 值类型和枚举，不引用 SwiftUI、ORM。unknown(kind,version) 作为可显示类型 |
| Features/MapChat/Application | ChatRuntime、RoomSync、SendQueue、ReadCoordinator、ShareCoordinator | 每个账号一个 Runtime，每个打开的房间一个同步任务，outbox 独立于页面生命周期 |
| Features/MapChat/Infrastructure | ChatHTTP、ChatSocket、ChatStore、ChatMediaTransfer、ChatClock | 承载网络、序列化、SQLite、文件、网络时间校准。已有 HikingTrackStore 与聊天隔离 |
| Features/MapChat/Presentation | InboxModel、ConversationModel、Timeline、Composer、PublicMap、TeamMap、ContactSheet | @MainActor 只负责页面状态和导航。列表与地图弹幕消费同一消息集合 |
| Features/HikingRoutes/Presentation/HikingDestinationDetailContent.swift | 概览与章节栏间插入 DestinationChatPreview | 仅查询当前 destination_id 的摘要。关闭或未部署时隐藏，不能影响路线列表 |
| Features/HikePlanning | 计划详情增加队伍群入口 | 用 plan.uuid 解析 room，不按 route_id 推断成员。退出或重确认触发权限刷新 |
| Features/HikingRecording | 只读位置适配器与可选头像图层 | 复用现有记录会话，不能从聊天修改轨迹采样、暂停、结束状态 |
| HikingAppTests/Features/MapChat | StoreTests、ReplayTests、QueueTests、AccessTests、MarkerTests | 固定时间与假网络，覆盖乱序、撤回和切号；地图与后台传输另做真机测试 |

~~~mermaid
flowchart TD
    Host[AppCoordinator 和 ChatSessionHost] --> Runtime[按服务器和正式账号隔离的 ChatRuntime]
    Screen[Inbox / Conversation / 地图弹幕] -->|用户动作| Runtime
    Runtime --> Sync[RoomSync]
    Runtime --> Queue[SendQueue]
    Runtime --> Share[ShareCoordinator]
    Sync --> HTTP[ChatHTTP]
    Sync --> Socket[ChatSocket]
    Queue --> HTTP
    Queue --> Media[ChatMediaTransfer]
    Media --> OSS[私有 OSS]
    Share --> HTTP
    Sync --> Store[(ChatStore SQLite)]
    Queue --> Store
    Store -->|提交后发出快照| Screen
    Share -->|仅内存临时位置| Screen
~~~

## 2. 对外接口与线程约束

以下为拟定边界，类型名与实现同名。网络 DTO 与 Domain 分离。公开 ID 映射 UUID，序号从十进制字符串安全解析为非负 Int64，越界报协议错误，禁止用 Double 解析。时间兼容带和不带小数秒的 UTC。DTO 对 snake_case 键显式 CodingKeys，避免 ID 与 Id 拼写不一致。

~~~swift
protocol ChatTransport: Sendable {
    func inbox(_ query: InboxQuery) async throws -> InboxPage
    func openRoom(_ id: UUID) async throws -> RoomDetail
    func history(_ request: HistoryQuery) async throws -> HistoryPage
    func changes(_ request: DeltaQuery) async throws -> EventPage
    func send(room: UUID, command: SendCommand) async throws -> Receipt
    func receipt(room: UUID, clientID: UUID) async throws -> Receipt
    func updateThread(room: UUID, mutation: ThreadMutation) async throws -> ThreadRow
}
protocol ChatStorage: Sendable {
    func watch(room: UUID) async -> AsyncStream<TimelineSnapshot>
    func enqueue(_ draft: FrozenCommand) async throws -> UUID
    func merge(_ receipt: Receipt, scope: SessionScope) async throws
    func apply(_ page: EventPage, expected: Checkpoint) async throws -> Checkpoint
    func revoke(room: UUID, generation: Int64) async throws
}
~~~

- ChatRuntime、ChatStore、ChatSocket、SendQueue 各自为 actor。Actor 在 await 期间可重入，网络返回后必须比对 SessionScope(serverFingerprint,accountID,loginGeneration)、roomGeneration、请求 ID。取消 Task 不能代替检查。
- ChatStore 持有一条串行 SQLite 写连接。写事务内不 await；成功提交后发快照。界面只订阅缓存状态，不在 HTTP 回调、Socket 回调和本地数组中分别插气泡。订阅终止释放观察者。高频变更按一帧合并，终态失权直接覆盖。
- 账号根启动过程为核对正式会话 → 创建账号目录并升级数据库 → 重新校验待办账号 → GET inbox → 恢复未决回执和已打开页面 → 在前台创建本人订阅。打开房间前须拿到当前 capabilities，不依据缓存允许发送。
- 切号、被顶下线时先增加 generation，停止共享、关闭连接、取消旧账号网络和媒体任务、清屏和导航栈、关闭旧数据库。按退出策略清除草稿及受限缓存。底层任务晚到不得用新令牌续传旧数据。重登原号先拉服务器状态，不能复用上一次授权。
- 退后台停止公共头像，关闭聊天长连接，保存编辑器和水位。队伍共享遵守记录权限与行程时限，不能用聊天心跳续期。回前台重新鉴权后核验失效、处理回执、恢复房间；不重放弹幕。
- 深链内部采用 ChatRoute.room(roomID,anchorID?)、destination(destinationID)、team(planID)、profile(roomID,authorID)。通知仅携引用。登录后重新解析，跳转失败回到原入口。地图进入详情在来源导航栈 push，通知走消息栈，避免生成重复连接。

## 3. SQLite 与文件目录

目录为 Application Support/MapChat/{不可逆服务器标识}/{accountID}/。库名 chat-v1.sqlite，子目录 drafts、outbox、cache/thumb、cache/display。文件路径只存受控相对路径。完整结构见 SQL。数据库及 WAL、SHM 与文件目录应用数据保护并排除备份。数据库文件权限和敏感列加密分别处理，草稿、冻结请求及正文使用受账号密钥保护的 BLOB，密钥由 Keychain 管理。不得把签名 URL、令牌、连续坐标或精确点写到普通日志和分析缓存。位置卡若需落盘只进入受保护 payload。

| 表 | 主键和数据来源 | 写入与清理 |
|---|---|---|
| thread | room，来自详情或 inbox | 只接收更新 revision；未关注且从地点进入的会话也先建本地行。权限过期清摘要、图片与历史 |
| message | local_id 为稳定 SwiftUI 行 ID，server_id 全局唯一，room+client_id 唯一 | 本人使用发送 UUID 作为 local_id，远端使用服务端 UUID。回执与事件合并时始终保留原行 ID |
| checkpoint / history_page | 房间已扫描水位与按筛选签名的历史游标 | 分页不会改变实时水位。只有首屏一致快照或整批事件成功落地才能推进水位 |
| tombstone | room+server_id | 撤回时保留无正文版本，屏蔽使用可见性修订重建。清理墓碑前清除更老分页和过期网络请求 |
| outbox / transfer | client_id 与 client_media_id | 事务保存消息及任务。媒体记录存相对路径、校验值、处理代次，已发布清文件与任务 |
| draft / pending_read | 房间隔离 | 草稿不保留可重复位置授权。已读只合并最大待报序号，服务成功后条件删除 |
| media_cache | media_id + variant | 服务器失效、撤回、退队、切号立即摘除索引并删文件；过期和容量淘汰只影响聊天目录 |

数据库打开时逐次启用外键；首次执行初始结构。后续按 user_version 逐级迁移，失败回滚并暂停发送，不得静默删库丢草稿。磁盘不足先清可再下载图片。写草稿附件先落本机临时文件，改名进入出站目录后再写 SQL，启动时清理未被引用且超出宽限期的文件。删文件失败记清扫待办，不延迟页面隐藏。

## 4. 发送队列与崩溃恢复

| 当前阶段 | 接下来执行 | 成功后 | 失败后 |
|---|---|---|---|
| editing | 校验目标、正文、图片、位置预览、额度；冻结权限上下文 | 同一事务写 message+outbox，有图加 transfer | 本地保存失败不清空编辑器 |
| queued | 文本直接提交；图文按 client_media_id 申请 media_id | 写入不可变发送体和请求摘要，进入 submitting | 同媒体键重试，不能重新生成图片 |
| submitting | POST messages，Idempotency-Key=client_message_id | 201 或重放已发布走 merge；202 进入上传或等待 | 已发出但无回执转 uncertain |
| uncertain | GET receipts/{C} | 有结果跟随其状态；404 重新核对输入有效期后复用原键 | 超时保持确认中，不换 ID |
| uploading | 本机文件直传 OSS，进度仅本人可见 | 调 complete，收到处理状态转 processing | 先确认是否已经传完；签名过期再 renew |
| processing | 私有 receipt.changed 或前台按 2、5、10、30 秒查回执 | published 合并消息和服务器时间，删除任务 | rejected 释放待办并显示原因，换内容新 C |
| cancel_requested | 已受理调用 DELETE message，回执未知先查；未绑定才删除媒体 | 服务端终态后清理 | 离线保留取消意图，禁止继续自动提交 |
| revoked / expired | 停止任务和读取，清理 UI、附件及本地授权 | 只保留必要非内容标识 | 不自动恢复发布 |

同房受理按本地排队顺序发出，已受理的图片不阻塞后续文字。不同房间可并行，初值全局最多两个媒体传输。每次认领写 lease_until_ms 与 generation，崩溃后先对账，旧代次回调不能推进阶段。读超时指数退避并加抖动，连续 5 次转人工恢复；超过 5 分钟且未受理的内容再次确认，改变位置或内容时先确定原键未成功，再生成新键。已受理内容继续查原回执。

**合并算法**　按 server_id 查询，再按 (room,client_id) 找本人占位。收到本人推送缺 client_id 时查原回执，不能用相同文字和时间猜测。如果已经有两行，在一笔事务里保留本地行，先删除重复远端行再写 server_id。仅较高 version 能覆盖内容，相同版本可补充本机缺的服务端标识。tombstone 版本更高或相等禁止复活。未受理阶段的 client_id 只有本人可见，服务端对他人剥离。

## 5. 页面与本地数据联动

| 页面 | 首次进入 | 交互与退出 |
|---|---|---|
| Inbox | GET inbox?folder=main，另拉 requests。游客点登录 | 置顶与最后可见发布时间排序，静音不增 Tab 角标。分类切换请求带查询代次，失败保留重试 |
| Conversation | GET room → history → 订阅与补差 | 首次定位未读行。上翻记录首行 ID 和偏移，插入历史和图片布局后恢复。真正可见且前台才推进已读 |
| DestinationPreview | 登录后 GET rooms?destination_id | 无授权只展示开放状态；进入后同一 room_id 在地图与列表切换，不重复查询不同会话 |
| PublicMap | GET avatar-shares 与 presence 并行 | 独立最新状态，不写 SQLite。18H 头像簇点击展开，移出历史时重新验时间。连接失败移除过期头像 |
| TeamMap | GET teams/{P}/room → positions | 检查成员修订、锁定线路、时效。退队清点和卡片，个人记录继续。回看不订阅实时点 |
| Profile / DM | 从可见作者取 card，再 POST direct | 以 peer.remaining 展示额度。quota.changed 重新 GET room，不在客户端自行重置 |

## 6. 客户端首轮单元测试

每例使用单独临时库和冻结时钟。模拟 WS 先到 / HTTP 先到 / 同键重复，均只得到一个 local_id。写入事件中途抛错后水位不前进。失权后回放旧分页不会出现正文。重启恢复 uncertain 时向 fake transport 断言先调用 receipt。切账号时让旧图片延迟 3 秒返回，断言新库无新增记录。动态字体和键盘测试用 1000 条消息，连续插 50 张预知比例的图，核对阅读锚点及无重复气泡。
