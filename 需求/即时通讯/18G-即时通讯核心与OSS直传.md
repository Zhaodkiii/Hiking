# 18G 即时通讯核心与 OSS 直传

**研发入口**　[技术实施设计](技术设计/README.md) · [新增接口清单](技术设计/接口清单.md) · [OpenAPI](技术设计/契约/openapi.json) · [iOS 架构](技术设计/01-iOS应用架构与本地状态.md) · [服务端与数据模型](技术设计/02-Django服务与数据模型.md) · [通信与联调](技术设计/03-通信协议与联调.md)

2026-12-13 · [基础契约与表结构](18B-地图聊天室-数据接口与实时同步.md) · [客户端与开源参考](18F-地点详情与消息客户端设计.md)

**一条图文是一条消息和一个媒体对象。原文件从 iPhone 直传私有 OSS，读图也由 iPhone 向 OSS 取。** Django 只处理业务请求、授权和发布。处理任务在服务侧直接读 OSS 隔离对象，生成安全衍生图。WebSocket 只负责消息变化，不能运送图片二进制、Base64 或长期 URL。

## G1. 建议的核心实现

| 层 | 建议技术 | 要解决的问题 |
|---|---|---|
| 设备 | SwiftUI、URLSession、受保护的 SQLite 发件箱、独立缓存目录 | 乐观气泡、进程重启、上传恢复、跨设备合并、账号隔离 |
| API | 现有 Django REST、JWT、MySQL 事务 | 统一三种会话的资格、额度、附件归属和幂等。HTTP 为唯一发送入口 |
| 实时 | ASGI + Django Channels 与 Redis 通道层作为首选验证方案 | 一台前台设备一条连接，复用本人收件箱和当前群订阅。频道分离，订阅和投递逐次检查，不将连接数视为现场人数 |
| 存储 | 私有 OSS、服务端单对象预签名 PUT 和短时 GET | 图片不经过业务 API。原件、展示图、缩略图分别授权和过期 |
| 异步 | 已有 Celery Worker、数据库事件表、定期补偿 | 图片处理、审核、事件出站和孤儿清理。消息事务不等待 OSS 或外部审核 |
| 离线 | APNs 提醒、前台 HTTP 追补 | 推送只提示有新内容，回前台按事件水位核对，避免漏收。先做前台闭环再上推送 |

项目的 Django ASGI 入口仍需实时路由及连接治理。首期沿用模块化单体，先验证房间写锁、热点扇出和图片处理队列。无需为了接入聊天先部署另一整套账号、好友和文件后台。若将来要端到端加密，服务端图像转码、审核、搜索、多设备密钥与历史恢复都要重新设计，当前方案不提供该承诺。

## G2. 优先复用哪段代码

- [HikingOSSBackend](../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingOSSBackend.swift) 的 start、complete、links 已把业务请求与 OSS 分离，还会绑定启动时账号。新建 ChatMediaAPI 对接房间权限，不能借活动 ID 伪造附件。
- [HikingOSSFiles](../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingOSSFiles.swift) 已有文件方式 PUT、签名头校验、重试前确认对象和过期恢复。抽取无私人活动依赖的传输部分。现有允许头需按聊天签名清单核对，不能把服务端返回的任意头无条件转发。
- [通用文件 STS 配置](../../HikingServer/file_manager/sts_utils.py) 对 hiking/* 有明确拒绝规则。保留该隔离。聊天对象置于受保护的 hiking/im/ 下或单独私有桶，用服务端专用角色签发；不向普通文件管理客户端扩展桶权限。对象键采用随机标识，不写昵称、聊天正文或经纬度。检查旧的列举与签发路径也无法泄露媒体。
- [现有线路图片处理](../../HikingServer/hiking_routes/publication_files.py) 可参考校验和重编码步骤。消息审核和访问策略独立，不复用公开线路的可见性。

## G3. 用户点击「发送图片」后发生什么

~~~mermaid
sequenceDiagram
    participant I as iPhone
    participant A as Django
    participant O as 私有OSS
    participant W as Worker
    participant R as 收件人
    I->>I: 本地落盘 C 与 F，显示一条气泡
    I->>A: 申请媒体 F，声明大小、类型、摘要
    A-->>I: media_id + PUT授权 + 指定请求头与截止时间
    I->>A: POST messages，携 C、media_id、文字、按需位置快照
    A-->>I: 202 + message_id，等待文件，仅本人可见
    I->>O: PUT 文件直传
    O-->>I: 上传响应
    I->>A: POST media/ID/complete
    A->>A: 记录确认任务并返回处理中
    W->>O: 读取确认版本、校验、转码、移除元数据
    W->>O: 写不可变展示图和缩略图
    W->>A: 通过审核后调用发布领域服务
    A->>A: 复核权限，提交消息、额度和房间事件
    A-->>R: 发布事件，仅携可见消息与媒体引用
    A-->>I: 本人回执更新，合并原气泡
    R->>A: 请求缩略图访问授权
    A-->>R: 限时 GET
    R->>O: 直读缩略图，点开再取展示图
~~~

1. 选图后只在本机预览和压缩，用户确认前不上传。点击发送生成 client_message_id=C、client_media_id=F，保存输入快照和临时文件路径。本地先画确定宽高比的气泡，进程重启从发件箱恢复。
2. POST rooms/{R}/media/ 先校验身份、群状态、陌生人余量、文件声明和上传配额。F 重试返回同一媒体。申请凭证不消耗聊天额度。建议先受理消息再传字节，若名额已被另一台设备用完直接放弃上传。
3. POST rooms/{R}/messages/ 用 C 关联媒体、位置快照与文字。服务端同时检查归属并预占名额，返回 pending，phase=awaiting_upload。受理并不代表已公开。上传完成先到的兼容客户端同样等两个条件都满足。
4. 上传只使用签名服务指定的 HTTPS 主机、方法和请求头，按签名原样发送。OSS 请求绝不携带业务 JWT。签名过期需保留 F 并续签；不要自行拼接参数。上传授权仅针对一个隔离对象，建议 5 分钟。参见[阿里云预签名 URL 上传](https://help.aliyun.com/zh/oss/user-guide/upload-files-using-presigned-urls)。
5. POST media/{F}/complete/ 的成功仅确认处理开始。服务端独立核验实际长度、签名绑定的文件、哈希、魔数、像素与解码结果。只读取锁定版本或校验后的同一份字节，绝不审核一个版本再公开可覆盖原件。未启用版本控制时可按部署条件使用禁止覆盖头；版本控制开启或暂停时不可依赖该头，见[禁止文件覆盖写](https://help.aliyun.com/zh/oss/user-guide/prevent-file-overwrite)。
6. 图片与配文联合审核，通过后才拿公开序号。原件不可公开；衍生图写一次，按实际 MIME、宽高、大小与版本入库。客户端列表只取缩略图，点开再取适屏展示图。图片读取超时仅显示重试，不重新发消息。
7. 服务端以 media_id、处理代次和阶段实现幂等。POST complete、客户端回执查询、定时扫描、可选 OSS 验签回调都可促成处理，但只有一次发布。若启用回调遇到 203，应查询对象与业务状态，不可把回调失败等同文件未写入，参见 [OSS 203 说明](https://help.aliyun.com/en/oss/user-guide/http-status-code-203)。

### G3.1 补充接口和示例

相对路径沿用 18B。示例为成功响应的 data 部分，URL 仅表示形状，无真实凭据。

~~~json
{
  "media_id": "f51",
  "state": "allocated",
  "upload": {
    "method": "PUT",
    "url": "https://bucket.example.invalid/hiking/im/staging/f51?signature=redacted",
    "headers": {"Content-Type": "image/jpeg"},
    "expires_at": "2026-12-13T01:10:00Z",
    "max_bytes": 8388608
  }
}
~~~

| 操作 | 契约与结果 |
|---|---|
| POST media/{F}/renew/ | 限同一上传者和会话。先查已有对象，已就绪返回当前状态；尚未上传才签发新的单对象授权。已取消不可续签 |
| GET media/{F}/ | 返回 state、phase、retryable、reason_code、关联 message_id。处理阶段严格区分等待上传、校验、转码、审核和失败 |
| POST media/access-batch/ | 对当前列表中最多 20 个缩略图逐项鉴权，结果逐项成功或不可用；失败项不得暴露原图路径 |
| DELETE rooms/{R}/messages/{M}/ | 已受理后取消走消息撤回，后台条件更新阻止迟到发布。未绑定的临时文件单独取消媒体 |
| GET rooms/{R}/receipts/{C}/ | 本人按发送键恢复，返回 state、phase、message_id、version、publish_seq?，不返回历史签名 |

媒体状态 allocated → uploaded → processing → ready / rejected / cancelled / expired。ready 只表明有合规衍生文件。消息状态 pending → published / rejected / withdrawn，已发布可撤回、下架、过期。再次提交同一 C 必须返回原结果，替换了文件或配文应显式新建发送请求。

### G3.2 故障与用户体验

| 故障 | 界面 | 恢复责任 |
|---|---|---|
| PUT 到 100% 后断网 | 「确认上传中」 | 先调用 complete 查是否已存在，明确缺失才重传相同文件，不重复记消息 |
| PUT 授权过期或文件已被覆盖 | 保留原气泡 | 过期先续签，校验失败隔离并拒绝处理。不能向通用桶路径降级 |
| App 被终止 | 恢复待办、核对状态 | 按账号和 C/F 恢复。文件不存在提示重选，禁止换账号续传。若要系统后台传输，使用基于文件的独立后台会话并验证重连，参考 [Apple 后台传输](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background) |
| 处理成功但消息已撤回或用户退队 | 不出现成功气泡 | 发布前再次验证成员、禁言、额度和撤回版本，清衍生文件 |
| 发布成功推送丢失 | 「确认发送中」 | HTTP 查原回执，事件补拉按 seq 和 version 去重 |
| 客户端先收到实时事件后收到 201 | 仍为一条 | 本人事件或回执同时带 C，合并临时和正式 ID，其他用户拿不到 C |
| 图片上传中切房 | 原房保留进度 | 不改接收方，上传失败只在原房提示。切账号立刻取消旧身份任务 |
| 审核超时或文件长时间缺失 | 显示具体阶段，可取消 | 建议等待上传 15 分钟后终止未就绪消息并释放预占，隔离垃圾 24 小时内清理。审核等待另设告警，不能擅自发出 |
| 读图 403 | 图上显示刷新 | 重新核验访问资格并最多续签一次。撤回或失权后清缓存，已发短链存在到期窗口 |

## G4. 消息类型如何扩展

稳定外层沿用 18B 的 id、room_id、kind、author、publish_seq、version、published_at、reply_to。新增 schema_version 表示内容结构版本，和撤回等更新版本分离。注册每个类型的校验器、存储策略、可见范围、摘要生成器、渲染器、撤回清理和旧客户端降级。沿用现有 text/image/image_text 字段，避免同时写两份正文。

| 能力 | 推荐载荷 | OSS 与权限 | 如何计数 |
|---|---|---|---|
| Unicode 表情 | 普通 text，例如「出发啦 ⛰️」 | 不需 OSS，按扩展字素簇验证长度 | 普通消息 1 条 |
| 内置贴纸 sticker | pack_id、sticker_id、asset_version、alt | 服务器核验已上架贴纸。随包或 OSS 分发同一版本资源，无需每次上传 | 独立消息 1 条 |
| 自定义表情包 | 先审核独立素材，消息只引 ID | 使用专用媒体类型和可见性，限制像素、动画帧、解码成本，禁止随意引用其他会话文件 | 每条发送计 1 |
| 对消息表态 reaction | message_id、允许的 emoji、当前用户 | PUT / DELETE rooms/{R}/messages/{M}/reactions/{key}/，按用户与消息幂等，发更新事件，不替换原文 | 不占新消息额；陌生私聊禁用以防绕过限制 |
| 地点群讨论位置 | topic_place_id 和地标名称快照 | 只准本地点公开地标，不发送作者真实坐标；本人粗片区独立同意 | 随原消息计数 |
| 队伍位置卡 team_pin | source、point、label、sampled_at、route_version_id | 结构化存储，MapKit 本地绘制，默认不把坐标图上传 OSS。撤回时失效；私聊暂不开放 | 独立消息 1 条 |
| 队伍持续共享 | 独立会话、采样序号、截止时间 | 短期最新点，成员鉴权，过期清除。不得每个点写一条消息 | 不计聊天 |
| 系统提示 system | 服务端事件模板与参数 | 客户端不能伪造，仅投递有资格的接收者 | 不占陌生人额度 |

未知 kind 或更高 schema_version 显示「暂不支持此消息，请更新客户端」，仍推进已处理水位。不自动执行任意附件 URL，不把受限坐标拼入通知。消息表态与修改内容都需当前访问权限，撤回后清理关联数据。

## G5. 上线前验证

1. 通过网络记录确认文件字节只走 iPhone ↔ OSS，API 无图片正文、原图 Base64、GPS 或签名日志；抓取测试证据时脱敏。私有下载按房间资格校验，禁止跨群换 ID 取图。
2. 在弱网、系统锁屏、手动终止、恢复、回调重复、Worker 重启下验证同一图文仅有一次公开发布和一次额度消费。待审前撤回永远不复活。
3. 测试同一有效会话并发争第 3 条私聊额度、队伍退出瞬间读位置、图片审核时拉黑、授权链接过期和跨设备撤回。
4. 断开实时连接，模拟后台提醒延迟，恢复靠 HTTP 事件补齐而非推送顺序。参考 [Apple 后台推送](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app)。
5. 对旧客户端分别注入 sticker、reaction、位置卡与未知类型，验证列表、引用、历史和未读不会卡住。观察发送受理、上传、审核、分发的分段耗时、重试率、孤儿文件量、已发布事件积压和 OSS 下行成本。
