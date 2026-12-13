"""Instrument in-process HTTP and transactional races against a disposable MySQL database."""

import json
from concurrent.futures import ThreadPoolExecutor
from math import ceil
from threading import Barrier
from time import perf_counter
from uuid import uuid4

from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.management.base import BaseCommand, CommandError
from django.db import connections
from rest_framework.test import APIClient

from hiking_routes.models import Destination
from map_chat.models import DmQuota, Event, Room


class Command(BaseCommand):
    help = (
        "Smoke benchmark for disposable MySQL instances. Writes synthetic records, never cleans the database."
    )

    def handle(self, *args, **kwargs):
        db = settings.DATABASES["default"]
        if not (
            settings.DEBUG
            and getattr(settings, "IM_ALLOW_BENCHMARK", False)
            and db["NAME"] == "im_check"
            and db["HOST"].startswith("/")
            and db["ENGINE"] == "django.db.backends.mysql"
        ):
            raise CommandError(
                "Requires a disposable im_check MySQL socket and an isolated IM_ALLOW_BENCHMARK test setting"
            )
        users = [get_user_model().objects.create_user(username=uuid4().hex) for _ in range(12)]
        room = Room.objects.get(
            destination=Destination.objects.create(name="合成压测", region_code="TEST", status="published")
        )
        r = f"rooms/{room.uuid}/"

        def client(uid):
            api = APIClient()
            api.force_authenticate(users[uid])
            return api

        base = "/api/v1/hiking/map-chat/"

        def post(uid, path, body):
            key = body.get("client_message_id", str(uuid4()))
            return client(uid).post(base + path, body, format="json", HTTP_IDEMPOTENCY_KEY=key)

        def command():
            return dict(client_message_id=str(uuid4()), kind="text", body="样本")

        def send(uid):
            return post(
                uid,
                r + "messages/",
                dict(**command(), presence_snapshot={"identity": "unknown"}, location={"state": "omitted"}),
            )

        def run(label, n, workers, fn, expected):
            def work(i):
                start = perf_counter()
                try:
                    response = fn(i % workers)
                    return (perf_counter() - start) * 1000, response.status_code
                finally:
                    connections.close_all()

            start = perf_counter()
            with ThreadPoolExecutor(max_workers=workers) as pool:
                results = list(pool.map(work, range(n)))
            duration = perf_counter() - start
            elapsed = sorted(t for t, _ in results)
            statuses = [s for _, s in results]
            counts = {s: statuses.count(s) for s in set(statuses)}
            self.stdout.write(
                json.dumps(
                    dict(
                        test=label,
                        workers=workers,
                        n=n,
                        rps=round(n / duration, 1),
                        p50_ms=round(elapsed[ceil(n * 0.5) - 1], 1),
                        p95_ms=round(elapsed[ceil(n * 0.95) - 1], 1),
                        statuses=counts,
                    )
                )
            )
            if counts != expected:
                raise CommandError(f"{label} expected {expected}")

        run("publish", 36, 12, send, {201: 36})
        run("history_30", 60, 6, lambda i: client(i).get(base + r + "messages/"), {200: 60})
        run(
            "events_36",
            36,
            6,
            lambda i: client(i).get(base + r + "events/?after=0&visibility_revision=1"),
            {200: 36},
        )
        seqs = list(Event.objects.filter(room=room).order_by("seq").values_list("seq", flat=True))
        if seqs != list(range(1, 37)):
            raise CommandError("Non-contiguous room sequence")
        item = client(0).get(base + r + "messages/").json()["data"]["items"]
        author = next(a["author"]["id"] for a in item if not a["mine"])
        card = client(0).get(base + r + f"authors/{author}/card/").json()["data"]
        direct = post(0, "direct/", {"contact_token": card["contact_token"]}).json()["data"]
        path = "rooms/" + direct["room_id"] + "/messages/"
        for _ in range(2):
            if post(0, path, command()).status_code != 201:
                raise CommandError("Failed to prepare quota")
        barrier = Barrier(8)

        def race(_):
            barrier.wait(timeout=10)
            return post(0, path, command())

        run("third_dm", 8, 8, race, {201: 1, 403: 7})
        quota = DmQuota.objects.get(sender=users[0])
        if quota.used != 3 or quota.reserved != 0:
            raise CommandError("Quota mismatch")
        identical = dict(
            **command(), presence_snapshot={"identity": "unknown"}, location={"state": "omitted"}
        )

        def retry(_):
            barrier.wait(timeout=10)
            return post(1, r + "messages/", identical)

        run("duplicate", 8, 8, retry, {201: 1, 200: 7})
