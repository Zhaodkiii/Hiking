# 19 用户头像上传与 OSS 直传设计

| 文档属性 | 内容 |
|---|---|
| 状态 | v1.1 开发环境已接入 · 2026-12-13 · 真机验收待完成 |
| 业务归属 | 账户管理，依赖登录会话、文件服务、异步任务和内容审核。IM 与地图是消费方 |
| 目标平台 | iOS SwiftUI、Django REST Framework、MySQL、Celery、阿里云 OSS、运营后台 |
| 关联规范 | [总纲](00-Hiking项目需求总纲与分期交付.md) · [文件清单](03-OSS直传与文件存储.md) · [聊天图片](即时通讯/18G-即时通讯核心与OSS直传.md) · [地图头像](即时通讯/18H-现场头像与地图聚合.md) |
| 交付口径 | 第 1 至 10 节为需求基线，已实现行为、配置、实测与待验收项见第 11 节 |

## 1. 产品目标与范围

用户在「设置 → 账户管理 → 头像」设置一次头像，审核通过后，同一账号在其他设备、联系人、私聊、群聊和地图标记使用同一张已发布图片。本人能看见上传进度和审核结果。换图失败保留旧头像，删除后回到默认头像。

**首版采用私有 OSS 单对象预签名 PUT。** iOS 在本地完成方形裁剪、转码和清除元数据，将裁剪图直接上传到 OSS。Django 签发上传权限并管理状态。后台任务从私有区读取、校验、审核，生成两个展示版本。客户端直连 OSS 读取限时展示图。上传和下载均不经过 Django 业务接口转发二进制文件。

### 1.1 首版边界

| 编号 | 必须交付 | 完成条件 |
|---|---|---|
| AV-01 | 首次设置、相册选图、拍照、方形裁剪、预览 | 本人确认保存前不产生远端文件 |
| AV-02 | 直传、进度、取消、断网恢复、状态查询 | PUT 成功只表示上传完成，发布状态由服务端返回 |
| AV-03 | 校验、派生图、内容审核、拒绝原因与重选 | 未审核内容只在本人本地预览 |
| AV-04 | 替换、删除、后台下架、账号注销清理 | 迟到的任务或旧设备不能恢复已删除的头像 |
| AV-05 | 多设备同步、所有头像组件、默认图和缓存失效 | 同一版本不重复下载，身份切换无串图 |
| AV-06 | 地图、聚合名单与位置权限隔离 | 换图不改变共享状态、坐标、租约、地图缩放和聚合数量 |
| AV-07 | 审核后台、审计、监控、灰度与回滚 | 可停止新增上传，仍可删除、下架和清理 |

后续再考虑动态头像、挂件、历史头像选择、第三方账号头像导入、队伍头像。首版不提供他人头像原图下载、上传任意外部 URL、按用户 ID 枚举头像或自动公开位置。

### 1.2 默认产品决策

- 仅允许拥有有效会话的正式账号设置头像。访客显示登录入口。设备临时账号若未绑定可恢复身份，先引导绑定。禁用、注销中账号不能创建或发布头像。
- 头像随原业务身份展示。能看到作者资料的人可看到当前头像。历史消息仍用当前头像，不留每条消息的头像副本。屏蔽、封禁、退队及历史消息可见性沿用所属业务规则。
- 首次保存前显示「头像会显示在你的个人资料、聊天和已授权的位置共享中。更换头像不会开启位置共享。」地图上的「公开我的大致位置」「显示现场头像」和匿名统计继续独立。
- 用户可以没有头像。默认使用系统人物符号或已有公开昵称首字，私聊列表沿用昵称占位。不能用邮箱、手机号、真实姓名或账号编号生成头像。

## 2. 实施前的功能与缺口

下表路径相对 Hiking 仓库根目录。iOS 功能路径以 HikingApp/HikingAppClient/Features 为起点。

| 现有实现 | 本次衔接 |
|---|---|
| [设置入口](../HikingApp/HikingAppClient/Features/Settings/Presentation/SettingsView.swift)、[账户仓库](../HikingApp/HikingAppClient/Features/AccountManagement/Infrastructure/DefaultAccountManagementRepository.swift) | 当前从 UserSession 组装 AccountProfile。新增头像状态读取，不使账户页依赖 IM 是否开启 |
| [账户路由](../HikingServer/accounts/urls.py) | 已有 auth/session/ 和账户身份管理。新增 accounts/me/avatar/ 资源，归属由登录态确定 |
| [文件模型](../HikingServer/file_manager/models.py) | 复用 ManagedFile 和 ManagedFileBusinessRelation。现有 ManagedFile 有 object_key、file_md5、is_public，没有独立 bucket 字段。头像资产记录存储配置引用 |
| [聊天媒体直传](../HikingServer/map_chat/media.py) | 复用单键签名、短时读链、冲突恢复的实现经验。头像不要求 room_id，不消耗陌生人消息额度，不写聊天消息 |
| [作者头像](../HikingServer/map_chat/core.py)、[私聊列表](../HikingServer/map_chat/rooms.py) | IM_AVATAR_RESOLVER 当前接收 user 并返回 URL 与到期时间，要求 HTTPS 且最长 5 分钟。私聊列表目前仅复制 avatar_url。需补齐版本、有效期及故障降级 |
| [本地消息存储](../HikingApp/HikingAppClient/Features/MapChat/Infrastructure/ChatStore.swift) | 已清除消息作者签名 URL。扩展检查会话行、联系人、草稿、持久化会话和错误日志 |
| [地图](../HikingApp/HikingAppClient/Features/MapChat/Presentation/Map/HikingChatMap.swift)、[原生标记](../HikingApp/HikingAppClient/Features/MapChat/Presentation/Map/LiveAvatarLayer.swift) | 当前用 URL 作为 avatarRevision，签名轮换会触发错误的换图判断。改为稳定版本，保留标记复用和过期保护 |

## 3. iOS 页面与交互

### 3.1 账户入口

1. 设置页账户行显示 40 pt 头像、公开昵称与系统箭头。点击进入账户管理。账户页顶部显示 80 pt 圆形头像和「更换头像」，点击头像也可操作。
2. 使用原生 confirmationDialog，提供「从相册选择」「拍照」「查看当前头像」「移除头像」「取消」。无图隐藏查看和移除，无相机隐藏拍照。审核中另有「取消本次更换」。移除操作二次确认「将移除当前头像，并取消正在审核的新头像」。
3. 使用 PhotosPicker 单选，拍照时按需申请相机权限；拒绝时提供打开系统设置与改用相册。检查 NSCameraUsageDescription。相册素材不可用或 iCloud 下载失败可重试，不将拍摄结果默认保存到系统相册。
4. 裁剪页使用原生导航、取消和完成按钮。图片按 EXIF 方向纠正，初始居中铺满正方形，双指缩放、拖动，圆形蒙版提示最终可见部分。限制空白边缘，提供重置和可访问的缩放操作。输出方图，显示时裁圆。点击「完成」才提交。
5. 查看当前头像仅加载已发布的 512 图。首版不新增聊天气泡头像列，沿用现有会话布局。点击现有作者名或头像进入资料卡。

### 3.2 状态和反馈

| 状态 | 本人账户页 | 其他人及本人其他页面 | 可执行动作 |
|---|---|---|---|
| 未设置 | 默认头像、设置头像 | 占位图 | 选择、拍照 |
| 准备与上传 | 本地裁剪图、进度环、百分比 | 旧图或占位 | 取消、离开页面 |
| 已传待确认 | 显示「正在确认上传」 | 保持旧图 | 查状态、重试确认 |
| 校验或审核 | 本机预览标记「审核中」，其他设备只见旧图和状态 | 保持旧图 | 取消、更换 |
| 已发布 | 显示新图，播报成功 | 按新版本刷新 | 查看、更换、移除 |
| 被拒或失败 | 旧图和可理解的原因 | 保持旧图 | 重选或重试 |
| 已删除或下架 | 默认图，下架时本人可查看通用原因 | 默认图 | 允许时重选 |

进度到 100% 后切换为确认或审核提示。不得提前提示「更换成功」。所有可点击控件至少 44 pt，支持深色模式、动态字号、VoiceOver 和减少动态效果。进度播报按阶段更新。

### 3.3 图片规格与本地任务

| 项目 | 首版建议 |
|---|---|
| 选入 | JPEG、PNG、HEIC 静态图，最大 25 MiB，最多 48 MP。短边不足 256 px 提示重选。Live Photo 只用静态帧，动画、多帧文件不接收 |
| 处理 | ImageIO 先读尺寸再按需降采样，后台执行裁剪、方向归一、透明底合成白色、转 sRGB。避免一次性解码超大原图 |
| 上传 | 256 至 1024 px 正方形 JPEG，最大 2 MiB。优先 1024，不放大低分辨率输入。初始质量 0.85，逐步压缩或降尺寸，超限提示重选 |
| 元数据 | 客户端重编码时不拷贝 EXIF、GPS、设备信息和原文件名。服务端再次解码重编码，输出不含用户元数据 |
| 展示 | small 为 128×128 JPEG，目标不超过 64 KiB。large 为最长 512 px 的方形 JPEG，目标不超过 256 KiB。小图不拉伸到 512。地图与列表取 small，资料大图取 large |

上传由账户级任务管理器持有，离开账户页继续。客户端最多一个活跃上传，重复点击复用任务。暂存带文件保护且排除备份的裁剪图、账号、客户端请求 UUID、操作 ID、摘要、阶段和到期时间。不得落盘原始相片、上传签名或下载签名。退出登录取消任务，清理暂存和缓存；后台被系统终止后下次前台恢复，不承诺后台常驻。旧账号任务回调按账号和登录代次丢弃。

## 4. OSS 存储与交互标准

### 4.1 正常路径

```mermaid
sequenceDiagram
    participant I as iOS
    participant D as Django
    participant O as 私有 OSS
    participant W as Celery 与审核服务
    I->>D: 申请上传，附大小、摘要、期望修订号
    D-->>I: 操作 ID、单对象 PUT URL、原样请求头、到期时间
    I->>O: HTTPS PUT 上传裁剪后的 JPEG
    O-->>I: 200 和 ETag
    I->>D: complete，提交操作 ID
    D->>O: HEAD 服务端预分配键
    D-->>I: 202 verifying
    W->>O: 受限读取，校验实际内容并重新编码
    W->>W: 审核规范化内容
    W->>O: 通过后写入 128 与 512 两份私有展示图
    W->>D: 事务切换当前版本，提交后发送变更事件
    I->>D: 查询本人状态或刷新已授权业务对象
    D-->>I: 版本、限时 GET 链接和有效期
    I->>O: 按所需尺寸下载
```

### 4.2 存储与权限矩阵

开发、测试、生产使用独立存储配置。建议使用独立私有头像 bucket，或现有私有 bucket 的独立前缀。以配置别名绑定 region、bucket、内网访问端点和客户端外网 HTTPS 域名。文件记录绑定不可漂移的配置版本，迁移时可读旧配置。不得将私有 OSS 源站改为公共读。

| 对象 | 键模板 | 写入方 | 读取方 |
|---|---|---|---|
| 待检裁剪图 | avatars/v1/staging/{upload_uuid}/source.jpg | iOS 持指定键签名 PUT | 仅校验与审核任务 |
| 小图 | avatars/v1/ready/{asset_uuid}/s128.jpg | 后台派生任务 | 获业务授权的客户端持限时 GET |
| 大图 | avatars/v1/ready/{asset_uuid}/s512.jpg | 后台派生任务 | 本人、获授权的资料页、经审计的审核员 |

- UUID 由后端生成，禁止手机号、真实姓名、经纬度、原文件名和可枚举账号 ID 入键。每次更换使用新键，不覆盖上个版本。已知 object_key 或 file_uuid 不代表有访问权。
- 上传签名角色仅能写 staging 对象。处理角色可读 staging、写 ready。展示签名角色仅读 ready，审核后台单独鉴权。清理角色仅能清理专用前缀。iOS 不配置 AccessKey，不授予 ListBucket、删除或设置公共 ACL 权限。
- 首版单次 PUT，无需通用 STS 凭据或分片。服务端发放的签名只覆盖指定方法、对象、有效期及必要头。建议 PUT 有效 300 秒、业务会话 30 分钟、展示 GET 180 秒，均不得超过底层临时凭据剩余寿命。管理预览建议 60 秒。
- iOS 使用独立 URLSession，按服务端返回原样发送 URL 和签名头，不二次编码、不附加业务 Authorization、Cookie 或通用网络拦截器。限制上传与下载为配置的 OSS 域名，禁止跨域重定向。系统原生客户端无需放开浏览器 CORS。
- 采用 Content-Type、Content-MD5、x-oss-forbid-overwrite 等签名约束。Content-MD5 为最终 JPEG 字节 MD5 的 Base64，业务摘要另用 SHA-256 小写 hex。ETag 仅作诊断。若采用 bucket 默认私有 ACL，可省略对象 ACL 头并禁止客户端改 ACL。显式指定私有 ACL 时必须纳入签名并联调权限。
- **版本控制例外**  阿里云对已开启或暂停版本控制的 bucket 不支持依靠禁止覆盖头保护同名键。上线前检查配置。优先用未启用版本控制的专用 staging bucket；若有版本控制，必须绑定 versionId 并按版本读取和回收，禁止回退为读取最新对象。两种配置都要核对实际字节摘要。
- max_bytes 是应用契约。不能单靠预签名 PUT 中的声明限制实际体积。签名实现支持时绑定准确长度并实测，服务端 HEAD 查长度，流式下载设置硬上限，超限立即拒绝及清理。若要求上传前由 OSS 强制范围限制，另评估带大小条件的 POST Policy。
- 参考阿里云 [预签名上传说明](https://www.alibabacloud.com/help/en/oss/developer-reference/v2-presign-upload) 和 [PutObject 参数与错误](https://www.alibabacloud.com/help/en/oss/developer-reference/putobject)。

### 4.3 完成确认及后台校验

1. 根据登录账号和操作 ID 查服务端记录。禁止客户端传入目标用户、bucket、object_key、外部 URL 或直接选择已存在文件。核对待发布指针、会话状态和期限。
2. HEAD 检查对象存在、长度、类型，记录 ETag 和可用的版本 ID。查不到对象可短暂重试；权限和网络错误不能当作未上传。已取消或超时的键即使迟到写入，也永不发布。
3. 数据库提交后投递去重任务。工作进程对选定对象只读一次，边读边算 SHA-256，检查 JPEG 文件头、完整解码、实际边长、像素总数、颜色空间和帧数。声明不一致、解码异常、截断或超限进入拒绝状态。仅从校验过的同一份内容生成展示图。
4. 校验后进入审核，审核对象与待发布内容绑定同一个内容摘要。通过才写正式派生图并核对两份对象可读。若审核异步返回，校验来源、回调签名、任务 ID、摘要和重复回调。第三方不可用时保持待审，禁止超时自动放行。
5. 短事务锁定账号头像记录，再次核对账号状态、待发布操作、代次和资产状态。切换指针、递增版本、写审计及事件记录一起提交。不要在事务中等待 OSS 或审核服务。部分写入、事务回滚、旧任务迟到均交由后台回收。

### 4.4 失败、重试与回收

| 场景 | 处理 |
|---|---|
| PUT 超时或 409 同键已存在 | 先请求 complete。对象匹配则继续，确实缺失才重传。摘要不符废弃该次操作，重新申请新键 |
| PUT 签名过期 | 查询会话，未上传且仍有效时重签同键。先判断权限错误类型，禁止无限重签 |
| complete 返回前断网 | 用相同操作 ID 与幂等键重试，已进入处理的只返回现状 |
| 进程被杀 | 重新登录同一账号后查询服务端。待检阶段只查状态，未传且本地文件仍存在时允许重试，文件丢失则重选 |
| 审核或生成失败 | 短暂故障建议 10 秒、1 分钟、5 分钟重试并加随机延迟。持续异常转人工或失败并告警，旧图可继续显示 |
| 发布成功但通知失败 | 事件发件箱重投。前台、进入个人页和业务刷新主动对账 |
| 删除文件失败 | 先撤销展示及签发，再异步重试物理删除。404 视为已清理，其他失败进入重试队列 |

建议每 15 分钟扫描超时会话、未派发任务和孤儿对象。暂存图在完成、拒绝、取消或超时后尽快清除，最晚 24 小时内处理；签名到期后再次检查迟到上传。人审超过暂存期限需先转入隔离审核存储或终止重选。旧展示图、删除图及失败派生图在撤销引用后 24 小时内回收。清理前复查当前指针、任务依赖、其他有效引用和留证状态。仅 staging 可配置短期生命周期兜底，禁止对所有 ready 对象按年龄清除。若存在合规留证，按已批准期限隔离保存并记录原因，到期销毁。

## 5. 服务端数据与状态

### 5.1 Django 模块及数据表建议

在 HikingServer/accounts/avatar/ 集中放置模型、接口、状态机、签名服务与异步任务。接入现有 accounts 模型发现和迁移机制。文件读写适配器下沉到 file_manager，避免账号模块反向依赖聊天室。下表为逻辑结构，所有时间使用 UTC。

| 表 | 核心字段 | 约束及索引 |
|---|---|---|
| account_avatar | user_id、current_asset_id 可空、pending_asset_id 可空、revision、avatar_revision、updated_at | user_id 唯一。首次读取无行返回两个版本 0。指针只允许引用同账号资产 |
| account_avatar_asset | uuid、owner_id、state、source_file_id、small_file_id、large_file_id、storage_profile、source_version_id、expected_bytes、expected_sha256、actual_sha256、width、height、reason_code、review_task_id、expires_at、published_at、purge_after、created_at | UUID 唯一，索引 owner+created_at、state+expires_at、purge_after。审核任务 ID 非空唯一 |
| account_avatar_operation | user_id、action、idempotency_key、request_hash、asset_id、result_revision、created_at | 用户+动作+幂等键唯一，保留至少 24 小时。仅存结果引用，不保存签名 URL |
| account_avatar_event | event_id、user_id、asset_id、kind、revision、actor、reason_code、delivery_state、next_retry_at、created_at | 事件 ID 唯一；按投递状态和时间扫描。审计记录与可删除投递记录分开保留 |

复用 ManagedFile，暂存和派生图分别登记，is_public=false。业务关系 business_type 使用 account_avatar_source、account_avatar_small、account_avatar_large，business_id 为资产 UUID。文件模块新增用途白名单和专属访问检查。普通文件列表、通用签名、下载和删除接口不能绕过头像权限或清除有效引用。审核中原件即使本人持有文件 ID 也不能走通用下载。注销前先登记对象清理任务，避免用户外键级联删除后丢失存储键。

### 5.2 状态机与并发

```text
allocated → verifying → reviewing → publishing → active → retired
     │          │            │           │           └→ removed
     └→ expired └→ rejected  └→ rejected └→ failed
任何未发布操作 → cancelled / superseded
```

- revision 表示账户头像操作状态版本。创建请求、替代待处理操作、取消、终态发布、失败清空待处理项和移除时更新。内部处理进度使用操作状态，不能让客户端依赖某个中间状态一定可见。
- avatar_revision 仅在已展示内容改变时递增，包括发布、删除和下架。新建待审核操作不影响当前显示版本。删除后保留空指针及版本，防止旧缓存复活。
- 客户端写入前携带 expected_revision。先查幂等记录，再锁账户和头像行校验版本。相同幂等键及相同请求返回原操作当前状态；相同键不同内容返回 409。不同设备写冲突要求刷新和用户重新确认。
- 同一账号最多一个待处理操作。用户确认重选后，申请新操作时同时将旧操作标为 superseded。旧回调只能清理自己的文件，不能发布或清空新指针。
- 移除和管理员下架事务中同时撤销当前及待处理操作。被拒时仅清除匹配的 pending，保留 current。任务按资产 UUID 和预期状态比较更新，支持重复投递。严禁通过写入空 avatar_url 模拟删除。

## 6. 前后端接口契约草案

统一前缀 `/api/v1/accounts/me/avatar/`。使用现有认证、限流、请求跟踪和尾斜杠规范。成功响应为 `{"code":0,"msg":"success","data":{}}`，错误沿用整数 code，在 data.reason_code 内放稳定业务错误码。示例仅展示 data，时间为 UTC ISO 8601，UUID 使用字符串，大整数版本按十进制字符串传输。写操作携带 Idempotency-Key，客户端为同一次重试复用 UUID，主动重选生成新 UUID。签名 URL 响应设置 Cache-Control 为 private, no-store。

### 6.1 账户接口

| 编号 | 方法及相对路径 | 输入 | 成功及约束 |
|---|---|---|---|
| A01 | GET 根路径 | 无 | 200 当前头像、版本和 pending 摘要。无图仍为 200 |
| A02 | POST uploads/ | expected_revision、mime、byte_count、width、height、sha256、md5_base64 | 201 创建操作，返回上传凭据。重放 200，不另建资产 |
| A03 | GET uploads/{id}/ | 路径 ID | 200 操作状态、原因、重试提示、当前版本。不自动返回可写凭据 |
| A04 | POST uploads/{id}/renew/ | 空对象 | 200 仅本人、仍为 pending、allocated 未过期且尚无可确认对象时重签。不得延长操作总寿命 |
| A05 | POST uploads/{id}/complete/ | 可选 etag | 202 已受理待处理，已终态重放 200。校验失败返回明确原因 |
| A06 | DELETE uploads/{id}/ | 路径 ID | 200 取消该未发布操作，不影响当前头像或后续操作。已发布返回 409 并提示使用移除 |
| A07 | DELETE 根路径 | If-Match 携带 A01 的带引号 revision | 200 新版本及空头像，取消全部待发布操作。无图无 pending 时幂等成功 |

A01 返回 ETag，例如 `"12"`。A02 的 expected_revision 与其数值一致。A07 缺少条件头返回 428，版本冲突 412。A02 版本冲突 409。会话 ID 即资产 UUID。签名过期与业务到期独立。其他用户访问操作一律返回 404。

**申请参数示例**（摘要是格式示例，联调时必须由同一 JPEG 计算）

```json
{
  "expected_revision": "12",
  "mime": "image/jpeg",
  "byte_count": 184320,
  "width": 1024,
  "height": 1024,
  "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "md5_base64": "AAAAAAAAAAAAAAAAAAAAAA=="
}
```

**A02 响应示例**（示意域名与签名不可使用）

```json
{
  "upload_id": "a4c38ee0-4e71-4391-8e52-355336c89cd3",
  "revision": "13",
  "state": "allocated",
  "expires_at": "2026-12-13T13:30:00Z",
  "upload": {
    "method": "PUT",
    "url": "https://oss.example.invalid/staging/object?signature=REDACTED",
    "headers": {
      "Content-Type": "image/jpeg",
      "Content-MD5": "AAAAAAAAAAAAAAAAAAAAAA==",
      "x-oss-forbid-overwrite": "true"
    },
    "max_bytes": 2097152,
    "expires_at": "2026-12-13T13:05:00Z"
  }
}
```

**A03 / A05 处理响应示例**

```json
{
  "upload_id": "a4c38ee0-4e71-4391-8e52-355336c89cd3",
  "state": "reviewing",
  "revision": "13",
  "reason_code": null,
  "retry_after_seconds": 5
}
```

**A01 发布后示例**

```json
{
  "revision": "14",
  "avatar_revision": "4",
  "current": {
    "small_url": "https://oss.example.invalid/ready/s128.jpg?signature=REDACTED",
    "large_url": "https://oss.example.invalid/ready/s512.jpg?signature=REDACTED",
    "expires_at": "2026-12-13T13:04:00Z"
  },
  "pending": null
}
```

current 可空。pending 非空时包含 upload_id、state、expires_at。A01 另可返回 last_result，包含最近一次本人操作 ID、状态和安全原因码，解决另一台设备看不到拒绝结果的问题。发布后先读取 A01 再展示正式头像。移除后 current 与 pending 均为空。存储签名服务短暂不可用时返回 current 中的 availability=unavailable，省略链接并保留版本，不得被前端理解为已删除。

### 6.2 业务消费与批量续签

- GET auth/session/ 的用户摘要建议增加可选 avatar_revision 和 has_avatar。登录结果持久化只保存这两个字段。A01 不依赖聊天室权限。
- IM 作者、联系人、私聊线程、队员和现场共享列表统一返回可选 avatar_revision、avatar_url、avatar_expires_at。avatar_url 指向 small。私聊线程头像取对端，队伍与地点封面继续走各自规则。缺少字段的旧客户端仍能解码。删除明确返回 has_avatar=false 及新版本。
- 沿用现有 IM_AVATAR_RESOLVER 的二元组兼容路径，在 public_avatar 包装层合并版本。解析、签名失败按单个头像降级。列表先批量预取有效资产，同页同作者同规格只签一次。权限先由调用方过滤，不能从 resolver 推断查看者有权访问。
- 新增 `POST /api/v1/hiking/map-chat/rooms/{room_id}/avatar-links/`。请求为 `{"author_ids":["房间内的公开作者 UUID"],"variant":"small"}`，最多 50 人，去重。响应 items 含 author_id、available 和可用时的头像三字段。检查当前用户可访问此房间及这些作者的可见资料，不能仅检查房间存在。不可见、未知或已屏蔽项统一 available=false。无房间权限返回 403。地图只为当前可见共享条目请求，名单变化须立即移除旧标记。非聊天联系人通过原有资料接口重新鉴权。
- 上述批量接口不接受裸用户 ID、文件 ID 或任意对象键。large 只在本人或已授权的资料详情中签发。更新 IM 接口需同步 [服务端契约](../HikingServer/map_chat/openapi.json) 与 [需求契约副本](即时通讯/技术设计/契约/openapi.json)，并扩充契约测试。本文不改变当前接口基线。
- 本人设备接收 account.avatar.changed 或操作结果事件，携带 event_id、revision、avatar_revision、状态。对其他用户仅在已有授权上下文下按需推送公开作者 ID 和版本，禁止广播全局账号 ID、图片地址或审核原因。首版可通过已有业务刷新实现他人更新，无需对大群全员扇出。离线后以服务端读取为准。

### 6.3 异常处理表

| HTTP / 原因 | 客户端行为 |
|---|---|
| 400 INVALID_METADATA、413 FILE_TOO_LARGE、415 UNSUPPORTED_FORMAT | 阻止重试相同字节，重新处理或选图 |
| 401 SESSION_EXPIRED | 按现有认证流程刷新一次，仍失败要求重新登录；换号丢弃旧任务 |
| 403 AVATAR_DISABLED / ACCOUNT_RESTRICTED | 展示暂停或限制说明；保留旧头像。上传功能开关不阻止删除 |
| 404 UPLOAD_NOT_FOUND | 停止任务并对账，不暴露其他账号操作 |
| 409 REVISION_CONFLICT / SUPERSEDED / ALREADY_ACTIVE | 读取 A01，提示在其他设备已更改，不自动覆盖 |
| 409 IDEMPOTENCY_CONFLICT | 保留冲突诊断，禁止自动换键绕过 |
| 409 OBJECT_NOT_FOUND | 短暂重查，确认未收到再重传 |
| 410 UPLOAD_EXPIRED | 清理旧会话，经用户重试创建新操作 |
| 422 HASH_MISMATCH / INVALID_IMAGE | 废弃文件，提示重选；审核拒绝作为 A03 终态 rejected 返回 |
| 429 RATE_LIMITED | 遵循 Retry-After；建议单账号每小时 10 次、每天 30 次新申请，幂等重放不重复计费 |
| 503 STORAGE_UNAVAILABLE / REVIEW_UNAVAILABLE | 保留可恢复状态，指数退避；客户端不显示存储服务原始错误和凭据 |

## 7. 客户端开发拆分与刷新规则

| 层 | 文件或模块建议 | 具体职责 |
|---|---|---|
| 账户展示 | AccountManagementView、AccountManagementViewModel、SettingsView | 统一使用账户头像状态，呈现选择、裁剪、移除、待审和失败。保持原生导航及 TabView |
| 领域层 | AccountProfile、AvatarSnapshot、AvatarUploadState | 分开描述 current 和 pending。解码缺字段兼容旧接口，按版本拒收乱序结果 |
| 账户数据层 | DefaultAccountManagementRepository、AvatarRepository | 对接 A01 至 A07，幂等、刷新、账号隔离。网络不可用时不阻断已有资料页 |
| 本地处理 | AvatarImageProcessor、AvatarUploadCoordinator | 图片采样、裁剪、转码、摘要和上传任务恢复。UI 主线程只接收状态 |
| 文件传输 | Core/OSS 或现有签名传输适配器 | 独立 URLSession 上传文件，进度、取消、超时及 OSS 错误映射。禁止把业务 Token 带给 OSS |
| 展示与缓存 | AvatarImageView、AvatarImageLoader | SwiftUI 资料卡、列表和 UIKit 地图共用加载器。占位、合并并发、受控重签、内存警告清理 |
| IM 和地图 | ChatModels、ChatStore、ChatRuntime、HikingInboxStyle、LiveAvatarLayer | 同步字段、去除持久化签名、复用标记、离开房间清理。保留现有头像图层开关和匿名统计阈值 |

**缓存规则**

1. 本人键为「环境 + 登录账号 + avatar_revision + 规格」。房间内他人键增加房间 ID、公开作者 ID 与可见性代次。联系人使用对应业务作用域。头像图片首版只做受控内存缓存，禁止默认 URLCache 把带签名地址落盘。
2. 同键合并请求，列表和地图优先缩略图。图片下载失败保留默认图。签名临近到期只在需要下载时续签；403 或 404 先回查业务可见性，最多重新签名一次。禁止拿旧链接无限重试。权限失效、删除、下架、登出必须清除对应缓存和在途下载。
3. MapKit 标记以 session_id 维持身份，用 avatar_revision 判断内容变化。URL 轮换不重建标记。绑定回调核对账号、房间、会话、版本、可见性与位置有效期；旧图未返回时标记已复用，不得回填。失败的同版本允许限次重试，不能被原有版本判断永久跳过。
4. 当前版本变化后更新圆形头像与已展开的聚合名单。不得重设地图中心、清除其他成员、重新开启共享或打断聊天输入。无头像的活跃共享者仍应显示占位标记。
5. 前台本人设备优先事件刷新。审核时遵循 retry_after_seconds，缺省按 2、5、10、30 秒退避，页面离开或后台暂停。可见的其他人头像随列表刷新、房间重进及最多 180 秒的前台权限重检更新。账号切换后再收到旧响应必须丢弃。
6. 删除或下架后立即停止新签发。在线端收到事件立即清除，未收到事件的展示在权限重检时清除。已发出的独立 OSS 链接可能在有效期内仍可使用，已被他人保存的副本无法远程收回。若产品要求秒级强制撤销，需另外评估鉴权代理并调整直读设计。

## 8. 审核、运维与上线

### 8.1 审核后台

- 后台提供待审核、已通过、已拒绝、已下架和处理异常筛选。详情显示受控预览、提交时间、状态流转、原因码、操作记录。普通运营账号不可浏览暂存区或取得原始对象键。
- 拆分查看、复审、下架和解禁权限。复审与下架须填写原因，操作带资产 ID 与期望版本。若被举报的旧头像已更换，只处理该资产，不误删当前新图。禁止管理员以用户身份上传。
- 审核不通过提示「头像未通过审核，请更换图片」，网络故障提示「处理暂时失败，请稍后重试」。误判可走已有反馈渠道。封禁或注销后禁止签发和迟到发布。
- 参考 IM_REVIEWER 的适配方式，单独配置头像审核策略。开发模拟审核只在隔离测试配置下启用。生产审核未配置、超时或异常时保持待审或关闭新上传。

### 8.2 可观测性与容量

| 指标 | 建议目标与动作 |
|---|---|
| 申请、完成、查询接口 | 正常负载 P95 分别小于 300、800、300 毫秒；完成接口不等待审核 |
| 上传与处理 | 分别记录直传成功率、确认率、审核耗时、发布率。正常网络和自动审核下，完成确认至发布 P95 小于 30 秒，人工审核单列 |
| 刷新 | 本人在线收到发布结果后 2 秒内切换。100 个可见条目按 50 个一批续签，同一代次最多 2 次批量请求，重复作者合并 |
| 故障告警 | 15 分钟内有效样本至少 100 次，签名或确认服务端错误率高于 2% 告警；另监控待审积压、清理超时和签名刷新异常 |
| 成本 | 按 10 万个有效头像、每人两份合计 320 KiB 目标估算约 30.5 GiB。暂存、留证、版本和备份另计。每日 10 万次未命中读取、每次 64 KiB 约 6.1 GiB 下行 |

请求日志仅保留请求 ID、操作 ID、阶段、字节数、耗时、错误分类和脱敏 OSS request ID。检查 Django API 请求响应摘要、移动端网络日志、异常上报、抓包导出与后台审计。禁止完整签名、访问凭据、原始图片、GPS 和私有链接进入日志。上传及下载响应按敏感字段过滤。

### 8.3 分期交付

| 阶段 | 服务端与 OSS | iOS | 放行依据 |
|---|---|---|---|
| AV-S1 契约与只读 | 数据迁移、默认无头像、A01、读取权限、测试 bucket 与最小权限验证 | 账户行、默认图、兼容字段、加载器 | 老用户、旧客户端正常；跨账号不可读 |
| AV-S2 上传闭环 | A02 至 A06、校验、审核、派生、任务去重、清理 | 相册、拍照、裁剪、直传、恢复与待审状态 | 真 OSS 完成首次和替换上传；审核失败旧头像保留 |
| AV-S3 全端同步 | A07、IM 头像解析、批量续签、事件与注销 | 联系人、私聊、群聊、地图头像和名单刷新 | 两账号、两设备刷新，删除与权限撤销通过 |
| AV-S4 运营和灰度 | 审核后台、审计、压测、告警、清理演练 | 真机弱网、无障碍、内存、回归 | 验收清单全通过，回滚演练有记录 |

先部署兼容字段和迁移，再启用读取，最后按内部账号、小范围、全量开启写入。建议新增 ACCOUNT_AVATAR_UPLOAD_ENABLED、ACCOUNT_AVATAR_READ_ENABLED，独立于 IM_AVATARS 位置共享开关。关闭写入时拒绝新申请，允许在途任务安全收尾或统一取消。紧急下架时停止签发，客户端回退占位。回滚不删表、不清空 bucket，不关闭删除与审计通道。

## 9. 验收清单

全部为待执行用例。开发联调用独立测试 bucket、账号 A 和 B。A 在两台设备登录，B 用于验证他人视角。自动化可使用模拟存储，发布前需补真实 OSS 和真机记录。

| ID | 操作 | 预期结果 |
|---|---|---|
| T01 | 老用户首次打开，未登录用户进入设置 | 正确占位，未登录无上传权限，原有身份管理正常 |
| T02 | 选择 HEIC 横图、旋转照片、透明 PNG 并裁剪 | 预览与方图内容一致，方向正确，圆形显示无空边 |
| T03 | 取消选图、拒绝相机、iCloud 下载失败 | 有恢复路径，不产生上传会话或远端对象 |
| T04 | 上传超大、伪造 MIME、动画、截断图或解码异常图 | 端侧或后端拒绝，不出现在任何公开页面 |
| T05 | 正常首次上传，核对网络请求 | 二进制仅发往 OSS，无业务 Token，业务端只收元数据；审核通过后生成两份私有图 |
| T06 | 图片携带定位、拍摄时间和设备元数据 | 检查上传图和展示图，均不含用户元数据 |
| T07 | 篡改键、方法、签名头或上传其他字节 | OSS 或服务端拦截。摘要不符禁止发布，无法覆盖其他对象 |
| T08 | PUT 已成功但丢失响应，重复 complete，重复投递审核结果 | 仅一份有效资产和一次版本切换 |
| T09 | 断网、杀进程、签名过期、操作超时 | 先查状态再恢复。过期会话不复用，临时文件按时回收 |
| T10 | B 猜测 A 的操作 ID，尝试通用文件下载、删除或续签 | 返回拒绝，无他人文件信息及签名泄漏 |
| T11 | A 上传新图被拒、审核不可用、派生图只成功一份 | 旧头像始终可用；后台可追踪重试或回收 |
| T12 | 两台设备同时更换，慢任务后完成 | 旧版本请求冲突，用户确认的新操作胜出，无晚到覆盖 |
| T13 | 待审时删除或注销，再到达审核通过回调 | 当前及待审都撤销，头像不会复活，清理任务可追踪 |
| T14 | A 上传中退出并登录 B，原请求随后返回 | B 看不到 A 的预览、任务、图片缓存或错误反馈 |
| T15 | 私聊、联系人、历史消息资料卡、队伍和地图同时展示 A | 更新后版本一致，旧端缺字段仍能正常聊天 |
| T16 | A 未共享位置时换头像；再主动公开并由 B 打开头像图层 | 首次不产生位置会话；主动开启后 B 可看到 A，匿名统计不因此增加 |
| T17 | A 共享中换头像，B 查看聚合名单并缩放 | 头像更新，地图不跳动，聚合人数与剩余共享时间不变 |
| T18 | 同一头像轮换签名、下载失败、标记复用、共享到期 | 无签名引发的闪烁，无错图和过期标记；失败可重试 |
| T19 | 删除、运营下架、屏蔽、退出房间 | 当前权限下不再新签发，撤销相应可见缓存，旧链过期后不可用 |
| T20 | 模拟存储删除失败、任务重复和超时孤儿对象 | 后台可补偿，排除当前使用中对象，无重复误删 |
| T21 | 核对 API 日志、SQLite、持久化会话、崩溃上报 | 不含可复用签名、密钥、原始图和 GPS |
| T22 | 100 个头像快速滚动、重复进出地图，开启 VoiceOver 与大字号 | 批量请求有界，内存可释放，控件可读可点，退出后无旧图回填 |

验收记录应附构建号、环境、测试账号代号、操作 ID、结果截图、脱敏请求时序和对象清理证据。不能用静态预览替代实际上传、审核与双端验证。

## 10. 评审需确认

1. 设备临时账号是否开放上传。建议先仅开放可恢复账号。
2. 审核供应商、人工复审时限及留证规则。建议首版审核通过后才对其他用户生效。
3. 当前 OSS 配置是否支持专用私有前缀、禁止覆盖、独立生命周期和签名头。联调前核对真实 bucket 版本控制状态。
4. 首版是否接受最长 180 秒的已发读链有效窗口，以及只提供静态头像。以上验收以接受该窗口为前提。

## 11. 开发环境落地与复验记录

### 11.1 现在如何测试

1. 正式账号登录开发版，在「设置 → 账户管理」点顶部头像。选择静态照片或在真机拍照，拖动、缩放、重置后点「保存」。相机授权被拒时可打开系统设置或切换到相册。
2. 上传完成后，账户页轮询审核结果。其他页面继续使用原头像。上传中断可回到账户页继续上传。若进程重启后无本机草稿，可取消旧操作后重选。操作从申请起有效 30 分钟，包含人工审核等待时间。
3. 开发机打开 [Django 头像管理](http://127.0.0.1:18286/admin/accounts/avatarasset/)，使用有权限的员工账号筛选 reviewing，勾选目标记录，选择原因和「通过头像审核」或「拒绝头像」。通过须选择「符合规范」。下架只处理勾选时对应的有效资产，同时取消该账号待审更换。记录见 [审核事件](http://127.0.0.1:18286/admin/accounts/avatarevent/)。
4. 本人待审时每 5 秒刷新，其他时间账户页每 45 秒刷新。另一账号进入同一聊天室检查作者、联系人、私聊和历史消息。会话首版按最近 150 条中的作者分批续签，每批最多 50 人，前台每 45 秒重新鉴权。现场沿用现有共享权限和约 5 秒的快照，队伍约 10 秒。头像更新本身不会开启共享。
5. 删除时需要再次确认。旧读链最多约 180 秒有效。测试同一账号在不同设备上的竞争写入时，需同时满足现有登录会话策略。服务端用操作版本防止误覆盖，客户端收到冲突必须重新选择。

### 11.2 运行配置与源文件

| 范围 | 实现与注意事项 |
|---|---|
| 数据库 | [0017](../HikingServer/accounts/migrations/0017_account_avatar.py) 新增资产、指针、幂等记录和事件表。[0018](../HikingServer/accounts/migrations/0018_avatar_review_permissions.py) 拆分审核和下架权限。部署先执行 `python manage.py migrate accounts` |
| 后端 | [接口](../HikingServer/accounts/avatar_views.py) 和 [存储、校验、发布、回收](../HikingServer/accounts/avatars.py)。同账号每小时最多新建 20 次。签名 PUT 仅可写指定对象，绑定 MIME 和 Content-MD5，服务端核验长度、SHA-256 和实际解码结果 |
| OSS | 使用已有 ALIYUN_OSS 配置，实际键前缀为 `hiking/{HIKING_OSS_ENV}/avatars/`，下分 staging 与 ready。复用 hiking_oss 私有文件登记，通用文件接口与 STS 无权读取。部署须确认环境变量、bucket、HTTPS 外网端点、版本控制和拒绝覆盖策略。当前按未开启版本控制的 bucket 实现，未支持切换 bucket 后跨配置寻址 |
| 上传开关 | `AVATAR_UPLOAD_ENABLED` 仅 dev 默认开启。其他环境需显式设为 1。部署必须显式区分 HIKING_OSS_ENV。关闭新申请不影响删除。内建头像读取开关为 `AVATAR_READ_ENABLED`。IM_AVATARS 仍独立控制地图位置共享 |
| 审核 | [Django Admin](../HikingServer/accounts/admin.py) 使用 view_avatarasset、review_avatar、remove_avatar 和 view_avatarevent 权限。默认 `AVATAR_REVIEWER=manual`。可配置返回布尔值的审核函数导入路径，函数接收 image 和 text。不可用时保留旧图，定时补偿直至过期。生产未配置外部自动审核 |
| 异步任务 | [任务入口](../HikingServer/accounts/tasks.py) 绑定 hiking_server.celery。开发配置走 IM_LOCAL_QUEUE，worker 应注册 accounts.tasks.verify_avatar 和 accounts.tasks.avatar_maintenance。Beat 每分钟补偿超时、漏投与清理。过期后额外等待 10 分钟再清扫，覆盖迟到 PUT。不能对 ready 设置按年龄无差别删除的生命周期 |
| iOS | [相册、拍照、裁剪和预览](../HikingApp/HikingAppClient/Features/AccountManagement/Presentation/AvatarEditor.swift) · [受保护的本地草稿和上传恢复](../HikingApp/HikingAppClient/Features/AccountManagement/Infrastructure/AvatarTransfer.swift) · [内存缓存](../HikingApp/HikingAppClient/Features/AccountManagement/Presentation/AvatarPhoto.swift) |
| IM 与地图 | [房间授权和续签](../HikingServer/map_chat/social.py) · [会话刷新](../HikingApp/HikingAppClient/Features/MapChat/Application/ChatRuntime.swift) · [原生标记复用](../HikingApp/HikingAppClient/Features/MapChat/Presentation/Map/LiveAvatarLayer.swift)。通过业务刷新同步，未新增全局头像推送 |

### 11.3 验证结果与上线前检查

- 开发环境临时账号通过 HTTP 申请上传、真实 OSS PUT、确认、Celery 派生、人工待审、调用发布服务、签名读图、删除。分别读回 128 和 512 正方形图。另测重复 PUT 返回 409、匿名读取返回 403。临时账号和对象已清理。审核页面权限和按钮通过 Django 测试客户端单独验证。
- [头像服务端测试](../HikingServer/accounts/tests_avatar.py) 覆盖越权、幂等、撤销与审核竞争、文件隔离、后台权限和任务投递。头像、注销、文件、日志与 IM 定向回归 51 项通过。运行 `python scripts/verify_map_chat.py` 核对 69 项 HTTP 操作。扩大到 accounts 等 176 项后，4 项原有访问限制测试失败，在改动前版本可复现。
- [iOS 测试](../HikingApp/HikingAppTests/AvatarTests.swift) 覆盖 JPEG、摘要、签名头解码。模拟器测试不能替代真机相机、相册授权、弱网杀进程、两设备头像刷新、地图聚合和无障碍现场验收。
- 生产切换前还需在目标环境配置审核值班与告警、存储生命周期、容量压测和合规保留策略。当前未启用线上灰度，也未执行真实用户头像变更。
