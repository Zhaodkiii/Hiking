# Hiking 即时通讯技术实施设计

**开发排期**　[18I 八阶段开发计划](../18I-即时通讯分阶段开发计划.md) · [68 个接口开发清单](../技术设计/18I-接口排期.csv) · [92 项验收记录](../技术设计/18I-验收记录.csv)

[05 视频架构复盘与徒步场景补强](05-视频架构复盘与徒步场景补强.md) · [头像刷新容量估算](契约/traffic_estimate.py)

v1.0 · 2026-12-13 · [产品与交互目录](../README.md)

本文把 18B 和 18G 的产品约束映射到 App、服务、存储和接口。新增表、操作与协议是评审基线，未上线。已有 iOS 消息 Tab、登录和行程通知继续使用。聊天业务未接入，本文中的测试仅验证契约和局部存储约束。

## 先从一条消息看整体

~~~mermaid
sequenceDiagram
    participant A as 发送者 iOS
    participant L as 设备 SQLite
    participant H as Django HTTP
    participant D as MySQL
    participant O as 私有 OSS
    participant W as Worker 与网关
    participant B as 接收者 iOS
    A->>L: 保存冻结命令和本地气泡 C
    opt 带图
        A->>H: 申请媒体 F
        H-->>A: 附件 U 与限时 PUT
    end
    A->>H: POST messages 原键 C
    H->>D: 权限、幂等、消息 M 和预占
    alt 需要上传或审核
        H-->>A: 202 pending
        A->>O: 有图时直传文件
        A->>H: 有图时确认 U
        W->>O: 校验、转码、写私有展示图
        W->>D: 复核权限并提交消息、序号与事件
    else 可立即发布
        H->>D: 同事务分配序号并写事件
        H-->>A: 201 published
    end
    D-->>W: 扫描已提交事件
    W-->>B: WSS 推送当前可见版本
    W-->>A: 本人回执变化
    A->>L: 按 C 和 M 合并同一气泡
    B->>H: 断线按事件水位追补，按需签发缩略图
    B->>O: 直接读取处理后图片
~~~

## 技术分册

| 要解决的问题 | 直接阅读 | 产物 |
|---|---|---|
| App 从哪里注入、谁持有长连接、断网草稿和本地消息如何恢复 | [01 iOS 应用架构与本地状态](01-iOS应用架构与本地状态.md) | [10 张 SQLite 表与约束](契约/ios.sqlite.sql) |
| Django 新增哪些模块、如何绑地点和队伍、如何锁行与防重复 | [02 Django 服务与数据模型](02-Django服务与数据模型.md) | [27 张 MySQL 表和索引](契约/server.mysql.sql) |
| iOS 如何发消息、长连接如何订阅、补拉、重连及处理错误 | [03 通信协议与联调](03-通信协议与联调.md) | [WS JSON Schema](契约/ws.schema.json) · [9 帧示例](契约/ws-examples.json) |
| 文件直传、异步审核、部署拓扑、定时任务、灰度回滚 | [04 图片链路部署与验收](04-图片链路部署与验收.md) | 8 个交付工作包与联调检查项 |
| 每个新增接口具体传什么、返回什么 | [接口清单](接口清单.md) · [HTTP 模型字段字典](HTTP模型.md) | [OpenAPI 3.1](契约/openapi.json) · [20 组 HTTP 样例](契约/http-examples.json) |

## 既有规则的收敛

- 以 18 主文档、18A、18D、18E、18H 为用户可见行为依据。18B、18G 提供业务背景。HTTP 字段、路径、类型、必填性及版本以本目录 OpenAPI 为准，WS 以 JSON Schema 为准，跨字段、权限、时效按 02、03 执行。示例所用测试链接、令牌、用户与地点均为虚构。
- 一条前台 WSS 先订本人，再订当前房，写消息只走 HTTP。收件人可见事件包是 room.event，message.published 等为内层 kind。Redis 频道可丢失，数据库持久事件负责修复。未开放的贴纸表态、推送和地图能力通过 capabilities 管理。
- 账号沿用现有单活跃设备校验。双端并发用同一合法会话发两个并行请求验证，另测登录接管。方案没有改变账号系统。陌生人当前仍按双方各 3 条，内容滚动 30 天均为待评审值。
- 每条地点消息有现场身份快照和位置状态。公开头像、匿名分布、队伍精确位置各自申请和过期。只有主动发送的队伍位置卡是历史消息。位置服务失败不改变个人轨迹。
- 27 张服务表是独立空库可运行的设计 SQL。工程必须按实际外键和删除策略生成 Django 迁移，不能直接用于线上库。客户端和服务端不能共用数据库文件。

## 验证与复现

在本目录使用独立 Python 环境运行。校验脚本仅打开本地文件和 SQLite 内存库，不调用生产接口。

~~~sh
python3 -m venv /tmp/hiking-im-validation
/tmp/hiking-im-validation/bin/python -m pip install jsonschema==4.26.0 openapi-spec-validator==0.9.0
/tmp/hiking-im-validation/bin/python 契约/verify.py
~~~

[校验脚本](契约/verify.py) 检查 OpenAPI、操作 ID、请求路径参数、Body、响应、WS 帧、6 个非法消息体及 SQLite 唯一键和回滚。它不会验证真实鉴权、实际网络或已部署服务。

MySQL 8.1 已在无网络的临时实例执行建表，共 27 张表。复验时只使用独立空库，导入 server.mysql.sql，插入一个 pair 和一条 used=2、reserved=0 的额度记录。两个独立连接并行执行 02 第 4.3 节的同一方向条件 UPDATE 并提交。实测影响行数分别为 1 与 0，终值 2 与 1。此项仅验证 SQL 并发门槛，完整 Django 事务、预占释放、审核以及账号权限需按 04 联调。

## 评审后第一条开发路径

先完成 IM-01 的模型、路由、SQLite 与 DTO，再完成地点群只读和两账号文字闭环。若没有可验证的发布、撤回、重复发送、补拉和退订，先不接图片与实时位置。之后依照 04 的 IM-04 至 IM-08 分别开放媒体、关系、队伍和地图。
