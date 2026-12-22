"""T064: SIGKILL a real Celery worker between sink commit and outbox acknowledgement.

No deployment values, bucket operations or external queues. All connections are
blocked, the broker is in-process, the outbox and sink use separate local DBs.
"""

import logging
import os
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def deny_network(event, args):
    if event in {"socket.connect", "socket.sendto"}:
        raise RuntimeError("This test is offline")


def setup(folder):
    sys.addaudithook(deny_network)
    os.environ.update(
        DJANGO_SETTINGS_MODULE="hiking_server.test_settings",
        PYTHON_DOTENV_DISABLED="1",
        CELERY_BROKER_URL="memory://",
        CELERY_RESULT_BACKEND="cache+memory://",
    )
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import django
    from django.conf import settings

    if settings.DATABASES["default"]["NAME"] != ":memory:":
        raise RuntimeError("Need isolated Django settings")
    settings.ALLOWED_HOSTS = ["testserver"]
    settings.ALIYUN_ACCESS_KEY_ID = settings.ALIYUN_ACCESS_KEY_SECRET = ""
    settings.DEBUG = False
    settings.CACHES = {
        key: {
            "BACKEND": "django.core.cache.backends.locmem.LocMemCache",
            "LOCATION": key,
        }
        for key in ("default", "map_chat")
    }
    settings.DATABASES = {
        "default": {
            "ENGINE": "django.db.backends.sqlite3",
            "NAME": str(folder / "source.sqlite"),
        }
    }
    settings.HIKING_CHANGE_CONSUMERS = {}
    settings.CELERY_BROKER_URL = "memory://"
    settings.CELERY_RESULT_BACKEND = "cache+memory://"
    settings.CELERY_TASK_ALWAYS_EAGER = False
    settings.CELERY_WORKER_ENABLE_REMOTE_CONTROL = False
    settings.CELERY_TASK_ROUTES = {}
    settings.HIKING_CATALOG_AUTHORITY_READY = True
    django.setup()


def receive(consumer, event):
    # A transaction at the sink determines whether an effect has already been
    # applied. The delivery attempt itself can and should be retried.
    root = Path.cwd()
    assert event["operation"] == "deny"
    with sqlite3.connect(root / "sink.sqlite") as db:
        pair = (consumer, event["event_id"])
        db.execute("INSERT INTO attempts VALUES(?,?)", pair)
        committed = db.execute("INSERT OR IGNORE INTO seen VALUES(?,?)", pair)
        if committed.rowcount:
            db.execute("INSERT INTO effects VALUES(?,?)", pair)
    if consumer == "north" and os.environ["HK31_CRASH"] == "yes":
        (root / "sink-committed").touch()
        while True:
            time.sleep(1)


def north(event):
    receive("north", event)


def south(event):
    receive("south", event)


CONSUMERS = {"north": "__main__.north", "south": "__main__.south"}


def worker():
    folder = Path.cwd()
    if (
        not (folder / "owned-by-hk31").is_file()
        or not (folder / "source.sqlite").is_file()
    ):
        raise RuntimeError("Missing local test database")
    setup(folder)
    from celery import signals
    from django.conf import settings

    from hiking_routes.tasks import deliver_catalog_changes
    from hiking_server.celery import app

    settings.HIKING_CHANGE_CONSUMERS = CONSUMERS
    assert app.conf.broker_url == "memory://" and not app.conf.task_always_eager

    @signals.worker_ready.connect(weak=False)
    def start(**kwargs):
        deliver_catalog_changes.delay()

    @signals.task_postrun.connect(weak=False)
    def done(sender, state, **kwargs):
        if sender.name == deliver_catalog_changes.name and state == "SUCCESS":
            (folder / "delivered").touch()

    app.worker_main(
        [
            "worker",
            "--pool=solo",
            "--concurrency=1",
            "--without-gossip",
            "--without-mingle",
            "--without-heartbeat",
            "--loglevel=WARNING",
            "--hostname=hk31@localhost",
        ]
    )


def run_child(folder, crash):
    marker = folder / ("sink-committed" if crash else "delivered")
    marker.unlink(missing_ok=True)
    env = {**os.environ, "HK31_CRASH": "yes" if crash else "no"}
    child = subprocess.Popen(
        [sys.executable, "-B", str(Path(__file__).resolve()), "--worker"],
        env=env,
        cwd=folder,
        stdout=subprocess.DEVNULL,
    )
    try:
        for _ in range(400):
            if marker.is_file():
                break
            if child.poll() is not None:
                raise RuntimeError(f"Worker exited early ({child.returncode})")
            time.sleep(0.05)
        else:
            raise TimeoutError("Timed out waiting for isolated worker")
        if crash:
            child.kill()
            assert child.wait(timeout=5) == -signal.SIGKILL
        else:
            child.terminate()
            child.wait(timeout=10)
    finally:
        if child.poll() is None:
            child.kill()
            child.wait(timeout=5)


def run(folder):
    (folder / "owned-by-hk31").touch()
    setup(folder)
    from django.core.management import call_command
    from django.test import Client, override_settings
    from django.utils import timezone

    from hiking_routes.models import CatalogDelivery, Route

    logging.disable(logging.CRITICAL)
    call_command("migrate", run_syncdb=True, verbosity=0, interactive=False)
    call_command("seed_hiking_routes", "--demo")
    with sqlite3.connect(folder / "sink.sqlite") as db:
        db.executescript("""
        CREATE TABLE attempts(consumer TEXT, event TEXT);
        CREATE TABLE seen(consumer TEXT, event TEXT, PRIMARY KEY(consumer,event));
        CREATE TABLE effects(consumer TEXT, event TEXT);
        """)
    route = Route.objects.filter(status="published", destination__isnull=False).first()
    client = Client()
    path = f"/api/v1/hiking/routes/{route.uuid}/"
    tag = client.get(path)["ETag"]
    assert client.get(path, HTTP_IF_NONE_MATCH=tag).status_code == 304
    with override_settings(HIKING_CHANGE_CONSUMERS=CONSUMERS):
        route.status = "withdrawn"
        route.save()

    def denied():
        r = client.get(path, HTTP_IF_NONE_MATCH=tag)
        assert (
            r.status_code == 404
            and "ETag" not in r
            and "no-store" in r["Cache-Control"]
        )

    denied()
    assert CatalogDelivery.objects.filter(state="queued").count() == 2
    run_child(folder, True)
    denied()
    task = CatalogDelivery.objects.get(consumer="north")
    assert task.state == "sending" and task.lease and task.attempts == 1
    assert task.next_at > timezone.now()
    old_lease = task.lease
    # Another worker may finish the other region, but cannot steal an unexpired lease.
    run_child(folder, False)
    denied()
    task.refresh_from_db()
    assert task.state == "sending" and task.lease == old_lease and task.attempts == 1
    assert CatalogDelivery.objects.get(consumer="south").state == "sent"
    with sqlite3.connect(folder / "sink.sqlite") as db:
        assert db.execute("SELECT count(*) FROM attempts").fetchone() == (2,)
    if "--real-lease" in sys.argv:
        time.sleep(max(0, (task.next_at - timezone.now()).total_seconds()) + 0.05)
    else:
        # Accelerate only the deadline in the isolated DB.
        CatalogDelivery.objects.filter(pk=task.pk).update(next_at=timezone.now())
    run_child(folder, False)
    denied()
    assert CatalogDelivery.objects.filter(state="sent", lease=None).count() == 2
    task.refresh_from_db()
    assert task.attempts == 2
    with sqlite3.connect(folder / "sink.sqlite") as db:
        assert db.execute("SELECT count(*) FROM attempts").fetchone() == (3,)
        assert db.execute("SELECT count(*) FROM effects").fetchone() == (2,)
        assert db.execute(
            "SELECT count(DISTINCT consumer) FROM effects"
        ).fetchone() == (2,)
        assert db.execute("SELECT count(DISTINCT event) FROM effects").fetchone() == (
            1,
        )
    size = sum(f.stat().st_size for f in folder.iterdir())
    print(
        f"PASS T064: SIGKILL after commit; lease respected, two fresh Celery workers; 3 attempts, 2 effects, 2 sent; old-tag 404 before/after crash and recovery; workspace={size} B"
    )


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Assertions required for acceptance")
    if sys.argv[1:] == ["--worker"]:
        worker()
    else:
        with tempfile.TemporaryDirectory(prefix="hk31-crash-") as directory:
            run(Path(directory))
