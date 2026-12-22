# HikingServer

徒步应用的 Django 服务端。HTTP 由 Gunicorn 处理，地图聊天使用 Uvicorn 和 Django Channels。Celery 负责推送、通知和定时任务，管理后台使用 Vue。生产部署见 [单机部署与回滚](docs/deployment.md)。

## 目录和兼容性

| 目录 | 内容 |
| --- | --- |
| `apps/` | 用户、路线、计划、记录、地图聊天、文件、通知、推送及后台共 11 个应用 |
| `hiking_server/settings/` | 公共配置、开发、生产、测试、日志及消息队列 |
| `common/` | 中间件、权限、日志、异常与公共 API 能力 |
| `backoffice-web/` | 管理前端 |
| `requirements/` | 公共、开发和生产 Python 依赖。根目录 requirements.txt 保留开发安装入口 |
| `deployment/server/` | 生产 Compose、Nginx、镜像和服务器运维脚本 |
| `scripts/` | 本地启停、deploy 发布、maintenance 维护、verify 检查和历史专项验证脚本 |
| `docs/` | 运维文档、业务说明和历史发布记录 |

业务源码位于 `apps/<模块>/`。PyCharm 将 `apps/` 标为源码根目录，Django 和 Celery 在加载 `hiking_server` 时注册同一路径。始终按原包名导入，例如 `from hiking_routes.models import Route`。避免使用 `apps.hiking_routes` 导致同一模型重复加载。新增应用直接放入 `apps/` 并登记到 INSTALLED_APPS，无需根目录链接。独立脚本先初始化 Django 再导入业务模块。

## 本地开发

使用 Python 3.12、MySQL 8、Redis、Node.js 和 pnpm。按 [.env.example](.env.example) 配置本地 .env，使用独立开发库和账号。首次安装后确认数据库目标再执行迁移。

```bash
python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
(cd backoffice-web && pnpm install --frozen-lockfile)
.venv/bin/python manage.py migrate
./scripts/start.sh --check
./scripts/start.sh
```

默认 API 为 http://127.0.0.1:18286/ ，后台为 http://localhost:6018/ 。[本地启停说明](scripts/后台管理/README.md)列出了单独启动和停止选项。默认 `hiking_server.settings` 加载开发配置，旧的 `hiking_server.test_settings` 继续支持。

## 验证

```bash
.venv/bin/python manage.py test --settings=hiking_server.settings.testing
.venv/bin/python -m unittest discover -s scripts/tests
.venv/bin/python scripts/verify/production.py
.venv/bin/python scripts/verify_hk30_mysql.py
```

第一项使用 SQLite 内存库，不执行 MySQL 专用迁移。第二项包含 Compose 解析和发布包检查。第三项使用临时密钥检查生产配置。最后一项需要本机 mysqld 8 和非 root 用户，单独创建临时实例与 Unix 套接字，执行空库迁移和推送并发测试。

日志路由、慢请求筛选、异步任务追踪和保留周期见[日志与排障](LOGGING.md)。
