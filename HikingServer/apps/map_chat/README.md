# 徒步即时通信服务端

本目录包含 IM 业务表及其迁移、HTTP 和 WebSocket 网关、消息与关系逻辑、现场位置共享、图片直传授权以及举报治理。用户接口固定在 `/api/v1/hiking/map-chat/`，管理接口固定在 `/api/admin/v1/map-chat/`。HTTP 请求由 [openapi.json](openapi.json) 注册和校验。若修改协议，请同步 [契约检查](schema_checks.py) 和 iOS。

## 先决条件

服务端使用 MySQL 8、Redis、Django、Celery Worker、单实例 Beat，本地由 Daphne 同时处理 HTTP 和 WebSocket。生产 Compose 保留 Gunicorn 和独立 Uvicorn。以下命令在 HikingServer 目录执行。实际部署前按现有流程配置数据库、JWT、Redis 和对象存储。确保 shell、HTTP、ASGI、Worker 和 Beat 使用同一套环境。生产禁用 DEBUG。

```sh
python -m pip install -r requirements.txt
python manage.py check
python manage.py showmigrations map_chat
python manage.py migrate --plan
```

HK-18K V1.3 保持已执行的初始迁移不变。新增 hiking_routes 0017、map_chat 0006 和 0007。先备份开发库，执行 `python manage.py migrate` 和 `python manage.py check_im_schema` 后启动新版本。0007 删除旧好友申请表、好友状态和申请偏好，互关只取决于关注记录。删除账户逻辑会引用聊天表，因此即使保持总开关关闭也要完成迁移。生产不要导入设计 SQL。初始迁移与草案的差异包括以下几处。

- 聊天室绑定地点和计划，位置引用边界和线路版本，均使用 PROTECT。账号注销走原有软停用流程，在清理关联数据时先撤回本人消息、撤销共享、释放未决额度、匿名化作者。不要直接删除组织者或计划。
- 好友由 HikingFollow 双向边派生，普通回复发布后独立解锁对话。私信已用与预占总量受数据库约束。回执增加 result，用于有限操作的非敏感确认。媒体和消息每次按当前权限重新取状态，治理操作重放重新鉴权。后台受理人和处罚操作人沿用内部数字标识。
- 每个附件仅记录一份私有主图。缩略图、展示图和高清图签发独立的 OSS 处理参数，普通 STS 拒绝访问 IM 路径。

### HK-18K 账号同步

- 执行至 map_chat 0010 和 hiking_routes 0017，随后运行只读校验 `python manage.py check_im_schema`。本地启动脚本、开启 IM 的 runserver 和部署脚本均检查 IM 全部表的列、关注表的列、配对索引和旧申请表残留。AccountInboxClock 序列化账号变更与投影水位，InboxChange 只保留变更种类和标识。私聊、队伍、通知、邀请与关注事件在业务事务中批量写入，WebSocket 唤醒在事务提交后发出。公共地点发布只改变房间水位，按订阅版本向量比对。
- 持续运行 im-maintain。服务端账号基线有效期七天，翻页游标一小时，日志至少八天。日志回收只处理完整版本。基线不可用或积压超过 5,000 条时返回 CURSOR_EXPIRED，重新建立摘要基线。
- 运行 `.venv/bin/python manage.py test map_chat.test_journal map_chat.test_relationships --settings=hiking_server.test_settings` 验证事务回滚、日志回收、订阅补偿和对话解锁。预发布环境使用实际 MySQL、Redis 和并发设备另测锁等待与时延。

## 开关和试点次序

| 设置 | 默认值及含义 |
|---|---|
| IM_ENABLED | false。开启时接入新增地点、计划和成员变更钩子，开放读接口及 WS。关闭后仍保留停止位置、撤回、清位置、取消未绑定附件、回执、案件及管理入口 |
| IM_MAINTAIN | 0。历史数据存在时设 1，即使总开关关闭也让 Beat 保留过期和清理任务 |
| IM_TEXT_ENABLED | 0。设 1 允许发送。只读阶段保持 0 |
| IM_BLOCKED_TERMS | 逗号分隔的文本拦截词。默认为空，仅有结构、长度、权限和限频检查。没有接入第三方文本审核 |
| IM_IMAGES | 0。需同时在地点群配置开启图片。已有入口不随新建房间默认值自动变更 |
| IM_PRESENCE / IM_AVATARS / IM_TEAM_LIVE | 各自默认 0，设 1 后仍要满足房间、成员、范围、同意及会话条件 |
| IM_PIN_KEY | 留空停用队伍位置卡。启用时由密钥系统注入 Fernet 密钥，密钥必须跨服务一致，切换前需安排旧数据重加密 |
| IM_AVATAR_RESOLVER | 可选受控头像适配器 Python 路径。接收 User，返回 HTTPS 地址和有效期的二元组，时效不超过 5 分钟。没有正式头像资源时客户端使用默认头像 |
| IM_REDIS_URL | 默认 `redis://127.0.0.1:6379/4`。本机 .env 覆盖为 6379/0，缓存和 Channels 使用带前缀的键，勿暴露公网。生产限制访问者，临时位置实例不持久化，不与其他系统共享缓存 |

总开关使用 true 或 1，其余布尔开关使用 1。创建地点或多人行程前开启 IM_ENABLED。保存地点时自动绑定群聊，草稿群为 closed，正式发布后开放。多人行程和参与人变更由保存事件同步群聊及成员权限。每次更新环境需重启对应进程。

## 本机和容器启动

### MySQL 回归

使用 `HK_POSITION_FANOUT=1 .venv/bin/python scripts/verify_18k_mysql.py`。脚本默认使用 /usr/local/mysql，可通过 MYSQL_HOME 指定本机安装目录。数据库仅监听临时目录中的独立 Unix socket，测试账号和密钥在本次运行中创建。先用原始迁移建立开发库样例，检查字段缺失能否检出，再执行新迁移、并发发送与去重、JWT 认证的本地 HTTP 请求和 Django 测试。测试使用进程内缓存及消息通道，真实 Redis 与 OSS 需另行验证。

若有 503，按请求 ID 在 app.log 搜索 `IM operation failed`。关注 operation、db_code 和 missing_column。MySQL 1054 表示字段不存在，应同时检查 `manage.py migrate --plan` 与 `manage.py check_im_schema`。不要修改已执行的迁移，也不要用 --fake 跳过未实际创建的字段。

### 本机 PyCharm 联调

Daphne 位于 INSTALLED_APPS 首位。PyCharm 沿用 manage.py 的 runserver 参数，启动日志应包含 Starting ASGI/Daphne。先启动 MySQL 和本机 Redis。开发机 .env 设置 IM_REDIS_URL=redis://127.0.0.1:6379/0，与 Celery 共用默认库。脚本只启动任务进程。共享库禁止执行清库操作，测试使用 hiking_server.test_settings。若开启快照，临时位置可能写入磁盘。机器重启后执行以下命令，第二行也可交给 PyCharm 执行。

```sh
./scripts/start_im_local.sh
.venv/bin/python manage.py runserver 127.0.0.1:18286 --noreload
```

若脚本已占用端口，先运行 `.venv/bin/python scripts/runtime.py stop backend` 再在 PyCharm 启动。独立 im_worker 包含 IM 专用 Beat，全量启动脚本会停止该进程并切换到统一 Worker 和 Beat。不要同时运行两套调度器。


以下命令仅用于独立部署示例，同一 Celery 集群只运行一个调度器。

```sh
python -m uvicorn hiking_server.asgi:application --host 127.0.0.1 --port 12027 --ws-max-size 65536 --ws-max-queue 32 --no-access-log --lifespan off
celery -A hiking_server.celery worker --loglevel=INFO
celery -A hiking_server.celery beat --loglevel=INFO
```

部署包的 [Compose](../../deployment/server/docker-compose.yml) 增加可选 im profile。先按现有流程将新版本打包进 build/current 并构建 web 镜像，运行迁移，更新 web、celery_worker、celery_beat。再从包含 .deploy.env 的部署根目录执行以下命令。旧版启停脚本按服务名操作，不会自动更新可选的 im_asgi。

```sh
docker compose --env-file .deploy.env --profile im config --services
docker compose --env-file .deploy.env --profile im up -d --no-deps im_asgi
docker compose --env-file .deploy.env --profile im ps im_asgi
```

Uvicorn 仅监听本机 IM_ASGI_PORT，默认 12027。宿主 Nginx 在 HTTPS server 中选择一个片段，用 nginx -t 验证后再按运维流程生效。改端口时同步替换 proxy_pass。根路径选 [map-chat.locations.inc](../../deployment/server/nginx-host/map-chat.locations.inc)。开发环境的 /hiking 前缀选 [map-chat-dev.locations.inc](../../deployment/server/nginx-host/map-chat-dev.locations.inc)，该文件已被 hiking-dev.locations.inc 引入，须一起安装，避免重复 include。开发流量经 28286 转发到本机 Daphne 18286。前者复用已有 /api/ 转发，后者还为管理接口单独放行 28286 端口。不要把 WS 转给 Gunicorn。

确认 HTTP 签票成功后在 30 秒内连接 `/ws/v1/hiking/map-chat/`，5 秒内以第一帧传 auth。票据仅一次有效，不加入 URL、日志或代理请求头。按 25 秒发送业务 ping。即使平台已收到 WS 推送也要通过 HTTP 追补水位，过期重建快照。账户信息、消息、工单及短链不应出现在网关请求体或错误追踪系统中。

## 上传、运维和回退

1. 设置 ALIYUN_OSS_BUCKET、ALIYUN_OSS_ENDPOINT、ALIYUN_OSS_REGION 和服务端凭据。私有桶仅接受指定路径的 HTTPS PUT，有效期至多 300 秒。固定内容类型、实际长度、Content-MD5、私有 ACL 及禁止覆盖。
2. 确认发送后，一张图请求 media/，多张请求 media-batch/。PUT 成功后直接提交 messages/，传有序的 media_ids 和 upload_generations。首次发布返回 201 和正式消息，重复提交按客户端消息 ID 恢复。只有上传结果不确定时才通过 renew/ 对账。
3. 存储前缀为 hiking/im/master/。手机完成脱敏和编码，服务端事务内绑定文件并发布，不下载对象、不读取 image/info。读链接只签发固定处理参数。定期核查过期记录、删除失败和迟到写入。启用桶版本控制时另外配置非当前版本清理。
4. 检查 Beat 的 im-scheduled 和 im-outbox 每 5 秒和 im-maintain 每 60 秒。监控已提交未投递事件、卡住的处理代次、15 分钟未上传、过期文件删除失败、清理水位和权限错误。图文有效 30 天，事件按连续已派发前缀保留 7 天，回执保留 31 天。恢复备份时先对齐删除水位和账号状态，再开放读取。
5. 回退先关图片和位置，再关写入及总开关。保持 IM_MAINTAIN=1、Redis、Worker 和 Beat 运行，确保已受理清理和过期流程继续工作。单独停止可选网关使用 `docker compose --env-file .deploy.env --profile im stop im_asgi`。生产不要反向删除聊天表。后台 APNs、真实 OSS、真机弱网和长时续航仍需独立验收。

## 记录中进入附近现场与共享开关

记录地图和地点地图均使用同一套接口。选参考线路、查询附近和进入房间都不会创建位置共享会话。下列路径均相对于 `/api/v1/hiking/map-chat/`。

- 客户端从 [空间目录](../../docs/spatial-catalog.md) 同步已发布地点及其可见房间，在本地完成文字搜索、地图范围和附近匹配。附近匹配不上传经纬度。重叠区域由用户选择，发现结果不授予位置共享权限。
- 通过 `GET /api/v1/hiking/spatial-catalog/rooms/?ids=id1,id2` 查询最多 20 个房间的可见状态。游客无消息预览，正式账号仅看到有权读取的最新消息和未读数。仅已核验边界返回 `boundary_revision`。客户端按房间 ID 合并结果，边界版本变更后重新核对范围。
- 打开共享时请求 `POST rooms/{room_id}/avatar-shares/`，携带唯一 `client_session_id`、`takeover=false`、`policy_version=1` 和当前 `boundary_revision`。省略 `duration_minutes`。旧客户端显式传入时仍遵守原同意时限。创建后尚无公开标记。
- 每隔返回的 `interval_seconds`（默认 15 秒）使用 `PUT rooms/{room_id}/avatar-shares/{session_id}/` 上传片区键、精度档、采样时间、边界版本、代次和递增序号。只有有效样本延长 `lease_until` 至服务端当前时间后 90 秒。公开头像的 `expires_at` 最迟为采样后 90 秒，且不得晚于租约。未上传原始坐标、历史轨迹和方向。公开头像仅向有权限的房间成员展示，包含场外成员。
- 关闭或退出时立即停止采样并对同一会话调用 `DELETE`。重试删除已停止会话仍成功，旧会话的迟到更新不能覆盖后续会话。网络中断后客户端优先补撤销，失联时标记与租约自行过期。再次打开使用新会话标识。

在 HikingServer 目录下运行隔离验收。配置使用 SQLite 内存库、进程内缓存和内存消息通道。

```sh
.venv/bin/python manage.py test hiking_routes.test_spatial_catalog map_chat.test_sharing --settings=hiking_server.test_settings
.venv/bin/python manage.py test map_chat --settings=hiking_server.test_settings
```

服务端专项覆盖房间批量查询、边界版本、可见性、账号权限、双账号可见性、跨租约续期、无效样本拒绝、换地点、迟到请求、重复关闭、权限撤回和旧版固定时限。

## HK-18L 图片、协作与私有任务

- 应用迁移至 map_chat.0014 后运行 python manage.py check_im_schema。客户端和服务端同步发布。
- 同一账号同时最多 9 个未完成上传、18 个未绑定对象。每次 1–9 张，按文件 ID 保序，按客户端消息 ID 去重。私信陌生人配额在正式发布事务中检查并计入，失败回滚。
- 提交过期附件返回 410 MEDIA_EXPIRED，已绑定返回 409 MEDIA_BOUND。取消和发布共用行锁。接收端折叠媒体需点击并获得读授权。
- 定时正文由 Django 应用密钥派生的独立用途密钥封装。轮换时务必保留旧密钥在 SECRET_KEY_FALLBACKS 直至任务不再依赖。集合点坐标由 IM_PIN_KEY 单独保护。禁止把配置、正文、相簿标识、坐标或私有签名写入联调日志。
- 详见 [队伍协作回归测试](test_18l.py)。

## 隔离验收记录

2026-12-13 在本机使用 Django 测试专用配置，执行以下命令。

```sh
python manage.py test map_chat --settings=hiking_server.test_settings
python manage.py test --settings=hiking_server.test_settings
```

- 临时 MySQL 8.1.0 仅监听 Unix socket，map_chat 从零迁移 27 张表、回退到 zero、重建 0001 均成功。单独的 Redis 8.6.1 实例关闭 TCP、AOF 与快照。结合 MySQL、Redis、Uvicorn 随机回环端口和合成 JWT，实际完成 HTTP 取票、WS 鉴权订阅、另一账号 HTTP 发布和收件人实时接收，确认不泄漏发送端 client_message_id。
- [im_loadcheck](management/commands/im_loadcheck.py) 使用 Django APIClient 与正式 ORM，跳过 JWT 和外部网络。仅在专用临时配置中运行，配置需继承测试设置，使用全新 MySQL Unix socket 库 im_check、真实迁移、ALLOWED_HOSTS 含 testserver、隔离 Redis，设置 IM_ALLOW_BENCHMARK=True。先执行 `manage.py migrate` 和 `manage.py migrate accounts`。然后运行 `python manage.py im_loadcheck --settings=<临时设置模块>`。脚本会写入合成样本，不清理原数据库。
- 初次联合并发发现 MySQL 同键唯一冲突后的回执锁升级死锁。已将已提交回执改为不可变读取，复测三轮每轮 148 次请求。下表记录三轮 p95 范围。短时样本不能外推为线上容量。

| 场景 | 每轮线程与请求 | p95 毫秒 | 每轮结果 |
|---|---|---|---|
| 单房发布 | 12 线程 36 次 | 171.1–513.6 | 36 条，序号连续 |
| 30 条历史 | 6 线程 60 次 | 58.1–157.8 | 60 次成功 |
| 补拉 36 个事件 | 6 线程 36 次 | 79.7–384.0 | 36 次成功 |
| 同方向争第 3 条私信 | 8 线程 8 次 | 58.0–139.7 | 1 次成功、7 次拒绝，used=3、reserved=0 |
| 重复发送同一命令 | 8 线程 8 次 | 55.6–198.5 | 1 次创建、7 次重放 |

部署配置只做本地静态解析和服务端回环验证。没有修改实际环境、启动生产容器、加载 Nginx 或发送真实推送。

最终服务端回归共 310 项，305 项通过。聊天模块 22 项均通过，使用隔离 Redis 复测也全部通过。全仓未通过的 5 项在初始提交 94761af 的副本使用相同设备登录配置时也出现，涉及 accounts.tests_access_deny 的 4 个断言和 common.tests_travel_cleanup 中旧 AI 路由的解析。检查迁移未出现模型漂移。临时数据库与缓存实例均已关闭。

## HK-27 途中组队

- 暂停旧版写入并备份数据库后，运行 `.venv/bin/python manage.py migrate`。hiking_plans 0006 和 map_chat 0009 将邀请码、地图状态及申请迁入 Plan 和 Participant，保留计划 UUID、房间和成员，删除旧表。同步切换 Web、ASGI、Worker、Beat 和客户端。
- 既有总开关 `IM_ENABLED`、文字权限 `IM_TEXT_ENABLED` 与 `IM_TEAM_LIVE` 分别控制聊天、文字及位置。新增 `IM_TRAIL_TEAMS` 和 `IM_TRAIL_ROUTES` 默认 1，分别允许途中组队和推荐线路。关闭组队时保留离队、结束和撤销队伍码的能力。继续运行已有 im-maintain，回收过期队伍。时间到期后即使定时任务未执行，也会阻止新发言和位置查询。读图和上传仍依赖独立的图片开关。
- 首页、日历、地图通过 `plans/` 创建草稿、发布和编辑。日历读取公开招募的计划，用户通过 `plans/{plan_id}/applications/` 报名。仅邀请计划通过邀请链接或六位码邀请。
- [实时功能契约](openapi.json) 的 `plan-live/` 列出可进入的计划。`plan-live/{plan_id}/` 处理邀请码、位置、线路和成员操作。`plan-live/join/` 接受六位码或地图申请。各入口共用 Participant，刷新或撤销邀请码时只作废凭该码提交的待审申请。
- 标记与聊天使用原 `teams/{plan_id}/`、`rooms/{room_id}/` 契约。新客户端无需传共享时长。成员变更后客户端先获取新 member_revision 再更新位置。退出重入必须领新租约。点位仅存在于短期缓存。iOS 切换频道不应转移共享授权。六位码、签名、位置点和用户正文均不应出现在业务日志中。
- 隔离测试使用 `.venv/bin/python manage.py test map_chat hiking_plans --settings=hiking_server.test_settings`。上线前单独复测 MySQL 并发最后名额、Redis 回收和真机后台续约。
- 每名队员使用本人的记录 UUID 作为 `activity_id`。进入队伍时发送 `resume_activity`，个人记录结束发送 `finish_activity`。上次活动迟到请求返回 409 ACTIVITY_CHANGED。单人结束会停止其共享，所有仍在队内的成员均明确结束后才关闭房间；退出和移除也会重新计算。无报告、锁屏、失联和暂停均不视为结束。

### 地图人员与所属队伍

- 首页探索不加载人员。地点现场通过当前地点的 `rooms/{id}/avatar-shares/` 及其位置订阅获取人员，遵循已核实地点边界、位置有效期、头像共享和屏蔽规则。队伍没有独立坐标、图钉或查询接口。
- 录制时使用 `GET avatar-shares/nearby/?lat=27.45&lon=114.14` 查询 5 公里内最多 100 位公开共享位置的人员。客户端定位取整至 0.01 度并传 `rounded=true` 时额外返回 800 米缓冲区候选项，客户端按实际定位复核 5 公里。无有效定位时不按地图中心兜底。网关日志应屏蔽经纬度查询参数。
- 两个接口及位置推送复用同一份 Avatar 数据。可选字段 `team` 提供队名、人数、上限、队长名、公开线路、被点击者身份 `role` 和查看者的申请状态 `status`。仅共同成员可收到 `member_id` 与 `room_id`，用于在录制地图合并同一人的公开位置与队内位置。队内位置仍走独立成员鉴权，绝不生成公开人物。缺少 team 仅表示没有可展示的队伍。两人同行邀请仅对开放邀请的公开同行计划提供。
- 队长开启队内位置共享后，向 `plan-live/{plan_id}/` 发送 `{"action":"map_visibility","map_visible":true}` 可允许他人从成员卡片申请入队。默认关闭，独立于日历招募。队长主动停止共享、撤销授权、转让或结束队伍将取消公开。队长最后一次有效上报超过 30 分钟也会停止对外展示。授权缓存只记录队长共享会话标识，不缓存位置。优先展示本人当前正在共享的队伍，否则展示同地点已到出发日的有效队伍，同等情况下优先展示共同队伍。
- 向 `plan-live/join/` 发送 plan_id、via_map=true 和 action。预览、申请、查看和撤回分别用 preview、apply、status、withdraw。申请须队长批准，未公开时不能凭 ID 加入。撤销授权时清理地图申请，失效时禁止审批。

### 队内徒步详情

- 队友位置通过队伍订阅获取，不受附近公开人员的 5 公里搜索范围、查看者的定位状态或是否回传位置限制。定位暂时中断时保留真实采样时间，不得用当前时间重报旧坐标。
- 先执行 hiking_records 的 0013 迁移。向 `POST /api/v1/hiking/activities/{activity_id}/live/` 申请上传地址和确认上传时，现场公开传 `session`，队内授权传 `team_session`，两者可同时传入。签收凭证绑定两项授权，轨迹与标记只上传一份。进入队伍并开始记录时，iOS 默认随队内位置开启详情，允许单独关闭。同一次记录、同一队伍内保留关闭选择。服务端仍要求明确提交 team_session，队内详情不会发布为公开线路。
- 使用相应会话访问 `GET /api/v1/hiking/live/{session_id}/` 和其下的 `photos/{file_id}/`。每次重新验证可见性、队伍成员、有效定位与屏蔽状态。详情不可用返回 `available=false`，照片不可用返回 404。已签发的临时读取 URL 有效期为 60 秒。
- 关闭详情发送 `DELETE /api/v1/hiking/activities/{activity_id}/live/?scope=team` 或 `scope=avatar`。省略范围或使用 `all` 关闭两项。停止位置共享则相应的会话失效。

### 队伍和地点位置订阅

- 先发布服务端，再发布 iOS。以队伍或地点的 room_id 获取一次性票据，在独立 WebSocket 的 auth 帧中设置 positions_only 为 true，用相同 room_id 发送 ping。队伍位置订阅跟随记录会话，切换聊天不会切换队伍授权。关闭互动、停止共享、退出队伍和停止记录各自执行相应的撤回逻辑。
- 服务端逐个接收者校验会话、访问权限、共享窗口和屏蔽关系。team.positions 携带 positions，对应队内 GPS。avatar.positions 携带 avatars，只含地点网格的模糊中心。普通聊天连接继续使用旧版变更通知。
- 首次、重连或权限变化后 reset 为 true，清除旧列表。后续按 session_id 覆盖变化项，removed 列出移除的会话。more 为 true 表示尚有分帧，等最后一帧到达再刷新地图。每帧上限 64 KiB，连接中断后重新获取快照。订阅异常时由 HTTP 补偿。
- 有效点首次立即上报，此后至少间隔 60 秒。队内点 75 秒后提示更新延迟，最多保留 300 秒，停止共享或退出立即撤销，地点点 90 秒过期，不续传旧坐标。超过 32 个活跃位置时合并 5 秒内的更新。队伍默认 20 人，允许 2–1000 人。
- 执行 `.venv/bin/python scripts/verify_map_chat.py` 核对契约和常规测试。设置 `HK_POSITION_FANOUT=1` 同时运行千连接测试。测试在 SQLite 和进程内通道执行，分别验证千点分帧、单点增量和千连接分发。生产容量需使用实际 Redis、数据库及网关另测。

### HK-27 本地模拟器联调

在 HikingServer 根目录执行以下命令。默认端口为 18947，若已占用可替换为其他非特权端口。

```sh
.venv/bin/python scripts/run_trail_local.py --port 18947
```

脚本固定监听 127.0.0.1，每次在系统临时目录下新建 `hiking-hk27-随机值/`。控制台仅打印文件路径。测试包从该目录的 `info` 读取 JSON，使用 `base_url`、`account`、`plan`、`room`、`place`、`destination`、`route` 分别作为 API 地址、当前账号、队伍计划、队内聊天房间、地点聊天房间、地点和线路版本 ID。使用同目录 `token` 的内容作为山行的 Bearer 凭据，`peer-token` 对应小溪（`peer_account`），五小时有效，每次重启重新读取。不要将 token 写入项目、截图或日志。

iPhone 18 Pro 模拟定位设为 27.450, 114.140。默认测试账号山行是云海小队的队员，小溪为队长，阿远为另一名队员。默认不公开，两个账号可直接在今天登记单人同行。添加 `--recruiting` 时队伍在武功山当天日历公开招募，此时请改用明天测试单人同行。两名模拟队友每 10 秒更新位置。在地图上点选林间可查看「金顶日出队」。林间的账号与队伍标识对应 `info.nearby_account` 和 `info.nearby_plan`，可用 `nearby-token` 审批。传入 `--leader` 则山行为队长，便于验收发线和审批。模拟地点武功山及环线坐标仅用于测试，不能用于实际导航。脚本强制使用全新临时 SQLite、内存缓存和测试数据，关闭发图、头像读取与真实网络外连。支持现场和队内文字、定位与跟线。按 Ctrl+C 关闭并自动清除临时数据库、凭据和会话。执行 `.venv/bin/python scripts/verify_map_chat.py` 核对 OpenAPI 副本与接口覆盖情况。

## 队伍线路推荐

- 部署时先执行 `python manage.py migrate map_chat`，再执行 `python manage.py repair_route_validity`。后者只处理缺少标志的历史版本，核验原始轨迹后原地补齐 JSON 标志。存储暂时不可读的版本保留待重试，已判无效的版本不会自动放行。
- 未设置推荐时沿用活动原定线路。队长通过 `POST plan-live/{plan_id}/` 提交 `publish` 和当前 `route_revision`，在 `route_version_id` 和 `private_route` 中二选一。前者必须是当前公开版本，可跨地点。后者仅保存轨迹、线路名、爬升、标记名与坐标及主动选中的图片。两者都不会修改活动目的地或原定线路。换线时清空采用记录，`clear` 后不再显示推荐。已保存到本机的导航轨迹不远程删除。
- `GET plan-live/library/{version_id}/` 仅允许原作者读取本人转私密的线路，不允许读取运营下架的线路。私人推荐生成独立随机版本号。仅有效成员可读取 `GET plan-live/{plan_id}/route/{version_id}/`，撤销、换线、退队和队伍结束后不可再获取。人员发现及入队预览不返回私人线路名称。
- 单条队内线路最多 30000 个轨迹点、1024 段、500 个标记。可附带最多 3 张 JPEG，服务端只保留重编码的像素。推荐请求上限 2 MiB。
