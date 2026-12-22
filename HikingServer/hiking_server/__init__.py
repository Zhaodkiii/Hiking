"""Shared bootstrap for Django, Gunicorn, Uvicorn and Celery."""
import sys
from pathlib import Path

# apps/ is a Python source root. Keep existing app labels, migrations and task names.
_apps_dir = str(Path(__file__).resolve().parents[1] / "apps")
if _apps_dir not in sys.path:
    sys.path.insert(0, _apps_dir)

from .celery import app as celery_app  # noqa: E402

__all__ = ("celery_app",)
