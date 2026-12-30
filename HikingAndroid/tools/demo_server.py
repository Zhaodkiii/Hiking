"""Loopback-only manual and instrumentation QA using the project's Django test profile."""
import os
import sys
import tempfile
from pathlib import Path

server = Path(__file__).resolve().parents[2] / "HikingServer"
os.chdir(server)
sys.path.insert(0, str(server))
os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.settings.testing"
import django
from django.conf import settings
from django.core.management import call_command

with tempfile.TemporaryDirectory(prefix="ontrail-android-") as folder:
    assert settings.DATABASES["default"]["ENGINE"] == "django.db.backends.sqlite3"
    settings.DATABASES["default"]["NAME"] = str(Path(folder) / "qa.sqlite3")
    settings.DATABASES["default"]["OPTIONS"] = {
        "timeout": 25, "transaction_mode": "IMMEDIATE",
        "init_command": "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;",
    }
    settings.ALLOWED_HOSTS = ["localhost", "127.0.0.1"]
    settings.LOG_API_IO_ENABLED = False
    settings.CACHES["default"] = {"BACKEND": "django.core.cache.backends.locmem.LocMemCache"}
    settings.ALIYUN_ACCESS_KEY_ID = settings.ALIYUN_ACCESS_KEY_SECRET = ""
    settings.ALIYUN_SMS_ACCESS_KEY_ID = settings.ALIYUN_SMS_ACCESS_KEY_SECRET = ""
    settings.OTP_WHITELIST_PHONES = []
    if sys.argv[1:] == ["--fixtures"]:
        # Test doubles are active only for this disposable SQLite server.
        settings.OTP_WHITELIST_PHONES = ["+8613800000000", "+8613800000001"]
        settings.OTP_FIXED_WHITELIST_CODE = "135790"
        settings.ALIYUN_SMS_OTP_TEMPLATE_CODE = ""

    django.setup()
    call_command("migrate", run_syncdb=True, interactive=False, verbosity=0, skip_checks=True)
    call_command("seed_hiking_routes", "--demo")
    if sys.argv[1:] == ["--fixtures"]:
        from social_fixtures import seed

        seed()
    call_command("runserver", "127.0.0.1:18290", use_reloader=False, skip_checks=True)
