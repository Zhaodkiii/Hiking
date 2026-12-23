from celery import shared_task
from django.utils import timezone

from .models import PendingActivitySnapshot
from .pending_snapshots import process


@shared_task(ignore_result=True)
def process_pending_snapshot(pk):
    process(pk)


def recover_pending_snapshots():
    rows = PendingActivitySnapshot.objects.filter(state="pending", next_at__lte=timezone.now()).order_by("next_at")
    for pk in rows.values_list("pk", flat=True)[:100]:
        process_pending_snapshot.delay(pk)


def audit_stale_uploads():
    """Count unconfirmed sessions outside live snapshots. Never delete an offline phone's upload."""
    import logging
    from datetime import timedelta

    from django.db.models import Q

    from hiking_routes.models import RoutePublicationJob
    from hiking_routes.publication_jobs import ACTIVE

    from .models import HikingUploadSession

    now = timezone.now()
    candidates = HikingUploadSession.objects.filter(
        Q(verification_expires_at__isnull=True) | Q(verification_expires_at__lte=now),
        file__isnull=True, created_at__lt=now - timedelta(hours=24),
    ).exclude(
        activity_id__in=PendingActivitySnapshot.objects.filter(state__in=("pending", "blocked")).values("activity_id")
    ).exclude(
        activity_id__in=RoutePublicationJob.objects.filter(state__in=ACTIVE).values("activity_id")
    )
    count = candidates.count()
    if count:
        logging.getLogger(__name__).warning("unconfirmed_uploads_over_24h=%s", count)
    return count


@shared_task(ignore_result=True)
def verify_activity_file(pk):
    from .services import verify_pending
    verify_pending(pk)


def recover_activity_files():
    from .models import HikingUploadSession
    rows = HikingUploadSession.objects.filter(file__isnull=True, verification_due__lte=timezone.now())
    for pk in rows.order_by("verification_due").values_list("pk", flat=True)[:100]:
        verify_activity_file.delay(pk)
