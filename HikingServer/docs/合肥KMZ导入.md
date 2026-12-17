# 合肥开发库 KMZ 导入

在 Hiking/HikingServer 目录使用既有 .env 和 .venv。仅支持本机 hiking_local、开发 OSS 和首批合肥 8 份文件。命令不启动手机采集，不写客户端。无需后台审核，发布后对有权访问开发服务的客户端可见。

```bash
# 只读解析，输出标题、分段数、标注数、图片数、已匹配图片数
.venv/bin/python manage.py import_hiking_kmz
# 上传并核对私有原件
.venv/bin/python manage.py import_hiking_kmz --archive
# 导入、发布、回读核验。中断可用同一命令重跑
.venv/bin/python manage.py import_hiking_kmz --publish --verify
# 只读核对已发布目录和 OSS 文件
.venv/bin/python manage.py import_hiking_kmz --verify
```

源目录为两步路导出/徒步线路导出/GDP前30城/19 合肥。保持源文件不变。文件 SHA-256 决定 Route.seed_key、线路和版本 UUID。不同内容产生新线路。不得同时启动多个写入任务。已导入版本跳过，单条 SQL 事务失败会回滚，已上传的私有对象保留以供重试。

系统账号 hiking_explorer 禁止登录。原件在 hiking/dev/imports/2bulu/CN-AH-HF/{sha256}/source.kmz。线路资源复用版本包和媒体目录，图片按标注关联，重新编码为 JPEG，不复制原图 EXIF。时间戳和原始说明留在原件中。--verify 回读每条清单、轨迹和标注文件，核对 SHA-256、标注与图片引用，不重复下载全部图片。

开发数据说明：地点使用线路缓冲区近似覆盖，非官方边界。坐标沿用 KML，未进行实地偏移校准。难度按里程粗分，首尾 250 米内标环线，其余标点到点。未填写估计耗时和累计爬升。开发账号仅用于归属。正式上线前另行核实图片与线路的使用范围、敏感信息、坐标和实际通行状况。
