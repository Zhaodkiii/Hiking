"""HK-30 restart and recovery checks. Run with .venv/bin/python scripts/verify_hk30_recovery.py.

Only temporary databases and private Unix sockets are used. The provider test double
sends a single marker to a local socket. No Apple credentials or live services.
"""

import json
import os
import socket
import sqlite3
import subprocess
import sys
import time
from contextlib import contextmanager
from datetime import timedelta
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
from uuid import uuid4
from wsgiref.simple_server import WSGIRequestHandler, WSGIServer

import httpx
from redis import Redis

BASE = Path(__file__).resolve().parents[1]


def block_network(event, args):
    if (
        event in {"socket.connect", "socket.bind", "socket.sendto"}
        and args[0].family != socket.AF_UNIX
    ):
        raise RuntimeError("Only temporary Unix sockets are allowed")


def wait_until(test):
    deadline = time.monotonic() + 25
    while not test():
        if time.monotonic() > deadline:
            raise TimeoutError(test.__name__)
        time.sleep(0.05)


def configure(directory):
    sys.path[:0] = [str(directory), str(BASE)]
    url = "redis+socket://" + str(directory / "broker.sock")
    os.environ.update(
        DJANGO_SETTINGS_MODULE="recovery_settings",
        PYTHON_DOTENV_DISABLED="1",
        PYTHONPATH=str(directory),
        CELERY_BROKER_URL=url,
        CELERY_RESULT_BACKEND="cache+memory://",
        PUSH_EXTERNAL_ENABLED="false",
        APNS_AUTH_KEY_PATH="",
    )
    import django

    django.setup()
    from django.conf import settings

    from hiking_server.celery import app

    assert settings.DATABASES["default"]["NAME"] == str(directory / "domain.sqlite3")
    assert settings.DATABASES["default"]["ENGINE"] == "django.db.backends.sqlite3"
    assert not settings.APNS_AUTH_KEY_PATH and not settings.PUSH_EXTERNAL_ENABLED
    assert app.conf.broker_url == url


def worker(directory, mode):
    from unittest.mock import patch

    from django.test import override_settings

    from accounts.infrastructure.apns_provider import APNsProvider, Result
    from hiking_server.celery import app
    from push_core import dispatch

    original = dispatch._prepare

    def prepare(pk, lease):
        if mode == "leased":
            (directory / "leased").touch()
            time.sleep(60)
            raise RuntimeError("Test controller lost")
        return original(pk, lease)

    def transport(**_kwargs):
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as sock:
            sock.sendto(b"attempt", str(directory / "provider.sock"))
        if mode == "sending":
            (directory / "sending").touch()
            time.sleep(60)
            raise RuntimeError("Test controller lost")
        return Result(200)

    with patch.object(APNsProvider, "send", side_effect=transport), patch.object(
        dispatch, "_prepare", prepare
    ), override_settings(PUSH_EXTERNAL_ENABLED=True):
        app.worker_main(
            [
                "worker",
                "--pool=solo",
                "--without-gossip",
                "--without-mingle",
                "--without-heartbeat",
                "--loglevel=INFO",
                "--queues=notification.chat,notification.transactional",
            ]
        )


@contextmanager
def process(command, log):
    with log.open("ab") as stream:
        child = subprocess.Popen(
            command, cwd=BASE, stdout=stream, stderr=stream, stdin=subprocess.PIPE
        )
        try:
            yield child
        finally:
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(6)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()


def spawn(directory, mode):
    return process(
        [sys.executable, str(Path(__file__).resolve()), str(directory), mode],
        directory / "test-process.log",
    )


@contextmanager
def broker(directory):
    path = directory / "broker.sock"
    path.unlink(missing_ok=True)
    command = [
        "redis-server",
        "--port",
        "0",
        "--unixsocket",
        str(path),
        "--unixsocketperm",
        "700",
        "--save",
        "",
        "--appendonly",
        "no",
        "--dir",
        str(directory),
    ]
    with process(command, directory / "broker.log") as child:
        wait_until(path.exists)
        with Redis(unix_socket_path=str(path)) as redis:
            assert child.poll() is None and redis.ping()
            yield redis


class UnixWSGI(WSGIServer):
    address_family = socket.AF_UNIX

    def server_bind(self):
        self.socket.bind(self.server_address)
        self.server_name = "testserver"
        self.server_port = 80
        self.setup_environ()

    def get_request(self):
        channel, _ = self.socket.accept()
        return channel, ("127.0.0.1", 0)


class Handler(WSGIRequestHandler):
    def log_message(self, *_args):
        pass


@contextmanager
def http(directory, hold_reply=False):
    from django.core.wsgi import get_wsgi_application

    path = directory / "domain.sock"
    with UnixWSGI(str(path), Handler) as server:
        app = get_wsgi_application()

        def handle(environ, start_response):
            response = app(environ, start_response)
            if hold_reply and environ["PATH_INFO"].endswith("/notifications/actions/"):
                (directory / "reply_committed").touch()
                wait_until((directory / "reply_released").exists)
            return response

        server.set_app(handle)
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield
        finally:
            server.shutdown()
            thread.join()
    path.unlink(missing_ok=True)


def http_client(directory, access):
    return httpx.Client(
        transport=httpx.HTTPTransport(uds=str(directory / "domain.sock")),
        base_url="http://testserver/api/v1/",
        headers={"Authorization": "Bearer " + access},
        trust_env=False,
    )


def request(client, path, data=None, method="POST", code=200, key=None):
    response = client.request(
        method, path, json=data, headers={"Idempotency-Key": key or str(uuid4())}
    )
    assert response.status_code == code, (path, response.status_code)
    if code < 400:
        return response.json()["data"]


def install(user):
    from django.conf import settings

    from accounts.services.device_session_service import DeviceSessionService

    device = str(uuid4())
    auth = DeviceSessionService.activate_and_issue_tokens(
        user=user, bundle_id=settings.APNS_TOPIC, device_id=device
    )
    return device, auth["access_token"]


def bind(client, installation):
    from django.conf import settings

    payload = {
        "installation_id": installation,
        "environment": "sandbox",
        "topic": settings.APNS_TOPIC,
        "client_build": "recovery",
        "registration_rev": "1",
        "permission": "authorized",
        "capabilities": {"alert": "enabled", "badge": "enabled"},
        "token_hex": uuid4().hex * 2,
    }
    return request(client, "notifications/endpoints/current/", payload, "PUT")


def outbox(directory, sender, reader):
    from django.db import transaction
    from django.utils.timezone import now
    from rest_framework.test import APIClient

    from hiking_server.celery import app
    from map_chat.models import Message, Room
    from map_chat.relationships import lock_pair
    from push_core.dispatch import retry
    from push_core.events import emit
    from push_core.models import Attempt, Delivery, Notice

    def service():
        n = emit(
            "account.security",
            user_id=reader.pk,
            key=str(uuid4()),
            source_id=str(uuid4()),
            source_type="service",
        )
        return Delivery.objects.get(notice=n).pk

    def scan(task="pump"):
        app.send_task("push_core.tasks." + task, ignore_result=True)

    def status(pk, state):
        return Delivery.objects.filter(pk=pk, status=state).exists()

    def run_task(pk, state, task="pump"):
        with spawn(directory, "consumer"):
            scan(task)
            wait_until(lambda: status(pk, state))

    pair = lock_pair(sender, reader)
    pair.dialogue_opened_at = now()
    pair.save()
    room = Room.objects.create(
        pair=pair, type="direct", state="open", timezone="Asia/Shanghai"
    )
    path = f"hiking/map-chat/rooms/{room.uuid}/messages/"
    _, author = install(sender)
    installation, access = install(reader)
    with http(directory), http_client(directory, access) as b:
        bind(b, installation)
    # The rollback assertion deliberately runs on the same ORM connection as the write.
    a = APIClient()
    a.credentials(HTTP_AUTHORIZATION="Bearer " + author)

    def send():
        key = str(uuid4())
        response = a.post(
            "/api/v1/" + path,
            {"kind": "text", "client_message_id": key, "body": "fixture"},
            format="json",
            HTTP_IDEMPOTENCY_KEY=key,
        )
        assert response.status_code == 201

    with broker(directory) as redis:
        assert redis.ping()
    assert not (directory / "broker.sock").exists()
    with transaction.atomic():
        send()
        assert Notice.objects.count() == 1
        transaction.set_rollback(True)
    assert not (
        Message.objects.exists() or Notice.objects.exists() or Delivery.objects.exists()
    )
    send()
    first = Delivery.objects.get()
    assert first.status == "waiting" and first.attempts == 0
    with http(directory), http_client(directory, access) as b:
        assert len(request(b, path, method="GET")["items"]) == 1
    with broker(directory), socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as channel:
        channel.bind(str(directory / "provider.sock"))
        channel.settimeout(2)
        wait_until(lambda: first.next_at <= now())
        run_task(first.pk, "accepted", "pump_chat")
        assert channel.recv(100) == b"attempt" and Attempt.objects.count() == 1
        print(
            "T17 PASS: broker stopped, rollback=0, committed=1, readable before restart, recovered attempts=1",
            flush=True,
        )
        for phase, final in [("leased", "accepted"), ("sending", "unknown")]:
            pk = service()
            with spawn(directory, phase) as child:
                scan()
                wait_until((directory / phase).exists)
                assert status(pk, phase)
                if phase == "sending":
                    assert channel.recv(100) == b"attempt"
                child.kill()
                child.wait()
            # Accelerate the expiry only in this disposable database.
            Delivery.objects.filter(pk=pk).update(
                lease_until=now() - timedelta(seconds=1)
            )
            run_task(pk, final)
            if phase == "leased":
                assert channel.recv(100) == b"attempt"
            assert not retry(pk)
            assert Attempt.objects.filter(delivery_id=pk).count() == 1
        channel.setblocking(False)
        try:
            channel.recv(100)
        except BlockingIOError:
            pass
        else:
            raise AssertionError("Unexpected duplicate transport write")
        print(
            "T18 PASS: SIGKILL leased -> accepted once, SIGKILL after socket write -> unknown, no retry",
            flush=True,
        )
    return access, first, room


@contextmanager
def cache(directory):
    # Protocol-level client fixture, distinct from the Swift application.
    conn = sqlite3.connect(directory / "client.sqlite3")
    try:
        with conn:
            yield conn
    finally:
        conn.close()


def save_page(db, page, *, older=False):
    db.executemany(
        "INSERT OR REPLACE INTO item(id,rev) VALUES (?,?)",
        [(item["id"], item["revision"]) for item in page["items"]],
    )
    # A historical page must not replace the bootstrap watermark. Equivalent
    # snapshots can have different signatures when signed in different seconds.
    if older:
        return
    db.execute(
        "INSERT OR REPLACE INTO meta(name,value) VALUES ('delta',?)",
        (page["delta_cursor"],),
    )


def list_pages(client):
    result = []
    args = {"mode": "bootstrap", "page_size": 100}
    while True:
        page = request(client, "notifications/sync/", args)
        result.append(page)
        if not page["has_more"]:
            return result
        assert len(result) < 32
        args = {"mode": "older", "page_size": 100, "cursor": page["next_cursor"]}


def rebuild_incomplete(directory):
    with cache(directory) as db:
        db.execute("DELETE FROM item")
        page = json.load(sys.stdin)
        save_page(db, page)
        assert db.execute("SELECT COUNT(*) FROM item").fetchone()[0] == 100
        (directory / "rebuilding").touch()
        time.sleep(60)
        raise RuntimeError("Test controller lost")


def reload_fixture(directory):
    from django.contrib.auth import get_user_model
    from django.utils.timezone import now

    from push_core.events import emit
    from push_core.models import Clock, Intent, Notice

    user = get_user_model().objects.create_user(username=str(uuid4()))
    _, access = install(user)
    intents = [
        Intent(
            key=str(uuid4()),
            scene="system.announcement",
            source_type="service",
            source_id=str(uuid4()),
            expires_at=now() + timedelta(days=1),
        )
        for _ in range(2000)
    ]
    Intent.objects.bulk_create(intents)
    Clock.objects.create(user=user, seq=len(intents))
    Notice.objects.bulk_create(
        [
            Notice(
                user=user,
                intent=intent,
                group="system",
                seq=i,
                title="fixture",
                summary="fixture",
            )
            for i, intent in enumerate(intents, 1)
        ]
    )
    with http(directory), http_client(directory, access) as client, cache(
        directory
    ) as db:
        db.executescript("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE item(id TEXT PRIMARY KEY,rev INTEGER);
            CREATE TABLE meta(name TEXT PRIMARY KEY,value TEXT);
            CREATE TABLE pending(id TEXT PRIMARY KEY,target TEXT);
        """)
        pages = list_pages(client)
        assert len(pages) == 20
        for index, page in enumerate(pages):
            save_page(db, page, older=index > 0)
        assert db.execute("SELECT COUNT(*) FROM item").fetchone()[0] == 2000
        anchor = pages[10]["items"][0]["id"]
        db.execute("INSERT INTO meta VALUES ('anchor',?)", (anchor,))
        etag = client.get("notifications/counters/").headers["ETag"]
        cursor = pages[0]["delta_cursor"]
    assert not (directory / "domain.sock").exists()
    started = time.perf_counter()
    for _ in range(10):
        with cache(directory) as db:
            assert db.execute("SELECT count(*) FROM item").fetchone()[0] == 2000
            assert (
                db.execute(
                    "SELECT id FROM item WHERE id=(SELECT value FROM meta WHERE name='anchor')"
                ).fetchone()[0]
                == anchor
            )
    elapsed = round((time.perf_counter() - started) * 1000, 2)
    with http(directory), http_client(directory, access) as client:
        sent = []
        client.event_hooks["request"].append(lambda req: sent.append(req.url.path))
        response = client.get(
            "notifications/counters/", headers={"If-None-Match": etag}
        )
        assert response.status_code == 304 and not response.content
        delta = request(
            client, "notifications/sync/", {"mode": "delta", "cursor": cursor}
        )
        assert not delta["items"] and not delta["tombstones"]
        assert len(sent) == 2
        print(
            f"T29 PASS: cached=2000, disconnected reopens=10 in {elapsed} ms, requests while offline=0, reconnect=304 + empty delta",
            flush=True,
        )
        op = str(uuid4())
        with cache(directory) as db:
            db.execute("INSERT INTO pending VALUES (?,?)", (op, anchor))
        request(
            client,
            "notifications/sync/",
            {"mode": "delta", "cursor": "expired"},
            code=410,
        )
        first = request(
            client, "notifications/sync/", {"mode": "bootstrap", "page_size": 100}
        )
        with spawn(directory, "rebuild") as child:
            child.stdin.write(json.dumps(first).encode())
            child.stdin.close()
            wait_until((directory / "rebuilding").exists)
            added = emit(
                "system.announcement",
                key=str(uuid4()),
                source_type="service",
                source_id=str(uuid4()),
                user_id=user.pk,
            )
            child.kill()
            child.wait()
        with cache(directory) as db:
            assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
            assert db.execute("SELECT COUNT(*) FROM item").fetchone()[0] == 2000
            assert (
                db.execute("SELECT value FROM meta WHERE name='delta'").fetchone()[0]
                == cursor
            )
            assert db.execute("SELECT * FROM pending").fetchone() == (op, anchor)
            db.execute("DELETE FROM item")
            page = first
            while True:
                save_page(db, page, older=page is not first)
                if not page["has_more"]:
                    break
                page = request(
                    client,
                    "notifications/sync/",
                    {"mode": "older", "cursor": page["next_cursor"], "page_size": 100},
                )
            delta = request(
                client,
                "notifications/sync/",
                {"mode": "delta", "cursor": first["delta_cursor"]},
            )
            assert [item["id"] for item in delta["items"]] == [str(added.id)]
            save_page(db, delta)
            assert db.execute("SELECT COUNT(*) FROM item").fetchone()[0] == 2001
        for _ in range(2):
            result = request(client, "notifications/read/", {"ids": [anchor]}, key=op)
            assert result["updated"] == 1
        assert Notice.objects.filter(user=user, read_at__isnull=False).count() == 1
        assert result["counters"]["service_unread"] == 2000
        print(
            "T30 PASS: HTTP 410, concurrent insert, SIGKILL mid-transaction, recovered 2000 + pending read, delta to 2001, replay applied once",
            flush=True,
        )


def reply_client(directory):
    access, body, key = json.load(sys.stdin)
    with http_client(directory, access) as client:
        request(client, "notifications/actions/", body, key=key)
        raise AssertionError(
            "Client should have been killed before receiving the response"
        )


def interrupted_reply(directory, access, delivery, room):
    from map_chat.models import Message
    from push_mobile.models import ActionReceipt

    op = str(uuid4())
    body = {
        "action": "reply",
        "action_ref": delivery.action_ref,
        "client_message_id": op,
        "text": "fixture reply",
    }
    with http(directory, hold_reply=True), spawn(directory, "reply") as client:
        client.stdin.write(json.dumps([access, body, op]).encode())
        client.stdin.close()
        wait_until((directory / "reply_committed").exists)
        assert Message.objects.filter(room=room, client_message_id=op).count() == 1
        client.kill()
        client.wait()
        (directory / "reply_released").touch()
    with http(directory), http_client(directory, access) as client:
        replay = request(client, "notifications/actions/", body, key=op)
        receipt = request(
            client,
            "notifications/actions/" + replay["operation_id"] + "/",
            method="GET",
        )
        assert (
            receipt["result"] == "succeeded"
            and receipt["receipt_ref"] == replay["receipt_ref"]
        )
        assert ActionReceipt.objects.filter(delivery=delivery).count() == 1
        assert Message.objects.filter(room=room, client_message_id=op).count() == 1
    print(
        "T41 PASS: SIGKILL after commit before HTTP reply, replayed operation and U18 receipt, exactly one persisted message",
        flush=True,
    )


def second_installation(directory, reader, access, sender, room):
    from push_core.models import Delivery, Notice
    from push_mobile.bridge import endpoints

    def write(client):
        key = str(uuid4())
        result = request(
            client,
            f"hiking/map-chat/rooms/{room.uuid}/messages/",
            {"kind": "text", "body": "fixture", "client_message_id": key},
            code=201,
            key=key,
        )
        return Notice.objects.get(intent__source_id=result["message_id"])

    install_b, access_b = install(reader)
    _, access_sender = install(sender)
    with http(directory), http_client(directory, access_b) as b:
        binding = bind(b, install_b)

    # The disconnected client cannot claim a foreground delivery.
    with http(directory), http_client(directory, access) as a, http_client(
        directory, access_sender
    ) as origin:
        incoming = write(origin)
        queued = Delivery.objects.filter(notice=incoming)
        assert queued.filter(status="waiting").count() == 2
        request(
            a,
            f"hiking/map-chat/rooms/{room.uuid}/me/",
            {"read_through": str(incoming.intent.meta["publish_seq"])},
            "PATCH",
        )
        assert queued.filter(status="cancelled", reason="read_elsewhere").count() == 2
        incoming.refresh_from_db()
        assert incoming.read_at is not None

    with http(directory), http_client(directory, access_b) as b:
        assert request(b, "notifications/counters/", method="GET")["chat_main"] == 0

    with http(directory), http_client(directory, access) as a:
        result = a.delete(
            "notifications/devices/" + binding["endpoint_id"] + "/",
            headers={
                "If-Match": '"' + binding["binding_rev"] + '"',
                "Idempotency-Key": str(uuid4()),
            },
        )
        assert result.status_code == 200
    with http(directory), http_client(directory, access_b) as b, http_client(
        directory, access_sender
    ) as origin:
        info = request(b, "notifications/diagnostics/", method="GET")
        assert info["reason"] == "disabled" and not info["binding_ready"]
        assert endpoints(reader.pk).count() == 1
        next_notice = write(origin)
        assert Delivery.objects.get(notice=next_notice).status == "waiting"
    print(
        "T43 PASS: two installs queued, A read cancels both, reconnect B=0, stop B leaves only A eligible",
        flush=True,
    )


def run(directory):
    config = directory / "recovery_settings.py"
    config.write_text(
        "from hiking_server.test_settings import *\n"
        f"DATABASES['default']['NAME']={str(directory/'domain.sqlite3')!r}\n"
        f"CELERY_BROKER_URL={'redis+socket://'+str(directory/'broker.sock')!r}\n"
        "CELERY_RESULT_BACKEND='cache+memory://'\n"
        "ALLOWED_HOSTS=['testserver']\n"
    )
    configure(directory)
    from django.contrib.auth import get_user_model
    from django.core.management import call_command

    call_command(
        "migrate", run_syncdb=True, interactive=False, verbosity=0, skip_checks=True
    )
    sender, reader = [
        get_user_model().objects.create_user(username=str(uuid4())) for _ in range(2)
    ]
    access, delivery, room = outbox(directory, sender, reader)
    interrupted_reply(directory, access, delivery, room)
    second_installation(directory, reader, access, sender, room)
    reload_fixture(directory)


if __name__ == "__main__":
    sys.addaudithook(block_network)
    if len(sys.argv) == 3:
        root = Path(sys.argv[1])
        assert root.parent == Path("/tmp") and root.name.startswith("hk30-drill-")
        if sys.argv[2] == "rebuild":
            rebuild_incomplete(root)
        elif sys.argv[2] == "reply":
            reply_client(root)
        else:
            configure(root)
            worker(root, sys.argv[2])
    else:
        with TemporaryDirectory(prefix="hk30-drill-", dir="/tmp") as tmp:
            run(Path(tmp))
