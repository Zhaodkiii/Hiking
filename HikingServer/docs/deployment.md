# HikingServer 单机部署与回滚

生产模板面向 Linux、Docker Engine 和支持 `up --wait` 的 Docker Compose v2。使用宿主机网络，MySQL 8 和 Redis 由宿主机或独立服务提供。Compose 内有 8 个服务。宿主机 Nginx 负责 HTTPS 和 WSS，证书由宿主机维护。

| 请求 | 宿主机回环地址 | 服务 |
| --- | --- | --- |
| /api/、/health/ | 127.0.0.1:13026 | web，Gunicorn |
| /ws/v1/hiking/map-chat/ | 127.0.0.1:13027 | im_asgi，Uvicorn |
| / | 127.0.0.1:13018 | frontend，Vue 静态文件 |
| 异步任务 | 无公网入口 | celery_worker、push_worker、chat_worker、bulk_worker |
| 定时调度 | 无公网入口 | celery_beat，单实例 |

## 首次准备

1. 核实目标机器、域名、端口占用、证书和备份位置。仓库沿用原有发布白名单，只允许 39.106.39.110，禁止 139.196.215.51。白名单不代表已经选定生产机。其他服务器需要先更新并测试本地和远端的目标校验。新项目使用 /opt/hiking 和独立 Compose 项目名 hiking。
2. 在目标机准备独立 MySQL 8 库和非 root 账号，仅授权业务库内的迁移、读写和备份权限。配置独立 Redis，模板使用逻辑库 8、9、10。防火墙仅开放 HTTP、HTTPS 及受限 SSH。MySQL 和 Redis 仅供内网或本机访问。
3. 在服务器创建 /opt/hiking/shared，放入 [生产模板](../deployment/server/.deploy.env.example) 的副本，命名为 .deploy.env，权限设为 0600。Compose 按环境文件语法读取，包含特殊字符时使用单引号。开发 .env 不参与发布。
4. 填写真实主机名，保留 127.0.0.1 用于探活。配置独立数据库、Redis 地址、OSS 生产桶、地域及 STS 角色和凭证。核对客户端的 Bundle ID、Apple 登录、短信和邮件配置。按需启用 IM 图片、实时位置等功能。外部推送默认关闭，启用前把正式 APNs 私钥放在 shared/credentials/apns/AuthKey.p8 并填写对应标识。
5. 新环境在可信终端生成一次 Django 密钥和两个独立的 Fernet 密钥，按输出顺序对应 DJANGO_SECRET_KEY、IM_PIN_KEY、PUSH_ENDPOINT_KEY。妥善备份。已存在的数据必须沿用原密钥及身份配置，切换前核对账号范围和加密数据读取。不要把真实密钥提交到仓库。

```bash
.venv/bin/python -c 'import secrets; from cryptography.fernet import Fernet; print(secrets.token_hex(48)); print(Fernet.generate_key().decode()); print(Fernet.generate_key().decode())'
```

## 发布

在开发机项目目录执行。REMOTE_HOST 需要显式提供，核实后再执行实际发布。目标检查和实际发布共用下方入口。发布包来自当前工作目录，包含未提交的业务代码，发布前检查工作区。

```bash
export REMOTE_HOST='root@已核实的服务器IP'
bash scripts/deploy/release.sh --check-target
.venv/bin/python scripts/verify/production.py
bash scripts/deploy/release.sh
```

脚本本地构建后台，按目录和文件类型打包应用，校验 SHA-256 后解压到 /opt/hiking/releases/版本号。服务器持有发布锁，构建版本镜像，检查生产配置、数据库、推送、Redis 和迁移，备份数据，再执行迁移、聊天表检查和静态文件收集。MySQL 可能提示两个长度为 300 的上传键的唯一索引警告 mysql.W003，已在 MySQL 8.1 空库验证，使用不同数据库版本时需复验。

Compose 更新完成并通过启动检查后切换 current 链接。单机更新可能短暂中断。若中途失败，current 仍可能指向旧版，但数据库和部分容器可能已经更新。先查实际容器、日志与迁移记录，再决定修复或回滚。发布不会清空数据库，不会覆盖宿主机 Nginx、证书和环境文件。

## 接入域名和验收

在服务器安装 [WebSocket 片段](../deployment/server/nginx-host/map-chat.locations.inc) 到 /etc/nginx/snippets/hiking-map-chat.inc。将 [站点模板](../deployment/server/nginx-host/hiking.conf) 中的 hiking.example.com 和证书路径替换为实际值，安装到宿主机启用的站点目录。证书须事先签发。检查通过后重载并验证公网域名。

```bash
nginx -t && systemctl reload nginx
cd /opt/hiking/current/deployment/server/bin
./status_snapshot.sh
./domain_healthcheck.sh 已配置的域名
```

域名检查验证 API、后台首页和 WebSocket 101 握手，要求 IM_ENABLED=true。上线验收还需用测试账号验证登录、OSS 上传下载、地图聊天与推送。健康探测不能代替端到端测试。

## 运维和回滚

- 从 /opt/hiking/current/deployment/server/bin 运行 start.sh、stop.sh、restart.sh 和 status_snapshot.sh。生产后台禁止直接操作宿主机 Redis 和本地 Worker，避免重复调度。
- backup.sh 按当前版本环境执行一次数据库逻辑备份，写入 shared/backups。每次发布迁移前也会备份。另行配置异地加密备份、留存策略和定期恢复演练。日志按天存放在 shared/logs。媒体和 OSS 对象需单独保护。
- rollback.sh 接收历史版本目录名。要求本地仍保留该版本镜像、前端产物和迁移清单。脚本会比对数据库实际迁移记录，出现差异即停止。回滚只切换应用，不撤销数据写入。迁移清单相同也需确认业务数据格式兼容。
- 监控建议覆盖域名检查、容器健康、Beat 调度、各队列积压、磁盘余量和最近一次备份时间。Docker 重启策略处理进程退出，单纯 unhealthy 需要告警和排查。

以下是服务器 crontab 示例，安装前确认执行账号及日志目录。仓库不会自动修改系统计划任务。

```cron
15 3 * * * /opt/hiking/current/deployment/server/bin/backup.sh >> /opt/hiking/shared/logs/backup.log 2>&1
45 3 * * * /opt/hiking/current/deployment/server/bin/cleanup_logs.sh >> /opt/hiking/shared/logs/cleanup.log 2>&1
```
