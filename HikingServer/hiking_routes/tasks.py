from celery import shared_task
from .place_index import drain


@shared_task(ignore_result=True)
def refresh_track_places():
    return drain(limit=100)
