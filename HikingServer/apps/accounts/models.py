import uuid

from django.conf import settings
from django.contrib.auth.models import User
from django.db import models


class AccountProfile(models.Model):
    """
    Business fields that don't belong to Django's default User.
    Login identifiers such as phone numbers live in SocialIdentity.
    """

    user = models.OneToOneField(User, on_delete=models.CASCADE, related_name="profile")
    updated_at = models.DateTimeField(auto_now=True)
    created_at = models.DateTimeField(auto_now_add=True)

    def __str__(self):
        return f"profile:{self.user_id}"


class TrustedDevice(models.Model):
    """
    可信设备（安装实例 + 用户维度）。

    - 匿名：`(bundle_id, device_id, user=NULL)` 唯一，仅用于从未登录的安装（ACCOUNTS-000003）。
    - 已绑定用户：`(bundle_id, device_id, user)` 唯一；登录可将匿名行升级为当前用户行。
    - 退出后保留用户行并 `is_revoked=true`；未登录登记更新 revoked 行或匿名行，不凭 body 创建任意用户行。
    """

    user = models.ForeignKey(User, null=True, blank=True, related_name="trusted_devices", on_delete=models.SET_NULL, db_comment="关联 Django User；NULL=匿名冷启动画像，非 NULL=该用户设备行（与匿名行并存，不改绑匿名行）")
    bundle_id = models.CharField(max_length=255, db_index=True, default="", db_comment="应用维度分组键；用户设备行与 device_id、user 共同唯一")
    device_id = models.CharField(max_length=255, db_index=True, db_comment="客户端安装级稳定设备标识（如 Keychain UUID）；允许同一安装保留多个用户历史行")
    app_version = models.CharField(max_length=50, blank=True, default="", db_comment="面向用户的应用版本号（如 Marketing 版本）")
    build_version = models.CharField(max_length=50, blank=True, default="", db_comment="构建号（CFBundleVersion 等）")
    bundle_identifier = models.CharField(max_length=255, blank=True, default="", db_comment="包标识符（如 com.example.app），与 bundle_id 区分时可并存")
    platform = models.CharField(max_length=20, blank=True, default="", db_comment="平台标识（如 ios、android）")
    system_version = models.CharField(max_length=50, blank=True, default="", db_comment="操作系统版本字符串")
    device_model = models.CharField(max_length=100, blank=True, default="", db_comment="设备硬件型号代码（如 iPhone15,2）")
    device_model_name = models.CharField(max_length=100, blank=True, default="", db_comment="设备市场友好名称（若客户端可解析）")
    device_name = models.CharField(max_length=255, blank=True, default="", db_comment="用户在系统中设置的设备名称（可能含隐私，注意展示策略）")
    screen_size = models.CharField(max_length=50, blank=True, default="", db_comment="逻辑分辨率描述（如 393x852）")
    screen_scale = models.FloatField(null=True, blank=True, db_comment="屏幕 scale（@2x/@3x 等）")
    time_zone = models.CharField(max_length=50, blank=True, default="", db_comment="当前系统时区标识符")
    language_code = models.CharField(max_length=10, blank=True, default="", db_comment="首选语言代码（BCP 47 或短码）")
    region_code = models.CharField(max_length=10, blank=True, default="", db_comment="区域代码（如 CN、US）")
    country_code = models.CharField(max_length=10, blank=True, default="", db_index=True, db_comment="客户端 SparkSystemInfo.mostLikelyCountryCode 推断的最可能国家/地区标识，可空")
    is_simulator = models.BooleanField(default=False, db_comment="是否在模拟器环境运行")
    verified = models.BooleanField(default=False, db_comment="是否通过额外设备证明（预留，默认未验证）")
    first_seen = models.DateTimeField(auto_now_add=True, db_comment="首次登记时间")
    last_seen = models.DateTimeField(auto_now=True, db_comment="最近一次上报或刷新时间")
    request_id = models.CharField(max_length=64, blank=True, default="", db_comment="关联网关或链路 request id，便于日志串联")
    is_revoked = models.BooleanField(default=False, db_index=True, db_comment="是否已吊销（禁止推送或拒绝敏感操作等策略可读取）")

    class Meta:
        db_table_comment = "客户端上报的可信安装实例：匿名 bundle+device 唯一；已登录用户 bundle+device+user 唯一。"
        verbose_name = "可信设备"
        verbose_name_plural = "可信设备"
        constraints = [
            models.UniqueConstraint(
                fields=["bundle_id", "device_id", "user"],
                name="uniq_bundle_device_user_bound",
            ),
        ]


class InstallationSlot(models.Model):
    """Serialize competing first logins even when no session row exists yet."""
    bundle_id = models.CharField(max_length=255)
    device_id = models.CharField(max_length=255)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["bundle_id", "device_id"], name="account_installation_slot")]


class AccountDeviceSession(models.Model):
    """
    用户当前有效登录设备会话（与 TrustedDevice 安装画像解耦）。

  同一安装同时只允许一个有效身份。不同安装可以独立登录、刷新、登出。
    """

    class Status(models.TextChoices):
        ACTIVE = "active", "有效"
        REVOKED = "revoked", "已失效"
        LOGGED_OUT = "logged_out", "已退出"

    user = models.ForeignKey(User, related_name="device_sessions", on_delete=models.CASCADE, db_comment="所属用户")
    trusted_device = models.ForeignKey(
        TrustedDevice,
        related_name="account_sessions",
        on_delete=models.CASCADE,
        db_comment="绑定的可信设备安装实例",
    )
    bundle_id = models.CharField(max_length=255, db_index=True, default="", db_comment="登录时 bundle_id 快照")
    device_id = models.CharField(max_length=255, db_index=True, default="", db_comment="登录时 device_id 快照")
    session_version = models.PositiveIntegerField(default=1, db_index=True, db_comment="会话版本号，写入 JWT claim")
    refresh_jti = models.CharField(max_length=255, blank=True, default="", db_index=True, db_comment="当前 refresh token jti")
    status = models.CharField(
        max_length=32,
        choices=Status.choices,
        default=Status.ACTIVE,
        db_index=True,
        db_comment="会话状态",
    )
    revoked_reason = models.CharField(max_length=64, blank=True, default="", db_comment="失效原因（如 replaced_by_new_device）")
    replaced_by = models.ForeignKey(
        "self",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="replaced_sessions",
        db_comment="被哪条新会话替换",
    )
    last_refreshed_at = models.DateTimeField(null=True, blank=True, db_comment="最近一次 refresh 成功时间")
    created_at = models.DateTimeField(auto_now_add=True, db_index=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table_comment = "账号设备登录会话：单安装单 ACTIVE，供 token 校验与 APNs 投递。"
        verbose_name = "设备登录会话"
        verbose_name_plural = "设备登录会话"
        constraints = []


class AccountWebSession(models.Model):
    """
    Chat Web 独立登录会话（CHAT-WEB-019）。

    与 AccountDeviceSession 生命周期完全隔离：Web 登录/刷新/退出只影响本表，
    移动端登录不影响本表，反之亦然。不保存原始 refresh token，只存 JTI 哈希；
    不把浏览器随机 UUID 写入 TrustedDevice。
    """

    class Status(models.TextChoices):
        ACTIVE = "active", "有效"
        REVOKED = "revoked", "已失效"
        LOGGED_OUT = "logged_out", "已退出"
        EXPIRED = "expired", "已过期"

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False, db_comment="Web 会话 ID，写入 JWT web_session_id claim")
    user = models.ForeignKey(User, related_name="web_sessions", on_delete=models.CASCADE, db_comment="所属用户；与移动设备会话共享同一 User 的对话数据")
    status = models.CharField(
        max_length=32,
        choices=Status.choices,
        default=Status.ACTIVE,
        db_index=True,
        db_comment="会话状态",
    )
    session_version = models.PositiveIntegerField(default=1, db_index=True, db_comment="会话版本号，写入 JWT web_session_version claim；rotation 时递增")
    refresh_jti_hash = models.CharField(max_length=128, blank=True, default="", db_index=True, db_comment="当前 refresh token jti 的哈希（不存原始 token）")
    user_agent_hash = models.CharField(max_length=128, blank=True, default="", db_comment="登录时 User-Agent 哈希，用于异常环境审计")
    ip_prefix_hash = models.CharField(max_length=128, blank=True, default="", db_comment="登录时 IP 前缀哈希（可选，脱敏存储）")
    created_at = models.DateTimeField(auto_now_add=True, db_index=True)
    last_refreshed_at = models.DateTimeField(null=True, blank=True, db_comment="最近一次 refresh 成功时间")
    expires_at = models.DateTimeField(db_index=True, db_comment="会话过期时间（对齐 refresh token 生命周期）")
    revoked_at = models.DateTimeField(null=True, blank=True, db_comment="失效时间")
    revoked_reason = models.CharField(max_length=64, blank=True, default="", db_comment="失效原因（user_logout/replaced_by_replay/account_deactivated 等）")
    request_id = models.CharField(max_length=64, blank=True, default="", db_comment="创建或最近失效请求的 request id，便于日志串联")
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table_comment = "Chat Web 独立登录会话：与设备会话隔离，支持多浏览器并存，不参与单设备替换。"
        verbose_name = "Web 登录会话"
        verbose_name_plural = "Web 登录会话"
        constraints = []


class LoginAudit(models.Model):
    class LoginProvider(models.TextChoices):
        PASSWORD = "password"
        EMAIL_OTP = "email_otp"
        PHONE_OTP = "phone_otp"
        GOOGLE = "google"
        APPLE = "apple"
        DEVICE = "device"

    class LoginOutcome(models.TextChoices):
        SUCCESS = "success"
        FAILED = "failed"

    user = models.ForeignKey(User, null=True, blank=True, related_name="login_audits", on_delete=models.SET_NULL)
    provider = models.CharField(max_length=32, choices=LoginProvider.choices)
    outcome = models.CharField(max_length=16, choices=LoginOutcome.choices, db_index=True)
    ip_address = models.CharField(max_length=64, blank=True, default="")
    user_agent = models.TextField(blank=True, default="")
    bundle_id = models.CharField(max_length=128, blank=True, default="")
    device_id = models.CharField(max_length=128, blank=True, default="")
    raw_claims = models.JSONField(null=True, blank=True)
    request_id = models.CharField(max_length=64, blank=True, default="")
    created_at = models.DateTimeField(auto_now_add=True, db_index=True)


class SocialIdentity(models.Model):
    """
    用户第三方登录身份绑定记录

    bundle_id 存储账号身份域标识（参考身份域服务 IdentityScopeService），
    并不等同于客户端真实应用的包标识。客户端真实包标识会记录在手机验证码、登录审计、可信设备、账号设备会话相关表中。
    """


    class Provider(models.TextChoices):
        APPLE = "apple"
        GOOGLE = "google"
        PHONE = "phone"
        EMAIL = "email"
        DEVICE = "device"

    user = models.ForeignKey(User, related_name="social_identities", on_delete=models.CASCADE)
    provider = models.CharField(max_length=32, choices=Provider.choices, db_index=True)
    provider_uid = models.CharField(max_length=255, db_index=True)
    bundle_id = models.CharField(
        max_length=128,
        blank=True,
        default="",
        db_index=True,
        db_comment="账号身份作用域 identity_scope；可能与真实客户端 bundle_id 不同",
    )
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["bundle_id", "provider", "provider_uid"],
                name="uniq_social_identity_bundle_provider_uid",
            ),
        ]


class DeviceLoginCredential(models.Model):
    """
    安装级设备登录凭证（决策 1A）。

    归属安装而非 User：正式身份升级只删除 device SocialIdentity，保留本凭证，
    以便同一安装之后可创建新的游客账户。
    """

    class Status(models.TextChoices):
        ACTIVE = "active", "有效"
        REVOKED = "revoked", "已吊销"

    identity_scope = models.CharField(
        max_length=128,
        db_index=True,
        db_comment="账号身份作用域 identity_scope",
    )
    device_id = models.CharField(
        max_length=255,
        db_index=True,
        db_comment="客户端安装级稳定设备标识",
    )
    secret_hash = models.CharField(
        max_length=128,
        db_comment="device_secret 的不可逆哈希（Django make_password）",
    )
    status = models.CharField(
        max_length=32,
        choices=Status.choices,
        default=Status.ACTIVE,
        db_index=True,
    )
    failed_attempts = models.PositiveIntegerField(default=0)
    locked_until = models.DateTimeField(null=True, blank=True)
    last_used_at = models.DateTimeField(null=True, blank=True)
    last_used_ip = models.CharField(max_length=64, blank=True, default="")
    revoked_at = models.DateTimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table_comment = "设备游客登录安装凭证：UNIQUE(identity_scope, device_id)"
        verbose_name = "设备登录凭证"
        verbose_name_plural = "设备登录凭证"
        constraints = [
            models.UniqueConstraint(
                fields=["identity_scope", "device_id"],
                name="uniq_device_login_credential_scope_device",
            ),
        ]


class EmailOTP(models.Model):
    scene = models.CharField(max_length=32, default='login')
    otp_id = models.CharField(max_length=64, unique=True, db_index=True)
    email = models.EmailField(db_index=True)
    code_hash = models.CharField(max_length=64, db_index=True)
    expires_at = models.DateTimeField(db_index=True)
    used_at = models.DateTimeField(null=True, blank=True, db_index=True)
    attempts = models.PositiveIntegerField(default=0)
    locked_until = models.DateTimeField(null=True, blank=True)

    # Dimensions for rate limiting / anomaly detection.
    provider_uid = models.CharField(max_length=128, blank=True, default="", db_index=True)
    bundle_id = models.CharField(max_length=128, blank=True, default="")
    device_id = models.CharField(max_length=128, blank=True, default="")
    ip_address = models.CharField(max_length=64, blank=True, default="")

    request_id = models.CharField(max_length=64, blank=True, default="")
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        indexes = [
            models.Index(fields=["email", "expires_at"]),
        ]


class PhoneOTP(models.Model):
    class SendStatus(models.TextChoices):
        QUEUED = "queued", "Queued"
        ACCEPTED = "accepted", "Accepted"
        SUBMIT_FAILED = "submit_failed", "Submit Failed"
        SUBMIT_UNKNOWN = "submit_unknown", "Submit Unknown"
        UNKNOWN = "unknown", "Unknown"

    otp_id = models.CharField(max_length=64, unique=True, db_index=True)
    phone_number = models.CharField(max_length=32, db_index=True)
    code_hash = models.CharField(max_length=64, db_index=True)
    expires_at = models.DateTimeField(db_index=True)
    used_at = models.DateTimeField(null=True, blank=True, db_index=True)
    attempts = models.PositiveIntegerField(default=0)
    locked_until = models.DateTimeField(null=True, blank=True)

    provider_uid = models.CharField(max_length=128, blank=True, default="", db_index=True)
    bundle_id = models.CharField(max_length=128, blank=True, default="")
    device_id = models.CharField(max_length=128, blank=True, default="")
    ip_address = models.CharField(max_length=64, blank=True, default="")
    scene = models.CharField(max_length=64, blank=True, default="login", db_index=True)
    requested_user = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        null=True,
        blank=True,
        related_name="requested_phone_otps",
        on_delete=models.SET_NULL,
    )
    resolved_identity = models.ForeignKey(
        SocialIdentity,
        null=True,
        blank=True,
        related_name="phone_otps",
        on_delete=models.SET_NULL,
    )

    request_id = models.CharField(max_length=64, blank=True, default="")
    send_status = models.CharField(max_length=24, choices=SendStatus.choices, default=SendStatus.UNKNOWN, db_index=True)
    notification_message_id = models.PositiveBigIntegerField(null=True, blank=True, db_index=True)
    provider_request_id = models.CharField(max_length=255, blank=True, default="")
    provider_biz_id = models.CharField(max_length=255, blank=True, default="")
    send_error_code = models.CharField(max_length=128, blank=True, default="")
    send_error_message = models.TextField(blank=True, default="")
    invalidated_at = models.DateTimeField(null=True, blank=True, db_index=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        indexes = [
            models.Index(fields=["phone_number", "expires_at"]),
        ]


class AccountDeactivation(models.Model):
    class DeactivationState(models.TextChoices):
        REQUESTED = "requested"
        SCHEDULED = "scheduled"
        DATA_BACKED_UP = "data_backed_up"
        ANONYMIZED = "anonymized"
        RELATED_DATA_DELETED = "related_data_deleted"
        ACCOUNT_DISABLED = "account_disabled"
        COMPLETED = "completed"
        CANCELLED = "cancelled"
        FAILED = "failed"

    user = models.ForeignKey(User, related_name="deactivations", on_delete=models.CASCADE)
    state = models.CharField(max_length=32, choices=DeactivationState.choices, db_index=True, default=DeactivationState.REQUESTED)

    requested_at = models.DateTimeField(auto_now_add=True, db_index=True)
    scheduled_at = models.DateTimeField(null=True, blank=True, db_index=True)
    processed_at = models.DateTimeField(null=True, blank=True)
    completed_at = models.DateTimeField(null=True, blank=True)
    cancelled_at = models.DateTimeField(null=True, blank=True)
    failed_at = models.DateTimeField(null=True, blank=True)

    # Freeze original identifiers for compliance-safe deletion order.
    freeze_email = models.EmailField(blank=True, default="")
    freeze_phone_number = models.CharField(max_length=32, blank=True, default="")

    reason = models.CharField(max_length=256, blank=True, default="")
    data_retention_days = models.PositiveIntegerField(default=30)
    anonymize_personal_data = models.BooleanField(default=True)
    delete_related_data = models.BooleanField(default=True)
    backup_uri = models.CharField(max_length=1024, blank=True, default="")
    backup_checksum = models.CharField(max_length=128, blank=True, default="")
    backup_expires_at = models.DateTimeField(null=True, blank=True)

    error_message = models.TextField(blank=True, default="")
    request_id = models.CharField(max_length=64, blank=True, default="")
    created_at = models.DateTimeField(auto_now_add=True)


class AccountDeactivationAudit(models.Model):
    class AuditAction(models.TextChoices):
        REQUESTED = "requested"
        DATA_BACKUP = "data_backup"
        DATA_ANONYMIZE = "data_anonymize"
        RELATED_DATA_DELETE = "related_data_delete"
        ACCOUNT_DEACTIVATE = "account_deactivate"
        COMPLETED = "completed"
        CANCELLED = "cancelled"
        FAILED = "failed"

    deactivation = models.ForeignKey(AccountDeactivation, related_name="audits", on_delete=models.CASCADE)
    action = models.CharField(max_length=64, choices=AuditAction.choices, db_index=True)
    request_id = models.CharField(max_length=64, blank=True, default="")
    details = models.JSONField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)


class AccountIdentityVerificationTicket(models.Model):
    """
    账号管理绑定/修改前的一次性再认证凭证。
    明文 ticket 只返回一次，库内仅存 hash。
    """

    class Purpose(models.TextChoices):
        BIND_IDENTITY = "bind_identity"
        CHANGE_IDENTITY = "change_identity"

    class VerifiedProvider(models.TextChoices):
        PHONE = "phone"
        EMAIL = "email"
        APPLE = "apple"

    user = models.ForeignKey(
        User,
        related_name="identity_verification_tickets",
        on_delete=models.CASCADE,
        db_comment="签发对象用户",
    )
    purpose = models.CharField(max_length=32, choices=Purpose.choices, db_index=True)
    verified_provider = models.CharField(max_length=32, choices=VerifiedProvider.choices, db_index=True)
    identity_scope = models.CharField(max_length=128, db_index=True, default="", db_comment="账号身份作用域")
    bundle_id = models.CharField(max_length=128, blank=True, default="", db_comment="真实客户端 bundle_id")
    device_id = models.CharField(max_length=128, blank=True, default="")
    ticket_hash = models.CharField(max_length=64, unique=True, db_index=True)
    expires_at = models.DateTimeField(db_index=True)
    used_at = models.DateTimeField(null=True, blank=True, db_index=True)
    request_id = models.CharField(max_length=64, blank=True, default="")
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table_comment = "账号登录方式绑定/修改再认证一次性 ticket"
        indexes = [
            models.Index(fields=["user", "purpose", "expires_at"]),
        ]


class AccessDenyEntry(models.Model):
    """登录/注册黑名单：按 user_id、手机号、邮箱、设备维度拦截。"""

    class Dimension(models.TextChoices):
        USER_ID = "user_id", "用户 ID"
        PHONE = "phone", "手机号"
        EMAIL = "email", "邮箱"
        DEVICE = "device", "设备"

    class Source(models.TextChoices):
        ADMIN = "admin", "后台手动"
        AUTO_EXPAND = "auto_expand", "用户封禁自动展开"

    dimension = models.CharField(max_length=32, choices=Dimension.choices, db_index=True)
    dimension_value = models.CharField(max_length=255, db_index=True)
    reason_code = models.CharField(max_length=64, default="account_banned", db_index=True)
    reason_note = models.TextField(blank=True, default="", db_comment="后台内部备注，不返回客户端")
    source = models.CharField(max_length=32, choices=Source.choices, default=Source.ADMIN, db_index=True)
    related_user_id = models.IntegerField(null=True, blank=True, db_index=True, db_comment="关联用户 ID（展示用）")
    expires_at = models.DateTimeField(null=True, blank=True, db_index=True, db_comment="空=永久")
    revoked_at = models.DateTimeField(null=True, blank=True, db_index=True)
    created_by_id = models.IntegerField(null=True, blank=True)
    metadata = models.JSONField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True, db_index=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table_comment = "登录注册黑名单：有效条目在应用层保证 dimension+dimension_value 唯一"
        verbose_name = "访问拒绝条目"
        verbose_name_plural = "访问拒绝条目"
        indexes = [
            models.Index(fields=["dimension", "dimension_value", "revoked_at"]),
        ]


class AccessDenyHit(models.Model):
    """黑名单拦截记录：每次 check / check_device_registration 命中写一行。"""

    class Action(models.TextChoices):
        LOGIN = "login", "登录"
        REGISTER = "register", "注册"
        OTP_REQUEST = "otp_request", "OTP 请求"
        IDENTITY_BIND = "identity_bind", "身份绑定"

    deny_entry = models.ForeignKey(
        AccessDenyEntry,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="hits",
        db_comment="命中的黑名单条目，解封后保留记录",
    )
    action = models.CharField(max_length=32, choices=Action.choices, db_index=True)
    hit_dimension = models.CharField(max_length=32, db_index=True)
    hit_value = models.CharField(max_length=255, db_index=True)
    reason_code = models.CharField(max_length=64, default="account_banned", db_index=True)
    provider = models.CharField(max_length=32, db_index=True)
    attempted_user_id = models.IntegerField(null=True, blank=True, db_index=True)
    attempted_email = models.CharField(max_length=255, blank=True, default="")
    attempted_phone = models.CharField(max_length=32, blank=True, default="")
    device_id = models.CharField(max_length=255, blank=True, default="", db_index=True)
    bundle_id = models.CharField(max_length=128, blank=True, default="")
    ip_address = models.CharField(max_length=64, blank=True, default="")
    user_agent = models.TextField(blank=True, default="")
    request_id = models.CharField(max_length=64, blank=True, default="", db_index=True)
    created_at = models.DateTimeField(auto_now_add=True, db_index=True)

    class Meta:
        db_table_comment = "黑名单拦截记录：append-only，供后台查询"
        verbose_name = "访问拒绝拦截记录"
        verbose_name_plural = "访问拒绝拦截记录"
        indexes = [
            models.Index(fields=["created_at", "id"]),
            models.Index(fields=["hit_dimension", "hit_value"]),
            models.Index(fields=["deny_entry", "created_at"]),
        ]


class AvatarAsset(models.Model):
    """Private OSS inventory. Keep keys even after the account is hard-deleted."""
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    user = models.ForeignKey(User, on_delete=models.SET_NULL, null=True)
    prefix = models.CharField(max_length=128)
    state = models.CharField(max_length=24, default="allocated", db_index=True)
    reason = models.CharField(max_length=64, blank=True)
    byte_count = models.PositiveIntegerField()
    width = models.PositiveIntegerField()
    sha256 = models.CharField(max_length=64)
    md5 = models.CharField(max_length=24)
    expires_at = models.DateTimeField(db_index=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)
    cleaned = models.BooleanField(default=False)
    object_version = models.CharField(max_length=1024, blank=True, default="")

    class Meta:
        permissions = (
            ("remove_avatar", "下架用户头像"),
        )

    @property
    def source_key(self):
        return f"{self.prefix}/master/{self.pk.hex}.jpg"


class AvatarProfile(models.Model):
    user = models.OneToOneField(User, on_delete=models.CASCADE, primary_key=True)
    revision = models.PositiveBigIntegerField(default=0)
    avatar_revision = models.PositiveBigIntegerField(default=0)
    current = models.ForeignKey(AvatarAsset, on_delete=models.PROTECT, null=True, related_name="+")
    pending = models.ForeignKey(AvatarAsset, on_delete=models.PROTECT, null=True, related_name="+")


class AvatarReceipt(models.Model):
    user = models.ForeignKey(User, on_delete=models.CASCADE)
    key = models.UUIDField()
    fingerprint = models.CharField(max_length=64)
    asset = models.ForeignKey(AvatarAsset, null=True, on_delete=models.CASCADE)
    created_at = models.DateTimeField(auto_now_add=True, db_index=True)

    class Meta:
        unique_together = ("user", "key")


class AvatarEvent(models.Model):
    asset = models.ForeignKey(AvatarAsset, on_delete=models.CASCADE)
    actor = models.ForeignKey(User, null=True, on_delete=models.SET_NULL)
    state = models.CharField(max_length=24)
    reason = models.CharField(max_length=64, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)
