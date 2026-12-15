"""Loopback iOS fixture with an empty author account, a verified park and in-memory OSS.

Run .venv/bin/python scripts/tests/live_publication_fixture.py /tmp/hk23-live.json
from HikingServer. Use the generated API URL, author token and destination in a
temporary test build which allows HTTP PUT and GET only on this exact loopback
origin. A track from (117.145, 31.846) to (117.153, 31.846) gets a suggestion.
Press Ctrl-C to close the fixture and remove its configuration file.
"""
import argparse
import json
import math
import os
import sys
from datetime import timedelta
from io import BytesIO
from pathlib import Path
from time import monotonic
from unittest.mock import patch
from uuid import uuid4
from wsgiref.simple_server import make_server


def add_park(options):
    from hiking_routes.models import Destination, DestinationBoundary

    x, y = options.lon, options.lat
    park = Destination.objects.create(name=options.name, region_code="340104", center_lon=x, center_lat=y,
                                      status="published", revision=1)
    dy = options.radius / 111195
    dx = dy / math.cos(math.radians(y))
    ring = [[x + dx * math.cos(i * math.tau / 96), y + dy * math.sin(i * math.tau / 96)] for i in range(96)]
    park.active_boundary = DestinationBoundary.objects.create(
        destination=park, revision=1, quality="verified", reason="Synthetic park for loopback acceptance",
        geometry={"type": "Polygon", "coordinates": [[*ring, ring[0]]]},
    )
    park.save(update_fields=["active_boundary"])
    return park


def make_bucket():
    from hiking_records.tests import FakeBucket

    class LoopbackBucket(FakeBucket):
        def __init__(self):
            super().__init__()
            self.grants = {}
            self.origin = None

        def sign_url(self, method, key, expires, **kwargs):
            path = "/oss/" + uuid4().hex
            self.grants[path] = (method, key, monotonic() + expires, kwargs.get("headers", {}))
            return self.origin + path

        def get_object(self, key, headers=None):
            if headers:
                return super().get_object(key, headers)
            self.head_object(key)
            return BytesIO(self.objects[key][0])

        def put_object(self, key, data, headers):
            assert headers["x-oss-object-acl"] == "private"
            assert headers["x-oss-forbid-overwrite"] == "true"
            if key in self.objects:
                assert self.objects[key][0] == data
            self.add(key, data, headers["Content-Type"])

        def serve(self, env, start):
            def reply(status, body=b"", mime="application/octet-stream"):
                start(status, [("Content-Length", str(len(body))), ("Content-Type", mime),
                               ("Cache-Control", "private, no-store")])
                return [body]

            grant = self.grants.get(env["PATH_INFO"])
            if not grant or grant[0] != env["REQUEST_METHOD"] or monotonic() >= grant[2]:
                return reply("403 Forbidden")
            method, key, _, headers = grant
            if method == "GET":
                if key not in self.objects:
                    return reply("404 Not Found")
                return reply("200 OK", *self.objects[key])
            if (method != "PUT" or env.get("CONTENT_TYPE") != headers.get("Content-Type")
                    or env.get("HTTP_X_OSS_OBJECT_ACL") != "private"):
                return reply("403 Forbidden")
            size = int(env.get("CONTENT_LENGTH") or 0)
            if not 0 < size <= 128 * 1024 * 1024:
                return reply("413 Payload Too Large")
            data = env["wsgi.input"].read(size)
            if len(data) != size:
                return reply("400 Bad Request")
            self.add(key, data, env["CONTENT_TYPE"])
            return reply("200 OK")

    return LoopbackBucket()


def run(options):
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"
    import django
    django.setup()
    from django.conf import settings
    from django.contrib.auth import get_user_model
    from django.core.management import call_command
    from django.core.wsgi import get_wsgi_application
    from django.utils import timezone
    from rest_framework_simplejwt.tokens import AccessToken

    from hiking_records.models import PendingActivitySnapshot
    from hiking_records.pending_snapshots import process
    from hiking_records.photo_assets import RUNNABLE, HikingPhotoAsset, render_photo
    from hiking_routes.models import RoutePublicationJob
    from hiking_routes.publication_jobs import EXECUTABLE, process_job

    if settings.DATABASES["default"]["NAME"] != ":memory:" or settings.CELERY_BROKER_URL != "memory://":
        raise RuntimeError("Requires isolated test settings")
    settings.ALIYUN_OSS_BUCKET = "loopback-test"
    settings.ALIYUN_ACCESS_KEY_ID = settings.ALIYUN_ACCESS_KEY_SECRET = ""
    settings.HIKING_OSS_ENV = "test"
    settings.ALLOWED_HOSTS = ["127.0.0.1"]
    call_command("migrate", run_syncdb=True, verbosity=0)
    bucket = make_bucket()
    app = get_wsgi_application()

    def handle(env, start):
        if env["PATH_INFO"].startswith("/oss/"):
            return bucket.serve(env, start)
        return app(env, start)

    with (
        patch("oss2.Bucket", side_effect=AssertionError("Remote OSS disabled")),
        patch("hiking_records.storage.bucket_for_upload", return_value=bucket),
        patch("hiking_routes.publication_files.bucket_for_upload", return_value=bucket),
        make_server("127.0.0.1", 0, handle) as server,
    ):
        server.timeout = .25
        bucket.origin = f"http://127.0.0.1:{server.server_port}"
        author = get_user_model().objects.create_user("fixture-author")
        token = AccessToken.for_user(author)
        token.set_exp(lifetime=timedelta(hours=4))
        destination = add_park(options)
        payload = {
            "HIKING_ROUTES_E2E_URL": bucket.origin + "/",
            "HIKING_ROUTES_E2E_AUTHOR_TOKEN": str(token),
            "HIKING_ROUTES_E2E_DESTINATION": str(destination.uuid),
        }
        with os.fdopen(os.open(options.output, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w") as fp:
            json.dump(payload, fp)
        print("Fixture ready", bucket.origin, destination.name, flush=True)
        workers = (
            (PendingActivitySnapshot, ["pending"], process),
            (HikingPhotoAsset, RUNNABLE, render_photo),
            (RoutePublicationJob, EXECUTABLE, process_job),
        )
        try:
            while True:
                server.handle_request()
                for model, states, worker in workers:
                    due = model.objects.filter(state__in=states, next_at__lte=timezone.now())
                    for pk in list(due.values_list("pk", flat=True)):
                        worker(pk)
                        print(model.__name__, pk, model.objects.get(pk=pk).state, flush=True)
        finally:
            options.output.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--lon", type=float, default=117.149)
    parser.add_argument("--lat", type=float, default=31.846)
    parser.add_argument("--radius", type=float, default=1300)
    parser.add_argument("--name", default="大蜀山森林公园")
    try:
        run(parser.parse_args())
    except KeyboardInterrupt:
        pass
