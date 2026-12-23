"""Opt-in iOS round trip. Isolated Django users, real private OSS PUT/GET, scoped cleanup.

Run with HikingServer/.venv/bin/python from the server checkout. The caller selects
a prebuilt simulator test bundle. Only the iOS test generates and uploads images.
"""
import argparse
import json
import logging
import os
import plistlib
import re
import secrets
import subprocess
import sys
import tempfile
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from unittest.mock import patch
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]


def cleanup(keys, bucket):
    """Only delete keys allocated to this run. Keep a private recovery list on failure."""
    pending = set(keys)
    with tempfile.NamedTemporaryFile(mode="w", prefix="hk-chat-test-", suffix=".json", delete=False) as file:
        json.dump(sorted(pending), file)
        manifest = Path(file.name)
    try:
        for attempt in range(5):
            if not pending:
                break
            if attempt:
                time.sleep(2 ** (attempt - 1))
            client = None
            for key in sorted(pending):
                if not re.fullmatch(r"hiking/im/(staging/[a-f0-9]{32}|rendered/[a-f0-9]{32}\.jpg)", key):
                    continue
                try:
                    if client is None:
                        client = bucket()
                    if client.delete_object(key).status == 204:
                        pending.remove(key)
                except Exception:
                    client = None
        if pending:
            raise RuntimeError("Check test object cleanup")
    finally:
        print("OSS_CHAT_CLEANUP", len(keys), "errors", len(pending))
        if pending:
            with tempfile.NamedTemporaryFile(mode="w", dir=manifest.parent, delete=False) as file:
                json.dump(sorted(pending), file)
            os.replace(file.name, manifest)
            print("Pending test keys in private file", manifest)
        else:
            manifest.unlink()


def run(args):
    from dotenv import dotenv_values
    sys.path.insert(0, str(ROOT))
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"
    import django
    from django.conf import settings
    from django.core.management import call_command
    from django.contrib.auth import get_user_model
    from django.db import transaction
    from django.test import TestCase, override_settings

    db = settings.DATABASES["default"]
    if db["NAME"] != ":memory:" or db["ENGINE"] != "django.db.backends.sqlite3" or settings.CELERY_BROKER_URL != "memory://":
        raise RuntimeError("Isolated settings required")
    django.setup()
    logging.disable(logging.CRITICAL)
    from map_chat.test_chat import Base, public
    from map_chat.media import process, bucket, cleanup_objects
    from map_chat.models import Media

    env = {**dotenv_values(ROOT / ".env"), **os.environ}
    credentials = {k: env[k] for k in (
        "ALIYUN_ACCESS_KEY_ID", "ALIYUN_ACCESS_KEY_SECRET", "ALIYUN_OSS_ENDPOINT",
        "ALIYUN_OSS_REGION", "ALIYUN_OSS_BUCKET")}
    if not re.fullmatch(r"https://oss-" + re.escape(credentials["ALIYUN_OSS_REGION"]) + r"\.aliyuncs\.com/?",
                        credentials["ALIYUN_OSS_ENDPOINT"]):
        raise RuntimeError("Unexpected endpoint")
    call_command("migrate", run_syncdb=True, verbosity=0, interactive=False, stdout=sys.stderr)

    class Case(Base, TestCase):
        pass

    case = Case()
    token = "/" + secrets.token_urlsafe(24) + "/"
    ids = {}
    discarded = set()
    counts = {"published": 0, "batch": 0, "full": 0}

    def track_discarded(oss, keys):
        # A timeout during rendition PUT can leave a key outside the database.
        discarded.update(keys)
        cleanup_objects(oss, keys)

    def dispatch(path, body):
        case.login(case.a)
        if path == "room/":
            return {"id": str(case.room.uuid)}
        if path == case.r + "media/" and len(ids) < 9:
            if body["bytes"] > 2097152 or body["mime"] != "image/jpeg":
                raise ValueError()
            # A destination timeline includes multiple participants. Each isolated
            # author sends at most three photos within the normal one-minute limit.
            sender = senders[len(ids) // 3]
            case.login(sender)
            grant = case.call(path, body)
            ids[grant["media_id"]] = sender
            return grant
        parts = path.strip("/").split("/")
        if len(parts) == 3 and parts[0] == "media" and parts[1] in ids and parts[2] == "complete":
            mid = parts[1]
            case.login(ids[mid])
            result = case.call(path, body, status=202)
            item = Media.objects.get(uuid=mid)
            # No Celery beat in this isolated transaction. Run its processing
            # lease recovery early, only after the synchronous worker returned.
            with patch("map_chat.media.cleanup_objects", track_discarded):
                for attempt in range(3):
                    process(item.pk, item.generation)
                    item.refresh_from_db()
                    if item.state != "processing" or attempt == 2:
                        break
                    print("OSS_CHAT_WORKER_RETRY", attempt + 1, flush=True)
                    time.sleep(2 ** attempt)
                    item.state = "uploaded"
                    item.generation += 1
                    item.save()
            if item.state != "ready":
                raise ValueError("Derivative not ready")
            packet = public()
            del packet["body"]
            packet.update(kind="image", media_ids=[mid])
            case.call(case.msg, packet, status=201)
            counts["published"] += 1
            return result
        case.login(case.b)
        if path == case.msg:
            return case.call(path)
        if path == "media/access-batch/" and set(body["media_ids"]) <= ids.keys():
            counts["batch"] += 1
            return case.call(path, body)
        if len(parts) == 3 and parts[0] == "media" and parts[1] in ids and parts[2] == "access":
            counts["full"] += 1
            return case.call(path, body)
        raise ValueError()

    class Bridge(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            path = urlsplit(self.path).path
            length = int(self.headers.get("Content-Length", 0))
            if not path.startswith(token) or not 0 <= length <= 8192:
                self.send_error(404)
                return
            try:
                data = dispatch(path[len(token):], json.loads(self.rfile.read(length) or b"{}"))
                payload = json.dumps(data).encode()
            except Exception as exc:
                print("QA endpoint failure", type(exc).__name__, getattr(exc, "status", ""),
                      "line", __import__("traceback").extract_tb(exc.__traceback__)[1].lineno, flush=True)
                self.send_error(503)
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

    products = args.products.resolve()
    (source,) = products.glob("HikingApp_*.xctestrun")
    config = plistlib.loads(source.read_bytes())
    with override_settings(**credentials, ALLOWED_HOSTS=["testserver"], IM_REQUIRE_MEDIA_V2=False), \
            HTTPServer(("127.0.0.1", 0), Bridge) as server, transaction.atomic():
        case.setUp()
        senders = [case.a, case.c, get_user_model().objects.create_user(username="qa3", first_name="qa3")]
        server.timeout = 0.35
        url = "http://127.0.0.1:" + str(server.server_port) + token
        for configuration in config["TestConfigurations"]:
            for target in configuration["TestTargets"]:
                target.setdefault("EnvironmentVariables", {})["HK_CHAT_OSS_TEST"] = url
        try:
            with tempfile.NamedTemporaryFile(dir=products, suffix=".xctestrun") as test:
                plistlib.dump(config, test)
                test.flush()
                command = ["xcodebuild", "test-without-building", "-xctestrun", test.name,
                           "-destination", "platform=iOS Simulator,id=" + args.device,
                           "-parallel-testing-enabled", "NO",
                           "-only-testing:HikingAppTests/ChatMediaRoundTripTests/testLiveTransferAndScroll"]
                with subprocess.Popen(command) as child:
                    try:
                        deadline = time.monotonic() + 420
                        while child.poll() is None and time.monotonic() < deadline:
                            server.handle_request()
                    finally:
                        if child.poll() is None:
                            child.terminate()
                print("OSS_CHAT_SUMMARY", counts)
                return child.returncode == 0 and counts == {"published": 8, "batch": 1, "full": 1}
        finally:
            keys = {k for row in Media.objects.filter(uuid__in=list(ids)).values_list(
                "source_key", "thumb_key", "display_key", "high_key") for k in row if k}
            transaction.set_rollback(True)
            cleanup(keys | discarded, bucket)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--products", type=Path, required=True)
    try:
        passed = run(parser.parse_args())
    except Exception as exc:
        print("QA failure", type(exc).__name__, "line", __import__("traceback").extract_tb(exc.__traceback__)[-1].lineno)
        passed = False
    raise SystemExit(0 if passed else 1)
