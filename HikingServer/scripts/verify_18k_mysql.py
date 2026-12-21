"""Exercise the real migration chain, HTTP views and concurrency in a private MySQL instance."""

import os
import secrets
import subprocess
import sys
import tempfile
import time
from datetime import timedelta
from pathlib import Path
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
MYSQL = Path(os.getenv("MYSQL_HOME", "/usr/local/mysql"))


def check_http():
    """Use a real local ASGI listener and JWTs issued only by this disposable process."""
    import json
    import socket
    import threading
    from http.client import HTTPConnection

    import uvicorn
    from django.contrib.auth import get_user_model
    from rest_framework_simplejwt.tokens import AccessToken

    from hiking_server.asgi import application
    from map_chat.models import Message, Room

    room = Room.objects.get(type="destination", destination__name="合成压测")
    authors = Message.objects.filter(room=room).values("author__user_id")
    viewer, peer = get_user_model().objects.filter(pk__in=authors).order_by("pk")[:2]
    target = Message.objects.filter(room=room, author__user=peer).first().author
    token = str(AccessToken.for_user(viewer))

    def request(path, body=None):
        client = HTTPConnection("127.0.0.1", port, timeout=10)
        try:
            client.request(
                "POST" if body else "GET",
                "/api/v1/hiking/map-chat/" + path,
                json.dumps(body) if body else None,
                {
                    "Authorization": "Bearer " + token,
                    "Content-Type": "application/json",
                },
            )
            response = client.getresponse()
            if response.status != 200:
                raise AssertionError(f"HTTP {response.status} on {path.split('/')[-2]}")
            return json.loads(response.read())["data"]
        finally:
            client.close()

    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
        server = uvicorn.Server(
            uvicorn.Config(
                application, lifespan="off", access_log=False, log_level="error"
            )
        )
        thread = threading.Thread(
            target=server.run, kwargs={"sockets": [listener]}, daemon=True
        )
        thread.start()
        try:
            for _ in range(100):
                if server.started:
                    break
                time.sleep(0.05)
            else:
                raise TimeoutError("Local ASGI startup timed out")
            card = request(f"rooms/{room.uuid}/authors/{target.public_uuid}/card/")
            if not card.get("contact_token"):
                raise AssertionError("Missing contact token")
            initial = request(
                "inbox/sync/", {"mode": "bootstrap", "request_id": str(uuid4())}
            )
            request(
                "inbox/sync/",
                {
                    "mode": "delta",
                    "token": initial["next_token"],
                    "request_id": str(uuid4()),
                },
            )
            request("friends/")
            print(
                "JWT + ASGI card, inbox bootstrap/delta and contacts passed", flush=True
            )
        finally:
            server.should_exit = True
            thread.join(timeout=10)


def verify(socket):
    os.environ["PYTHON_DOTENV_DISABLED"] = "1"
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"
    sys.path.insert(0, str(ROOT))
    from hiking_server import test_settings as config

    config.DATABASES = {
        "default": {
            "ENGINE": "django.db.backends.mysql",
            "HOST": str(socket),
            "USER": "root",
            "PASSWORD": "",
            "NAME": "im_check",
            "OPTIONS": {"charset": "utf8mb4"},
        }
    }
    config.ALLOWED_HOSTS = ["testserver", "localhost", "127.0.0.1"]
    config.MIGRATION_MODULES = {}
    config.IM_ALLOW_BENCHMARK = True
    config.SECRET_KEY = secrets.token_urlsafe(48)
    config.SIMPLE_JWT = {**config.SIMPLE_JWT, "SIGNING_KEY": config.SECRET_KEY}
    import django

    django.setup()

    from django.conf import settings
    from django.core.management import call_command
    from django.db import connection
    from django.db.migrations.executor import MigrationExecutor
    from django.test.utils import get_runner
    from django.utils.timezone import now

    if connection.settings_dict["HOST"] != str(socket) or connection.vendor != "mysql":
        raise RuntimeError("Disposable database required")
    old = (
        MigrationExecutor(connection)
        .migrate(
            [
                ("map_chat", "0006_account_inbox_journal"),
                ("hiking_routes", "0016_simple_profile_visibility"),
            ]
        )
        .apps
    )
    from map_chat.schema_checks import schema_mismatches

    missing = " ".join(schema_mismatches())
    for column in (
        "sent_ordinary",
        "mute_preference",
        "dialogue_opened_at",
        "created_at",
    ):
        if column not in missing:
            raise AssertionError(f"Preflight missed original column drift: {column}")

    def objects(name):
        return old.get_model("map_chat", name).objects

    a, b, c = [
        old.get_model(settings.AUTH_USER_MODEL).objects.create(username=f"fixture-{i}")
        for i in range(3)
    ]
    old.get_model("hiking_routes", "HikingFollow").objects.create(
        follower_id=a.pk, target_id=b.pk
    )
    for peer in (b, c):
        pair = objects("Pair").create(
            user_low_id=a.pk, user_high_id=peer.pk, friend_state="friends"
        )
        room = objects("Room").create(
            type="direct", pair=pair, state="open", timezone="Asia/Shanghai"
        )
        for seq, user in enumerate((a, peer), 1):
            author = objects("Author").create(room=room, user_id=user.pk)
            objects("DmQuota").create(pair=pair, sender_id=user.pk, used=1)
            objects("Inbox").create(
                room=room, user_id=user.pk, folder="main", muted=seq == 1
            )
            objects("Message").create(
                room=room,
                author=author,
                client_message_id=uuid4(),
                request_hash="test",
                kind="text",
                entry_kind="text",
                state="published",
                published_at=now(),
                expires_at=now() + timedelta(days=1),
                publish_seq=seq,
                extension={"outing": {"id": "test"}} if user.pk == c.pk else None,
            )
    call_command("migrate", interactive=False, verbosity=0)
    call_command("check_im_schema")
    from hiking_routes.models import HikingFollow
    from map_chat.models import DmQuota, Inbox, Message, Pair

    if not (
        Pair.objects.get(user_high_id=b.pk).dialogue_opened_at
        and not Pair.objects.get(user_high_id=c.pk).dialogue_opened_at
        and Message.objects.count() == 4
        and DmQuota.objects.filter(sent_ordinary=True).count() == 3
        and Inbox.objects.filter(mute_preference="mute").count() == 2
        and HikingFollow.objects.get().created_at
    ):
        raise AssertionError(
            "Migration broke the dialogue, invitation, mute or follow fixture"
        )
    print("MySQL upgrade fixture passed", flush=True)
    call_command("im_loadcheck")
    check_http()
    errors = get_runner(settings)(verbosity=1, interactive=False).run_tests(
        ["map_chat", "hiking_plans", "hiking_routes.test_profiles"]
    )
    if errors:
        raise SystemExit(1)


def main():
    # Never use an existing socket, developer DB, service credentials or shared Redis.
    with tempfile.TemporaryDirectory(prefix="hk18k-", dir="/tmp") as tmp:
        socket = Path(tmp) / "test.sock"
        args = [
            str(MYSQL / "bin/mysqld"),
            "--no-defaults",
            f"--basedir={MYSQL}",
            f"--datadir={tmp}/data",
            f"--log-error={tmp}/mysql.log",
        ]
        subprocess.run([*args, "--initialize-insecure"], check=True)
        server = subprocess.Popen(
            [
                *args,
                "--skip-networking",
                "--mysqlx=0",
                f"--socket={socket}",
                f"--pid-file={tmp}/server.pid",
                "--skip-log-bin",
                "--innodb-flush-log-at-trx-commit=2",
            ]
        )
        try:
            for _ in range(200):
                if server.poll() is not None:
                    raise RuntimeError("Disposable MySQL failed to start")
                if (
                    socket.exists()
                    and subprocess.run(
                        [
                            str(MYSQL / "bin/mysql"),
                            "--no-defaults",
                            "-uroot",
                            f"--socket={socket}",
                            "-e",
                            "CREATE DATABASE im_check CHARACTER SET utf8mb4",
                        ],
                        check=False,
                    ).returncode
                    == 0
                ):
                    break
                time.sleep(0.1)
            else:
                raise TimeoutError("Disposable MySQL startup timed out")
            verify(socket)
        finally:
            server.terminate()
            server.wait()


if __name__ == "__main__":
    main()
