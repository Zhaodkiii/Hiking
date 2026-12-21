# 徒步即时通信服务端

本目录包含 30 张业务表及其迁移、HTTP 和 WebSocket 网关、消息与关系逻辑、现场位置共享、图片后台处理以及举报治理。用户接口固定在 `/api/v1/hiking/map-chat/`，管理接口固定在 `/api/admin/v1/map-chat/`。HTTP 请求由 [openapi.json](openapi.json) 注册和校验。若修改协议，请同步 [需求契约](../../需求/即时通讯/技术设计/契约/) 和 iOS。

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
- 缩略图与展示图直接使用专属 OSS 对象键。聊天文件不会通过通用文件注册接口入库，预留的 ManagedFile 外键可空。普通 STS 必须继续拒绝 `hiking/*`。部署前需要验证实际桶权限。

### HK-18K 账号同步

- 执行至 map_chat 0007 和 hiking_routes 0017，随后运行只读校验 `python manage.py check_im_schema`。本地启动脚本、开启 IM 的 runserver 和部署脚本均检查 IM 全部表的列、关注表的列、配对索引和旧申请表残留。AccountInboxClock 序列化账号变更与投影水位，InboxChange 只保留变更种类和标识。私聊、队伍、通知、邀请与关注事件在业务事务中批量写入，WebSocket 唤醒在事务提交后发出。公共地点发布只改变房间水位，按订阅版本向量比对。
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

总开关使用 true 或 1，其余布尔开关使用 1。新地点先写 closed 群，正式发布后开放。先开总开关保持只读，执行回填，再按验证结果放开文字、媒体和位置。每次更新环境需重启对应进程。

```sh
python manage.py backfill_chat_rooms --dry-run --kind destination
python manage.py backfill_chat_rooms --dry-run --kind plan
python manage.py backfill_chat_rooms --apply --kind destination --after 0 --limit 500
python manage.py backfill_chat_rooms --apply --kind plan --after 0 --limit 500
```

按输出的 last 分批续跑。出现失败清单请先处理同批失败主键，回到原 after 重试。全部完成后再从 0 做 dry-run，核对两类 missing 均为 0。只回填已发布的多人活动计划，不向历史已结束的行程追授新成员权限。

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

部署包的 [Compose](../deployment/server/docker-compose.yml) 增加可选 im profile。先按现有流程将新版本打包进 build/current 并构建 web 镜像，运行迁移，更新 web、celery_worker、celery_beat。再从包含 .deploy.env 的部署根目录执行以下命令。旧版启停脚本按服务名操作，不会自动更新可选的 im_asgi。

```sh
docker compose --env-file .deploy.env --profile im config --services
docker compose --env-file .deploy.env --profile im up -d --no-deps im_asgi
docker compose --env-file .deploy.env --profile im ps im_asgi
```

Uvicorn 仅监听本机 IM_ASGI_PORT，默认 12027。宿主 Nginx 在 HTTPS server 中选择一个片段，用 nginx -t 验证后再按运维流程生效。改端口时同步替换 proxy_pass。根路径选 [map-chat.locations.inc](../deployment/server/nginx-host/map-chat.locations.inc)。开发环境的 /hiking 前缀选 [map-chat-dev.locations.inc](../deployment/server/nginx-host/map-chat-dev.locations.inc)，该文件已被 hiking-dev.locations.inc 引入，须一起安装，避免重复 include。开发流量经 28286 转发到本机 Daphne 18286。前者复用已有 /api/ 转发，后者还为管理接口单独放行 28286 端口。不要把 WS 转给 Gunicorn。

确认 HTTP 签票成功后在 30 秒内连接 `/ws/v1/hiking/map-chat/`，5 秒内以第一帧传 auth。票据仅一次有效，不加入 URL、日志或代理请求头。按 25 秒发送业务 ping。即使平台已收到 WS 推送也要通过 HTTP 追补水位，过期重建快照。账户信息、消息、工单及短链不应出现在网关请求体或错误追踪系统中。

## 上传、运维和回退

1. 设置原有 ALIYUN_OSS_BUCKET、ALIYUN_OSS_ENDPOINT、ALIYUN_OSS_REGION 和服务端凭据。保持私有桶、HTTPS，使用 V4 受限 PUT，有效期至多 300 秒。只接受 JPEG 或 PNG，最大 8 MiB。签发时不用业务 JWT 请求 OSS。
2. 传入 width 和 height 申请 direct 凭证。客户端压缩去元数据后 PUT，成功直接提交消息，服务端只用 HEAD 确认对象存在，返回 201 published。读图用私有 OSS 图片处理签名，需启用 image/resize 和 format,jpg。
3. 配置桶生命周期清除 staging/ 的迟到写入和旧版本，前缀为 `hiking/im/staging/`，最长 1 天。对 `hiking/im/direct/` 和 `hiking/im/rendered/` 设置 31 天兜底，包含非当前版本。若已启用版本控制，核实删除标记和历史版本清理。发生上传失败特别是第二份衍生图失败时会尝试删除已发 PUT 的对象，断电、删除重试失败与迟到写入仍需桶策略补偿。
4. 检查 Beat 的 im-outbox 每 5 秒和 im-maintain 每 60 秒。监控已提交未投递事件、卡住的处理代次、15 分钟未上传、过期文件删除失败、清理水位和权限错误。图文有效 30 天，事件按连续已派发前缀保留 7 天，回执保留 31 天。恢复备份时先对齐删除水位和账号状态，再开放读取。
5. 回退先关图片和位置，再关写入及总开关。保持 IM_MAINTAIN=1、Redis、Worker 和 Beat 运行，确保已受理清理和过期流程继续工作。单独停止可选网关使用 `docker compose --env-file .deploy.env --profile im stop im_asgi`。生产不要反向删除聊天表。后台 APNs、真实 OSS、真机弱网和长时续航仍需独立验收。

## 记录中进入附近现场与共享开关

记录地图和地点地图均使用同一套接口。选参考线路、查询附近和进入房间都不会创建位置共享会话。下列路径均相对于 `/api/v1/hiking/map-chat/`。

- 用户主动打开附近列表后请求 `GET rooms/?near=经度,纬度,精度米`。经纬度使用 WGS84，建议保留四位小数，水平精度必须为正。与 `q`、`bbox`、`destination_id` 四选一。游客可查询，不返回聊天预览。附近只给出包含查询点或距边界不超过 20 km 的已发布开放或只读地点。无边界时按中心点筛选，不返回 `distance_m`。分页游标绑定查询条件且不含明文坐标。部署时反向代理应避免记录查询串。
- `match=inside` 要求已核验且点在范围内，到最近边界的距离大于水平精度加 8 米的舍入余量。重叠区域全部返回，客户端让用户选择。其余返回 `nearby`，按距离排序。`distance_m` 为到最近边界的估算米数，含内孔。发现结果不授予共享权限。
- 打开共享时请求 `POST rooms/{room_id}/avatar-shares/`，携带唯一 `client_session_id`、`takeover=false`、`policy_version=1` 和当前 `boundary_revision`。省略 `duration_minutes`。旧客户端显式传入时仍遵守原同意时限。创建后尚无公开标记。
- 每隔返回的 `interval_seconds`（默认 15 秒）使用 `PUT rooms/{room_id}/avatar-shares/{session_id}/` 上传片区键、精度档、采样时间、边界版本、代次和递增序号。只有有效样本延长 `lease_until` 至服务端当前时间后 90 秒。公开头像的 `expires_at` 最迟为采样后 90 秒，且不得晚于租约。未上传原始坐标、历史轨迹和方向。公开头像仅向有权限的房间成员展示，包含场外成员。
- 关闭或退出时立即停止采样并对同一会话调用 `DELETE`。重试删除已停止会话仍成功，旧会话的迟到更新不能覆盖后续会话。网络中断后客户端优先补撤销，失联时标记与租约自行过期。再次打开使用新会话标识。

在 HikingServer 目录下运行隔离验收。配置使用 SQLite 内存库、进程内缓存和内存消息通道。

```sh
.venv/bin/python manage.py test map_chat.test_nearby map_chat.test_sharing --settings=hiking_server.test_settings
.venv/bin/python manage.py test map_chat --settings=hiking_server.test_settings
```

专项覆盖重叠范围、内孔、定位误差、中心回退、游标、双账号可见性、跨租约续期、无效样本拒绝、换地点、迟到请求、重复关闭、权限撤回和旧版固定时限。

## HK-24 图片直传与自动发送

- 直传路径不调用 complete。缺少尺寸的旧客户端仍可走原完成接口和异步图像转换。
- 发送请求先查已有回执，再在同一事务中校验权限并锁定本人当前房间的媒体。未上传返回 409 `OBJECT_NOT_UPLOADED`（旧协议为 `MEDIA_NOT_UPLOADED`），过期返回 410 `MEDIA_EXPIRED`，已绑定返回 409 `MEDIA_BOUND`，其他账号或房间返回 409 `MEDIA_UNAVAILABLE`。取消和发送共用媒体行锁。未绑定附件只能由本人释放。
- 新图片与消息原子绑定并发布。仅有权查看消息的用户可取图，签名最长有效 60 秒。
- 新客户端携带 `X-IM-Media-Protocol: 2`。服务端始终严格校验上传状态。灰度时配置 `IM_REQUIRE_MEDIA_V2=1`，旧客户端申请新图或提交新图返回 403 `IMAGE_UPDATE_REQUIRED`。已绑定的旧任务仍可完成确认和回执重放。需要回滚时设置 `IM_IMAGES=0` 关闭图片发送，保留文字及已发布图片的授权读取。
- 监控过期清理失败数和旧版转图积压。
- 在 HikingServer 目录执行 `.venv/bin/python manage.py test map_chat --settings=hiking_server.test_settings`。测试使用进程内缓存和模拟存储，覆盖双账号、直接上传、取消、过期、拒审、重放、旧版限制及清理重试。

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

- 迁移 `.venv/bin/python manage.py migrate` 后再切换 Web、ASGI、Worker、Beat 进程。每支队伍只有一个 Plan、一份 Participant 成员关系和一个群聊房间。TrailTeam 记录该队伍的日程、位置共享有效期和跟线状态。日历和地图使用同一个 plan_id。
- 既有总开关 `IM_ENABLED`、文字权限 `IM_TEXT_ENABLED` 与 `IM_TEAM_LIVE` 分别控制聊天、文字及位置。新增 `IM_TRAIL_TEAMS` 和 `IM_TRAIL_ROUTES` 默认 1，分别允许途中组队和推荐线路。关闭组队时保留离队、结束和撤销队伍码的能力。继续运行已有 im-maintain，回收过期队伍。时间到期后即使定时任务未执行，也会阻止新发言和位置查询。读图和上传仍依赖独立的图片开关。
- 契约见 [OpenAPI](openapi.json) 的 `trail-teams/`。GET 仅列出已参与的有效队伍。POST 空对象即可创建，默认私密、20 人、有效期 24 小时。可选地点、出发日期、时间、集合点、人数上限（2–1000 人）和公开线路版本。队长可用 edit 修改资料，字段省略保持原值，选填项传 null 清空。日期使用上海时区，选定日期后有效期至少覆盖当日，手动续期加 24 小时。未定日期及未来日期都能立即聊天和共享。请求写操作使用唯一 Idempotency-Key，重试复用原键。
- 公开招募需地点和日期。在 `trail-teams/join/` 使用公开队伍 plan_id 或六位 code，两者只能传一个。先 preview 再 apply，status 查看结果，withdraw 撤回。两种入口共用同一条申请和成员权限。队长刷新或撤销六位码时只作废凭该码提交的待审申请，关闭招募时仅撤销待审公开申请。详情接口可见成员、转让和线路状态，队长额外可见未过期的邀请与申请。操作目标使用房间公开作者 UUID 或申请 UUID。发布、撤销、采用只接受当前 route_revision，线路须为公开现行版本，完整线路和分段线路均需有可用轨迹且不属于演示数据。私有本地 GPX 不上传。
- 标记与聊天使用原 `teams/{plan_id}/`、`rooms/{room_id}/` 契约。新客户端无需传共享时长。成员变更后客户端先获取新 member_revision 再更新位置。退出重入必须领新租约。点位仅存在于短期缓存。iOS 切换频道不应转移共享授权。六位码、签名、位置点和用户正文均不应出现在业务日志中。
- 隔离测试使用 `.venv/bin/python manage.py test map_chat hiking_plans --settings=hiking_server.test_settings`。上线前单独复测 MySQL 并发最后名额、Redis 回收和真机后台续约。
- 每名队员使用本人的记录 UUID 作为 `activity_id`。进入队伍时发送 `resume_activity`，个人记录结束发送 `finish_activity`。上次活动迟到请求返回 409 ACTIVITY_CHANGED。单人结束会停止其共享，所有仍在队内的成员均明确结束后才关闭房间；退出和移除也会重新计算。无报告、锁屏、失联和暂停均不视为结束。统一队伍依赖 map_chat 0004。

### 地图公开队伍

- 执行 map_chat 0005 迁移。队长有有效队内共享位置时，向 `trail-teams/{plan_id}/` 发送 `{"action":"map_visibility","map_visible":true}`，传 false 随时关闭。默认关闭，独立于日历招募。位置只保留在共享缓存中，数据库只保存独立随机授权标识。停止共享、退出记录、结束队伍和转让队长会撤销授权。失联最迟 120 秒后从地图消失。重开共享须主动重新公开。
- 正式账号调用 `GET trail-teams/nearby/?lat=27.45&lon=114.14` 获取约 5 公里内最近的 100 支公开队伍。约 278 米网格中心用于排序、范围判定和展示。结果不包含已加入队伍及互相屏蔽的队长，客户端不应缓存过期标记。网关日志应屏蔽经纬度查询参数。
- 向 `trail-teams/join/` 发送 plan_id、via_map=true 和 action。预览、申请、查看和撤回分别用 preview、apply、status、withdraw。申请须队长批准，未公开时不能凭 ID 加入。三种渠道共用每人每队一条申请，先提交的有效申请保留其来源。地图授权撤销时单独清理地图申请，失效时禁止审批。

### 队伍和地点位置订阅

- 先发布服务端，再发布 iOS。以队伍或地点的 room_id 获取一次性票据，在独立 WebSocket 的 auth 帧中设置 positions_only 为 true，用相同 room_id 发送 ping。队伍位置订阅跟随记录会话，切换聊天不会切换队伍授权。关闭互动、停止共享、退出队伍和停止记录各自执行相应的撤回逻辑。
- 服务端逐个接收者校验会话、访问权限、共享窗口和屏蔽关系。team.positions 携带 positions，对应队内 GPS。avatar.positions 携带 avatars，只含地点网格的模糊中心。普通聊天连接继续使用旧版变更通知。
- 首次、重连或权限变化后 reset 为 true，清除旧列表。后续按 session_id 覆盖变化项，removed 列出移除的会话。more 为 true 表示尚有分帧，等最后一帧到达再刷新地图。每帧上限 64 KiB，连接中断后重新获取快照。订阅异常时由 HTTP 补偿。
- 有效点首次立即上报，此后至少间隔 60 秒。队内点 120 秒过期，地点点 90 秒过期，不续传旧坐标。超过 32 个活跃位置时合并 5 秒内的更新。队伍默认 20 人，允许 2–1000 人。
- 执行 `.venv/bin/python scripts/verify_map_chat.py` 核对契约和常规测试。设置 `HK_POSITION_FANOUT=1` 同时运行千连接测试。测试在 SQLite 和进程内通道执行，分别验证千点分帧、单点增量和千连接分发。生产容量需使用实际 Redis、数据库及网关另测。

### HK-27 本地模拟器联调

在 HikingServer 根目录执行以下命令。默认端口为 18947，若已占用可替换为其他非特权端口。

```sh
.venv/bin/python scripts/run_trail_local.py --port 18947
```

脚本固定监听 127.0.0.1，每次在系统临时目录下新建 `hiking-hk27-随机值/`。控制台仅打印文件路径。测试包从该目录的 `info` 读取 JSON，使用 `base_url`、`account`、`plan`、`room`、`place`、`destination`、`route` 分别作为 API 地址、当前账号、队伍计划、队内聊天房间、地点聊天房间、地点和线路版本 ID。使用同目录 `token` 的内容作为山行的 Bearer 凭据，`peer-token` 对应小溪（`peer_account`），五小时有效，每次重启重新读取。不要将 token 写入项目、截图或日志。

iPhone 18 Pro 模拟定位设为 27.450, 114.140。默认测试账号山行是云海小队的队员，小溪为队长，阿远为另一名队员。默认不公开，两个账号可直接在今天登记单人同行。添加 `--recruiting` 时队伍在武功山当天日历公开招募，此时请改用明天测试单人同行。两名模拟队友每 10 秒更新位置。另有地图公开的「金顶日出队」，队长林间的账号与队伍标识对应 `info.nearby_account` 和 `info.nearby_plan`，可用 `nearby-token` 审批。传入 `--leader` 则山行为队长，便于验收发线和审批。模拟地点武功山及环线坐标仅用于测试，不能用于实际导航。脚本强制使用全新临时 SQLite、内存缓存和测试数据，关闭发图、头像读取与真实网络外连。支持现场和队内文字、定位与跟线。按 Ctrl+C 关闭并自动清除临时数据库、凭据和会话。执行 `.venv/bin/python scripts/verify_map_chat.py` 核对 OpenAPI 副本与接口覆盖情况。
