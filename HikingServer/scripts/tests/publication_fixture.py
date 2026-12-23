"""Disposable loopback Django with synthetic identities and per-run real OSS keys.

The fixture only accepts the generated test token. Its token has no meaning on
another server. Every signed PUT is registered for cleanup before replying.
"""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import signal
import sys
from time import perf_counter
from unittest.mock import patch
from uuid import uuid4
from wsgiref.simple_server import WSGIRequestHandler, make_server


class QuietHandler(WSGIRequestHandler):
    def log_message(self, *args):
        pass


@contextmanager
def fixture():
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    from scripts.hk31_oss_qa import isolated_oss

    with isolated_oss() as (client, track):
        import oss2
        from django.contrib.auth import get_user_model
        from hiking_server.wsgi import application as app
        from django.test import override_settings
        from hiking_records.models import HikingActivity
        from hiking_routes.models import Destination
        author = get_user_model().objects.get(username="oss-qa")
        from rest_framework_simplejwt.tokens import AccessToken
        token = str(AccessToken.for_user(author))
        park = Destination.objects.create(name="测试公园", region_code="340104", center_lon=117.149,
                                          center_lat=31.846, status="published", revision=1)
        activity = HikingActivity.objects.create(uuid=uuid4(), owner=author, status="finished", sync_revision=1)
        original = oss2.Bucket.sign_url

        def grant(bucket, method, key, *args, **kwargs):
            url = original(bucket, method, key, *args, **kwargs)
            if method == "PUT":
                track(url)
            return url


        def serve(env, start):
            path = env["PATH_INFO"]
            read = env["REQUEST_METHOD"] == "GET" or path.endswith("/file-links/")
            if not path.startswith("/api/v1/hiking/") or (not read and env.get("HTTP_AUTHORIZATION") != "Bearer " + token):
                start("403 Forbidden", [])
                return [b""]
            begin = perf_counter()
            result = app(env, start)
            if env["REQUEST_METHOD"] == "POST" and path.endswith(("/route-file-uploads/", "/route-publications/")):
                print("HK23", path.rsplit("/", 2)[1], result.status_code,
                      round((perf_counter() - begin) * 1000, 1), "ms", flush=True)
            return result

        with override_settings(ALLOWED_HOSTS=["127.0.0.1"]), patch.object(oss2.Bucket, "sign_url", grant), \
                make_server("127.0.0.1", 0, serve, handler_class=QuietHandler) as server:
            yield server, {
                "HIKING_ROUTES_E2E_URL": f"http://127.0.0.1:{server.server_port}/",
                "HIKING_ROUTES_E2E_AUTHOR_TOKEN": token,
                "HIKING_ROUTES_E2E_ACTIVITY": str(activity.uuid),
                "HIKING_ROUTES_E2E_DESTINATION": str(park.uuid),
            }


def main(output):
    running = True

    def finish(*args):
        nonlocal running
        running = False
    signal.signal(signal.SIGTERM, finish)
    signal.signal(signal.SIGINT, finish)
    with fixture() as (server, env):
        with os.fdopen(os.open(output, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w") as fp:
            json.dump(env, fp)
        try:
            print("Fixture ready", flush=True)
            server.timeout = .25
            while running:
                server.handle_request()
        finally:
            output.unlink(missing_ok=True)


if __name__ == "__main__":
    main(Path(sys.argv[1]))
