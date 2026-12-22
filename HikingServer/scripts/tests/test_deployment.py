"""Offline release checks. No Docker daemon, SSH or running database needed."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SERVER = ROOT / "deployment/server"


class DeploymentTests(unittest.TestCase):
    def test_package_preserves_imports_without_exporting_runtime_files(self):
        with tempfile.TemporaryDirectory() as folder:
            temp = Path(folder)
            dist = temp / "dist"
            dist.mkdir()
            (dist / "index.html").write_text("admin")
            archive = temp / "release.tgz"
            subprocess.run(
                [sys.executable, ROOT / "scripts/deploy/package.py", archive, dist],
                check=True,
            )
            with tarfile.open(archive) as bundle:
                files = bundle.getnames()
                for path in (
                    "frontend-dist/index.html",
                    "deployment/server/docker/backend.Dockerfile",
                    "apps/map_chat/ws.schema.json",
                    "requirements/production.txt",
                    "apps/hiking_routes/data/wugongshan.geojson",
                    "hiking_server/settings/production.py",
                ):
                    self.assertIn(path, files)
                for path in (ROOT / "apps").glob("*/__init__.py"):
                    name = path.parent.name
                    self.assertNotIn(name, files)
                    self.assertIn(f"apps/{name}/__init__.py", files)
                    self.assertFalse((ROOT / name).is_symlink())
                self.assertFalse(
                    any(entry.issym() or entry.islnk() for entry in bundle)
                )
                for path in files:
                    self.assertFalse(
                        set(Path(path).parts)
                        & {
                            ".env",
                            ".deploy.env",
                            "shared",
                            "logs",
                            "run",
                            "__pycache__",
                        }
                    )
                    self.assertFalse(
                        path.endswith((".p8", ".pem", "reset_database.py", ".sql"))
                    )

                extracted = temp / "server"
                bundle.extractall(extracted, filter="data")

            # The release must boot without the IDE, workspace or PYTHONPATH.
            probe = """
import asyncio
from pathlib import Path
import sys

import django
django.setup()
from django.apps import apps
from django.conf import settings
from django.test.utils import get_runner
from channels.testing import WebsocketCommunicator
from hiking_server import celery_app
from hiking_server.asgi import application
from hiking_server.wsgi import application as web
from django.test import Client

source = Path.cwd() / 'apps'
expected = {p.parent.name for p in source.glob('*/__init__.py')}
loaded = {a.name for a in apps.get_app_configs() if Path(a.path).parent == source}
assert expected and expected == loaded, (expected, loaded)
assert not any(name.startswith('apps.') for name in sys.modules)
celery_app.loader.import_default_modules()
scheduled = {entry['task'] for entry in settings.CELERY_BEAT_SCHEDULE.values()}
assert scheduled and scheduled <= set(celery_app.tasks), scheduled - set(celery_app.tasks)
assert Client().get('/health/').status_code == 200
assert get_runner(settings)(verbosity=0).build_suite(['map_chat']).countTestCases() > 1

async def check_chat():
    socket = WebsocketCommunicator(application, '/ws/v1/hiking/map-chat/')
    connected, _ = await socket.connect()
    assert connected
    await socket.disconnect()

asyncio.run(check_chat())
"""
            subprocess.run(
                [sys.executable, "-c", probe],
                cwd=extracted,
                env={
                    "PATH": os.environ["PATH"],
                    "DJANGO_SETTINGS_MODULE": "hiking_server.settings.testing",
                },
                check=True,
                timeout=45,
            )

    def test_compose_matches_django_and_nginx(self):
        command = (
            ["docker-compose"]
            if shutil.which("docker-compose")
            else ["docker", "compose"]
        )
        if not shutil.which(command[0]):
            self.skipTest("Compose CLI unavailable")
        with tempfile.TemporaryDirectory() as folder:
            shared = Path(folder) / "shared"
            shared.mkdir()
            shutil.copy(SERVER / ".deploy.env.example", shared / ".deploy.env")
            env = {**os.environ, "HIKING_BASE": folder, "HIKING_RELEASE": "test"}
            result = subprocess.check_output(
                [
                    *command,
                    "-f",
                    SERVER / "docker-compose.yml",
                    "config",
                    "--format",
                    "json",
                ],
                env=env,
            )
            services = json.loads(result)["services"]
        self.assertEqual(
            set(services),
            {
                "web",
                "im_asgi",
                "celery_worker",
                "push_worker",
                "chat_worker",
                "bulk_worker",
                "celery_beat",
                "frontend",
            },
        )
        queues = []
        for name, spec in services.items():
            if name == "frontend":
                continue
            self.assertEqual(
                spec["environment"]["DJANGO_SETTINGS_MODULE"],
                "hiking_server.settings.production",
            )
            self.assertEqual(spec["image"], "localhost/hiking-backend:test")
            for arg in spec["command"]:
                if arg.startswith("--queues="):
                    queues.extend(arg.split("=")[1].split(","))
        expected = subprocess.check_output(
            [
                sys.executable,
                "-c",
                "from hiking_server.settings import testing as s; "
                "print(','.join(sorted({s.CELERY_TASK_DEFAULT_QUEUE} | "
                "{r['queue'] for r in s.CELERY_TASK_ROUTES.values()} | "
                "{t['options']['queue'] for t in s.CELERY_BEAT_SCHEDULE.values() if 'queue' in t.get('options', {})})))",
            ],
            env={
                **os.environ,
                "DJANGO_SETTINGS_MODULE": "hiking_server.settings.testing",
            },
            cwd=ROOT,
            text=True,
        )
        self.assertCountEqual(queues, expected.strip().split(","))
        host = (SERVER / "nginx-host/hiking.conf").read_text()
        chat = (SERVER / "nginx-host/map-chat.locations.inc").read_text()
        self.assertIn("hiking-map-chat.inc", host)
        self.assertIn("127.0.0.1:13026", host)
        self.assertIn("127.0.0.1:13026", services["web"]["command"])
        self.assertIn("127.0.0.1:13027/ws/v1/hiking/map-chat/", chat)
        self.assertIn("--port=13027", services["im_asgi"]["command"])
        self.assertIn(
            "127.0.0.1:" + services["frontend"]["environment"]["FRONTEND_PORT"], host
        )
