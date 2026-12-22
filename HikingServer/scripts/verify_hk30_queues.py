"""Exercise the real Celery routing table with a private Redis socket and temporary DB."""

import os
from pathlib import Path
import subprocess
import sys
import time
from tempfile import TemporaryDirectory

from redis import Redis


def verify(directory):
    base = Path(__file__).resolve().parents[1]
    socket = str(directory / "queue.sock")
    redis = Redis(unix_socket_path=socket)
    for _ in range(100):
        if Path(socket).exists() and redis.ping():
            break
        time.sleep(0.05)
    else:
        raise RuntimeError("Private Redis socket unavailable")
    url = "redis+socket://" + socket
    settings_file = directory / "queue_checks.py"
    settings_file.write_text(
        "from hiking_server.test_settings import *\n"
        f"DATABASES['default']['NAME'] = {str(directory / 'private.sqlite3')!r}\n"
        f"CELERY_BROKER_URL={url!r}\n"
        "CELERY_RESULT_BACKEND='cache+memory://'\n"
    )
    os.environ.update(
        DJANGO_SETTINGS_MODULE="queue_checks",
        CELERY_BROKER_URL=url,
        CELERY_RESULT_BACKEND="cache+memory://",
        PYTHONPATH=str(directory),
        PUSH_EXTERNAL_ENABLED="false",
        APNS_AUTH_KEY_PATH="",
    )
    sys.path[:0] = [str(directory), str(base)]
    import django

    django.setup()
    from django.conf import settings
    from django.core.management import call_command
    from hiking_server.celery import app

    assert settings.DATABASES["default"]["NAME"] == str(directory / "private.sqlite3")
    assert app.conf.broker_url == url and not settings.PUSH_EXTERNAL_ENABLED
    call_command(
        "migrate", run_syncdb=True, interactive=False, verbosity=0, skip_checks=True
    )
    tasks = {
        k: v["queue"]
        for k, v in settings.CELERY_TASK_ROUTES.items()
        if k.startswith(("push_core.", "push_admin."))
    }
    assert len(tasks) == 7
    for name in tasks:
        app.send_task(name, ignore_result=True)
    queues = sorted(set(tasks.values()))
    for name in queues:
        assert redis.llen(name) == list(tasks.values()).count(name), name
    # Enqueue before starting the consumer. A worker restart must not lose these tasks.
    log = directory / "worker.log"
    with log.open("wb") as stream:
        worker = subprocess.Popen(
            [
                sys.executable,
                "-m",
                "celery",
                "-A",
                "hiking_server",
                "worker",
                "--pool=solo",
                "--without-mingle",
                "--without-gossip",
                "--without-heartbeat",
                "--loglevel=INFO",
                "--queues=" + ",".join(queues),
            ],
            cwd=base,
            stdout=stream,
            stderr=stream,
        )
        try:
            for _ in range(160):
                lines = log.read_text(errors="replace").splitlines()
                pending = [
                    name
                    for name in tasks
                    if not any(
                        name + "[" in line and "succeeded in" in line for line in lines
                    )
                ]
                if not pending:
                    print(
                        "HK-30 private Redis/Celery OK",
                        len(tasks),
                        "tasks across",
                        len(queues),
                        "queues",
                    )
                    return
                if worker.poll() is not None:
                    break
                time.sleep(0.15)
            print(
                [
                    line[:155]
                    for line in lines
                    if "Error:" in line or "unregistered task" in line
                ][-4:]
            )
            raise RuntimeError("Incomplete tasks: " + ",".join(pending))
        finally:
            worker.terminate()
            worker.wait(20)


if __name__ == "__main__":
    with TemporaryDirectory(prefix="hk30-q-", dir="/tmp") as temp:
        home = Path(temp)
        server = subprocess.Popen(
            [
                "redis-server",
                "--port",
                "0",
                "--unixsocket",
                str(home / "queue.sock"),
                "--unixsocketperm",
                "700",
                "--save",
                "",
                "--appendonly",
                "no",
                "--dir",
                temp,
            ],
            stdout=subprocess.DEVNULL,
        )
        try:
            verify(home)
        finally:
            server.terminate()
            server.wait(10)
