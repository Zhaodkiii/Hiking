"""Isolated SQLite model tests; historical MySQL migrations are checked separately.

Run: python manage.py test --settings=hiking_server.test_settings
"""
from .base import *  # noqa: F403

DEBUG = True
SECURE_SSL_REDIRECT = False
SECRET_KEY = 'hiking-tests-only-key-never-use-for-deployment'
SIMPLE_JWT = {**SIMPLE_JWT, 'SIGNING_KEY': SECRET_KEY}
DATABASES = {'default': {'ENGINE': 'django.db.backends.sqlite3', 'NAME': ':memory:'}}
MIGRATION_MODULES = {name.rsplit('.', 1)[-1]: None for name in INSTALLED_APPS}
CELERY_BROKER_URL = 'memory://'
CELERY_RESULT_BACKEND = 'cache+memory://'
EMAIL_BACKEND = 'django.core.mail.backends.locmem.EmailBackend'
PASSWORD_HASHERS = ['django.contrib.auth.hashers.MD5PasswordHasher']
ALIYUN_SMS_ACCESS_KEY_ID = ''
ALIYUN_SMS_ACCESS_KEY_SECRET = ''
APNS_AUTH_KEY_PATH = ''
LOGGING_CONFIG = None
IM_ENABLED = True
CACHES = dict(CACHES)
CACHES['map_chat'] = {'BACKEND': 'django.core.cache.backends.locmem.LocMemCache', 'LOCATION': 'im'}
CHANNEL_LAYERS = {'default': {'BACKEND': 'channels.layers.InMemoryChannelLayer'}}
IM_IMAGES = IM_PRESENCE = IM_AVATARS = True
IM_PIN_KEY = 'MDEyMzQ1Njc4OTAxMjM0NTY3ODkwMTIzNDU2Nzg5MDE='
IM_RAISE = True
IM_TEXT_ENABLED = True
IM_TEAM_LIVE = True
HIKING_TEST_GEO_STORE = {}
PUSH_ENDPOINT_KEY = IM_PIN_KEY
PUSH_ENVIRONMENT = "sandbox"
PUSH_EXTERNAL_ENABLED = False
APNS_TOPIC = "cn.zhaodk.DreamHua"
APNS_USE_SANDBOX = True

# Explicit opt-in for isolated contract tests and loopback fixtures.
HIKING_CACHE_PROJECTIONS = frozenset({"regions", "destinations", "routes", "detail", "search", "files"})

IM_SENDER_PREVIEW = True

FCM_PROJECT_ID = ""
