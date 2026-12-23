"""Durable outbox and maintenance scans. Run on Celery beat with a worker."""

import logging
from datetime import timedelta

from django.conf import settings
from django.db import transaction
from django.db.models import F, Q
from django.utils.timezone import now

from hiking_server.celery import app

from .core import dispatch
from .messages import candidates, remove, remove_location
from .models import Event, LocationCleanup, Media, Message, Pair, Receipt, Room


@app.task(ignore_result=True, bind=True, max_retries=3)
def process_media(self, pk, generation):
    from .media import process

    if settings.IM_ENABLED:
        if process(pk, generation) is False and not self.request.called_directly and self.request.retries < 3:
            raise self.retry(countdown=2 ** self.request.retries)


@app.task(ignore_result=True)
def cleanup_locations(pk):
    with transaction.atomic():
        job = LocationCleanup.objects.select_for_update().filter(pk=pk, state="pending").first()
        if not job:
            return
        rows = candidates(job.user, job.room_id, job.cutoff)
        for message in rows.order_by("room_id", "pk")[:100]:
            Room.objects.select_for_update().get(pk=message.room_id)
            message.refresh_from_db()
            if remove_location(message):
                job.affected_count += 1
        if not rows.exists():
            job.state = "completed"
            job.completed_at = now()
        job.save()


@app.task(ignore_result=True)
def send_due():
    from .personal import drain
    drain()


@app.task(ignore_result=True)
def flush_events():
    if not settings.IM_ENABLED:
        return
    rows = Event.objects.filter(
        Q(dispatch_state="pending") | Q(dispatch_state="leased", lease_until__lt=now()),
        next_attempt_at__lte=now(),
    )
    for pk in rows.order_by("pk").values_list("pk", flat=True)[:300]:
        dispatch(pk)


@app.task(ignore_result=True)
def maintain():
    from .journal import prune
    from .trail import expire_teams
    expire_teams()
    prune(now())
    stamp = now()
    for pk in LocationCleanup.objects.filter(state="pending").values_list("pk", flat=True)[:30]:
        cleanup_locations(pk)
    Receipt.objects.filter(expires_at__lt=stamp).delete()
    Media.objects.filter(state="processing", updated_at__lt=stamp - timedelta(minutes=3)).update(
        state="uploaded", generation=F("generation") + 1, updated_at=stamp
    )
    if settings.IM_ENABLED and settings.IM_IMAGES:
        for item in Media.objects.filter(state="uploaded", expires_at__gt=stamp)[:100]:
            process_media.delay(item.pk, item.generation)
    # Reconcile a crash between marking the final part ready and publishing.
    from .media import finish_intent
    for mid in Media.objects.filter(message__state="pending", state__in=["ready", "rejected"]).values_list(
            "message_id", flat=True).distinct()[:100]:
        finish_intent(mid)
    expired_media = Media.objects.filter(expires_at__lte=stamp, message__isnull=False).values("message_id")
    for msg in Message.objects.filter(
        Q(state="published", expires_at__lte=stamp)
        | Q(state="pending", submitted_at__lte=stamp - timedelta(minutes=15))
        | Q(state="pending", pk__in=expired_media)
    ).order_by("pk")[:300]:
        with transaction.atomic():
            if msg.room.pair_id:
                Pair.objects.select_for_update().get(pk=msg.room.pair_id)
            Room.objects.select_for_update().get(pk=msg.room_id)
            msg.refresh_from_db()
            if msg.state == "published" and msg.expires_at <= stamp:
                remove(msg, "expired")
            elif msg.state == "pending":
                msg.reason_code = "UPLOAD_EXPIRED"
                remove(msg, "rejected")
    purged = failed = 0
    for item in Media.objects.filter(expires_at__lte=stamp).exclude(phase="purged").order_by("updated_at")[:100]:
        from .media import bucket

        try:
            if item.source_key:
                bucket().delete_object(item.source_key)
        except Exception:
            # Retry this object on a later beat without starving the rest.
            failed += 1
            Media.objects.filter(pk=item.pk, generation=item.generation).update(updated_at=stamp)
            continue
        purged += Media.objects.filter(pk=item.pk, generation=item.generation).update(
            state="expired" if item.state not in ("rejected", "cancelled") else item.state,
            phase="purged",
            source_key="",
        )
    backlog = Media.objects.filter(state__in=["uploaded", "processing"], message__isnull=False).count()
    logging.getLogger(__name__).info("im.media purged=%d purge_failed=%d verification_backlog=%d", purged, failed, backlog)
    for pk in (
        Event.objects.filter(created_at__lt=stamp - timedelta(days=7))
        .values_list("room_id", flat=True)
        .distinct()[:100]
    ):
        with transaction.atomic():
            room = Room.objects.select_for_update().get(pk=pk)
            cutoff = room.min_after
            for event in Event.objects.filter(room=room).order_by("seq")[:1000]:
                if event.dispatch_state != "done" or event.created_at >= stamp - timedelta(days=7):
                    break
                cutoff = event.seq
            if cutoff > room.min_after:
                Event.objects.filter(room=room, seq__lte=cutoff).delete()
                room.min_after = cutoff
                room.save(update_fields=["min_after"])
