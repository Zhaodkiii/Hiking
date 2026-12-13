"""
Celery task discovery entrypoint for the `accounts` app.

Celery autodiscover looks for `<installed_app>.tasks`, so we re-export
nested tasks modules here.
"""

from hiking_server.celery import app

from accounts.deactivation.tasks import process_deactivation_task  # noqa: F401
from accounts.notification_tasks import send_notification_campaign_task  # noqa: F401


@app.task(ignore_result=True)
def verify_avatar(pk):
    from .avatars import process

    process(pk)


@app.task(ignore_result=True)
def avatar_maintenance():
    from .avatars import maintenance

    maintenance()
