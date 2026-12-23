from celery import shared_task

from .place_index import drain


@shared_task(ignore_result=True)
def refresh_track_places():
    return drain(limit=100)


@shared_task(ignore_result=True)
def deliver_catalog_changes():
    from django.conf import settings
    if settings.HIKING_CHANGE_CONSUMERS:
        from .catalog_operations import drain_deliveries
        return drain_deliveries(limit=100)
    return 0
