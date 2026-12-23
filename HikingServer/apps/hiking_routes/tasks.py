from celery import shared_task

from .place_index import drain


@shared_task(ignore_result=True)
def refresh_track_places():
    return drain(limit=100)


@shared_task(ignore_result=True)
def prepare_photo(asset_id):
    from hiking_records.photo_assets import render_photo
    render_photo(asset_id)


@shared_task(ignore_result=True)
def execute_publication(job_id):
    from .publication_jobs import process_job
    process_job(job_id)


@shared_task(ignore_result=True)
def recover_publications():
    """Re-enqueue stranded rows after broker loss, worker death or a delayed retry."""
    from django.utils import timezone

    from hiking_records.photo_assets import RUNNABLE, HikingPhotoAsset
    from hiking_records.tasks import recover_activity_files, recover_pending_snapshots

    from .publication_jobs import EXECUTABLE, RoutePublicationJob
    from .models import RouteFileOperation
    recover_pending_snapshots()
    recover_activity_files()
    for model, states, task in (
        (RouteFileOperation, ("pending",), execute_file_operation),
        (HikingPhotoAsset, RUNNABLE, prepare_photo),
        (RoutePublicationJob, EXECUTABLE, execute_publication),
    ):
        rows = model.objects.filter(state__in=states, next_at__lte=timezone.now()).order_by("next_at")
        for pk in rows.values_list("pk", flat=True)[:100]:
            task.delay(pk)


@shared_task(ignore_result=True)
def clean_deleted_activity_media():
    from hiking_records.photo_assets import collect_unreferenced_photos
    from hiking_records.tasks import audit_stale_uploads
    audit_stale_uploads()
    collect_unreferenced_photos()


@shared_task(ignore_result=True)
def deliver_catalog_changes():
    from django.conf import settings
    if settings.HIKING_CHANGE_CONSUMERS:
        from .catalog_operations import drain_deliveries
        return drain_deliveries(limit=100)
    return 0


@shared_task(ignore_result=True)
def execute_file_operation(pk):
    from .file_operations import process
    process(pk)
