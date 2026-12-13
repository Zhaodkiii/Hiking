"""Run only the Hiking IM queue and its maintenance schedule beside PyCharm."""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

if __name__ == "__main__":
    from hiking_server.celery import app
    from django.conf import settings

    if not settings.IM_LOCAL_QUEUE or not (settings.IM_ENABLED or settings.IM_MAINTAIN):
        raise SystemExit("IM_LOCAL_QUEUE and IM_ENABLED or IM_MAINTAIN required")
    settings.CELERY_BEAT_SCHEDULE = {
        name: job for name, job in settings.CELERY_BEAT_SCHEDULE.items()
        if job["task"].startswith("map_chat.tasks.") or job["task"] == "accounts.tasks.avatar_maintenance"
    }
    settings.CELERY_BEAT_SCHEDULER = "celery.beat:PersistentScheduler"
    app.worker_main([
        "worker", "-B", "--pool=solo", "--concurrency=1", "--hostname=hiking-im@%h",
        "--loglevel=INFO", "--queues", settings.IM_LOCAL_QUEUE,
        "--schedule", str(ROOT / "run" / "im-beat"),
    ])
