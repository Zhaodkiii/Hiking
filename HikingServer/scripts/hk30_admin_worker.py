"""Spawn-safe worker used only by scripts/verify_hk30_mysql.py --admin-contention."""

import os
import sys
from unittest.mock import patch
from uuid import uuid4

barrier = None


def configure(gate):
    global barrier
    barrier = gate
    host = os.environ["DB_HOST"]
    if (
        not host.startswith("/tmp/hk30-sql-")
        or os.environ.get("HK30_ADMIN_MP") != "1"
        or os.environ.get("DJANGO_SETTINGS_MODULE") != "hk30_disposable_settings"
    ):
        raise RuntimeError("Private MySQL instance required")

    def offline(event, args):
        if event == "socket.connect" and args[1] != host:
            raise PermissionError("Only the temporary MySQL socket is available")

    sys.addaudithook(offline)
    import django
    from django.conf import settings

    db = settings.DATABASES["default"]
    if (
        db["HOST"] != host
        or db["TEST"]["NAME"] != "hk30_tests"
        or settings.PUSH_EXTERNAL_ENABLED
    ):
        raise RuntimeError("Unexpected connection scope")
    db["NAME"] = "hk30_tests"
    settings.ALLOWED_HOSTS = ["testserver"]
    django.setup()


def request(token, op, body, ref=None, **headers):
    import re
    from rest_framework.test import APIClient
    from push_admin.catalog import OPERATIONS

    method, pattern, _ = OPERATIONS[op]
    api = APIClient()
    api.credentials(HTTP_AUTHORIZATION="Bearer " + token)
    path = "/api/admin/v1/notification-center/" + re.sub("<[^>]+>", str(ref), pattern)
    return getattr(api, method.lower())(
        path,
        {"env": "sandbox", **body},
        format="json",
        HTTP_IDEMPOTENCY_KEY=str(uuid4()),
        **headers,
    )


def execute(job):
    from django.db import transaction, connections, connection
    from push_admin.tasks import batch
    from push_core.policy import reserve_rate
    from push_mobile.bridge import effective
    from push_core.models import Notice, Delivery, Attempt
    from django.utils.timezone import now

    kind, *args = job
    try:
        with connection.cursor() as c:
            c.execute("SELECT DATABASE(), CONNECTION_ID()")
            database, sql_id = c.fetchone()
        if database != "hk30_tests":
            raise RuntimeError("Unexpected test schema")
        barrier.wait(45)
        if kind == "http":
            response = request(*args)
            value = response.status_code
        elif kind == "download":
            token, pk, key = args
            value = request(token, "M36", {}, pk, HTTP_X_DOWNLOAD_REF=key).status_code
        elif kind == "overlap":
            from push_admin.tasks import blocked
            import time

            pk, when = args

            def slow_check(*params):
                reason = blocked(*params)
                time.sleep(0.2)
                return reason

            with patch("push_core.events.now", return_value=when), patch(
                "push_admin.tasks.blocked", side_effect=slow_check
            ):
                batch(pk, when)
            value = True
        elif kind == "batch":
            pk, when = args
            with patch("push_core.events.now", return_value=when):
                batch(pk, when)
            value = True
        elif kind == "prepare":
            from django.test import override_settings
            from push_core.dispatch import _prepare, APNsProvider

            pk, lease, when = args
            # Exercise the preflight transaction only. Never call process() or
            # the provider, even if test expectations fail.
            with patch.object(
                APNsProvider, "send", side_effect=AssertionError("offline")
            ) as provider, patch(
                "push_mobile.bridge.decrypt_token", return_value="synthetic"
            ), patch(
                "push_core.dispatch.now", return_value=when
            ), override_settings(
                PUSH_EXTERNAL_ENABLED=True
            ):
                value = _prepare(pk, lease) is None
                provider.assert_not_called()
        elif kind == "rate":
            with transaction.atomic():
                notice = Notice.objects.get(pk=args[0])
                value = reserve_rate(notice, effective(notice.user_id))
        elif kind == "im":
            from rest_framework.test import APIClient

            token, room, size = args
            api = APIClient()
            api.credentials(HTTP_AUTHORIZATION="Bearer " + token)
            value = []
            for _ in range(size):
                key = str(uuid4())
                r = api.post(
                    f"/api/v1/hiking/map-chat/rooms/{room}/messages/",
                    dict(client_message_id=key, kind="text", body="HK30 并发验收"),
                    format="json",
                    HTTP_IDEMPOTENCY_KEY=key,
                )
                value.append(r.status_code)
        elif kind == "record":
            with transaction.atomic():
                for d in Delivery.objects.filter(pk__in=args[0]):
                    d.status = "accepted"
                    d.accepted_at = now()
                    d.save()
                    Attempt.objects.create(
                        delivery=d, number=1, code=200, apns_id=uuid4()
                    )
            value = True
        else:
            raise ValueError("Unknown scenario")
        return os.getpid(), sql_id, value
    finally:
        connections.close_all()
