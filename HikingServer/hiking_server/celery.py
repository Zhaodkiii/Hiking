import os

from celery import Celery

from common import task_logging  # noqa: F401 - register Celery signal handlers

# Ensure Django settings are loaded before Celery app config.
os.environ.setdefault("DJANGO_SETTINGS_MODULE", "hiking_server.settings")

app = Celery("hiking_server")
app.config_from_object("django.conf:settings", namespace="CELERY")
app.autodiscover_tasks()
