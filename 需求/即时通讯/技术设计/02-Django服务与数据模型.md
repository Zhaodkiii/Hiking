# 02 Django 服务、数据库与事务

[总入口](README.md) · [完整建表 SQL](契约/server.mysql.sql) · [接口索引](接口清单.md)

## 1. 现有工程与新增目录

后端以 HikingServer 为根。现有 [settings.py](../../../HikingServer/hiking_server/settings.py) 已有 SimpleJWT、Redis broker、Celery Beat 与 OSS 配置。[asgi.py](../../../HikingServer/hiking_server/asgi.py) 仅初始化 Django。当前 requirements 尚无 Channels、channels-redis、ASGI 网关依赖。实施前锁定与项目 Python 和 Django 版本匹配的依赖并跑现有 HTTP 回归。旧 WSGI HTTP 入口可以独立保留。WS 路径由代理转发专用 ASGI 进程。

~~~text
map_chat/
  apps.py                       注册应用，不在进程启动时扫描业务表
  models/
    room.py                     Room、Author、TeamMember、Inbox、Place、Area、AreaPlace
    message.py                  Message、MessageLocation、PresenceSnapshot、TeamPin、Media、Reaction
    delivery.py                 Event、Receipt
    contacts.py                 Pair、FriendRequest、DMQuota、DMReservation、Block、Deny、Preferences
    governance.py               Report、Appeal、Restriction、Audit、LocationCleanup
  api/
    rooms.py messages.py media.py contacts.py presence.py admin.py
    serializers/                输入类型校验、按角色输出 DTO，禁止直接 fields=全字段
  services/
    rooms.py membership.py      绑定、生命周期、成员区间
    send.py publish.py          接收、幂等、审核、发布、撤回
    media.py storage.py         分配、核验、转码与签发
    friendships.py quotas.py    双向关系与限额事务
    access.py visibility.py     策略检查与可见字段投影
    sharing.py                  三套临时共享生命周期
    moderation.py cleanup.py    处置与过期
  queries/                      inbox、timeline、events、reports 的批量查询
  realtime/                     routing、consumer、tickets、dispatcher
  tasks.py urls.py admin_urls.py migrations/ tests/
  management/commands/          backfill_chat_rooms、reconcile_chat、purge_chat
~~~

[根路由](../../../HikingServer/hiking_server/urls.py) 增加 api/v1/hiking/map-chat/ 和 api/admin/v1/map-chat/。按接口表 operationId 命名 DRF handler 或 url name。HTTP views 仅负责验参、鉴权、调用领域函数和映射响应。跨域调用通过服务函数传已锁定的业务对象，不能请求本进程 HTTP。WebSocket consumer 不重复实现写消息，异步入口对 ORM 事务使用独立同步函数边界，不能跨 await 持锁。

## 2. 业务域对接点

| 现有位置 | 新增调用与事务要求 | 失败行为 |
|---|---|---|
| [hiking_routes/services.py](../../../HikingServer/hiking_routes/services.py) 的 new_destination、publish | 新建草稿后同事务 ensure_destination_room，按 destination_id 唯一，初始 closed。发布或换范围时锁地点再锁群，更新 state、revision、分布修订与失效事件 | 群绑定写失败回滚创建或发布；Redis 广播失败不回滚。历史地点以批量命令补建，隐藏、合并与显式停用不得自动开放 |
| [hiking_plans/services.py](../../../HikingServer/hiking_plans/services.py) 的 create_draft、publish、decide、withdraw、reconfirm、cancel_plan | 多人计划创建或从单人转多人时绑定；发起人取 organizer_id。每次资格变化同事务刷新 member_revision 和 membership_epoch，重确认冻结资格；终态前冻结可回看成员 | 若入口绕过钩子，所有敏感读请求仍检查 Plan 和 Participant。对账发现不一致先拒绝再修复 |
| [账号鉴权](../../../HikingServer/accounts/auth/authentication.py) | 走 SparkJWTAuthentication，复核正式账号和实际 session_class，用户票据绑定设备或 Web 会话；管理操作按功能与地区校验 | 设备被替换、注销、封禁时淘汰 WS 和共享。旧手机不再用新账号令牌重发 |
| [私有文件](../../../HikingServer/file_manager/models.py) 与 [OSS 工具](../../../HikingServer/hiking_records/storage.py) | 复用 ManagedFile 记账和服务端签名校验思路，配置独立 im 前缀。文件域需识别聊天专属用途，普通文件下载、列举、删除和关联接口都要排除 | 不允许只凭文件 owner 取隔离源图。注销清文件前先失效消息和关联。不能通过通用客户端 STS 绕过 |
| [统一异常](../../../HikingServer/common/exception_handlers.py) | 用 APIError(msg=机器码,status_code=HTTP,details=非敏感字段)。DRF 字段校验与认证错误在聊天域适配成固定 code/msg/data | 不改变既有账号和徒步接口的错误行为；客户端不能依赖自然语言报错 |

**队伍准入**　先判断计划终态和处罚，再判断发起人或当前 accepted 且有效行程修订。加入时锁 room，visible_from_seq=last_seq+1。退出将 revoked_at 置时刻，重新入队在同一行提升 epoch 并重设起点，不能回溯旧记录。仅重确认通过按 18D 恢复原区间。加入、退出、换线、完成都触发 member_revision++，旧精确位置凭据和订阅立即失效。禁止仅用本地群成员缓存放行。

## 3. 关系模型与外键约束

~~~mermaid
erDiagram
    Destination ||--o| Room : binds
    Plan ||--o| Room : binds
    Pair ||--o| Room : binds
    Pair ||--o{ FriendRequest : history
    Pair ||--o{ DMQuota : direction
    Room ||--o{ TeamMember : epoch
    Room ||--o{ Author : alias
    Room ||--o{ Inbox : preference
    Room ||--o{ Message : timeline
    Author o|--o{ Message : sends
    Room ||--o{ Event : orders
    Message ||--o| Media : owns
    Message ||--o| TeamPin : protects
    Message ||--o| MessageLocation : records
    Message ||--o| PresenceSnapshot : labels
    Message ||--o| DMReservation : reserves
    Message ||--o{ Reaction : receives
~~~

[SQL](契约/server.mysql.sql) 为 27 张拟新增表的完整列、索引、唯一键及内部外键。图中前三种来源互斥。为能在独立空库验证，跨应用的外键在 SQL 中仅留列，Django migration 必须按以下清单补真实关系。业务表主键类型从目标迁移读取，不能假定 user、file 一律是 BIGINT。

| 字段族 | Django 引用与删除约定 |
|---|---|
| room.destination_id、area.boundary_id、位置快照 boundary_id | hiking_routes.Destination / DestinationBoundary。PROTECT，发布替换 active_boundary 不覆盖旧快照 |
| room.plan_id、team_pin.route_version_id | hiking_plans.Plan / hiking_routes.RouteVersion。PROTECT，运营清理先归档或解除受控引用，计划取消不删群 |
| user_id、sender_id、actor_id、recipient_id、target_id、双方 ID、assigned_to | settings.AUTH_USER_MODEL。作者和受理人可 SET_NULL。关系与额度先按注销服务清理，禁止误级联删除其他用户消息；明确处理 Plan.organizer 已有 CASCADE 与 room.plan 的 PROTECT 冲突 |
| source_file_id、display_file_id、thumb_file_id、avatar_asset_id | file_manager.ManagedFile 或账号头像资源映射。可空，清理先停签再解除关联，不得删文件级联删对话 |
| report.message_uuid、event.subject_uuid、receipt.resource_uuid | 刻意使用稳定引用，允许消息清除后留下无正文的案件指向、失效事件和幂等回执 |

**必须由服务层额外保证**　作者、话题、回复、附件与消息同房；author.user 等于请求主体；发送者属于 pair；team_pin 只允许 team 类型；地点群每条普通消息同时写身份与位置状态；私聊不接受这两类字段；扩展 JSON 只存已登记的贴纸和系统模板。审计不能用 extension 存任意聊天正文。双向关系和 DMQuota 两行随 pair 创建，不能缺行时默认无限额。

**字段解释**　数据库 uuid CHAR(32) 用 UUIDField 映射，对外序列化带连字符。Message.identity 来自 PresenceSnapshot.identity_label；消息中的 author.id 是 room 范围内 public_uuid。friend.contact_id 对外映射 pair.uuid，必须验证调用者是当事人。Media.bytes 对应 byte_count。room.last_seq 包含撤回等所有事件，publish_seq 只在首次公开时赋值。version 表示消息版本，schema_version 表示内容协议版本。room.revision 记录配置改变，member_revision 记录受众变更，visibility_revision 为用户可见性世代。后者不兼作时间线游标。

## 4. 新消息的事务实现

### 4.1 固定锁顺序

先处理 Idempotency-Key 的唯一键占位（同一事务首次插入，冲突回读），随后按类型选择一个业务根对象，再锁 room → message → media → reservation，更新 event 和 receipt。direct 根为按 low/high 规范化的 pair 再按 sender_id 升序锁方向额度；team 根为 Plan → 对应 Participant；destination 根为 Destination。涉及双账号隐私配置时先按 user_id 升序获取两方策略行再锁 pair，所有同类写路径统一顺序。审核任务只能先从只读查询拿路由信息，进事务从根重新锁，不能先锁媒体后倒拿房间锁。事务冲突最多重试两次并加随机等待，同一个幂等键不变。

### 4.2 命令边界

~~~text
accept_message(actor, room_uuid, client_message_id, command):
  解析字段和授权；按 action、room_uuid 与规范化 JSON 计算摘要
  atomic:
    查或创建 receipt(actor, send, client_message_id)
    已存在 → 复核当前读取资格，摘要相同返回当前结果，不同报 409
    锁业务根、房间；重查成员、限制、接受偏好、额度、引用和位置预览
    新增 pending Message(version=1, publish_seq=NULL)
    同事务写地点身份与位置状态，或私有位置卡
    有附件 → 锁同一房间本人未绑定媒体，绑定一次
    如果陌生人 → 条件占额，创建 held reservation
    纯文字同步审查已通过 → publish_locked()
    其余 → 保存等待条件和处理任务依据
    更新 receipt 指向 message.uuid
  commit 后唤醒待处理扫描，返回 201 / 202
~~~

幂等占位与业务变更一起提交。MySQL 唯一冲突时在内层 savepoint 外处理冲突，再以锁定读获取已提交行。临时网络错误不能在事务内等待。普通文字若依赖远程审核应走 pending，审核服务不可用不擅自公开。重复提交已撤回消息返回 withdrawn，不能再创建。拒绝跨房重用同一 C。若 receipt 已过保留期，客户端不能自动重放旧任务。

~~~text
publish_locked(room, message, expected_version):
  终态、版本不匹配或未就绪 → 原结果或等待
  重新检查授权、撤销、位置清理水位、审核和附件
  私聊按当前好友状态消费或释放方向预占
  seq = room.last_seq + 1
  保存 room.last_seq、message.state=published、publish_seq=seq、
       version+1、published_at=now、expires_at=now+30d
  同事务写 Event(room,seq,message.published,uuid,version)
  更新需物化的队伍和私聊收件箱；本人关注或发言时创建地点收件箱
  事务提交后仅发送唤醒信号
~~~

**撤回与清位置**　撤回对 pending 释放 held，对 published 不退 used。将正文、快照、媒体授权和读取资格同步置失效，写新版本事件。未公开的撤回只通知本人，不占公共事件序号。清位置保留正文和手选地标，身份改 unknown，位置状态 removed；队伍位置卡清点后为失效占位。批量清理先写截止水位，旧消息立即在查询层掩码，再按主键批处理并触发旧缓存失效。引用只查当前允许的摘要。物理清理前删 reservation 明细但保留方向 used，媒体先解除绑定并建清理任务，避免 FK 阻断。

### 4.3 私聊第三条

~~~sql
UPDATE map_chat_dm_quota
SET reserved = reserved + 1, version = version + 1
WHERE pair_id = ? AND sender_id = ? AND used + reserved < 3;
~~~

受影响 0 行时需确认额度行存在，缺失属于数据异常，不能放行。受影响 1 行与 pending 消息和 held 明细同事务。审核通过时对 held/generation 条件更新一次，reserved−1 且 used+1；拒绝仅 reserved−1。好友成立释放双方 held 并增加 generation，解除后未决消息重新核验。删除消息、过期、解除拉黑不回退已使用数。好友关系以显式 accept 为准，申请同时发起返回已有申请，pending_pair 唯一列兜底。

## 5. 查询与一致性

1. **首屏**　在同一一致性快照内读 H 与 publish_seq≤H 的授权结果，或在明确的事务隔离级别下先读 H、限上界查消息、复核权限版本。不要依赖默认事务隔离。读到较新版本由客户端 version 去重。接口最多取 limit+1 条，首屏按序号倒序查、响应按正序显示。
2. **游标**　签名包含 user、room、filter_hash、visibility_revision、membership_epoch、upper_seq、last_scanned、direction、expire_at。用 publish_seq 小于上一页最后扫描值，非 offset。日期以房间当地日历转 UTC 半开区间。按地标和作者优先触发相应组合索引，EXPLAIN 验证扫描行。
3. **可见性**　同一 policy 供 history、context、event、quote、media、receipt、preview、通知使用。先过滤状态、期限和成员起点，再过滤屏蔽、拉黑和位置清理水位。事件被过滤仍推进 scanned_through。不可从新成员视角借引用读加入前原文。
4. **收件箱**　地点群只给关注或发言者保留行，不为每个浏览者写永久记录。队伍按有效成员、私聊按双方维护。小规模首版按收件箱候选房间集合批量查询最新可见消息、未读与预览，按 pinned、最近可见发布时间、room_id 排序。不能只按偏好 updated_at 排。隐藏条件为最新可见发布 seq≤hidden_until_seq。分页按签名锚点，实时变化时客户端按 room_id 合并并刷新首屏。
5. **已读**　请求 read_through 单调取最大且不得超过已发布可见上限。本人消息、撤回、过期、不可见内容和纯状态事件不贡献未读；免打扰只影响角标。SQL 在可见结果上统计 publish_seq>last_read_seq 且作者非本人。不能用 last_seq−last_read_seq。用户级通知丢失时重新拉 inbox 修复。
6. **广播**　Event 是持久事件兼 outbox，Worker 短事务锁定到期未投递行，设置 lease_token、lease_until 后提交，再发 Redis 提示，成功按 token 标记完成，超时重新认领。进程在广播后崩溃会造成重复，客户端按 seq/version 去重。不能仅依赖 on_commit。已派发事件留 7 天，再按房间连续前缀清理并更新 min_after，未派发的不能越过清理。

## 6. 临时存储与共享

| 键模式（含环境前缀） | 数据与到期 | 一致性 |
|---|---|---|
| ticket:{digest} | 账号、会话类型、登录版本、可选房间、截止；30 秒 | 原子消费一次，禁止日志中记录原票据 |
| share:{kind}:{user}:control | kind=anonymous/avatar/team、session、generation、scope、last_seq、lease | 区分三种授权；每种一位活跃发布者，接管提升代次 |
| share:{kind}:{scope}:latest | 按 session 存最新点或粗片区；配套过期有序集合 | 同一范围内更新与移除原子执行。读取复核 generation、权限、截止，即使后台清扫延迟也不返过期数据 |
| aggregate:{room}:{boundary}:{batch} | 人数档、已抑制分区和截止时间 | 同批固定结果，不能按视野和屏蔽名单重新计数 |
| rate:{scope}:{actor}:{window} | 原子计数及窗口到期 | 普通限频使用，私聊三条上限只由 MySQL 决定 |

共享 Redis 建议单独实例、禁持久化，首版单主实现控制行与过期索引原子更新，集群模式须另设计同槽或带 generation 的两段校验。匿名格和队伍点最多 120 秒，公开头像 90 秒，头像公开授权另限 15/30/60 分钟。每次读取检查 expired_at 与授权截止两者较早时间。相同序号同内容回原到期时间，不续期；旧序号、旧边界、旧行程和被接管会话一律拒绝。停止按 session_id 比较后删除，不能误删新会话。

匿名统计使用固定粗格，公开头像使用单独更细片区，队伍精确点仅当前有权限者读取；三种键禁止互查。头像与队伍点失效只发刷新提示，客户端重拉快照，不把坐标写入 Event、Celery 参数或 APNs。公共分布服务异常不阻断文字发言。
