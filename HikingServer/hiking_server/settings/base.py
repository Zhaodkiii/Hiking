from datetime import timedelta
import os
import re
from pathlib import Path

from .shared import BASE_DIR, TIME_ZONE as TIME_ZONE

# Use PyMySQL as the MySQLdb driver for Django's mysql backend.
# This avoids requiring the mysqlclient C extension in local/dev.
try:
    import pymysql  # type: ignore

    pymysql.install_as_MySQLdb()
    # Django 6.0 在 mysql 后端里会检查 MySQLdb 版本号（mysqlclient 版本校验）。
    # PyMySQL 的兼容层里 __version__ 可能不足以通过校验，因此我们做一个最小化注入。
    import MySQLdb  # type: ignore

    MySQLdb.__version__ = "2.2.99"
    MySQLdb.version_info = (2, 2, 99)
except Exception:
    # If mysqlclient is installed instead, Django will work as usual.
    pass


# SECURITY WARNING: keep the secret key used in production secret!
SECRET_KEY = os.getenv(
    "DJANGO_SECRET_KEY",
    "django-insecure-sln8o!z!x*=w&6boe+@cdfv_@))sx(02^=+qp6q^-#88l6_w9*",
)

# SECURITY WARNING: don't run with debug turned on in production!
DEBUG = os.getenv("DJANGO_DEBUG", "false").lower() in ("1", "true", "yes", "y")

ALLOWED_HOSTS = [h.strip() for h in os.getenv("DJANGO_ALLOWED_HOSTS", "*").split(",") if h.strip()]

# Apple Sign-In security hardening:
# optionally restrict accepted Apple audience(bundle_id) to this allowlist.
APPLE_ALLOWED_BUNDLE_IDS = [
    item.strip()
    for item in os.getenv("APPLE_ALLOWED_BUNDLE_IDS", "").split(",")
    if item.strip()
]
APPLE_IDENTITY_TOKEN_LEEWAY_SECONDS = int(os.getenv("APPLE_IDENTITY_TOKEN_LEEWAY_SECONDS", "30"))
APPLE_JWKS_VERIFY_SSL = os.getenv("APPLE_JWKS_VERIFY_SSL", "true").lower() in {
    "1", "true", "yes", "y",
}
APPLE_JWKS_TTL_SECONDS = int(os.getenv("APPLE_JWKS_TTL_SECONDS", "3600"))
APPLE_JWKS_TIMEOUT_SECONDS = int(os.getenv("APPLE_JWKS_TIMEOUT_SECONDS", "8"))

# Sign in with Apple 开发者密钥：移动端与 Web 共用同一套 Team / Key / Private Key。
# 登录配置仅在移动与 Web 间复用，专用 APNs 凭据不能用于 Apple 登录。
_APPLE_TEAM_ID = (
    os.getenv("APPLE_TEAM_ID") or os.getenv("APPLE_WEB_TEAM_ID") or ""
).strip()
_APPLE_KEY_ID = (
    os.getenv("APPLE_KEY_ID") or os.getenv("APPLE_WEB_KEY_ID") or ""
).strip()
_APPLE_PRIVATE_KEY = (os.getenv("APPLE_PRIVATE_KEY") or os.getenv("APPLE_WEB_PRIVATE_KEY") or "").strip()
APPLE_TEAM_ID = _APPLE_TEAM_ID
APPLE_KEY_ID = _APPLE_KEY_ID
APPLE_PRIVATE_KEY = _APPLE_PRIVATE_KEY

# CHAT-WEB-019: Chat Web independent Apple sign-in + Web session domain.
# Web 上游与移动端入口完全隔离：audience 只允许 Web Service ID，nonce 必填。
# JWKS TLS 与移动端一样默认严格校验；开发者密钥与移动端共用。
WEB_APPLE_LOGIN_V2_ENABLED = os.getenv("WEB_APPLE_LOGIN_V2_ENABLED", "false").lower() in {
    "1", "true", "yes", "on",
}
WEB_SESSION_DOMAIN_ENABLED = os.getenv("WEB_SESSION_DOMAIN_ENABLED", "true").lower() in {
    "1", "true", "yes", "on",
}
APPLE_WEB_SERVICE_IDS = [
    item.strip()
    for item in os.getenv("APPLE_WEB_SERVICE_IDS", "").split(",")
    if item.strip()
]
APPLE_WEB_ALLOWED_REDIRECT_URIS = [
    item.strip()
    for item in os.getenv("APPLE_WEB_ALLOWED_REDIRECT_URIS", "").split(",")
    if item.strip()
]
APPLE_WEB_JWKS_VERIFY_SSL = os.getenv("APPLE_WEB_JWKS_VERIFY_SSL", "true").lower() in {
    "1", "true", "yes", "y",
}
APPLE_WEB_JWKS_TTL_SECONDS = int(os.getenv("APPLE_WEB_JWKS_TTL_SECONDS", "3600"))
APPLE_WEB_JWKS_TIMEOUT_SECONDS = int(os.getenv("APPLE_WEB_JWKS_TIMEOUT_SECONDS", "8"))
# authorization code 兑换（client secret 仅服务端持有）
APPLE_WEB_TEAM_ID = (os.getenv("APPLE_WEB_TEAM_ID") or _APPLE_TEAM_ID).strip()
APPLE_WEB_KEY_ID = (os.getenv("APPLE_WEB_KEY_ID") or _APPLE_KEY_ID).strip()
APPLE_WEB_PRIVATE_KEY = (os.getenv("APPLE_WEB_PRIVATE_KEY") or _APPLE_PRIVATE_KEY).strip()
APPLE_WEB_TOKEN_ENDPOINT = (os.getenv("APPLE_WEB_TOKEN_ENDPOINT") or "https://appleid.apple.com/auth/token").strip()

# CHAT-WEB-020: Chat Web 手机验证码独立登录。默认关闭，正式环境在 AccountWebSession
# 迁移 0016 部署完成后才能开启；关闭时 Web 手机登录返回 503，不回退移动 OTP 入口。
WEB_PHONE_OTP_LOGIN_ENABLED = os.getenv("WEB_PHONE_OTP_LOGIN_ENABLED", "false").lower() in {
    "1", "true", "yes", "on",
}
# Web 手机登录的固定 Service ID：只来自服务端配置，不信任浏览器/BFF 传入。
# 必须存在 ACCOUNT_IDENTITY_SCOPE_ALIASES 映射，否则无法命中同一 User。
WEB_AUTH_SERVICE_ID = (os.getenv("WEB_AUTH_SERVICE_ID") or "cn.Zhaodk.Health.web").strip()

# Account identity scope: which client bundle_ids share one SocialIdentity namespace.
# SocialIdentity.bundle_id stores the resolved scope (not necessarily the real client bundle).
# Bundles absent from this map resolve to themselves.
ACCOUNT_IDENTITY_SCOPE_ALIASES = {
    "cn.Zhaodk.Health": "cn.Zhaodk.Health",
    "cn.Zhaodk.MedicineBox": "cn.Zhaodk.Health",
    "cn.Zhaodk.Health.web": "cn.Zhaodk.Health",
}

# Device guest account login (ACCOUNT-DEVICE-000001). Empty allow-list = all bundles.
DEVICE_ACCOUNT_LOGIN_ENABLED = os.getenv("DEVICE_ACCOUNT_LOGIN_ENABLED", "true").lower() in {
    "1",
    "true",
    "yes",
    "on",
}
DEVICE_ACCOUNT_LOGIN_ALLOWED_BUNDLES = [
    item.strip()
    for item in os.getenv("DEVICE_ACCOUNT_LOGIN_ALLOWED_BUNDLES", "").split(",")
    if item.strip()
]

# Aliyun OSS / STS（`file_manager` 签发客户端临时凭证）
# 来源：项目根目录 `.env`（由上方 `load_dotenv` 注入 `os.environ`），部署环境也可用容器/系统环境变量覆盖。
ALIYUN_ACCESS_KEY_ID = (os.getenv("ALIYUN_ACCESS_KEY_ID") or "").strip()
ALIYUN_ACCESS_KEY_SECRET = (os.getenv("ALIYUN_ACCESS_KEY_SECRET") or "").strip()
ALIYUN_STS_ROLE_ARN = (os.getenv("ALIYUN_STS_ROLE_ARN") or "").strip()
ALIYUN_OSS_BUCKET = (os.getenv("ALIYUN_OSS_BUCKET") or "").strip() or "spark-oss"
ALIYUN_OSS_REGION = (os.getenv("ALIYUN_OSS_REGION") or "").strip() or "cn-hangzhou"
ALIYUN_OSS_ENDPOINT = (os.getenv("ALIYUN_OSS_ENDPOINT") or "").strip()
ALIYUN_STS_DURATION_SECONDS = int(os.getenv("ALIYUN_STS_DURATION_SECONDS", "3600"))
# Public, durable image URLs for destination profiles, never private object storage.
HIKING_GUIDE_IMAGE_HOSTS = {
    host.strip().lower() for host in os.getenv("HIKING_GUIDE_IMAGE_HOSTS", "upload.wikimedia.org").split(",")
    if host.strip()
}
HIKING_OSS_ENV = os.getenv("HIKING_OSS_ENV", "dev").strip()
if HIKING_OSS_ENV not in {"dev", "staging", "prod"}:
    raise ValueError("HIKING_OSS_ENV must be dev, staging or prod")

# Aliyun SMS（通知）
ALIYUN_SMS_ACCESS_KEY_ID = (os.getenv("ALIYUN_SMS_ACCESS_KEY_ID") or "").strip()
ALIYUN_SMS_ACCESS_KEY_SECRET = (os.getenv("ALIYUN_SMS_ACCESS_KEY_SECRET") or "").strip()
ALIYUN_SMS_ENDPOINT = (os.getenv("ALIYUN_SMS_ENDPOINT") or "dysmsapi.aliyuncs.com").strip()
ALIYUN_SMS_SIGN_NAME = (os.getenv("ALIYUN_SMS_SIGN_NAME") or "").strip()
ALIYUN_SMS_NOTIFICATION_TEMPLATE_CODE = (os.getenv("ALIYUN_SMS_NOTIFICATION_TEMPLATE_CODE") or "").strip()
ALIYUN_SMS_OTP_TEMPLATE_CODE = (os.getenv("ALIYUN_SMS_OTP_TEMPLATE_CODE") or "").strip()
ALIYUN_SMS_ACCOUNT_BANNED_TEMPLATE_CODE = (
    os.getenv("ALIYUN_SMS_ACCOUNT_BANNED_TEMPLATE_CODE") or "SMS_511660153"
).strip()

# OTP（邮箱 / 手机号验证码）
OTP_DEFAULT_REGION_CODE = (os.getenv("OTP_DEFAULT_REGION_CODE") or "86").strip()
OTP_FIXED_WHITELIST_CODE = (os.getenv("OTP_FIXED_WHITELIST_CODE") or "989898").strip() or "989898"
OTP_WHITELIST_PHONES = [
    item.strip()
    for item in (os.getenv("OTP_WHITELIST_PHONES") or "").split(",")
    if item.strip()
]

# APNs（通知）
APNS_AUTH_KEY_PATH = (os.getenv("APNS_AUTH_KEY_PATH") or "").strip()
APNS_KEY_ID = (os.getenv("APNS_KEY_ID") or "").strip()
APNS_TEAM_ID = (os.getenv("APNS_TEAM_ID") or "").strip()
APNS_TOPIC = (os.getenv("APNS_TOPIC") or "").strip()
APNS_USE_SANDBOX = (os.getenv("APNS_USE_SANDBOX") or "true").strip().lower() in ("1", "true", "yes", "y")

# SMTP 邮件（成员邀请、通知等；QQ 邮箱示例：465 + SSL）
EMAIL_BACKEND = os.getenv(
    "EMAIL_BACKEND",
    "accounts.infrastructure.smtp_email_backend.EmailBackend",
)
EMAIL_HOST = (os.getenv("EMAIL_HOST") or "localhost").strip()
EMAIL_PORT = int(os.getenv("EMAIL_PORT", "25"))
EMAIL_HOST_USER = (os.getenv("EMAIL_HOST_USER") or "").strip()
EMAIL_HOST_PASSWORD = (os.getenv("EMAIL_HOST_PASSWORD") or "").strip()
EMAIL_USE_SSL = os.getenv("EMAIL_USE_SSL", "false").lower() in ("1", "true", "yes", "y")
EMAIL_USE_TLS = os.getenv("EMAIL_USE_TLS", "false").lower() in ("1", "true", "yes", "y")
EMAIL_TIMEOUT = int(os.getenv("EMAIL_TIMEOUT", "15"))
DEFAULT_FROM_EMAIL = (os.getenv("DEFAULT_FROM_EMAIL") or EMAIL_HOST_USER or "webmaster@localhost").strip()

# Application definition

INSTALLED_APPS = [
    "daphne",  # Override staticfiles.runserver for HTTP + WebSocket.
    'django.contrib.admin',
    'django.contrib.auth',
    'django.contrib.contenttypes',
    'django.contrib.sessions',
    'django.contrib.messages',
    'django.contrib.staticfiles',
    'corsheaders',
    'django_filters',
    'rest_framework',
    'rest_framework_simplejwt.token_blacklist',
    'django_celery_beat',
    'django_celery_results',
    'accounts',
    'file_manager',
    'hiking_records',
    'hiking_routes',
    'hiking_plans',
    'map_chat',

    'notification_center',
    'push_mobile', 'push_core', 'push_admin',
    'backoffice',
]

# Public catalog projections only apply to anonymous requests.
# An explicit empty value disables all conditional read projections.
HIKING_CACHE_PROJECTIONS = frozenset(
    item.strip() for item in os.getenv("HIKING_CACHE_PROJECTIONS", "files,routes,regions,destinations,detail").split(",")
    if item.strip()
)

# Keep this router ahead of any future read-replica routers.
DATABASE_ROUTERS = ["common.middleware.catalog_guard.PrimaryCatalogRouter"]
HIKING_CATALOG_AUTHORITY_READY = os.getenv("HIKING_CATALOG_AUTHORITY_READY", "1") == "1"
# Per process, opt in after sizing the web worker pool. Zero disables the limit.
_hiking_active = os.getenv("HIKING_BROWSE_MAX_ACTIVE", "0")
HIKING_BROWSE_MAX_ACTIVE = int(_hiking_active) if re.fullmatch(r"[0-9]{1,5}", _hiking_active) else 0

MIDDLEWARE = [
    "common.middleware.mobile_patch.MobilePatchMiddleware",
    'common.middleware.request_id_middleware.RequestIdMiddleware',
    'common.middleware.request_logging_middleware.RequestLoggingMiddleware',
    'common.middleware.representation_cache.RepresentationCacheMiddleware',
    'corsheaders.middleware.CorsMiddleware',
    'django.middleware.security.SecurityMiddleware',
    'django.contrib.sessions.middleware.SessionMiddleware',
    'django.middleware.common.CommonMiddleware',
    'common.middleware.catalog_guard.CatalogGuard',
    'django.middleware.csrf.CsrfViewMiddleware',
    'django.contrib.auth.middleware.AuthenticationMiddleware',
    'django.contrib.messages.middleware.MessageMiddleware',
    'django.middleware.clickjacking.XFrameOptionsMiddleware',
]

ROOT_URLCONF = 'hiking_server.urls'
TEST_RUNNER = "hiking_server.test_runner.HikingTestRunner"

TEMPLATES = [
    {
        'BACKEND': 'django.template.backends.django.DjangoTemplates',
        'DIRS': [],
        'APP_DIRS': True,
        'OPTIONS': {
            'context_processors': [
                'django.template.context_processors.request',
                'django.contrib.auth.context_processors.auth',
                'django.contrib.messages.context_processors.messages',
            ],
        },
    },
]

WSGI_APPLICATION = 'hiking_server.wsgi.application'
ASGI_APPLICATION = 'hiking_server.asgi.application'


# Database
# https://docs.djangoproject.com/en/6.0/ref/settings/#databases

DB_ENGINE = os.getenv("DB_ENGINE", "django.db.backends.mysql")
db_options = {}
if "mysql" in DB_ENGINE:
    db_options = {"charset": "utf8mb4"}

DATABASES = {
    'default': {
        'ENGINE': DB_ENGINE,
        'NAME': os.getenv("DB_NAME", "hiking_local"),
        'USER': os.getenv("DB_USER", "root"),
        'PASSWORD': os.getenv("DB_PASSWORD", ""),
        'HOST': os.getenv("DB_HOST", "127.0.0.1"),
        'PORT': os.getenv("DB_PORT", "3306"),
        'OPTIONS': db_options,
        'CONN_MAX_AGE': int(os.getenv("DB_CONN_MAX_AGE", "60")),
    }
}

# Default PK type
DEFAULT_AUTO_FIELD = "django.db.models.BigAutoField"

# Password validation
# https://docs.djangoproject.com/en/6.0/ref/settings/#auth-password-validators

AUTH_PASSWORD_VALIDATORS = [
    {
        'NAME': 'django.contrib.auth.password_validation.UserAttributeSimilarityValidator',
    },
    {
        'NAME': 'django.contrib.auth.password_validation.MinimumLengthValidator',
    },
    {
        'NAME': 'django.contrib.auth.password_validation.CommonPasswordValidator',
    },
    {
        'NAME': 'django.contrib.auth.password_validation.NumericPasswordValidator',
    },
]


# Internationalization
# https://docs.djangoproject.com/en/6.0/topics/i18n/

LANGUAGE_CODE = 'en-us'


USE_I18N = True

USE_TZ = True


# Static files (CSS, JavaScript, Images)
# https://docs.djangoproject.com/en/6.0/howto/static-files/

STATIC_URL = 'static/'
STATIC_ROOT = Path(os.getenv("STATIC_ROOT", BASE_DIR / "staticfiles"))

MEDIA_URL = "/media/"
MEDIA_ROOT = Path(os.getenv("MEDIA_ROOT", BASE_DIR / "media"))

DEFAULT_FILE_STORAGE = "django.core.files.storage.FileSystemStorage"

# -------------------------
# DRF + JWT (SimpleJWT)
# -------------------------
REST_FRAMEWORK = {
    "DEFAULT_AUTHENTICATION_CLASSES": (
        "accounts.auth.authentication.SparkJWTAuthentication",
    ),
    "DEFAULT_PERMISSION_CLASSES": (
        "rest_framework.permissions.IsAuthenticated",
    ),
    "DEFAULT_FILTER_BACKENDS": (
        "django_filters.rest_framework.DjangoFilterBackend",
    ),
    "EXCEPTION_HANDLER": "common.exception_handlers.api_exception_handler",
}

SIMPLE_JWT = {
    "ACCESS_TOKEN_LIFETIME": timedelta(minutes=int(os.getenv("JWT_ACCESS_MINUTES", "30"))),
    "REFRESH_TOKEN_LIFETIME": timedelta(days=int(os.getenv("JWT_REFRESH_DAYS", "30"))),
    "ROTATE_REFRESH_TOKENS": True,
    "BLACKLIST_AFTER_ROTATION": True,
    "AUTH_HEADER_TYPES": ("Bearer",),
    # Keep signing key consistent across workers.
    "SIGNING_KEY": os.getenv("JWT_SIGNING_KEY", SECRET_KEY),
}

# -------------------------
# CORS
# -------------------------
CORS_ALLOW_ALL_ORIGINS = os.getenv("CORS_ALLOW_ALL_ORIGINS", "false").lower() in ("1", "true", "yes", "y")
CORS_ALLOWED_ORIGINS = [
    item.strip()
    for item in os.getenv(
        "CORS_ALLOWED_ORIGINS",
        "http://localhost:5173,http://127.0.0.1:5173,"
        "http://localhost:5174,http://127.0.0.1:5174,"
        "http://localhost:5175,http://127.0.0.1:5175,"
        "http://localhost:6018,http://127.0.0.1:6018",
    ).split(",")
    if item.strip()
]
CSRF_TRUSTED_ORIGINS = [
    item.strip()
    for item in os.getenv("CSRF_TRUSTED_ORIGINS", "").split(",")
    if item.strip()
]

# -------------------------

# -------------------------
# Security headers (only enforce in prod)
# -------------------------
SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")

if not DEBUG:
    SECURE_HSTS_SECONDS = int(os.getenv("SECURE_HSTS_SECONDS", "31536000"))
    SECURE_HSTS_INCLUDE_SUBDOMAINS = True
    SECURE_HSTS_PRELOAD = True
    SESSION_COOKIE_SECURE = True
    CSRF_COOKIE_SECURE = True
    SECURE_SSL_REDIRECT = os.getenv("SECURE_SSL_REDIRECT", "true").lower() in ("1", "true", "yes", "y")

# Set to "free" for permitted non-commercial use, or supply the customer API key.
HIKING_OPEN_METEO = os.getenv("HIKING_OPEN_METEO", "").strip()

AVATAR_READ_ENABLED = os.getenv("AVATAR_READ_ENABLED", "1") == "1"
AVATAR_UPLOAD_ENABLED = os.getenv("AVATAR_UPLOAD_ENABLED", "1" if HIKING_OSS_ENV == "dev" else "0") == "1"
OSM_SEARCH_URL = os.getenv("OSM_SEARCH_URL", "https://nominatim.openstreetmap.org/search")


# HK-30. Environment is selected by the process, never by a client request.
PUSH_ENDPOINT_KEY = os.getenv("PUSH_ENDPOINT_KEY", "")
FCM_PROJECT_ID = (os.getenv("FCM_PROJECT_ID") or "").strip()
PUSH_ENVIRONMENT = "sandbox" if APNS_USE_SANDBOX else "production"
PUSH_EXTERNAL_ENABLED = os.getenv("PUSH_EXTERNAL_ENABLED", "false").lower() in ("true", "1")

# Optional catalog invalidation adapters. Only trusted deployment configuration
# may name handlers (dotted Python callables). No external sinks by default.
HIKING_CHANGE_CONSUMERS = {}
# Optional non-sensitive region names keyed by consumer, never URLs.
HIKING_CHANGE_REGIONS = {}


from .logging_config import *  # noqa: E402,F403
from .messaging import *  # noqa: E402,F403

# Public native OAuth client. No Google client secret is used by an installed app.
GOOGLE_IOS_CLIENT_ID = os.getenv(
    "GOOGLE_IOS_CLIENT_ID",
    "646970880015-hgj2mm24o9eno03tnhmh578fci46r9lp.apps.googleusercontent.com",
).strip()
# Android Credential Manager targets the web audience. Only configured Android builds may present it.
GOOGLE_ANDROID_WEB_CLIENT_ID = os.getenv("GOOGLE_ANDROID_WEB_CLIENT_ID", "").strip()
GOOGLE_ANDROID_CLIENT_IDS = frozenset(
    value.strip() for value in os.getenv("GOOGLE_ANDROID_CLIENT_IDS", "").split(",") if value.strip()
)
GOOGLE_IOS_BUNDLE_ID = "cn.zhaodk.DreamHua"

# Managed outside the web process. Never fetch keys on a login request.
GOOGLE_JWKS_FILE = os.getenv("GOOGLE_JWKS_FILE", str(BASE_DIR / ".runtime/google/jwks.json"))
