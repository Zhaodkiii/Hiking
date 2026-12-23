"""Explicit local OSS exercises with disposable SQLite users and a per-run namespace."""
from contextlib import contextmanager
import json
import logging
import os
from pathlib import Path
import re
import secrets
import sys
import tempfile
import time
from unittest.mock import patch
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[1]


def _cleanup(keys, journal):
    from common.oss_direct import worker_bucket

    pending = set(keys)
    for attempt in range(5):
        if not pending:
            break
        if attempt:
            time.sleep(2 ** (attempt - 1))
        for key in sorted(pending):
            try:
                if worker_bucket().delete_object(key).status == 204:
                    pending.remove(key)
            except Exception:
                continue
    print("OSS_CLEANUP", len(keys), "errors", len(pending))
    if pending:
        print("Test-only recovery journal", journal)
        raise RuntimeError("OSS cleanup incomplete")
    journal.unlink()


@contextmanager
def isolated_oss():
    """Yields a forced-auth APIClient and a registration hook for external PUT URLs."""
    from dotenv import dotenv_values

    sys.path.insert(0, str(ROOT))
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"
    import django
    import oss2
    from django.conf import settings
    from django.core.management import call_command
    from django.contrib.auth import get_user_model
    from django.db import transaction
    from django.test import override_settings

    db = settings.DATABASES["default"]
    if (db["NAME"] != ":memory:" or db["ENGINE"] != "django.db.backends.sqlite3"
            or settings.CELERY_BROKER_URL != "memory://"):
        raise RuntimeError("A standalone isolated test process is required")
    django.setup()
    from rest_framework.test import APIClient

    logging.disable(logging.CRITICAL)
    env = {**dotenv_values(ROOT / ".env"), **os.environ}
    values = {k: env[k] for k in ("ALIYUN_ACCESS_KEY_ID", "ALIYUN_ACCESS_KEY_SECRET",
                                   "ALIYUN_OSS_ENDPOINT", "ALIYUN_OSS_REGION", "ALIYUN_OSS_BUCKET")}
    endpoint = values["ALIYUN_OSS_ENDPOINT"].rstrip("/")
    if not re.fullmatch(r"https://oss-" + re.escape(values["ALIYUN_OSS_REGION"]) + r"\.aliyuncs\.com", endpoint):
        raise RuntimeError("Unexpected OSS endpoint")
    host = values["ALIYUN_OSS_BUCKET"] + "." + urlsplit(endpoint).hostname
    namespace = "qa-" + secrets.token_hex(10)
    prefix = f"hiking/{namespace}/"
    tracked = set()
    journal = None

    def track(value):
        if value.startswith("https://"):
            parts = urlsplit(value)
            if parts.netloc != host:
                raise RuntimeError("Unexpected OSS host")
            value = unquote(parts.path[1:])
        if not value.startswith(prefix) or any(item in ("", ".", "..") for item in value.split("/")):
            raise RuntimeError("Write outside this QA run")
        if value not in tracked:
            with journal.open("a") as file:
                print(json.dumps(value), file=file)
            tracked.add(value)
        return value

    put, copy = oss2.Bucket.put_object, oss2.Bucket.copy_object

    def put_tracked(bucket, key, *args, **kwargs):
        track(key)
        return put(bucket, key, *args, **kwargs)

    def copy_tracked(bucket, source_bucket, source, target, *args, **kwargs):
        track(target)
        return copy(bucket, source_bucket, source, target, *args, **kwargs)

    with override_settings(**values, HIKING_OSS_ENV=namespace, ALLOWED_HOSTS=["testserver"],
                           AVATAR_READ_ENABLED=True, AVATAR_UPLOAD_ENABLED=True):
        call_command("migrate", run_syncdb=True, verbosity=0, interactive=False, stdout=sys.stderr)
        with transaction.atomic(), patch.object(oss2.Bucket, "put_object", put_tracked), \
                patch.object(oss2.Bucket, "copy_object", copy_tracked):
            user = get_user_model().objects.create_user(username="oss-qa", password=secrets.token_hex())
            client = APIClient()
            client.force_authenticate(user=user)
            with tempfile.NamedTemporaryFile(prefix="hk31-oss-", suffix=".jsonl", delete=False) as output:
                journal = Path(output.name)
            try:
                yield client, track
            finally:
                transaction.set_rollback(True)
                _cleanup(tracked, journal)
