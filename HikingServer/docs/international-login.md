# 在路上 · 国际登录

## 发布配置

[Google Auth Platform](https://console.cloud.google.com/auth/audience?project=ontrail-hiking) 的项目为 ontrail-hiking，外部受众，正式版。品牌为「在路上 OnTrail」。[首页](https://dreamwhale.top/)、[隐私政策](https://dreamwhale.top/legal/privacy/)和[服务条款](https://dreamwhale.top/legal/terms/)共用已配置的 dreamwhale.top。正式版状态与品牌验证是两个不同的状态。

iOS Bundle ID 为 cn.zhaodk.DreamHua。更换凭据时，同时调整 Info.plist 中 GoogleIOSClientID、反序 URL Scheme，以及 Django 的 GOOGLE_IOS_CLIENT_ID。使用原生公开客户端，无需在 App 或后端保存 Google client secret。不要复用 Aera 的 OAuth ID。

## 登录与会话

* iOS 根据系统地区选择入口。CN 显示手机号，其余显示邮箱。Google 另按 GoogleLogin.swift 中的 googleMarkets 开放，未知地区和配置缺失时隐藏。地区取自设备设置，无法反映实时网络可达性。Apple 和游客入口保留。
* Google 使用系统浏览器请求 openid，校验回调地址和 state，向 POST /api/v1/auth/google/login/ 提交授权码、PKCE verifier、nonce 及设备上下文。服务端兑换并校验 ID Token，使用身份范围、Google 和 sub 识别账号，避免按同名邮箱合并。重复登录应回到同一账号。授权取消后不切换会话。
* 邮箱通过 POST /api/v1/otp/email/request/ 申请验证码，scene 为 login。保存 otp_id，用相同的 email、bundle_id、device_id 和验证码访问 POST /api/v1/otp/email/verify/。默认 5 分钟有效，同一邮箱冷却 30 秒，连续错误 5 次锁定。拒绝跨设备、非登录场景和已用验证码。
* 两种方式均沿用现有游客升级、登录审计、访问限制、令牌保存及账号快照流程。客户端的登录入口限制不等同于按来源 IP 拒绝 API 请求。

## 部署与验收

1. 开发环境可在 HikingServer/.env 指定 HIKING_SMTP_ENV_FILE，仅读取邮件字段。生产将 deployment/server/.deploy.env.example 中的邮件参数注入私有 shared/.deploy.env。阿里企业邮箱使用 smtp.qiye.aliyun.com，465 端口，SSL 开启、STARTTLS 关闭。发件地址使用获授权的邮箱，密码仅存于受保护的配置。
2. 先运行 python manage.py migrate accounts，确认 accounts.0023_emailotp_scene 已应用。旧的无场景邮箱验证码需要重新申请。更新 API 和 Celery 工作进程，确认 relay_notification_outbox_task 正常调度，celery_worker 消费 notification.security.high。API 返回 otp_id 仅代表请求已受理，SMTP accepted 表示邮件服务器已接收。
3. 在测试环境执行 python manage.py test accounts notification_center --settings=hiking_server.test_settings --noinput。iOS 执行 LocalizationUITests 的 testInternationalLogin、testPhoneLoginInputWithoutSendingSMS 及 SupportAuthSessionPersistenceTests 的 testInternationalLoginPersistsSession。使用支持钥匙串的签名构建。
4. 上线前使用真实海外账号检查 Google 取消、首次授权、退出重登，邮箱收件、重发、过期和重复提交，重启后恢复同一账号，再验证大陆手机号登录。不要记录验证码、授权码或令牌。
