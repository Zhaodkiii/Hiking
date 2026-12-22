# Hiking 项目需求总纲与分期交付

> **2026-12-22 · HK-31 离线优先、多级缓存与统一资源管理**　[需求总纲](31-离线优先与统一缓存/README.md) · [全文检索](31-离线优先与统一缓存/index.html) · [体验与规模](31-离线优先与统一缓存/00-体验目标与规模设计.md) · [ETag 契约](31-离线优先与统一缓存/09-ETag与HTTP协议.md) · [跨系统协作](31-离线优先与统一缓存/10-服务端OSS与关联系统.md)。V1.0 为需求基线，已接入客户端、服务端和管理后台。[工程实施与分阶段验收](31-离线优先与统一缓存/实施与分阶段验收.md) 记录本地证据和待放行项。[90 条复验](31-离线优先与统一缓存/90条复验.html) · [需求与资源覆盖](31-离线优先与统一缓存/台账/需求与资源复验覆盖.csv)。本轮 19 条通过、65 条部分通过、6 条阻塞，暂不放行。

> **2026-12-22 · HK-30 统一通知与推送**　[需求总纲](30-统一通知与推送/README.md) · [全文检索](30-统一通知与推送/index.html) · [配置状态](30-统一通知与推送/00-现状与配置.md)。通知交付、用户偏好、角标和后台治理以该专篇为评审基线。三端七阶段已接入，已执行本地迁移，真机沙盒前台与锁屏测试通过，日常外发关闭。[102 项复验](30-统一通知与推送/实测验收.html) · [真机记录](30-统一通知与推送/10-本地迁移与真机复验.md) · [工程交接](30-统一通知与推送/09-工程落地与验收.md) · [实测截图](../运行截图/HK30/index.html)

> **2026-12-15 · 活动发布重构实施记录**　[HK-23 产品需求](23-拍照自动上传与线路发布/01-产品需求.md) · [技术重构](23-拍照自动上传与线路发布/02-技术重构.md) · [验收计划](23-拍照自动上传与线路发布/03-验收计划.md)。后文记录的手选 12 张照片、按版本生成图片和同步提交为历史实现。开发版已实现拍照后自动私密上传、公开范围内全部标记及照片随线发布、任务等待补传、按版本引用已有图片。尚未上线。

| 文档信息 | 内容 |
|---|---|
| 版本与状态 | v1.4 · 2026-12-12 · 整合地点群、队伍群、私聊与好友评审提案，原有实现基线沿用 12 月 10 日核对结果。汇总评审稿。阶段按依赖排序，未约定日历工期 |
| 使用对象 | 产品用第 1–3 节定范围，iOS 与服务端用第 4–7 节对齐实现，测试与运营用各阶段的放行条件及第 8 节验收 |
| 范围 | 个人徒步记录、目的地与线路、离线线路、出发计划与同行、发现首页、客户端管理与服务端运营、即时通讯试点提案 |
| 维护方式 | 本文管理跨模块规则、阶段和契约口径。专篇保留逐屏设计、算法、错误场景和逐帧依据。变更时同时更新总纲对应行和所属专篇，沿用已有字段与路径 |

**目录**　[产品目标](#goal) · [现状与功能](#scope) · [阶段交付](#phases) · [架构与目录](#architecture) · [数据与文件](#data) · [OSS 直连与目录](#oss) · [参考项目实现](#oss-reference) · [接口契约](#api) · [跨端调用示例](#flows) · [验收与决策](#release) · [原文导航](#sources)

<a id="goal"></a>

## 1. 最终目标与业务对象

**让用户能决定去哪、走哪条线、哪天和谁出发，到现场断网也能记录，结束后能回看，并自行决定是否把一份处理过的线路分享给别人。** 管理员能在手机上维护可被找到的目的地和范围，并解释每条公开线路为什么列在该地点下。

以武功山为验收样例。管理员发布武功山及其范围。作者发布金顶往返、穿越两条线路。用户按耗时选金顶往返 v2，下载后约周六出发，或独自前往。途中在岔路标一点、拍两张照片，暂停后继续，结束时可跳过归类和评分。下次打开手机仍看得到这次活动。选择启用备份后，同账号另一设备能看到完整活动；另一位游客只能看到作者明确发布的线路。

| 对象 | 回答的问题 | 关系与边界 |
|---|---|---|
| 目的地 D、范围 B | 去哪个区域？哪些线可能穿过？ | 一地多线、一地多次范围修订。可先有名称和地区再补范围。集合点、个人标记点均有各自的数据归属 |
| 线路 R、版本 V | 推荐怎么走？当时选了哪个版本？ | 每条线有稳定身份，可发布多版。公开版有一个经确认的主目的地。部分轨迹可标记 partial，组队选线要求 complete |
| 计划 P、报名 M | 哪天、哪些人一起走？ | 一版线路可有多次出发。计划发布锁定 V；改期换线产生行程修订。报名成功、获批、确认成行分别有回执 |
| 私人活动 A、标记 W、附件 T、文件 F | 这个人实际走了什么、看到了什么？ | 一次行走一个 A。参考 V、计划 P、归类 D 均可空。每张照片有独立附件；一个 W 可有多张。本人保存、备份、公开分别确认 |
| 离线包 | 这台设备断网能看什么？ | 按 R/V 固定参考线、点位与必需图片；线路包和底图分别校验、分别显示状态。实走轨迹另存 |
| 即时通讯 IM | 在哪交流、跟谁同行、如何单独联系？ | 每个地点自动绑定长期公共群，按发送时判定现场或场外。每支队伍绑定私密群。双人私聊由好友关系与陌生人额度控制 |

<a id="scope"></a>

## 2. 当前基线与目标功能

以下 S1–S6 基线于 2026-12-10 按本地工作树静态核对。下表的“已有代码”表示找到入口或存储实现；设备实测、服务联调和生产发布分别验收。

| 功能 | 已有依据 | 目标与交付阶段 |
|---|---|---|
| 记录入口、地图与统计 | AppCoordinatorView 持有单一会话，记录 Tab 打开全屏；HikingRecording 下有地图、系统底卡、海拔与偏离计算；有 Live Activity 扩展 | S1 验证权限拒绝、锁屏、低精度、暂停与恢复；计时、定位、跟随及回到正在记录的活动可独立使用 |
| 地点照片、完成、评价、历史 | 有 SQLite 的 hike/fix/hike_waypoint/hike_review，独立照片目录、完成流程和历史详情 | S1 验证保存先于评价、草稿与正式评价隔离。S2 增加稳定附件 ID、账号归属、备份与恢复 |
| 账号、文件与后台 | Django 根路由已挂账号、令牌、文件、OSS、后台；ManagedFile 有归属、对象键、大小、MIME、MD5、软删除 | S2 在现有能力上增加徒步事务、文件字节校验与活动级授权。12 月 12 日复核根路由已挂载记录、线路和计划，聊天室尚待接入 |
| 地点库、选线、地图管理 | 12/13/17 有关系、候选算法及管理员交互设计；现有 iPhone 导航有五项 | S3 起建设受权的地点管理、正式线路归属和公开发现。管理入口根据角色显示 |
| 找线路、发布、离线与收藏 | 01/03/05/06 定义轨迹和清单；本机以前次活动作参考已有模型 | S3 提供可查询的版本；S4 完成用户生成线路、收藏、文件下载和离线包管理 |
| 首页与找同行 | 现首页入口为 HomeDashboardView；11/14 定义目标首页和招募 | S1 接本地入口；S3 接公开地点线路；S5 接计划、报名与行前卡；S6 验收首页跨模块状态 |

代码入口见 [iOS 导航](../HikingApp/HikingAppClient/App/Sources/App/AppCoordinatorView.swift)、[记录模块](../HikingApp/HikingAppClient/Features/HikingRecording)、[SQLite 建库](../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingTrackStore.swift)、[服务端根路由](../HikingServer/hiking_server/urls.py)、[文件模型](../HikingServer/file_manager/models.py)。

**角色与入口。** 游客可离线记录、查公开线路；已登录用户可启用私密同步、收藏、投稿、发布自己的线路和参与计划。作者只能编辑自己的工作版。发起人审批名额；有效成员可读准确集合说明。管理员按查看、编辑、发布范围、线路重归属、审核等能力及地区授权。客户端隐藏无权操作，服务端对列表、计数、详情、深链和文件签发逐次检查。

<a id="phases"></a>

## 3. 开发路线与阶段放行条件

S1–S6 是全项目阶段。原文中的 P0/P1 是对应功能内部的优先级，例如组队 P0 在全项目 S5 交付。一个阶段可拆成以下小目标，每项都要通过正常用户入口验证。

| 阶段与依赖 | 可演示的小目标 | iOS 交付 | 服务端、数据与运营交付 | 放行证据 |
|---|---|---|---|---|
| S1 本机记录，基于现有实现 | ① 无账号进入记录 ② 徒步中标点、拍照、暂停 ③ 结束后评分或跳过，从历史回看 | Tab → fullScreenCover → 原生 MapKit 与系统 sheet；定位授权按操作触发；中断恢复为暂停；支持多段、评价草稿、封面、删除和再次参考历史 | 业务运行全在本机；盘点旧 SQLite 及照片目录，保留回归用旧库样例 | 飞行模式录两段，加点和照片，结束后跳过评价，重开补评、换封面；同一活动仅一条，两段间无连线；真机验证熄屏、授权变化和文件保护 |
| S2 私密备份，依赖 S1 的稳定活动身份 | ① 同意将本机活动归属到账户 ② 弱网续传 ③ 第二台设备恢复或收到删除 | 本机升级、冻结快照、持久待办、分文件进度、切号隔离、修订冲突；明确显示仅本机／待传／已同步 | hiking_records、文件会话、不可变活动修订、幂等回执、变更游标；MySQL 迁移、私有 OSS 与校验 Worker | 两设备同账号恢复两段轨迹、点位、照片顺序、封面；丢失回执重试只增一版。第二账号无法获取文件。删除重放后无复活 |
| S3 地点与可选线路，依赖文件和身份能力；地点基本资料可与 S2 并行 | ① 管理员建立武功山 ② 画范围、预览后发布 ③ 运营录入两条经确认的种子线路 ④ 用户筛选，个人活动可选择归类 | 管理入口、画点/移点/撤销、历史与影响预览；目的地搜索→所属线路→固定版详情；展示附近、范围命中、待复核；归类可更改/跳过/提交新地点 | hiking_routes；地点、别名、范围、种子版本、匹配和发布事务；角色及地区能力；原始素材经合法授权进入；首页出现可用公开模块 | 同名异地可区分；穿越而起点在外也有候选；缩小范围不改变既有归属；草稿不可被游客看到；两条不同难度线路可筛选 |
| S4 用户发布与离线使用，依赖 S2、S3 | ① 从活动修订或 GPX 做草稿 ② 裁剪并选择要公开的点图 ③ 另一台设备收藏、下载、离线打开 | 导入预览、草稿编辑、版本比较、发布状态、收藏与下载管理；线路包和底图分列；断网从固定版本进入记录，展示偏离或精度不足 | 工作版与发布任务、公开衍生文件、清单、签名、下架与审计；版本就绪后切换指针。离线底图供应方获授权并验证后单独开放 | 下载 v1，发布 v2 时中断；旧包仍能用；无底图可见轨迹和点位。另一用户只能取得裁剪线及选中图片；公开文件清除敏感元数据 |
| S5 出发与同行，依赖 S3 的完整公开版；离线行前卡复用 S4 | ① 地点内选线和日期 ② 保存私人计划或发布招募 ③ 审批、确认成行 ④ 改期、退出和取消 | 发起表单、发现筛选、申请/审批、我的计划、行前卡、邀请与举报；离线可读有时间戳的行前卡和写草稿；关键动作联网提交 | hiking_plans、计划修订、成员名额、邀请兑换、通知及过期扫描。精确集合点与公开摘要分开；审核和屏蔽复用账号与后台 | 两人抢最后一席只通过一人；关键变更触发重确认；未通过者读不到精确位置；成员在集合点可无网开始个人记录 |
| S6 首页整合与上线验收，依赖各模块可用 | ① 首页回答当前最该做什么 ② 各入口共享同一条线路或计划 ③ 用户和运营能处理异常 | 首页依次呈现进行中活动、待重确认、临近集合等主卡；地区、找路线、找同行、发起、最近活动和已下载分块加载 | 复用领域查询；按身份隔离缓存，变更失效；运营下架、监控、事务补偿、备份恢复、灰度开关 | 首页一块失败仍可开始记录；计划取消替换旧卡；下架后详情、公开搜索、计数和签发均更新；从本机结束到跨设备回看的全链路回归 |
| IM 独立试点，公共群依赖 S3，队伍群依赖 S5，私聊复用账号与文件能力 | 地点自动建群、队伍地图协作、私聊与加好友 | 统一消息列表，地点弹幕、队伍实时位置、陌生人消息请求 | map_chat 负责通用会话与消息，按会话类型鉴权，队伍资格取 Plan 与 Participant | 按 18C 验收地点身份、退队断权、坐标隔离、并发第 4 条和好友状态切换 |

**阶段边界。** S3 先让运营能供给可用内容，S4 再开放用户完整创作链路，两者调用同一版本发布服务。S1 的本地首页入口可先交，S5 的同行入口待有真实计划及可执行动作再显示。候补、签到、手表、自动重规划、付费领队、天气热力、年度汇总属于后续选题；自动照片、视频、公开评论与个人手动加照片、私人评价分别立项。历史 DreamHua 数据若决定引入，在 S3 用导入台账小批演练，权限不明仅进待审草稿。

<a id="architecture"></a>

## 4. 框架、目录与数据流

iOS 持有正在采样的会话、SQLite 事务和未传原件。Django 模块化单体负责授权和业务写入，MySQL 持久化状态与引用；Celery/Redis 负责可重试的耗时任务。手机凭短时授权直传、直读 OSS。首页、后台和外部分享均读取业务模块的授权结果。

| 根目录 | 目录归属与新增时机 |
|---|---|
| HikingApp/HikingAppClient/App | 现有导航、依赖、会话生命周期及深链。全屏打开同一记录会话。底部为首页、徒步记录、消息、设置。有地点查看权限的账号额外显示「地点管理」Tab，切换账号时重新核对权限 |
| HikingApp/HikingAppClient/Features/HikingRecording | 现有 Domain 管轨迹、标记、评价；Application 管采样、保存和恢复；Infrastructure 管 SQLite/文件，S2 增同步仓储及队列；Presentation/Recording、Review、History 分别归属记录、评价、回看 |
| HikingApp/HikingAppClient/Features/ | 拟建 DestinationManagement 管范围编辑；HikingRoutes 管发现、详情、收藏、发布和版本下载；HikePlanning 管 Discovery、PlanEditor、GroupDetail、MyPlans；HikingHome 只组合摘要和导航。各自沿用 Domain/Application/Infrastructure/Presentation |
| HikingApp/HikingAppClient/Core、Foundation | 复用账户、网络和通用工具；跨功能调用传稳定 ID 和版本，定位/绘图逻辑在适配层。ActivityKit 共享模型放已有 SharedLiveActivity，扩展放 HikingLiveWidget（均在 HikingApp 下） |
| HikingApp/HikingAppTests/Features | 随阶段覆盖旧库迁移、恢复、权限、队列和状态。真机另验后台定位、照片、内存和耗电 |
| HikingServer/hiking_server、accounts、common、file_manager | 现有 settings/urls/celery 注册与路由；账号鉴权、公共响应和文件元数据复用现有实现 |
| HikingServer/hiking_records、hiking_routes、hiking_plans | 分别在 S2、S3、S5 引入；models/ 按聚合分文件，api/ 管 serializers 与 HTTP，services/ 管发布/审批/提交事务，queries.py 管授权读取，tasks.py 管异步；每个 app 带 migrations/、tests/、urls.py |
| HikingServer/backoffice、backoffice-web、notification_center | 现有模块。后台与客户端管理共用领域服务；S5 复用通知投递。discovery/ 仅在首页出现独立聚合需求时引入；部署及运维沿用 deployment/、scripts/ |
| HikingApp/HikingAppClient/Features/MapChat、HikingServer/map_chat | 试点拟新增。前者负责地图与收发，后者独立维护消息和可见性。后台沿用 backoffice-web，目的地沿用 hiking_routes |

新增一个字段的落地顺序：明确所有者、单位和空值 → 在下节定位唯一可写实体 → 设计 SQLite/旧文件兼容或 Django 迁移 → 定义序列化与授权 → 明确页面缺值展示 → 增加前后版本互读和权限用例。例如为点位新增精度时，旧点读取为未知，新点写入采样精度，详情展示“精度未知”，不会用默认 0 米改变匹配结果。

<a id="data"></a>

## 5. 数据模型、字段字典与文件

### 5.1 全局约定

以下是**目标数据字典**。物理表的既有字段以迁移为准，新增逻辑对象可由同一事务内的表或不可变 JSON 清单承载。记法为 `字段 类型`，省略 `?` 即该对象成立时必填，`?` 表示允许空；“发布必填”等条件优先。数组默认空数组，省略 PATCH 字段表示保持，显式 null 只清空允许为空的字段。布尔值不表达未知状态。

| 通用字段或类型 | 统一含义、默认与限制 |
|---|---|
| id、uuid、*_id | 服务端业务实体内部 id 为 BIGINT 主键，外部实体身份为唯一 UUID；关联 *_id 为指向目标的 FK，HTTP 传外部 ID，账号键沿用 accounts。内部表可用组合主键。所有者、审计人由令牌推导 |
| R/V 与 version_no | R 为线路 UUID，V 为**版本 UUID**；version_no 为线路内从 1 递增的整数。route-versions/{V}/ 用 UUID；routes/{R}/versions/{version_no}/ 用组合键，二者解析到同一行 |
| created_at、updated_at、deleted_at | 前两项为服务端生成的 UTC 时间（创建、最后变更），deleted_at 可空；下文用“审计时间”代指前两项。业务发生时间与上传时间分别记录；HTTP 使用 RFC 3339 |
| revision、base_revision、itinerary_revision | 前两项是服务端整数版本和客户端期望的基础版；活动空壳初始 0。行程关键变更另增 itinerary_revision，客户端用它确认所见行程。文件 revision 是文件内容版，不能充当并发令牌 |
| 经纬度、距离、时长、散列 | WGS84，GeoJSON [lon,lat]，经纬度分别在 ±180、±90 内，经纬度可空时成对。*_m 为米数，时长 *_s 为秒，均非负（海拔可负）；SHA-256 用 64 位十六进制，按实际传输字节计算 |
| 状态、标签与分页 | 枚举用稳定代码；文案按语言映射。未知枚举兼容读、受校验写。列表 items[]、next_cursor?，游标与账号、筛选、排序绑定；limit 默认 20，最大值由服务端限制 |

### 5.2 S1–S2 本机记录、活动云快照

| 对象 | 字段与含义 | 约束与读取 |
|---|---|---|
| SQLite hike，已有 | id 文本 UUID、activity 文本类型、route 整数旧参考标志、started/ended? 时间戳、seconds 有效秒、distance/ascent/descent 米、segment 当前段号、reference_id? 本机前次活动 FK | 最多一条 ended 为空。旧库保留原 ID。reference_id 对外映射 reference_activity_uuid，公开线路版另存 reference_version_id |
| SQLite fix，已有 | hike FK、segment 整数、stamp 定位时刻、lat/lon、altitude、hacc/vacc 浮点；后两者为水平/垂直精度 | 现主键 (hike,stamp)。升级按原段与采样顺序生成段 ID 和 seq；无效高程或精度导出为 null。暂停或断点不补线 |
| SQLite hike_waypoint / hike_review，已有 | 标记 id、hike、lat/lon、title、note、created、symbol、has_photo；评价 hike、draft 布尔、payload JSON、updated 时间 | 评价主键 (hike,draft)，本地草稿可未打星。保留旧原图与 UUID；为同点多照片生成独立 T、F。created 与拍摄时刻分别保留 |
| 本机活动同步元数据，拟增 | A、owner_scope 文本（设备游客域或指定账号）、local_revision、acked_local_revision、server_revision 整数、deleted_at?、reference_version_id?、plan_uuid?；事件 type、time，按活动及序号唯一 | 变更与入队同事务；迁移原活动先绑定本机域。明确同意后归入指定账号。旧库缺少事件用历史不全标识，不补造暂停时间 |
| 本机附件／冻结快照 | T、A、W?、F、role、relative_path、mime_type、size_bytes、sha256、sort_order、captured_at?；快照 snapshot_id UUID、A、local_revision、base_revision、manifest、manifest_hash、created_at | 相对路径定位文件；快照保留当时字节和引用。后台传输映射保存 upload_id、task_id、part_no/etag 和进度，进程重启可继续 |
| 本机待办、增量游标 | op_id UUID、owner_scope、A、snapshot_id、kind、depends_on UUID[]、state、attempt_count、next_attempt_at?、lease_until?、last_error?；每账号保存 changes_cursor? | 就绪依赖后领取；租约到期可恢复，回执只推进对应修订。用户登出暂停原队列 |
| hiking_activity | uuid、owner_id、activity_type 代码、status 记录中/暂停/结束、started_at、ended_at?、active_s 有效秒、elapsed_s 起止跨度、moving_s? 移动估算、distance_m、ascent_m/descent_m 可未知、stats_algorithm_version、reference_activity_uuid?、reference_version_id?、plan_uuid?、destination_id?、destination_assignment、assignment_boundary_id?、sync_revision、deleted_at?、审计时间 | 结束须有 ended_at。默认私密，索引 (owner_id,started_at,id)。归类 pending/auto/manual/skipped/unmatched；手动或跳过后不得由后台覆盖 |
| hiking_activity_revision | activity_id、revision、snapshot_id、base_revision、manifest JSON、manifest_hash、track_file_id?、created_at | 唯一 (activity_id,revision) 和 (activity_id,snapshot_id)。manifest 冻结摘要、事件、正式评价、W/T 内容与顺序。零有效点可无轨迹文件，旧版内容始终可还原 |
| hiking_waypoint | uuid、activity_id? 或 route_version_id?、category 代码、condition_codes[]、geometry_kind 点/段、name、description?、lon/lat、altitude_m?、location_source、observed_at?、horizontal_accuracy_m?、sequence 整数、distance_from_start_m?；段类型附 segment_id、start_offset_m、end_offset_m | 归属恰选一个；位置来源现场/照片/时间匹配/手动/历史未知。段偏移必须位于同一有效段，0 ≤ 起点 < 终点 ≤ 段长；索引 (归属,sequence) |
| hiking_attachment | uuid、activity_id? / waypoint_id? / route_version_id?、file_id、role、sort_order 非负整数、captured_at? | 直接父对象三选一，点位附件可反查唯一 A 或 V。角色含主轨迹、沿途图、评价图、封面/缩略图、预览线及导入原件。单一版本主轨迹唯一。核验文件所有者与用途 |
| hiking_activity_review | activity_id 唯一、rating 整数 1–5、reasons[]、notes?、difficulty?、conditions[]、access[]、parking_cost?、parking_size?、photo_attachment_ids[] 有序、cover_attachment_id? | 结束可无整行；只同步正式评价。封面属于本评价有序相册，移除后取余图首张。标签联动与旧 Swift 字段映射见 09、15 |
| ManagedFile 与 hiking_upload_session | F 对应 file_uuid，复用 user、object_key、mime_type、file_size、is_public、is_deleted；新增/核对 bucket、sha256、verification_state。会话 uuid、owner_id、activity_id?、purpose、client_file_uuid、file_id、client_request_id、expected_size、expected_checksum、expires_at、state | 活动用途须有 A；GPX 草稿导入绑定获授权的导入草稿上下文。一次会话只认一个对象，(owner_id,client_request_id) 唯一。ready 后可引用。MD5 与分片 ETag 均不能替代整件 SHA-256 |
| 暂存、回执、变更日志 | 暂存键(owner_id,A,snapshot_id,对象 UUID)，值为 type、payload、object_revision、expires_at；回执 owner_id、operation、key、request_hash、response_status、response_body、result_revision?、created_at；变更 owner_id、cursor、A、revision、kind(upsert/delete)、occurred_at | 回执前三项唯一，先查重放再校验版本。账号游标按事务提交可见次序递增；墓碑阻止旧设备复活删除项。服务端只对外展示已提交的完整修订 |

### 5.3 S3–S4 目的地、版本与离线资料

| 对象 | 字段与含义 | 约束与查询 |
|---|---|---|
| hiking_destination | uuid、name 文本≤120、region_code 文本≤32、summary?、center_lon/center_lat?、status(draft/published/hidden/merged)、active_boundary_id?、merged_into_id?、created_by_id、revision、审计时间 | 显示中心与范围分别维护。合并后有规范目标且无循环；名称不唯一。公开查询按地区、状态、稳定 ID |
| hiking_destination_alias / boundary | 别名 destination_id、alias、normalized_alias、locale。范围 id、destination_id、revision、geometry MultiPolygon SRID 4326、source_kind、source_ref?、quality(verified/approximate)、created_by_id、published_at? | 别名唯一 (地点,语言,规范名)；范围唯一 (地点,revision)。边界包含、多片区和内孔按几何计算。基础资料可先发布，未设边界时 active_boundary_id 为空 |
| 管理草稿、预览与审计（17 的落地建议） | D、draft_revision、base_revision、profile_patch JSON、boundary_draft_id?、updated_by、updated_at；预览 preview_id、D、draft_revision、base_revision、impact_hash、expires_at；审计 actor_id、action、D、from_revision?、to_revision、reason、occurred_at | 草稿可编辑，公开范围不可变。恢复历史时复制成新草稿，重新预览；发布令牌绑定范围和影响，迟到的重算结果按版本丢弃 |
| hiking_route | uuid、owner_id、destination_id?、status(draft/published/withdrawn)、published_version_id?、审计时间、deleted_at? | 正式列表查 (destination_id,status,id)，归属与指针同事务更新；收藏指向 R |
| hiking_route_version | uuid、route_id、version_no、title、description?、region_code、difficulty、route_type(环线/往返/穿越)、distance_m、ascent_m?、estimated_duration_s?、start_name/end_name?、start_lon/start_lat、end_lon/end_lat、track_bbox、track_checksum、stats_algorithm_version、coverage(complete/partial)、processing_status、source_activity_id?、source_revision? | 草稿允许缺描述性字段和几何；公开前具备名称、难度、检查通过的真实分段轨迹、起终点与距离；未知爬升/耗时明示。唯一 (route_id,version_no)。来源成对存在，仅本人/获授权运营可读 |
| 版本归属字段 | primary_destination_id?、assignment_origin?(manual/recommended/migrated)、assignment_confirmed_by_id?、assignment_confirmed_at?、assignment_note?、boundary_revision_id? | 前四项公开必填；无边界也可人工确认。变更归属发布新 V。已发布计划继续引用旧 V |
| 地理证据，优先按需计算 | destination_id、boundary_revision_id、start_hit/end_hit 布尔、inside_m、valid_track_m、coverage_ratio?、confidence、algorithm_version、source_revision、track_checksum | bbox 初筛后按段裁切，使用地表米数。无有效里程时比例为空；端点或单点只能提供有限证据。重叠区域独立算。自动预填限高可信个人活动；阈值按 13 用试点样本校准 |
| hiking_favorite / 导入工作版 | 收藏 user_id、route_id、created_at，前两项唯一；导入 import_id、owner_id、source_file_id、state、error_code?、route_id?、version_id?、created_at | 公开详情撤回后收藏显示已失效；导入保留原件并校验分段、范围和文件格式。错误可重新选文件 |
| 线路包清单与设备索引 | manifest 含 route_id、version_id、version_no、schema_version、bbox、total_bytes、files[]；每项 file_id、role、相对路径 path、size、sha256、required。端上按 R/V 记目录、manifest_hash、state、downloaded_bytes、total_bytes、updated_at；底图另记 provider、region_id、bounds、zoom_range、state | 文件路径仅包内相对路径，拒绝重复/越界。必需文件全验后原子换包；活动持有的版本保留。签名 URL 临时签发。地图瓦片授权与校验独立 |

### 5.4 S5–S6 计划、发现及运营

| 对象 | 字段与含义 | 约束与访问 |
|---|---|---|
| hiking_departure_plan 身份/状态 | uuid、organizer_id、destination_id?、route_version_id?、title、intro?、visibility(private/public/invite)、lifecycle(draft/scheduled/confirmed/cancelled/completed/expired)、join_state(open/closed/locked)、revision、itinerary_revision、destination_name_snapshot?、route_title_snapshot?、审计时间 | 发布须有 D 和 V 且主归属一致，存两项显示快照。新组队要求可用完整版本。公开前校验标题 4–60 字。审核隐藏单列管理，满员按名额计算 |
| 计划时间、人数与准备 | starts_at、meet_at、ends_eta、signup_ends_at、timezone、min_people/max_people 整数、public_meet_area、requirements、equipment、transport_note?、cost_low_minor?/cost_high_minor?、currency?、cancellation_note?、confirmed_at?/cancelled_at?、cancel_reason? | 草稿字段可暂缺；公开发布时四时刻、时区、人数、公开集合区域与必要准备齐全。集合不晚于出发，结束晚于出发，截止早于出发；人数 1 ≤ 下限 ≤ 上限。费用用最小货币单位，填区间则低≤高且有币种。索引 (destination_id,starts_at,id) |
| hiking_plan_meeting | plan_id 唯一、lon/lat?、address?、instructions?、emergency_guidance? | 确认成行前补齐可定位的集合点。发起人和有效成员可读；公开卡只出集合区域。行前缓存隔离账号并显示时间 |
| hiking_plan_participant | uuid、plan_id、user_id、role(organizer/member)、status、application_note?、application_revision、confirmed_revision?、decision_reason?、requested_at、joined_at?、reconfirm_due_at?、departed_at?、updated_at | (plan_id,user_id) 唯一；状态 pending/accepted/reconfirm/rejected/withdrawn/removed/expired。发起人占一席；仅 accepted 和仍在保留期的 reconfirm 占位。审批先锁计划再校验余位和行程版 |
| hiking_plan_revision / announcement | 修订 plan_id、revision、itinerary_revision、changed_by、changed_at、change_reason?、public_diff、restricted_diff；公告 uuid、plan_id、author_id、body、created_at、withdrawn_at? | (plan_id,revision) 唯一。关键日期、线路或集合点变更进入重确认。精确差异与成员公告只发给有权用户 |
| hiking_plan_invite / 兑换 | uuid、plan_id、token_hash、issued_by、expires_at、revoked_at?、created_at；兑换 invite_id、plan_id、user_id、redeemed_at | token_hash 唯一，(invite_id,user_id) 唯一。明文只在创建时返回；兑换取得报名资格，获批后才能读成员资料 |
| hiking_plan_event_outbox / 通知 | event_uuid、plan_id、kind、subject_uuid、plan_revision、created_at、state、attempt_count、next_attempt_at?、payload；投递关联 recipient_id、channel、read_at?、deep_link | 业务事务写出事件，投递按 (event_uuid,recipient_id,channel) 去重。读通知深链时重新鉴权 |
| hiking_plan_report / 屏蔽 | 举报 uuid、plan_id、reporter_id、category、detail?、state、handled_by?、handled_at?、created_at；屏蔽 blocker_id、blocked_id、created_at | 同账号同计划同类未结举报去重；屏蔽对唯一，禁止自我屏蔽；运营处理留痕。屏蔽后同队必要变更仍可获知 |
| 首页读模型 | 地区 region_code/name/parent_code?；线路摘要 R/V/title/D/distance_m/ascent_m?/difficulty；计划摘要 P、role?、lifecycle、join_state、seats_remaining、starts_at、timezone、needs_attention、action_due_at?、updated_at；模块状态、缓存时间与当前账号 | 复用公开版本和计划名额查询，不增首页业务真值表。最近活动、下载状态来自本机；私人模块与公开模块使用不同缓存键 |
| IM 试点增量 | map_chat_room 按类型唯一关联地点、队伍计划或用户对；共用消息、媒体、事件与回执 | 地点身份按条冻结，队伍位置短时授权，好友与私聊额度按账号对维护。详见 18B |

**读模型的字段来源。** seats_remaining = max_people 减去当前有效占位人数，最小为 0；本人的 role、application_status 与 action_due_at 从成员和有效期限计算，游客不接收。公开计数 published_route_count 只统计当前可见且主目的地为 D 的线路身份；preview 中的 affected_count 按指定范围修订比较，不能进入公开计数。活动 active_s 来源于有效记录计时；elapsed_s 包含暂停；移动估算缺失时 moving_s 返回 null。首页和行程详情应共用这些口径。

### 5.5 文件放在哪里，各字段谁维护

| 内容 | 写入位置与字段契约 | 读取与清理 |
|---|---|---|
| 私人采样 | 手机先写 Application Support/HikingTracks/tracks.sqlite。上传冻结的 track.json.gz：schema_version、activity_id、revision、source、segments[] 必填；段有 id、start_reason、points[]；点有 seq/lon/lat，手机点须 time，altitude_m、horizontal_accuracy_m、vertical_accuracy_m 可空；events[] 可随文件携带 | 云端私有 OSS，数据库持 F 与散列。保留原始分段、历史未知原因和零点活动。详情统计从当前已确认快照读 |
| 标记、正式评价与照片 | 文字/坐标/相册顺序在 SQLite、云端业务表及修订中；照片字节先写 Application Support/HikingTracks/Photos/<A>/<照片 UUID>/ 或旧 WaypointPhotos，临时写后原子改名。公开版另生成裁剪轨迹、去元数据展示图、缩略图 | 沿途点图与评价相册分角色。保留仍被正式内容、草稿、待传快照、历史版本引用的原件；删除、移除下载、清理临时文件为不同操作 |
| GPX、GeoJSON 与离线包 | GPX 导入/交换保留 trk/trkseg/trkpt、可选 ele/time 与 wpt；GeoJSON v1 按 05 使用 FeatureCollection，每个连续段一个带稳定 ID 的 LineString，示例中的点位用 Point。正式包的 track.geojson 与 waypoints.json 分开，必需点位缩略图由同版清单绑定。可见标记及图片引用由版本导出生成；不把照片字节嵌入轨迹 | 公开包从已发布版本生成；私有原件不签给游客。线路清单和临时下载/正式目录分开。字段与样例见 [轨迹文件规范](05-徒步轨迹文件模型.md)、[武功山 GPX](示例/武功山示意线路.gpx)、[武功山 GeoJSON](示例/武功山示意线路.geojson) |

<a id="oss"></a>

### 5.6 OSS 直连、环境配置与对象目录

**传输要求。** iOS 和管理端上传、查看、下载照片、封面、轨迹、GPX、GeoJSON、点位快照、缩略图与离线清单时，文件字节必须直接在客户端与阿里云 OSS 之间通过 HTTPS 传输。Django API 交换业务 JSON，负责身份校验、用途检查、分配对象键、签发授权和确认状态。后台 Worker 可以从 OSS 读取原件做校验、裁剪和缩图，再将结果写回 OSS。已下载的文件在离线时直接从设备读取。

#### 环境配置

当前项目的配置入口是 [HikingServer 的 Django settings](../HikingServer/hiking_server/settings.py)，签发实现见 [file_manager/sts_utils.py](../HikingServer/file_manager/sts_utils.py)。下表记录项目指定的连接参数；实际 bucket 权限和角色策略须在 S2 联调时验证。

| Django 环境变量 | 项目约定 |
|---|---|
| `ALIYUN_OSS_BUCKET` | `zhaodkdream`。部署时显式设置，以免使用工程默认 bucket |
| `ALIYUN_OSS_REGION` | `cn-beijing` |
| `ALIYUN_OSS_ENDPOINT` | `https://oss-cn-beijing.aliyuncs.com`。客户端使用服务端签发的完整 HTTPS 地址，保留其中的主机、路径、查询参数和要求的请求头 |
| `ALIYUN_STS_ROLE_ARN` | 服务端注入已配置的 RAM 角色 `zhaodoss` 的完整 ARN，使用 AssumeRole；给客户端的分片上传授权仅限当前会话的一个对象 |
| `ALIYUN_STS_DURATION_SECONDS` | `3600` 秒，用于 STS 会话。每次 PUT/GET 签名按用途独立设置期限，客户端以响应中的 expires_at 为准 |
| `ALIYUN_ACCESS_KEY_ID`、`ALIYUN_ACCESS_KEY_SECRET` | RAM 凭据仅由服务端运行环境注入；本机可用 Git 忽略的 .env，部署用受控密钥配置。客户端、日志和数据库回执均不保存长期凭据 |

**本地联调配置（含真实凭据）。** 以下为本地保管的完整值。提交 Git 或对外分享本文前，须先移除本段中的 AccessKey ID 和 Secret。

```dotenv
- 从服务端环境变量 `ALIYUN_ACCESS_KEY_ID` 读取。
- 从服务端环境变量 `ALIYUN_ACCESS_KEY_SECRET` 读取。
ALIYUN_STS_ROLE_ARN=acs:ram::1589159843550123:role/zhaodoss
ALIYUN_OSS_BUCKET=zhaodkdream
ALIYUN_OSS_REGION=cn-beijing
ALIYUN_OSS_ENDPOINT=https://oss-cn-beijing.aliyuncs.com
ALIYUN_STS_DURATION_SECONDS=3600
```

现有 STS 工具在缺少角色时有返回静态凭据的开发分支。徒步端对外签发接口须关闭此回退；配置不完整时返回配置错误，保留设备待传任务。S2 放行前验证客户端响应中分片凭据有临时令牌和到期时间，签名 PUT/GET 响应只含本次操作所需的信息。

#### 对象键按环境、业务和版本分配

所有新对象统一放在 `hiking/{env}/` 下，env 由服务端部署固定为 dev、staging 或 prod。权限与清理任务只覆盖本项目、本环境的前缀；其他项目在同一 bucket 的对象保持独立。以下路径均相对该前缀。A、S、W、T、F、D、R、V 沿用本总纲定义，U 是上传会话 UUID，I 是导入 UUID，owner 是服务端映射的稳定账号标识。对象名由服务端按白名单生成，扩展名取核验后的格式。

| 相对对象键 | 内容与写入者 | 读取和生命周期 |
|---|---|---|
| `uploads/{owner}/{U}/{F}/source` | 客户端唯一可直写的暂存对象，用途由 U 锁定 | 仅对该键签发 PUT 或分片权限；完成后 Worker 从已锁定的上传内容生成服务端专写原件并核验大小、类型与 SHA-256，核验通过才记 ready。重放上传无法改写已确认原件 |
| `private/activities/{A}/snapshots/{S}/track.json.gz` | 本人的冻结分段轨迹 | 私密快照按 S 取回。评价单独改版可引用已有轨迹 F |
| `private/activities/{A}/photos/{F}/original.{ext}`、同目录 `thumb.jpg` | 沿途、点位及评价照片的原件与私有缩略图 | W/T、用途、相册顺序和封面选择记录在数据库。把照片从标记移到相册只改关联；原件以 F 定位 |
| `private/imports/{owner}/{I}/{F}/source.gpx` | 用户导入的 GPX 原件 | 供本人读取及重新解析；发布时从选中的分段另生成公开版 |
| `routes/{R}/versions/{V}/track.geojson`、`preview.geojson.gz`、`waypoints.json`、`exports/track.gpx` | 同一版本目录里的完整公开线、简化预览线、公开点位、可选导出 | 由发布任务写入，V 是不可变版本 UUID。接口使用 version_no 时由服务端解析到 V。只对可读取该版的用户签发 |
| `routes/{R}/versions/{V}/photos/{T}/display.jpg`、同目录 `thumb.jpg`；版本目录下 `cover.jpg` | 仅生成作者选中并去除敏感元数据的展示图、点位缩略图和封面 | 指向该版本衍生文件的新 F；公开清单仅引用这些 F。使某张图成为封面不会公开私密原图 |
| `routes/{R}/versions/{V}/offline/manifest.json` | 文件清单列出同版 F、包内相对路径、必需标志、大小和 SHA-256 | 复用同版轨迹、点位和图片。全部必需对象确认可用后，才切换发布指针。下载地址按需签发 |
| `destinations/{D}/revisions/{revision}/cover/{F}.jpg` | 管理员发布的目的地展示封面 | 随目的地公开修订读取；新版就绪后切换引用。地图边界由数据库的范围修订维护 |

MySQL 用 `file_uuid → bucket + object_key` 定位对象，保存用途、大小、MIME、散列、就绪状态和业务引用。OSS 前缀用于组织和限制授权，最终可见性由当前活动、线路版本或目的地权限决定。业务接口收 F 和业务上下文，服务端解析对象键。已确认对象使用服务端专写的不可变键；上传或发布重试复用原任务。过期分片与暂存文件按 U 回收；正式文件在活动快照、线路版本及其他有效引用全部解除并经过保留期后才能回收。离线底图仍按地图供应商的分发许可和 SDK 契约管理。

#### 客户端调用与放行验收

1. **直传。** 客户端先本地落盘，向 Django `POST uploads/` 提交用途、所属对象、MIME、大小和 SHA-256。小文件按返回的签名 URL 直接 PUT 到 OSS，大文件用仅限 U 对象的临时授权在 OSS 分片上传。客户端保留 U 和分片进度，完成后向 Django `POST uploads/{U}/complete/`。若返回 processing，查到 ready 后再绑定 F。续签沿用 U 和原暂存键。
2. **直读。** 客户端向 Django `POST file-links/` 提交文件 ID 和所属上下文。服务端逐个核验权限，返回 HTTPS 签名 GET 地址、到期时间、大小和 SHA-256。客户端直接 GET OSS，可下载同版缩略图、照片或轨迹。离线清单也是文件，客户端先通过版本接口取得其授权描述，再去 OSS 拉取 JSON；解析后批量签发所需文件。续传先核对对象身份，完成校验再原子切换本机包。
3. **黑盒验收。** 在测试环境上传两张照片和一条分段轨迹，并下载一版武功山离线包。核对请求主机和传输字节数：应用 API 仅出现授权、元数据、确认和轮询；照片、轨迹和清单的文件请求全部发往 OSS。模拟签名过期、分片中断和发布撤回；续签后已完成分片可复用，跨账号或撤回后申请新链接被拒绝，旧版包在新版未验完前仍可打开。验收记录屏蔽签名查询串和临时凭据。

<a id="oss-reference"></a>

### 5.7 从 TravelDiary 实现复用哪些直连经验

2026-12-10 对照两个本地工作树。服务端 SparkService 所在分支为 TravelDiary（HEAD 为 `74665b08`），iOS TravelDiary 所在分支为 main（HEAD 为 `2b8accf`）。以下为源码中的调用路径；第 5.6 节是 Hiking 的目标契约，联调结果由 S2、S4 验收填写。

| 参考业务 | 前后端实际怎么配合 | Hiking 采用的规则 |
|---|---|---|
| 通用附件上传 | iOS 生成文件 UUID、算 MD5、先写当前账号的缓存，再构造 `TravelDiaryClient/{UTC日期}/{UUID}/{清理后的文件名}`。登录态下调用 `GET /api/v1/oss/sts/credentials/` 获取运行配置和凭据，阿里云 iOS SDK 直接向 OSS 发送 PutObject 并上报进度。成功后再检查当前账号，调用 `POST /api/v1/files/register/` 登记对象键、大小、MIME、业务 ID 等元数据 | 保留本地优先、传输进度、账号切换检查。Hiking 在首次入队时持久化 F 和操作键，由 Django 创建 U、分配第 5.6 节的暂存键。重开 App 或登记响应丢失时仍使用原身份查 U，避免同一张照片出现两次 |
| 通用附件下载 | iOS 的 download 方法先查账号缓存，有 MD5 时校验；未命中便读取文件记录的 filePath 直链。服务端另有 `GET /api/v1/files/{id}/download-url/`，检查访问权后返回已有 HTTP(S) 地址或拼出 bucket 对象地址。这条通用路径没有为每次 GET 设置签名期限 | 私密轨迹、照片和可下架线路统一用 `file-links/` 按业务上下文签短时 GET；本机命中已验证文件可直接读。永久地址、对象名或文件 MD5 均不作为访问凭证 |
| 素材管理的小文件上传 | 管理 API 为原图和缩略图分别签发单对象 PUT，签名绑定 Content-Type 和 Content-MD5。complete 按操作者找会话，对 OSS 做 HEAD，比对大小、类型和单次 PUT 的 MD5；再凭已核验的源 ETag 条件执行 OSS 内部 COPY 到客户端不可写的键。已 verified 的会话可重复确认 | 用这条路径处理徒步照片和 GPX 的小文件上传。客户端须原样发送签名要求的请求头；源对象变化则停止确认。服务端按用途验真实内容及整件 SHA-256 后才置 ready。公开缩略图由发布流程生成；用户选了哪张图和谁有权读仍由附件关系决定 |
| 印制大文件分片上传 | SparkService 按文件角色分配 staging 键，给初始化、列片、逐片 PUT、合并和 HEAD 分别签 URL。iOS 按账号保存任务、OSS upload ID 和已完成角色，从本机文件按偏移读取，参考实现按 5 MiB 分片，收集 ETag 后向 OSS 合并。合并回执丢失时客户端用 HEAD 检查。该业务的 complete-upload 接受客户端完成声明 | S2 优先实现第 5.6 节约定的单对象受限 STS 分片，复用这套任务恢复顺序；逐操作预签名作为另一种可用的授权实现。分清业务会话 U 与 OSS multipart upload ID：续签保留 U，OSS 会话失效且确认对象未完成后才重新初始化。客户端 HEAD 用于恢复判断，最终 ready 仍由服务端核实 |
| 预设包的版本化下载 | Django 的 `plans/{id}/urls/` 核对计划所有者、版本权限及请求路径是否属于快照，一次接受 1–50 项并签发 900 秒 GET。iOS 缓存签名并按缺失文件下载，参考实现按 8 MiB 发 Range 请求；206、Content-Range 和块长度都符合才保留块。重开可复用完整块，顺序组装时计算整件 SHA-256，通过后才移入成品缓存 | S4 的离线线路包采用固定 V + 清单白名单 + 批量签名。对大文件持久化版本、F、散列和临时块；续签后仍对应同一对象才续传。若 OSS 回 200 而客户端请求了部分内容，丢弃该次分块结果，按同一版本整件重下并验散列。所有必需文件过检后才将新版标成可用 |

**源码定位。** 以下为同一台开发机上的相对路径，方便直接从总纲跳到调用方与实现。

- 通用传输可从 [iOS FileTransferService](../../../TravelDiary/TravelDiary/TravelDiaryClient/Core/FileStorage/FileTransferService.swift)、[iOS SDK 封装](../../../TravelDiary/TravelDiary/TravelDiaryClient/Projects/Core/OSS/OSSClient.swift) 对照 [Django STS 入口](../../../TravelDiary/SparkService/file_manager/oss_sts_views.py)、[文件登记与授权](../../../TravelDiary/SparkService/file_manager/views.py)、[通用直链构造](../../../TravelDiary/SparkService/file_manager/url_utils.py)。
- 凭据缓存和刷新分别在 [iOS 配置缓存](../../../TravelDiary/TravelDiary/TravelDiaryClient/Projects/Core/OSS/SupportOSSConfigurationStore.swift)和 [SDK 凭据管理](../../../TravelDiary/TravelDiary/TravelDiaryClient/Projects/Core/OSS/OSSManager.swift)。单对象 PUT 与条件 COPY 见[服务端素材上传确认](../../../TravelDiary/SparkService/material_library/direct_uploads.py)。
- 分片传输可对照 [iOS 印制上传任务](../../../TravelDiary/TravelDiary/TravelDiaryClient/Projects/Features/PrintOrders/PrintOrderService.swift)和[服务端分片授权计划](../../../TravelDiary/SparkService/print_orders/storage.py)。离线下载可对照 [iOS 版本包下载器](../../../TravelDiary/TravelDiary/TravelDiaryClient/Projects/Core/Downloads/PresetDownloadManager.swift)、[Django 下载计划鉴权](../../../TravelDiary/SparkService/diary_presets/views.py)及[对象签名](../../../TravelDiary/SparkService/diary_presets/storage.py)。

**在 Hiking 的实现位置。** iOS 在记录模块的 Infrastructure 保存待传任务和 U，从冻结的本机文件驱动传输；线路模块的 Infrastructure 管清单、分块与版本切换。两者共用传输层处理签名请求头、进度、取消及切号。参考工程在凭据剩余不足 300 秒时刷新，SDK 层合并并发刷新；Hiking 的刷新应按账号和 U 隔离，并在成功、失败、取消时都释放刷新任务。登出后到达的旧响应只能写回原账号任务。服务端由 file_manager 封装 OSS 签发与校验，hiking_records 检查 A/W/T/F 归属，hiking_routes 检查 V 与清单。参考工程中的分片大小、TTL 和单批项数用于测试起点，正式采用值由 Hiking 配额和真机弱网结果确定。

| 阶段 | 联调时主动制造的情况 | 通过条件 |
|---|---|---|
| S2 上传 | 传完照片后丢弃 complete 回执，再从同一任务重开；分片上传一半时过期，随后切换账号 | 同账号查 U 能接续或取回原 F；只补缺片；切号后新账号不能登记旧照片；业务详情只出现一次附件 |
| S2 校验 | 单次 PUT 改动已签 Content-Type；上传后到确认前修改暂存对象；分片文件声明错误 SHA-256 | 签名或对象校验失败时给出可重试原因；损坏对象不能进入活动修订；正式键上的已确认原件保持一致 |
| S4 下载 | 下载 v2 时令签名过期、返回错误字节区间或破坏最后一块；另请求同一 bucket 中该版本清单以外的 F | 有权文件可续签，越界文件拒签；错误块或错误整件无法进入 v2 可用状态；已下载 v1 仍能离线打开 |

### 5.8 S2 首个文件链路的交付与验收

2026-12-10 已接通私密文件备份。用户登录后，从「徒步记录 → 历史活动 → 活动详情 → 文件备份」确认首次备份的轨迹和原图。客户端先冻结本机文件及其 UUID，再申请单对象签名。重试读取同一批文件，确认回执丢失时可查询原上传会话。下载从活动文件清单选取已就绪文件，逐件取得短时 GET 地址，校验后存入账号关联的本机缓存。

本次实现使用 OSS V4 签名的单次 PUT 和 GET，签名有效期为 600 秒。轨迹上限 25 MiB，单张照片上限 15 MiB。Django 验证尺寸、格式和整件 SHA-256，并将通过校验的版本条件复制到只有服务端能写的正式键。首次文件快照的轨迹文件 UUID 同时作为对象目录的快照标识。完整活动修订、增量同步、大文件分片和生产环境角色临时凭据配置仍按 S2 后续工作推进。

| 验收项 | 结果 |
|---|---|
| 本地样本 | 武功山示意 GPX 的 2 段、5 个采样点导出为 track.json.gz，另用 2 张本地 JPG |
| 真实 OSS 往返 | 执行 iOS 共用的 Swift 传输代码，对接本地 Django、MySQL 和北京 OSS。3 件文件均直传、直下，长度和 SHA-256 与本地一致 |
| 网络中断重试 | 在签发后的 OSS 传输层注入无网络错误。恢复后用原任务重试，正式目录保留 3 个对象，文件 ID、对象键、ETag 和最后修改时间保持一致 |
| 目录与暂存 | 开发环境正式对象位于活动目录的 snapshots 和 photos 前缀，MySQL 仅有 3 条就绪会话，3 个对应暂存键均已回收 |
| 访问控制 | 无签名访问由 OSS 拒绝，第二个账号索取签名由 Django 拒绝 |

入口与实现见[客户端文件备份](../HikingApp/HikingAppClient/Features/HikingRecording/Presentation/History/HikingActivityFileBackup.swift)、[Swift 传输层](../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingOSSFiles.swift)、[Hiking 文件 API](../HikingServer/hiking_records/urls.py)。

### 5.9 私密活动登记、原件处理与修订

客户端先用 `PUT activities/{A}/` 登记活动身份，再用同一个 A 创建上传会话。Django 签发指定暂存对象的 HTTPS PUT，客户端直传 OSS，再向 Django 请求确认。服务端流式校验长度和 SHA-256，解析轨迹或解码照片，通过后将已验证的字节固化到正式目录，并登记 F 和 OSS 对象定位。活动详情只展示已提交的业务版本，上传就绪的文件由文件列表单独查询。

| MySQL 模型 | 持久化内容及关键约束 |
|---|---|
| `hiking_activity` | 对外活动 UUID、所有者、类型、起止时间、参考活动／线路版本／计划 ID 预留、目的地归类字段、当前修订号和删除时间。只上传过文件的旧活动壳可补填身份字段 |
| `hiking_upload_session` 与 `file_manager_managedfile` | U、F、活动和账号绑定、用途、大小、MIME、SHA-256、bucket、临时与正式键、就绪时间及校验租约。附件使用已就绪的 F，签名地址按请求生成 |
| `hiking_activity_draft_item` | 以 A、snapshot_id、对象类型和对象 UUID 唯一保存标记／附件暂存、对象修订及删除标记。其他批次有各自工作副本 |
| `hiking_activity_revision` 和 `hiking_revision_file` | 保存完整不可变 manifest、manifest_hash、活动和基础修订号、冻结批次、关联文件及账号游标。标记、角色、相册顺序、评价和封面随当时版本一起冻结 |
| `hiking_idempotency_receipt` 和 `hiking_sync_state` | 按账号和操作保存幂等键摘要、请求摘要、回执，以及用于活动变化的单调水位。提交同一事务更新活动头、文件引用、回执和变更游标 |

轨迹处理记录格式版本、总点数、分段数、每段长度、总距离和可用的首末采样时间。段长在有效连续段内计算，以米表示。危险路段的起止偏移经过段长校验。照片解码后登记宽高，服务端只存业务关联和处理结果，原件保留在私有 OSS。

**服务端调用顺序。** 创建 A → 确认轨迹和照片的 U → 带 snapshot_id 暂存 W/T → 带 base_revision 提交完整清单 → 按 snapshot_id 对账或按固定修订号读取正文。旧 iOS 的文件入口可继续读取该活动的就绪文件。按 `server_revision` 申请文件直链时，服务端只签该修订引用的 F。关键写请求带幂等键。内容或版本冲突原样回报，客户端可据此重新读取和处理。删除写墓碑并停止签发新链接，已有签名有效期结束时失效。增量读取按账号游标前进，全量初始化以固定水位分页，跨页期间发生的更新由后续增量获取。

**真实联调记录。** 本地 MySQL 和阿里云北京 OSS 已使用武功山示意路线的两段轨迹和两张本地图片完成联调。服务端登记了一个沿途标记、两种角色的图片附件和带封面的评价。重复提交取得同一回执，并发更新只有一个成功。第一版文件和内容可按固定修订读取。两张图片和轨迹直下载后长度与 SHA-256 一致，正式目录只有 3 个对象。另用单独活动验证删除回执可重放、旧客户端不能复活已删活动、变更接口能取到墓碑。

### 5.10 iOS 自动同步与跨设备恢复

在「徒步记录 → 徒步云同步」确认开启后，新活动在开始时记录授权账号。结束时先提交本机 SQLite 事务，完成页随后可打开。正式评价和相册变更可独立排队，未提交的评价草稿留在本机。既有活动可在详情页选择「同步这次活动」。

- 本机持久化活动归属、本机与服务端修订、对象修订、待传状态及重试时刻。冻结的请求清单和文件按账号、活动存放在 ActivitySyncOutbox。服务端确认某批次后，客户端只推进该批次的回执。期间的新编辑由下一批次继续，轨迹与已有照片复用文件 ID。
- App 启动、恢复前台或重新联网时唤醒同步。顺序为创建活动壳、向 OSS 直传文件、确认文件、提交标记及照片关联、提交活动修订。失败保留冻结批次。回执丢失时用同一幂等键对账或重放，跨设备版本冲突时保留本机内容。
- 新设备初始化读取固定水位，之后按账号游标拉取活动修订及删除事件。客户端用业务授权链接从 OSS 下载，校验长度和 SHA-256 后复原 SQLite、标记原图、相册、封面和评价。应用完一页才推进游标。切换账号时暂停原账号任务并收起其历史。
- 本期使用小文件单次 PUT，进程可运行时自动同步。长文件分片与系统级后台传输另按 S2 后续设计推进。


实现见[活动 API](../HikingServer/hiking_records/activity_views.py)、[修订事务](../HikingServer/hiking_records/activity_services.py)、[数据模型](../HikingServer/hiking_records/models.py)、[OSS 内容处理](../HikingServer/hiking_records/content.py)。

**双模拟器验收已通过。** 2026-12-10 在两个 iPhone 18 Pro（iOS 27.2）实例运行同账号测试。发送端正常结束两段轨迹并保存两张照片。OSS 传输注入无网络错误后，重开本机记录库会自动补传。随后只修改评价，MySQL 保留一条活动和两个修订，复用三条文件登记。OSS 只有一份轨迹和两张图片，SHA-256 校验一致，暂存对象已清理。截图对应的 iPhone 18 Pro 从空的本地记录库恢复两段轨迹、标记、两张图片和新版评价，重复恢复仅有一条本地活动。已修复五个旧 Swift 6 测试文件并重新纳入构建。iPhone 18 Pro（iOS 27.2）的完整测试目标中，44 个常规用例通过，云同步用例使用测试账号在两台同型号实例分别执行并通过。重新联调后，MySQL 仍是一条活动、两个修订和三条文件登记，OSS 正式目录只有三个原件。 [验收用例](../HikingApp/HikingAppTests/Features/HikingCloudSyncEndToEndTests.swift)

### 5.11 S4 实现与联调

2026-12-10 接通从本人已确认活动修订或 GPX 创建公开线路的流程。活动详情有「从活动创建公开线路」，首页有「导入 GPX 并发布线路」以及「收藏与离线线路」。用户从地图和清单核对裁剪后的轨迹、标记及照片，再确认发布。「我的发布与预览」支持恢复有效预览和下架本人线路。发布新的版本时，已下载的旧版本保留独立文件。

| 交付项 | 实际实现 |
| --- | --- |
| 草稿及发布 | GPX 文本随预览请求提交，限制 2 MiB、12,000 个轨迹点及 100 个公开航点。保留航点的经纬度、名称和说明，作者可关闭公开航点。裁剪首尾时，最近轨迹已被裁掉的航点会从公开预览中移除并列明原因。活动源使用本人最新确认的已结束修订，可选最多 12 张照片。预览有效期 24 小时。发布以预览与幂等键确认，衍生文件全部写入后切换公开指针 |
| 公开文件与附件 | 版本独立保存轨迹、标记、展示图、缩略图及清单；重新编码公开照片以移除 EXIF 等元数据。签发时重查版本可见性和文件归属，下架后停止签发新链接 |
| 离线包 | 设备校验清单、文件大小和 SHA-256，全部必需文件通过后标记该版可用。离线可打开分段线路、点位和缩略图，并选为徒步参考。离线底图按独立供应方案交付 |
| 版本对比 | 线路详情按同一线路读取上一公开版本，离线详情可对比本机版本和当前公开新版，或对比两份已下载且通过校验的线路包。轨迹按统一比例叠加，支持只看任一版本，并并列显示里程、爬升、预计耗时、难度及点位数量 |
| 偏航提示 | 记录中基于已固定版本的各段轨迹在设备上计算最近距离。使用精确定位且水平误差不超过 30 米，扣除误差后持续至少 8 秒超出 50 米、且有至少 3 个有效定位才提示。连续至少 4 秒且有至少 2 个有效定位回到 35 米内后解除。定位质量不足或超过 12 秒未获新定位时显示定位状态 |
| Django 迁移 | `hiking_routes` 的 0004、0005 增加线路归属、预览、版本文件、收藏和下架状态 |
| 验收 | 用本地隔离服务、真实开发 OSS 和 iPhone 模拟器验证两段轨迹、照片选择、重复发布、固定版本下载与旧版恢复。另验证第二账号没有私密原件读取权限，以及路线上架后再下架的详情和签发行为 |

公开文件生成当前在确认请求内完成。过期预览与失败发布遗留对象的自动回收、离线底图供应商和授权属于后续交付条件。实现与验收入口见 [Django 线路 API](../HikingServer/hiking_routes/urls.py)、[iOS 发布联调](../HikingApp/HikingAppTests/Features/HikingRoutePublicationEndToEndTests.swift)、[iOS 离线包联调](../HikingApp/HikingAppTests/Features/HikingOfflineRouteEndToEndTests.swift)。

<a id="api"></a>

## 6. 前后端接口契约

### 6.1 共用协议与授权

下表均为**拟交付接口**。用户端相对路径统一挂在 `/api/v1/hiking/`，管理端挂在 `/api/admin/v1/`。A、W、T、F、D、R、V、P、M 含义见第 1、5 节；S 表示某次冻结提交的 snapshot_id。表中“？”为选填，实体字段类型、必填条件和权限沿用第 5 节。端上输入、本机存储和服务端 DTO 分开演进。接口与专篇不同名时的统一口径如下。

- 用户业务写入使用 Bearer 令牌和 Idempotency-Key，关联的版本可变时加预期修订。重试须使用同键同请求；同键不同摘要或旧版并发写返回 409。服务端生成 owner、时间、回执与允许动作。匿名公开读仅返回仍可见的投影。
- 成功沿用 `{code,msg,data}`；201 表示新建，202 带可查询的 job_id 或 upload_id，204 无正文。错误使用 HTTP 状态与可机读业务码，data 携带 field_errors?、current_revision?、retry_after?。401 刷新一次，403 收起越权动作，无权探知资源存在时返回 404；409 取最新值并保留草稿；410 重取链接或重建游标；413/422 定位具体文件或字段；429/5xx 按回退策略重试。
- 活动壳和活动写回执统一对外返回 server_revision（02/06 的 sync_revision 为同一活动头数据库字段）。只有与本地最新修订相符的回执可点亮“已同步”。发布工作流统一用预览再确认，13 中的版本发布动作与 06 中的预览确认共用一次领域事务。以下标“补充”的路径是补足已有用户动作的建议契约，需在所属阶段固化为序列化器与联调用例。

### 6.2 S1–S2 私人活动、图片与恢复

| 方法及路径 | 谁在什么时候传哪些字段 | 响应与读写结果 |
|---|---|---|
| S1 本地命令 start / pause / resume / finish / saveReview | 用户点击；session 持 A，定位批写、保存 W/T；结束先写 ended，再打开评价 | SQLite 成功后更新页面。S1 不发徒步 HTTP；未选择备份可一直停在本机 |
| PUT activities/{A}/ | 本人首次联网建壳；started_at、activity_type、reference_activity_uuid?/reference_version_id?、plan_uuid? | activity_id、server_revision=0。普通历史不显示空壳 |
| POST uploads/；GET uploads/{U}/ | 本人先申请；activity_id 或授权导入上下文、client_file_uuid、purpose、mime_type、size_bytes、sha256；GET 查 U | upload_id、file_id、state、expires_at、method、url 或分片描述；查询返回 ready/processing/failed 和可恢复原因 |
| POST uploads/{U}/renew/；POST uploads/{U}/complete/ | 续签传已知 parts?；直传 OSS 后确认，分片传 part_no/etag 列表 | 续签同一对象或返回已有 F；确认 200 ready 或 202。字节校验后才能把文件绑到业务对象 |
| PUT activities/{A}/pending-snapshots/{S}/ | 本人提交 revision、waypoints、attachments，已上传轨迹由 revision.track_file_id 引用。清单包含当前全部对象 ID，未改变项可从基线修订继承 | 同一 S 幂等登记并返回缺失项。资源全部验证后提交正式修订，更新活动头并唤醒发布任务 |
| GET / DELETE activities/{A}/ | 本人查看当前详情；删除携 base_revision、操作键 | GET 返回活动摘要及已提交的标记、附件、评价；DELETE 返回墓碑及 server_revision。下载私有字节需再次鉴权 |
| GET activities/{A}/pending-snapshots/{S}/；GET activities/{A}/revisions/{revision}/；GET activities/；GET changes/ | 本人分别用于丢失回执对账、读取固定修订正文、全量初始化、增量恢复。全量传 snapshot_cursor?/page_token?；增量传 cursor、limit? | 对账回 server_revision、manifest_hash；全量首屏固定水位，后续按页继续；增量含 changes[{activity_id,revision,kind}]、next_cursor、has_more。整页落库后才推进游标 |
| POST file-links/、POST route-versions/{V}/file-links/ | 私有活动必须传 activity_id、server_revision 和 file_ids[]。公开线路在版本路径下仅传 file_ids[] | 每项返回 file_id、url、expires_at、size、sha256。每次签发均检查引用与可见性 |

### 6.3 S3–S4 地点、管理、线路和下载

| 方法及路径 | 身份、输入 | 响应与约束 |
|---|---|---|
| GET regions/、destinations/、destinations/{D}/ | 游客；地区 q?/parent?/cursor?，地点 q?/region?/cursor? | 地区码及父级；地点 ID、主名/别名、地区、可选中心/封面、公开数；详情有可公开范围、修订或合并目标 |
| GET destinations/{D}/routes/；GET routes/；GET routes/nearby/ | 游客；按 difficulty、里程/爬升/时长、用途、cursor 筛选；全库 q?/region?，地图视窗 bbox?（补充），附近须 lat/lon/radius_m | 返回 R/V/version_no、D、标题、摘要和分页。所属按发布版 FK，视窗做线窗相交，附近按起点距离并返回 start_distance_m；组队仅列可选完整版本 |
| GET routes/{R}/、route-versions/{V}/、routes/{R}/versions/{version_no}/ | 游客读当前公开或按权限读固定版 | 完整度、起终点、分段预览、公开点图、指标与包状态；历史授权与下载授权分别检查 |
| GET activities/{A}/destination-candidates/?revision=N；GET route-versions/{V}/destination-candidates/ | 本人或有权工作版维护者；指定源修订 | 候选证据按第 5.3 节返回，含就绪/待算/无匹配。近似范围、短轨迹或并列保留选择权 |
| POST destinations/；PATCH activities/{A}/destination/；PATCH route-versions/{V}/destination/ | 已登录可提交新地点草稿 name、region_code、center?/geometry?/source?；本人归类传 base_revision、destination_id?、assignment；线路工作版传 expected_revision、destination_id、origin、note? | 草稿 ID 及重复候选，普通投稿进入审核；活动返回新修订，skipped 允许 D 为空；线路返回已确认的草稿修订。普通地点投稿由管理员复核后发布 |
| 管理端 GET/POST destinations/；GET destinations/{D}/；PATCH destinations/{D}/draft/ | 有地区范围内能力的管理员；列表 q/region/status/has_boundary/cursor；新增或修改传基础资料、aliases[]、expected_revision（编辑时） | 详情区分公开版与草稿、返回 draft_revision、allowed_actions。列表含已归属/待复核计数。登录能力列表复用鉴权上下文，接口定义阶段核对现有角色映射 |
| 管理端 PUT destinations/{D}/boundary-draft/；POST destinations/{D}/preview/；POST destinations/{D}/publish/ | 编辑时传 draft_revision、geometry、quality、source_kind/source_ref?；预览用草稿版；发布须有发布能力，传 preview_id、draft_revision、base_revision、reason | 几何错误返回对应环/边；预览返回增减覆盖、待算数量、impact_hash、有效期；原子切换范围与基础资料，回 revision、boundary_revision_id? 和重算状态 |
| 管理端 GET destinations/{D}/routes/、boundary-history/；POST destinations/{D}/restore-draft/（后两者同地点前缀，路径补充） | 管理员；线路 group=assigned/matched/review、cursor；恢复传 boundary_revision_id、expected_revision、reason | 分页线路与证据、操作者和历史版；恢复产生新 draft_revision。改归属须单独授权、发布线路新版 |
| POST route-imports/；GET route-imports/{I}/（补充） | 作者分配 client_uuid 申请导入工作区并取 import_id；走 uploads/ 以 import_id 上传源 GPX；就绪后 POST route-imports/{I}/parse/ 携 file_id | 202 后按 I 查处理状态、错误或工作版 R/V、分段和指标；解析失败保留原草稿 |
| POST route-previews/；POST route-publications/；GET route-publications/{job_id}/ | 作者/获权运营；源为 A+source_revision 或草稿 V+expected_revision，传 destination_id、title、difficulty、coverage、保留段及 W/T；确认传 preview_id、发布请求 UUID、更新时的预期当前版 | 预览含到期时间、裁剪线、公开点图；确认返回 201 R/V/version_no 或 202 job_id。运营 S3 发布种子线路也走同一服务。已预览数据改变需重新确认 |
| PATCH route-versions/{V}/、POST routes/{R}/withdraw/、DELETE routes/{R}/（补充） | 作者维护工作版的标题、说明、难度及标记选择，携 expected_revision；作者/运营撤下写明原因；删除要求权限与引用检查 | PATCH 回修订；撤下即时停止发现及新签发，固定行程提示失效；删除先软删除、保留有引用历史 |
| PUT/DELETE me/favorites/{R}/；GET me/favorites/（补充） | 本人收藏、取消或按 cursor 查询 | 幂等；收藏记录 R 并按当前公开版解引用，失效显示状态 |
| GET routes/{R}/versions/{version_no}/offline-manifest/ | 选定版本后取清单授权描述，直接 GET OSS 读取清单，再调用 file-links/ 批量签发所需 F | 返回 manifest_file_id、url、expires_at、size、sha256、version_id；OSS 上的清单正文见第 5.3 节。端上验完必需文件后原子换包 |

**跨设备草稿的补充契约。** 作者在活动详情点“另存为线路”，用 `POST route-drafts/` 传 client_uuid、source_activity_id、source_revision、destination_id?；运营录入种子线时可改传已验证的 import_id。返回 route_id、version_id、draft_revision。用 `GET me/route-drafts/?cursor=…` 恢复草稿清单。工作版点位/附件编辑用 `PUT/DELETE route-versions/{V}/waypoints/{W}/`、`PUT/DELETE route-versions/{V}/attachments/{T}/`，传 expected_revision 和第 5.2 节的业务字段，返回草稿修订或删除成功。只有该工作版的维护者可写，发布后再次编辑须从原版派生草稿。活动来源图需在预览时选择并生成公开衍生件；游客不能取得工作版或原件。简单的“直接从活动发布”可以在预览服务内建立同一工作版。

**管理操作的补充契约。** 隐藏或合并前预览引用数与受影响线路，`POST destinations/{D}/hide/`、`POST destinations/{D}/merge/` 走管理前缀，传 expected_revision、reason 和 preview_id，合并另须 target_destination_id。拒绝重复目标及环，写审计；旧 ID 指向规范目标，已确认历史引用仍可解释。目的地坐标隐私与点位照片分别授权。读范围历史、检索草稿和处理举报都应在授权地区内分页。

### 6.4 S5–S6 同行与首页

| 方法及路径 | 身份、请求字段 | 返回或业务结果 |
|---|---|---|
| GET plans/、plans/{P}/、me/plans/ | 游客公开筛选 destination_id?/route_id?/region?/from?/to?/difficulty?/seats_available?/cursor?；本人 scope 或 view=home | 列表含公开卡及 next_cursor；详情按角色出 revision、itinerary_revision、allowed_actions；我的摘要含 role、application_status、needs_attention、action_due_at?、server_time |
| POST plans/；PATCH plans/{P}/；POST plans/{P}/publish/ | 本人携 client_uuid 创建草稿，编辑携 revision 及第 5.4 节的计划字段；发布携 revision、visibility | 保存草稿，公开草稿经版本、人数、时区及截止校验进入 scheduled；重大变更返回影响人数、差异与重确认截止 |
| POST plans/{P}/applications/；GET plans/{P}/my-application/；GET plans/{P}/applications/ | 申请人携 itinerary_revision、note?、规则确认、邀请凭证?；本人读自己的申请；发起人按 status?/cursor? 查报名 | application_id、status、itinerary_revision、allowed_actions；pending 不占席。展示名额以服务器审批回执为准 |
| POST plans/{P}/applications/{M}/decision/；POST plans/{P}/participants/{M}/remove/ | 发起人携 revision、decision=approve/reject、reason?；移除成员须 reason | 锁内校验关联、版本与名额，回当前状态和 seats_remaining。不能移除发起人 |
| POST plans/{P}/my-application/withdraw/、reconfirm/、refresh/（均在 my-application 下） | 本人撤回/退出；重确认传 itinerary_revision、accept/decline；旧待审申请刷新传新行程版与规则确认 | 返回本人新状态，过期占位释放；重试不重复扣位 |
| POST plans/{P}/confirm/、close-signup/、cancel/（均在计划下） | 发起人携 revision；取消需 reason | 成行要求达到有效人数下限及可用精确集合点；关闭停止新报名；取消使未完成邀请失效，并产生通知 |
| GET plans/{P}/briefing/；GET/POST plans/{P}/announcements/ | 有效成员查看集合坐标、地址、变更摘要与公告；发起人写 body，读列表可分页 | 返回当前行程版与更新时间，限成员缓存。精确集合点在计划编辑中以受限 meeting 子对象提交，不回显于公开 DTO |
| POST plans/{P}/invites/；POST invites/redeem/；DELETE plans/{P}/invites/{id}/ | 发起人传 expires_at 创建；用户传 token 兑换；发起人撤销 | 明文只返回一次。撤销阻止未加入者继续凭该链接访问；申请和获批分开 |
| POST plans/{P}/reports/；POST me/blocks/；DELETE me/blocks/{user_id}/；GET me/plan-notifications/ | 本人传 category/detail? 举报；屏蔽传目标账号；通知可按 unread?/cursor? | 举报回执、屏蔽结果、带 deep_link 的消息和读态。已读复用通知服务，失权链接显示失效或取消摘要 |
| 首页并行读接口 | 地区/目的地用 regions、destinations；找线用 routes；同行用 plans；本人用 me/plans/?view=home；最近记录和已下载读本机 | S6 首版无额外首页写接口。单模块可 stale/empty/failed，登出清私密缓存，旧地区迟到的响应丢弃，表单写入在对应详情页完成 |
| IM 试点拟增 map-chat/ 下 rooms/、messages 子资源、presence/sessions/、media/、events 子资源与实时订阅 | 地点发现可匿名，队伍按成员关系、私聊按用户对验证。图文用 HTTP 幂等提交，WebSocket 推送及 HTTP 补拉 | 文件走专用隔离上传和授权读取，位置信息按 18A 分级，完整路径及错误见 18B |

<a id="flows"></a>

## 7. 三条联调路径

**路径 A · 无网结束再备份。** 手机先提交结束事务，显示“已保存到手机”。评价稍后单独保存；只有正式保存的评价进入下一份快照。启用备份后，队列建 A → 冻结 S → 为两个照片和轨迹分别申请 U 并直传 → 查到 F 均 ready → 暂存 W 和各个 T → 提交 S → 原子写回执。下例为零点、只计时活动的精简业务报文，验证“不选地点、不写评价也能保存”；服务器可从活动壳获取 activity_type。请求带令牌与幂等键。

```json
{
  "snapshot_id": "9d32d2a0-bf31-4aea-a361-20354809549f",
  "base_revision": 0,
  "status": "finished",
  "started_at": "2026-12-10T00:00:00Z",
  "ended_at": "2026-12-10T00:01:00Z",
  "active_s": 60,
  "elapsed_s": 60,
  "moving_s": null,
  "distance_m": 0,
  "ascent_m": null,
  "descent_m": null,
  "stats_algorithm_version": "1",
  "track_file_id": null,
  "events": [
    {"type": "start", "time": "2026-12-10T00:00:00Z"},
    {"type": "finish", "time": "2026-12-10T00:01:00Z"}
  ],
  "waypoint_ids": [],
  "attachment_ids": [],
  "review": null
}
```

首次成功返回 server_revision=1、同一 snapshot_id 和实际 manifest_hash。模拟成功回执丢失，以原键原请求重放；若回执过期先按 snapshot_id 对账。云端出现一条活动、一份已确认修订。对有照片的样例，中断最后一张上传时，第二台设备仍只读上个完整修订。

**路径 B · 武功山边界改版。** 管理员在地图依次选顶点、闭合区域，保存 B1 并预览发布。作者确认 R 的 V1 主目的地为 D。在 D 的“已归属”中能看到 R。管理员缩小边界发布 B2，某段落在边界外，已归属数保持，运营从“待复核”查看原因。只有明确改归属并发布 V2 后，新的目的地列表才变化。用户已下载的 V1 和已发起的 V1 计划继续引用 V1；若撤下，按当前权限限制获取并通知受影响计划。

**路径 C · 找同行与个人记录衔接。** 发起人选 D → 选完整 V2 → 选出发日期、当地时区、人数、集合区域 → 保存并预览招募 → 联网发布。用户报名时提交看到的 itinerary_revision，发起人审核后才占位。日期变更递增行程版、通知成员；成员确认或退出。出发日从行前卡手动开始，端上写新 A、plan_uuid、reference_version_id。队伍取消、成员离队或发起人改线后，已记录的 A 仍由本人保管。

<a id="release"></a>

## 8. 放行、风险与待定事项

| 验收层 | 最小检查 | 应留存的证据 |
|---|---|---|
| 存量升级与离线 | 用现存含照片、评价草稿、无海拔和本机参考活动的旧库升级；磁盘不足中止写入；未解锁时等待；断网冷启动 | 升级前后活动数、标记数、文件引用数对账，草稿与封面未丢，界面能区分本机与云端状态 |
| 真机地图与隐私 | 测同一已知位置的 GPS、导入点和手动落点；确认定位精度、拒绝后重试、后台锁屏、重新回到 App；未启用同步时检查网络流量 | 真机轨迹及分段、权限变化截图、端上流量记录；避免把经纬度、签名链接、精确集合点写入日志 |
| 协议、并发与文件 | 用两账号两设备测越权与竞争；模拟 401、409、410、413、422、签名过期、分片缺失、Worker 中断；删除旧版与引用同时发生 | 接口回执/状态码、隔离 MySQL 事务测试及 OSS 字节校验。跨账号下载/绑定均拒绝；重试无重复操作 |
| 内容、地图与运营 | 用无范围、同名、重叠、内孔、区外起点但途经和缺轨迹样例；双管理员同时发布；公开线撤回 | 影响清单、预览与最终修订一致；历史快照可读，公开目录和签名及时收回；重算可重跑 |
| 小队与首页 | 竞争最后一席、截止边缘、换时区、过期重确认、旧邀请、切换账号、首页单模块超时；大字号和旁白走关键流程 | 名额与成员一致；公开响应无精确集合点；首页一块失败仍能记录，登录前后返回原详情并重新核验 |
| 发布与运维 | 先兼容迁移，再 API/Worker，再按阶段开启客户端；演练禁用同步而保留本机记录、从备份恢复 MySQL＋OSS | 监控同步失败/待办时长、校验失败、发布与匹配积压、计划审批冲突。回滚后能读取前一版活动与下载包 |

| 待定决策 | 在哪一阶段前确定 | 决策人和放行依据 |
|---|---|---|
| 同步默认开关、游客数据认领、配额、签名有效期和原件/墓碑保留期 | S2 对真实账号开放前 | 产品与后端确认告知与选择；两设备恢复、长期离线重连、空间预算和删除策略通过联调 |
| 地点公开资质、管理 Tab 席位、地理置信阈值与旧资料导入范围 | S3 公开前 | 产品与运营确定地区能力和示例库；先评审武功山多个重叠/短线样本，记录误判率；有疑问只作候选 |
| 离线底图供应商与授权、下载走廊宽度/层级、公开 GPX 导出 | S4 对应入口开放前 | 地图负责人评估真机覆盖、包体和授权边界；线路包可独立验收，未提供底图时明示 |
| 公开招募身份条件、队伍上限、重确认期限、举报处理与成员缓存期限 | S5 试点前 | 产品与运营用实际试点验证。11 建议公开队伍 2–12 人并含发起人，私人计划可为 1；上限和时间窗作为服务端配置 |
| 评价标签文案及正式首页导航 | S1 本地评审、S6 主导航定版 | 核对录屏可观察交互与现有实现，按回看和首页真实可用模块决定入口。管理专属 Tab 调整需保留随时返回记录的路径 |
| 即时通讯的定位授权、退队历史、陌生人额度与保留期 | IM 试点前 | 先确认 18 第 12 节与 18C 的放行项。未开通时保留原记录和目的地能力 |

<a id="sources"></a>

## 9. 专篇索引与冲突处理

| 阶段 | 细化规格与材料 | 查什么 |
|---|---|---|
| 全局 | [01 基础功能](01-徒步软件基础功能.md)、[02 数据表与模型](02-数据表与模型.md)、[16 服务端架构](16-服务端架构与目录结构.md) | 功能范围、基表、事务和目录。02 的八张表是早期基表数；增量实体及版本归属以 13、15 为准。服务端按 16 分 app |
| S1 | [04 记录需求](04-徒步记录功能需求.md)、[07 iOS 落地](07-iOS本地徒步记录落地设计.md)、[08 原生地图与定位](08-iOS原生地图定位与隐私.md)、[09 评价与回看](09-徒步活动记录评价与回看产品需求.md)、[10 客户端目录](10-iOS客户端目录结构与功能归属.md) | 记录状态、授权、逐屏交互和本地归属。证据见[记录录屏分析](参考分析/AllTrails徒步记录/录屏分析.md)和[评价录屏分析](参考分析/录屏-20261210-055422/功能与页面设计分析.md) |
| S2/S4 | [03 OSS 与文件](03-OSS直传与文件存储.md)、[05 轨迹格式](05-徒步轨迹文件模型.md)、[06 接口与离线调用](06-徒步服务端接口与离线调用.md)、[15 离线同步及异常恢复](15-徒步活动离线同步与异常恢复.md) | 对象键及清单直读入口以第 5.6 节为准；03/05 查字节与格式，私密快照、幂等及删除以 15 对 06 的细化为准；离线线路包见 03/06。端上本机参考活动 ID 与公开线路版本 ID 分列 |
| S3/S4 | [12 地点与线路产品规则](12-目的地与徒步线路关联-产品需求.md)、[13 归属数据模型](13-目的地与徒步线路关联-数据模型.md)、[17 管理员地图范围编辑](17-管理员目的地维护与地图范围编辑.md) | 覆盖几何只在范围版本上写入；以 13 的高可信证据条件细化 06 的“唯一候选”。17 的草稿、影响预览、历史恢复和权限约束适用于管理端 |
| S5/S6 | [11 出发计划与同行](11-出发计划与同行招募-产品及技术需求.md)、[14 首页产品与技术](14-Hiking首页-产品与技术需求.md) | 计划状态机、P01 起的逐屏流程、成员授权与错误码；HH01 起的首页组件、排序、加载、降级和缓存规则 |
| 账户 / IM | [19 用户头像上传与 OSS 直传](19-用户头像上传与OSS直传设计.md) | 评审稿。账户统一管理头像，私有 OSS 直传、审核、版本切换、删除和地图展示。位置授权独立。 |
| [IM 总览](即时通讯/README.md) | [18 地图聊天室](即时通讯/18-地图聊天室-产品与技术设计.md)、[18A 区域位置与隐私](即时通讯/18A-地图聊天室-区域位置与隐私.md)、[18B 数据接口与实时同步](即时通讯/18B-地图聊天室-数据接口与实时同步.md)、[18C 运营测试与交付](即时通讯/18C-地图聊天室-运营测试与交付.md) | [18D 队伍地图与群聊](即时通讯/18D-队伍地图与群聊.md)、[18E 私聊与好友](即时通讯/18E-私聊与好友.md)。[18F 客户端原型](即时通讯/18F-地点详情与消息客户端设计.md)、[18G OSS 直传](即时通讯/18G-即时通讯核心与OSS直传.md)、[IM 技术实施设计及接口契约](即时通讯/技术设计/README.md) |

评审一项新增需求时，先在第 3 节标明它依赖哪个阶段和验收场景，再在第 4 节选唯一业务模块，在第 5 节登记新增字段或复用字段，最后在第 6 节明确读取和写入方式。这样可以从一个页面动作追到目录、数据所有者、接口和放行用例。
