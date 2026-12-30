from datetime import timedelta

from celery import shared_task
from django.utils.timezone import now

from common.oss_direct import worker_bucket

from .live import FILES, key
from .models import HikingActivity


@shared_task(ignore_result=True)
def clean_archived_live_files():
    """Wait out the last PUT grants before removing the two mutable objects."""
    from .models import CrewReplay
    CrewReplay.objects.filter(expires__lte=now()).delete()
    cutoff = now() - timedelta(minutes=10)
    activities = HikingActivity.objects.filter(live_at__lt=cutoff, sync_revision__gt=0).order_by("live_at")
    for activity in activities.only("uuid", "live_at")[:200]:
        bucket = worker_bucket()
        for kind in FILES:
            bucket.delete_object(key(activity, kind))
        HikingActivity.objects.filter(pk=activity.pk, live_at=activity.live_at).update(live_at=None)
