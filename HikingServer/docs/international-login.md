# 在路上 · 国际登录

## 发布配置

[Google Auth Platform](https://console.cloud.google.com/auth/audience?project=ontrail-hiking) 的项目为 ontrail-hiking，外部受众，正式版。品牌为「在路上 OnTrail」。[首页](https://dreamwhale.top/)、[隐私政策](https://dreamwhale.top/legal/privacy/)和[服务条款](https://dreamwhale.top/legal/terms/)共用已配置的 dreamwhale.top。正式版状态与品牌验证是两个不同的状态。

iOS Bundle ID 为 cn.zhaodk.DreamHua。更换凭据时，同时调整 Info.plist 中 GoogleIOSClientID、反序 URL Scheme，以及 Django 的 GOOGLE_IOS_CLIENT_ID。使用原生公开客户端，无需在 App 或后端保存 Google client secret。不要复用 Aera 的 OAuth ID。

## 登录与会话

* iOS 根据系统地区选择入口。CN 显示手机号，其余显示邮箱。Google 另按 GoogleLogin.swift 中的 googleMarkets 开放，未知地区和配置缺失时隐藏。地区取自设备设置，无法反映实时网络可达性。Apple 和游客入口保留。
* iOS 使用 GoogleSignIn 9.2.0 完成授权、回调及令牌获取。登录开始前不调用业务 API。客户端生成 32 字节随机值并按 Base64 编码为 code_verifier，用 Base64(SHA256(bundle_id:device_id:code_verifier)) 作为 nonce。授权取消后不切换会话。
* 授权完成后只向 POST /api/v1/auth/google/login/ 提交一次 id_token、code_verifier、bundle_id、device_id 和可选 device_secret。服务端离线核验 Google 签名、签发方、应用受众、有效期、签发时间及 nonce。只接受最近 5 分钟内签发的令牌，使用共享 Redis 原子去重，Redis 失联时拒绝登录。只按已验证的 Google sub 和身份范围登记用户，不通过邮箱自动合并。客户端不上传 Google 公钥、密码或访问令牌。
* 邮箱通过 POST /api/v1/otp/email/request/ 申请验证码，scene 为 login。保存 otp_id，用相同的 email、bundle_id、device_id 和验证码访问 POST /api/v1/otp/email/verify/。默认 5 分钟有效，同一邮箱冷却 30 秒，连续错误 5 次锁定。拒绝跨设备、非登录场景和已用验证码。
* 两种方式均沿用现有游客升级、登录审计、访问限制、令牌保存及账号快照流程。客户端的登录入口限制不等同于按来源 IP 拒绝 API 请求。

## 手动更新 Google 公钥

在能访问 Google 的可信开发机上进入 HikingServer。公钥只用于身份验签，来自 [Google 官方 JWKS](https://www.googleapis.com/oauth2/v3/certs)。客户端提交的密钥不可信。没有配置定时任务。

| 目的 | 命令 |
| --- | --- |
| 获取并替换本地开发公钥 | `.venv/bin/python scripts/sync_google_keys.py` |
| 获取并一次性同步至北京 | `REMOTE_HOST=root@39.106.39.110 scripts/deploy/sync_google_keys.sh` |

同步只使用已验证主机密钥的 SSH，目标目录为 /opt/hiking/shared/credentials/google，Docker 以只读方式挂载。首次部署需更新 Compose 并重建服务容器。以后更新文件无需重启。下载失败不会覆盖已有文件。确认 API 所在环境的 Redis 可用，并保持服务器时间准确。

同步命令输出 UTC 刷新期限，由官网 Cache-Control、Date 和 Age 决定。请在此前更新。如果 Google 提前启用新 kid，也需重新获取。缺少密钥、文件过期、异常或未知 kid 时服务端返回 50371，提示改用邮箱。已有业务会话不依赖此文件。仅手动更新无法保证 Google 登录持续可用。

旧客户端提交授权码与新协议不兼容。上线时同步安排客户端更新，保留 Apple、邮箱和手机入口。[Google 官方验签说明](https://developers.google.com/identity/sign-in/ios/backend-auth)

## 部署与验收

1. 开发环境可在 HikingServer/.env 指定 HIKING_SMTP_ENV_FILE，仅读取邮件字段。生产将 deployment/server/.deploy.env.example 中的邮件参数注入私有 shared/.deploy.env。阿里企业邮箱使用 smtp.qiye.aliyun.com，465 端口，SSL 开启、STARTTLS 关闭。发件地址使用获授权的邮箱，密码仅存于受保护的配置。
2. 先运行 python manage.py migrate accounts，确认 accounts.0023_emailotp_scene 已应用。旧的无场景邮箱验证码需要重新申请。更新 API 和 Celery 工作进程，确认 relay_notification_outbox_task 正常调度，celery_worker 消费 notification.security.high。API 返回 otp_id 仅代表请求已受理，SMTP accepted 表示邮件服务器已接收。
3. 在测试环境执行 python manage.py test accounts notification_center --settings=hiking_server.test_settings --noinput。iOS 执行 LocalizationUITests 的 testInternationalLogin、testPhoneLoginInputWithoutSendingSMS 及 SupportAuthSessionPersistenceTests 的 testInternationalLoginPersistsSession。使用支持钥匙串的签名构建。
4. 上线前使用真实海外账号检查 Google 取消、首次授权、退出重登，邮箱收件、重发、过期和重复提交，重启后恢复同一账号，再验证大陆手机号登录。不要记录验证码、授权码或令牌。
