import os

from celery.schedules import crontab

from .shared import TIME_ZONE

# Celery
# -------------------------
CELERY_BROKER_URL = os.getenv("CELERY_BROKER_URL", "redis://127.0.0.1:6379/0")
# Backoffice 异步任务页 Redis 启停：自定义命令（如 docker start/stop myredis）；不设则按本机 redis-server / redis-cli / brew / systemctl 尝试
REDIS_START_COMMAND = os.getenv("REDIS_START_COMMAND", "").strip()
REDIS_STOP_COMMAND = os.getenv("REDIS_STOP_COMMAND", "").strip()
CELERY_RESULT_BACKEND = os.getenv("CELERY_RESULT_BACKEND", CELERY_BROKER_URL)
CELERY_ACCEPT_CONTENT = ["json"]
CELERY_TASK_SERIALIZER = "json"
CELERY_RESULT_SERIALIZER = "json"
CELERY_TIMEZONE = TIME_ZONE
CELERY_TASK_TRACK_STARTED = True
CELERY_TASK_TIME_LIMIT = int(os.getenv("CELERY_TASK_TIME_LIMIT", "300"))
CELERY_TASK_SOFT_TIME_LIMIT = int(os.getenv("CELERY_TASK_SOFT_TIME_LIMIT", "240"))
# 未显式配置路由的任务统一进入 celery；不要创建一个未被使用的 default 队列。
CELERY_TASK_DEFAULT_QUEUE = "celery"
CELERY_TASK_ROUTES = {
    "accounts.deactivation.tasks.process_deactivation_task": {"queue": "deactivation"},
    "accounts.deactivation.tasks.schedule_deactivation_processing_task": {"queue": "deactivation"},
    "accounts.deactivation.tasks.cleanup_deactivation_backups_task": {"queue": "cleanup"},
    "accounts.deactivation.tasks.deactivation_health_check_task": {"queue": "monitoring"},
    "notification_center.tasks.execute_sms_otp_intent_task": {"queue": "notification.security.high"},
    "notification_center.tasks.execute_email_otp_intent_task": {"queue": "notification.security.high"},
    "notification_center.tasks.relay_notification_outbox_task": {"queue": "notification.transactional"},
    "notification_center.tasks.reconcile_notification_outbox_task": {"queue": "notification.receipt"},
    "notification_center.tasks.poll_sms_delivery_receipts_task": {"queue": "notification.receipt"},
}

CELERY_BEAT_SCHEDULE = {
    "hiking-plan-reminders": {
        "task": "hiking_plans.tasks.scan_plan_reminders",
        "schedule": crontab(minute="*/15"),
    },
    "process-due-account-deactivations": {
        "task": "accounts.deactivation.tasks.schedule_deactivation_processing_task",
        "schedule": crontab(minute="*/15"),
        "options": {"queue": "deactivation"},
    },
    "cleanup-expired-deactivation-backups": {
        "task": "accounts.deactivation.tasks.cleanup_deactivation_backups_task",
        "schedule": crontab(hour=2, minute=0),
        "options": {"queue": "cleanup"},
    },
    "account-deactivation-health-check": {
        "task": "accounts.deactivation.tasks.deactivation_health_check_task",
        "schedule": crontab(minute="*/30"),
        "options": {"queue": "monitoring"},
    },
    "notification-center-relay-outbox": {
        "task": "notification_center.tasks.relay_notification_outbox_task",
        "schedule": crontab(minute="*/1"),
        "options": {"queue": "notification.transactional"},
    },
    "notification-center-reconcile-outbox": {
        "task": "notification_center.tasks.reconcile_notification_outbox_task",
        "schedule": crontab(minute="*/5"),
        "options": {"queue": "notification.receipt"},
    },
    "notification-center-poll-sms-receipts": {
        "task": "notification_center.tasks.poll_sms_delivery_receipts_task",
        "schedule": crontab(minute="*/2"),
        "options": {"queue": "notification.receipt"},
    },
}

CELERY_BEAT_SCHEDULER = "django_celery_beat.schedulers:DatabaseScheduler"
DJANGO_CELERY_BEAT_TZ_AWARE = True
IM_ENABLED = os.getenv("IM_ENABLED", "false").lower() in ("1", "true")
IM_REDIS_URL = os.getenv("IM_REDIS_URL", "redis://127.0.0.1:6379/4")
CACHES = {
    "default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache"},
    "map_chat": {"BACKEND": "django.core.cache.backends.redis.RedisCache", "LOCATION": IM_REDIS_URL, "KEY_PREFIX": "hiking:im"},
}
CHANNEL_LAYERS = {"default": {"BACKEND": "channels_redis.core.RedisChannelLayer",
                              "CONFIG": {"hosts": [IM_REDIS_URL], "prefix": "hiking:im:ws:"}}}
IM_IMAGES = os.getenv("IM_IMAGES","0") == "1"
IM_SENDER_PREVIEW = os.getenv("IM_SENDER_PREVIEW", "1") == "1"

IM_PRESENCE = os.getenv("IM_PRESENCE","0") == "1"
IM_AVATARS = os.getenv("IM_AVATARS","0") == "1"
IM_PIN_KEY = os.getenv("IM_PIN_KEY","")

IM_TEXT_ENABLED = os.getenv("IM_TEXT_ENABLED","0") == "1"
IM_AVATAR_RESOLVER = os.getenv("IM_AVATAR_RESOLVER","")
IM_TRAIL_TEAMS = os.getenv("IM_TRAIL_TEAMS", "1") == "1"
IM_TRAIL_ROUTES = os.getenv("IM_TRAIL_ROUTES", "1") == "1"
IM_TEAM_LIVE = os.getenv("IM_TEAM_LIVE","0") == "1"
IM_MAINTAIN = os.getenv("IM_MAINTAIN", "0") == "1"
if IM_ENABLED or IM_MAINTAIN:
    CELERY_BEAT_SCHEDULE.update({
        "im-scheduled": {"task":"map_chat.tasks.send_due","schedule":5.0},
        "im-outbox": {"task": "map_chat.tasks.flush_events", "schedule": 5.0},
        "im-maintain": {"task": "map_chat.tasks.maintain", "schedule": 60.0},
    })
IM_BLOCKED_TERMS = tuple(term.strip().casefold() for term in os.getenv("IM_BLOCKED_TERMS","").split(",") if term.strip())

# Optional dedicated local IM worker. Do not send unrelated scheduled jobs to it.
IM_LOCAL_QUEUE = os.environ.get("IM_LOCAL_QUEUE", "")
if IM_LOCAL_QUEUE:
    CELERY_TASK_ROUTES["map_chat.tasks.*"] = {"queue": IM_LOCAL_QUEUE}

CELERY_BEAT_SCHEDULE["account-avatar-maintenance"] = {
    "task": "accounts.tasks.avatar_maintenance", "schedule": 60.0,
}
if IM_LOCAL_QUEUE:
    for avatar_task in ("verify_avatar", "avatar_maintenance"):
        CELERY_TASK_ROUTES[f"accounts.tasks.{avatar_task}"] = {"queue": IM_LOCAL_QUEUE}

CELERY_BEAT_SCHEDULE["hiking-track-places"] = {
    "task": "hiking_routes.tasks.refresh_track_places", "schedule": 10.0,
}

CELERY_BEAT_SCHEDULE["hiking-publication-recovery"] = {
    "task": "hiking_routes.tasks.recover_publications", "schedule": 30.0,
}
CELERY_BEAT_SCHEDULE["hiking-deleted-activity-media"] = {
    "task": "hiking_routes.tasks.clean_deleted_activity_media", "schedule": 3600.0,
}

for name, queue, interval in (
    ("push_core.tasks.fire_reminders", "notification.reminder", 60),
    ("push_core.tasks.pump_chat", "notification.chat", 1),
    ("push_core.tasks.expand_places", "notification.chat", 2),
    ("push_core.tasks.pump_bulk", "notification.bulk", 2),
    ("push_core.tasks.pump", "notification.transactional", 2),
    ("push_core.tasks.maintain", "notification.receipt", 3600),
    ("push_admin.tasks.dispatch_campaigns", "notification.bulk", 5),
):
    CELERY_TASK_ROUTES[name] = {"queue": queue}
    CELERY_BEAT_SCHEDULE[name] = {"task": name, "schedule": interval, "options": {"queue": queue, "expires": interval}}
CELERY_BEAT_SCHEDULE["hiking-catalog-delivery"] = {
    "task": "hiking_routes.tasks.deliver_catalog_changes", "schedule": 5.0,
}

# Optional dedicated worker in the OSS region. No queue split until explicitly
# enabled on the producers, scheduler and workers together.
HIKING_COMPUTE_QUEUE = os.getenv("HIKING_COMPUTE_QUEUE", "").strip()
if HIKING_COMPUTE_QUEUE:
    if (not all(c.isalnum() or c in "._-" for c in HIKING_COMPUTE_QUEUE)
            or HIKING_COMPUTE_QUEUE == CELERY_TASK_DEFAULT_QUEUE
            or any(r["queue"] == HIKING_COMPUTE_QUEUE for r in CELERY_TASK_ROUTES.values())):
        raise ValueError("HIKING_COMPUTE_QUEUE must be a dedicated queue name")
    for task in (
        "hiking_records.tasks.verify_activity_file",
        "hiking_records.tasks.process_pending_snapshot",
        "hiking_routes.tasks.execute_file_operation",
        "hiking_routes.tasks.execute_publication",
        "hiking_routes.tasks.prepare_photo",
        "hiking_routes.tasks.refresh_track_places",
        "hiking_routes.tasks.clean_deleted_activity_media",
    ):
        CELERY_TASK_ROUTES[task] = {"queue": HIKING_COMPUTE_QUEUE}
