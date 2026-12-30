# HikingServer 日志与排障

## 从一次请求定位问题

1. 复制响应头 `X-Request-ID`，在管理后台「系统日志」选择日期和「请求摘要」，按 request_id 查询。状态码为经过缓存和中间件后的最终响应状态。
2. 保留 request_id，切换到「应用日志」查看路线、记录、聊天、任务或异常。账号流程同时进入请求摘要和应用日志。通知、文件管理也分别有独立文件。
3. 异步任务在消息头中传递请求编号。任务执行阶段的 JSON 日志另有 task_id，便于区分同一请求发出的多个任务。无上游请求时，任务使用根任务编号或当前任务编号。Worker 收到消息但尚未执行的日志可能只有任务编号。
4. 选择「慢请求」查看超过或等于阈值的 HTTP 请求。橙色耗时标记表示慢，成功的慢请求不会被 HTTP 失败条件选中。流式请求计时到响应对象返回，不包含客户端下载耗时，字节数未知时不计作 0。
5. 切换模块或筛选条件会返回第一页。新到旧取文件末尾，旧到新取开头，最多解析 20 万行和 100 MiB。总数只代表当前窗口。按时间倒序读大文件时仍需统计前缀换行数，详情使用原文件行号。

## 徒步队伍共享与客户端补传

在「系统日志」的「应用日志」中选择 WARNING 级别，搜索 `im.team sharing_conflict`。`other_device` 表示两个已验证的安装不同，`unknown_device` 表示旧租约或当前登录缺少可核实的安装信息。两种情况都需要用户确认接管。

搜索 `im.client` 可查看 iOS 在前台联网并完成账号验证后补传的事件。`cloudWait` 表示等待网络或账号就绪，`localOnly` 表示本地拦截，`network` 表示传输错误，`conflict` 表示共享冲突，`service` 表示 HTTP 错误，`response` 表示响应解析失败。`occurred_at` 是客户端事件发生时的 Unix 秒数。按消息里的 `client_request` 在请求摘要中查询原始请求，日志自身的 `request_id` 属于补传请求。未到达服务端的原始请求没有对应摘要。

客户端按账号和服务地址分别保留最近 24 小时内最多 20 条待发事件，30 秒内合并同类同码的待发事件。接口 `POST /api/v1/hiking/map-chat/client-diagnostics/` 仅接受分类、错误码、时间及随机请求编号。每个账号每分钟最多提交 4 批，服务端按事件编号去重 24 小时。

## 输出位置

开发目录为 `HikingServer/logs/YYYY-MM-DD/`。容器内为 `/app/logs`，生产宿主机为 `/opt/hiking/shared/logs`。日期目录按上海时间切换，JSON 的 ts 是带 UTC 时区的事件时间。文件在首次写入时创建。

| 文件 | 主要内容 |
| --- | --- |
| access.log | HTTP 方法、路径、最终状态、耗时、响应字节数、账号流程 |
| access_api_io.log | 启用详细 IO 时的请求和响应记录 |
| app.log | Django、账号、徒步路线、计划、记录、地图聊天、推送及公共组件 |
| celery.log | Celery Worker 和 Beat 的运行事件 |
| notification_center.log | 通知中心、短信服务 |
| file_manager.log | 文件登记、下载与存储 |

访问摘要、业务事件和任务事件各有用途。统计 HTTP 请求量时仅计 `accounts.request`，不要把不同日志文件的行数相加。后台操作审计和登录审计仍由原有数据库模块管理。

## 配置

配置修改后重启对应进程。配置文件见 [.env.example](.env.example) 和 [生产模板](deployment/server/.deploy.env.example)。

| 配置 | 行为 |
| --- | --- |
| LOG_LEVEL | 默认 INFO |
| LOG_FORMAT | 本地默认 console，生产模板 json |
| LOG_ROOT | 输出根目录 |
| LOG_HOST_PATH_HINT | 管理后台展示的宿主机目录 |
| LOG_SLOW_REQUEST_MS | 默认 1000 毫秒，0 关闭。慢请求至少使用 WARNING，服务端错误仍为 ERROR |
| LOG_HEALTH_REQUESTS | 默认 false，跳过正常且未超时的 /health/ 200 响应。失败与慢响应仍记录 |
| LOG_API_IO_ENABLED | 代码默认 true，新的生产模板为 false。关闭时跳过 HTTP 详情的读取和解析，仍保留访问摘要 |
| LOG_API_IO_MAX_BODY_LEN | 控制 IO 消息文本的截取长度，默认不限。独立的 JSON 扩展字段不受此限制 |
| LOG_RETENTION_DAYS | 生产清理脚本默认保留含当天在内的 30 个自然日，优先使用进程环境，其次读取 shared/.deploy.env，兼容文件中的 LOG_BACKUP_COUNT |

## 运维

服务器执行 `/opt/hiking/current/deployment/server/bin/cleanup_logs.sh --dry-run` 预览。去掉参数才执行删除。脚本只处理合法日期目录内上表的六种日志，跳过符号链接和其他文件。宿主机需有 Python 3.9+ 和时区数据。定时运行见[部署说明](docs/deployment.md)。

清理任务独立于各应用进程。未安装定时任务时不会自动过期。Docker 标准输出、Nginx 日志、本地进程 stdout 和 stderr 使用各自的轮转策略。单日日志没有硬性容量上限，需监测磁盘余量。

## 本地调度日志

开发配置在分发给终端和文件之前，对 celery.beat 重复的 INFO 级 Scheduler 派发消息按完整消息限频。默认每 60 秒保留每种消息的第一条，LOG_BEAT_DISPATCH_INTERVAL=0 可关闭。进程重启后生效。告警、异常、任务结果和生产配置保持原行为。限频不会改变实际调度次数。排查高频任务时请核对调度周期，不要从采样行数推断任务次数。

本地只读检查用 du -sh logs/*。现有历史日志不自动删除，生产目录继续使用现有按日保留策略。
