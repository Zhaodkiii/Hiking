# 04　Django、数据库、实时与后台改造

配套 [N6 账号增量与房间边界](11-增量同步与去重协议.md) 和 [B15–B19 任务](12-本地体验验收与交付.md) 与本章一起交付。

[目录](README.md) · [关系规则](00-回复解锁与互关好友.md) · [接口](05-接口增量.md)。路径相对 HikingServer。所有新增列和服务名为研发目标。未上线，直接收敛为单套新模型和协议，不安排历史数据处理。

## 1　模块级工作分解

|ID|范围|现状与目标|
|---|---|---|
|B01|map_chat/models.py、hiking_routes/models.py|好友从两条 HikingFollow 派生。Pair 仅保留房间配对和互动事实。移除好友申请及独立好友状态。详见数据字典|
|B02|hiking_routes/profiles.py、community.py|Follow.put/delete 与用户主页、发布者、关注列表、粉丝列表统一计算 following、follows_me、is_mutual。保持公开范围和账号限制。互关不要求已有私聊|
|B03|map_chat/social.py|保留 lock_pair、合法来源、私聊、屏蔽和黑名单。抽离统一关系服务。移除好友审批、冷却、删除好友与申请通知。friends 从双向关注连接得到，不以 Pair 存在为前提|
|B04|map_chat/core.py|校验房间、内容、成员版本、双向 Deny、禁言和接收策略。write 不能再用 friend_state。新联系门禁、普通回复、持续对话由同一策略输出，避免各模块自行判定|
|B05|map_chat/rooms.py|房间 Peer、capabilities、首未读定位、主列表 badge、稳定分页、隐藏语义与服务摘要。room.team.members 与 trail.snapshot 使用同一隐私过滤。线程装饰仅当前页|
|B06|map_chat/messages.py|reserve、publish、settle、回执、回应、撤回和筛选统一。限制判定在幂等命中后，普通消息实际发布时原子解锁。新增房间内可见搜索与锚点|
|B07|map_chat/media.py、tasks.py|allocate、renew、complete、对象绑定、异步处理与最终发布全部复核。分配不扣聊天条数，进入消息处理后预占。拒绝、取消和清理释放预占|
|B08|hiking_plans/direct_pairs.py、outings.py、extras_models.py、通知视图|两人邀请调用 publish，必须识别 extension.outing。邀请与普通回复分开计算。复用可见通知与邀请选择器，产生两个独立摘要并处理变更通知|
|B09|map_chat/trail.py、lifecycle.py、discovery.py|统一队伍快照、计划终态、改线、退队、成员版本、队长权限与附近展示，停用账户时清理会话访问及联系令牌，不再处理申请表|
|B10|map_chat/sharing.py、地图服务|匿名、主动头像、队伍共享、定位预览、静态点独立授权。公开列表与个人主页解析必须复查有效会话。停止共享优先于开关和读请求|
|B11|map_chat/socket.py、ws.schema.json、core.emit/notify_user|移除 friend.requested，更新 relationship.changed、inbox.changed 和失效消息。按用户推送小型变更，事务提交后发，断线重同步走 HTTP|
|B12|map_chat/openapi.json、urls.py、hiking_server/urls.py|运行时 OpenAPI 同时生成路由和执行校验。新增操作必须显式分派，移除旧 operation 与类型。更新契约文档、脚本与两端 fixture|
|B13|map_chat/moderation.py、backoffice、backoffice-web/src/views/MapChatView.vue|案件处理、禁言、隐藏、限制、审计继续复用。移除申请相关枚举依赖，核对详情字段脱敏。客服不得手工设好友或替用户解锁|
|B14|management/commands、scripts/verify_map_chat.py、部署参数、测试|更新 im_loadcheck、契约校验、演示数据、测试启动指南。移除旧请求及好友审核样例，加入互关、回复解锁、跨端事件与回执校验|

## 2　目标数据字典

|实体|字段、约束与写入方|读取与一致性|
|---|---|---|
|HikingFollow|复用 follower_id、target_id 有向唯一及非本人约束。新增 created_at 时间用于互关排序。仅关注业务写入|反向 exists 计算互关，按两个方向中较晚时间倒序和稳定用户键排序。增加 target_id、follower_id 复合索引前核对执行计划|
|Pair|保留 uuid、user_low < user_high、唯一账号对、revision。删除 friend_state、friend_since。新增 dialogue_opened_at 可空时间|首个有效普通回复事务只写一次。两向事实不能由联系人标签或保留期内消息临时推算|
|DmQuota|每 pair+sender 唯一，used 改为首发保护计数 0…3，含互关期间单向发布，饱和至 3。reserved 为尚未结算的受限任务数，version 单调|used>0 表示有过主动联系。约束 used ≥0、reserved ≥0、used+reserved ≤3。对话成立后不再增加，保留足够事实。非互关且未解锁时才按本方向阻断|
|DmReservation|message 一对一，pair、sender、generation、state=held/used/released|仅受限任务预占。对话成立或互关释放两侧未结 held，再次发布时重新计算。发布路径不得因已释放跳过双向事实|
|Inbox|user+room 唯一，folder、pinned、followed、last_read_seq、hidden_until_seq、revision。将提醒偏好明确为 default/mute/notify，响应 muted 为计算值|default 在 requests 静音，在 main 提醒。用户明确选择优先。文件夹变化不清 read 或 hide，不重写其他偏好|
|Room / Author|Room.pair 一对一，地点与计划各自唯一房间。Author.public_uuid 仅当前 room 有效|不得把 author UUID 当 public_id，禁止暴露账户主键、电话号码、定位令牌|
|Message / Event|保留 client_message_id、request_hash、version、publish_seq、extension、expires_at、可见版本|已发布可见消息作为搜索来源。30 天内容过期并不清 Pair 解锁事实。删除消息时同步使引用和媒体授权失效|
|Receipt / Media|保留操作幂等键、请求摘要、上传 generation、对象版本、校验值、所属房间、owner、绑定 message|任何授权读取按当前权限重新投影。凭证、预览原始点、可复用图链不落普通结果缓存|
|Preferences / Block / Deny|删除 allow_requests。保留 allow_stranger_dm、revision、visibility_revision 及两种关系控制|拒绝联系优先于互关。拉黑、注销等撤销状态需使受影响用户的可见版本和缓存失效|
|FriendRequest|整表、索引、生成列、后台引用与有效期任务全部删除|不保留空表、不回填旧申请、不将历史关系转换成关注|
|PlanNotification / OutingInvite|复用 created_at、read_at 或 state、day、收件双方及原对象键|不将业务项伪装为房间。通知取未读；邀请取当前可见、未过期、收到待处理数。列表最新时间使用有效对象创建时间|
|TrailTeam / TeamMember / Plan / Participant|沿用角色、plan_id、member_revision、membership_epoch、visible_from_seq、terminal_readable、线路和日程版本|有效队伍按可见成员返回。终态不恢复成员、邀请码和实时点。计划普通群不强行创建 TrailTeam|

**建库原则**　更新 Django 模型后生成干净、可重复执行的结构定义和依赖图，校验其他 app 对 map_chat 初始节点和后续节点的依赖。允许保留框架建表所需有序 DDL，不写历史转换 RunPython，不做旧字段兼容。检查空库最终无废表、废列、旧事件和旧权限。所有验证使用隔离测试库，禁止把清库当常规运行逻辑。

## 3　并发与事务算法

### 3.1　统一关系服务

建议在 map_chat/relationships.py 集中 policy(viewer,target,pair)、record_publication、on_follow_changed、sync_inbox。服务内区分授权事实与 UI 标签。互关查询只用两条有效关注边，拒绝时不投影。只读列表用 Exists 或批量连接，不能为每个好友创建空房间。

**锁顺序**　账号对统一按较小、较大账号排列。关注写、私聊建房、黑名单变更、私聊发布及异步发布对同一 Pair 先 get_or_create 并加锁，必要时先按统一顺序锁定账号行解决首次并发创建。再锁双方关注关系、Room、涉及的 Media/Message、按 sender 排序的 DmQuota、DmReservation、按 user 排序的 Inbox。先取得 Pair 后重读关注边，不能混用锁前预读结果。检查 profiles.Follow 现有 profile 锁、媒体 worker、撤回和 direct_pairs 入口是否存在反序获取。网络和 OSS I/O 不占用关系锁，分离外部读取和事务内 generation 复核。提交后才通知。

1. 关注/取关先验证本人、目标可见范围和关系限制。取消本人已有边时允许清理，即便对象改为不公开。重复 PUT 或 DELETE 按目标状态幂等，不多发事件。写后重读 M，更新 revision。互关形成时释放两侧 held，转换已有文件夹；不制造消息或私聊 Room。
2. 取关后若 U 已成立保持聊天；否则根据双方已发布计数恢复门禁。仅有一方发言时恢复接收者 requests 和默认提醒策略。互关期间已提交但未发布的任务按最终发布时权限处理。关系失效时不可放行之前录入但未受理的第 4 条。
3. 关注页、好友列表、主页入口、私聊详情返回一致投影。会话已存在用 contact_id=Pair.uuid，好友未建房也可由有权的关系解析创建 Pair，再通过 direct 创建唯一房间。若无公开档案不展示公开内容。禁止任意 public_id 直开私聊。

### 3.2　消息送达与双向解锁

|阶段|必须在服务端完成的操作|
|---|---|
|幂等|确认调用者当前仍可访问，检查相同 operation+用户+键及请求摘要。相同请求返现状，异体冲突 409。不能因当前额度已用完拒绝查询上次成功|
|准入|检查账号、房间、双方限制、接收偏好、限流、内容、媒体、引用及位置。普通回复例外只在对方已有成功联系时成立。仅计划邀请不得冒充普通回复|
|预占|未互关、未解锁且非可解锁普通回复，锁定发送方额度。used+reserved=3 拒绝，否则同 message 只创建一次 held。首发图片申请凭证不占额，提交消息才占额|
|最终发布|重新校验关系、门禁、图片状态及 generation。先读取对方 used>0，识别普通消息与 extension.outing。当前为普通且对方已联系则设置 dialogue_opened_at。互关期间也执行此判断。两个并发首发按锁后提交顺序计算|
|结算|本任务 held 先释放其 reserved 并结算一次。互关或解锁时清剩余 held 后再记录当前方向饱和计数。若为普通限额发布不重复累加。严禁 reserve 与 publish 两处重复扣减|
|落账|Message 由 pending 到 published，写版本、发布时间、有效期和房间序列，更新两侧文件夹和 revision，生成回执，事务失败全回滚。禁止只 get_or_create 而不修正已存在的 requests 行|
|通知|提交后派发消息、账单变化、收件箱及关系变化。异步任务按媒体 generation、防重复 Message 状态及事件序号去重|
|失败|取消、拒绝、过期和 worker 失败只释放本条 held，不写解锁时间。已发布后再撤回不还额。任务结果未知时读 receipt，不用新键试投|

**关键反例**　当前 social.settle 没有 held 会提前 return；若简单复用，将漏记互关期间双方都发过消息的事实。当前 messages.publish 会再次 reserve，必须按消息幂等。当前 media.allocate 只读旧好友字段且判断 used+reserved，必须同样允许对方有效回复。邀请经 hiking_plans/direct_pairs.py 复用 publish，普通回复判断必须检查扩展位。

### 3.3　查询与隐私

- 房间查询统一 get_room 与 visible_messages。私聊双方鉴权，地点须已发布或授权合并存档，队伍校验版本、成员、终态。搜索、图链、引用、摘要、未读、上下文同一可见范围。可见性变化使查询游标失效。
- 现有 inbox 每页遍历所有行、逐房判权及统计，再切片。改为批量预取房间和关系、按房间类型准备可见范围、聚合最新可见消息与未读，分页后才装饰头像。权限和计数共用筛选条件。查询复杂度不能与页内每一条记录成固定 N+1。数据量大时以执行计划验证，不预建一人一份全量地点消息。
- 按 pinned 降序、latest_at 降序、room_id 升序稳定游标，空时间最后。游标服务端签发并绑定用户、查询、权限版本与排序边界。变化时客户端按主键去重并刷新第一页。不能把可见的人数、隐藏主题或明文检索词放进客户端可解析游标。
- 搜索先按 room、已发布、可见、未过期过滤，再按日期、作者、类别、关键词筛选。首版用参数化包含匹配，通配符按普通文本转义，不向外部搜索服务复制消息。建议以 room+state+publish_seq、room+kind+publish_seq 和 expiry 路径评估执行计划。超时返回可重试失败，不把超时当无结果。
- 资料来源按 room.author、当前好友 contact、有效公开头像验证。对 ordinary plan、trail 和公开现场名单统一排除不可见人员。可见主页调用 hiking_routes.profiles.visible_profiles，叠加聊天 Deny，当前 profiles.blocked_ids 与 map_chat.core.blocked_ids 口径需显式对齐。姓名相同、手机号、客户端拼接均不能用于身份匹配。

## 4　运维与治理

- WebSocket 只送最小变更标识，正文和受限数据经授权 HTTP 刷新。持久事件依托现有 Event 和 flush_events，非持久用户状态在前台恢复和重连主动重取。高频 Inbox 刷新合并，单用户失败不阻塞消息事务。
- 后台案件沿用现有角色与审核理由；撤回、下架、禁言、申诉结果影响摘要、检索、引用、图链和实时页面。只展示办理所需字段，关注关系不得变成运营可编辑的好友开关。
- 日志允许 operation、错误枚举、耗时、分页大小、是否命中和脱敏追踪号；禁止正文、草稿、关注对象清单、搜索词、精准位置、完整 URL、签名链接与 contact_token。关闭包括反向代理的请求正文采集。对账只统计聚合异常数。
- 定时检查 held 与任务实际状态、媒体过期对象、已撤销图链、过期消息、事件积压和清理作业。修复按同一锁和幂等路径，不能通过手改好友状态恢复服务。运行维护须覆盖 API、Worker、Socket 同一发布版本。

