"""Durable outbox and maintenance scans. Run on Celery beat with a worker."""

import logging
from datetime import timedelta

from django.conf import settings
from django.db import transaction
from django.db.models import Q
from django.utils.timezone import now

from hiking_server.celery import app

from .core import dispatch
from .messages import candidates, remove, remove_location
from .models import Event, LocationCleanup, Media, Message, Pair, Receipt, Room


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
    for msg in Message.objects.filter(state="published", expires_at__lte=stamp).order_by("pk")[:300]:
        with transaction.atomic():
            if msg.room.pair_id:
                Pair.objects.select_for_update().get(pk=msg.room.pair_id)
            Room.objects.select_for_update().get(pk=msg.room_id)
            msg.refresh_from_db()
            if msg.state == "published" and msg.expires_at <= stamp:
                remove(msg, "expired")
    purged = failed = 0
    for item in Media.objects.filter(expires_at__lte=stamp).exclude(source_key="").order_by("updated_at")[:100]:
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
            source_key="",
        )
    logging.getLogger(__name__).info("im.media purged=%d purge_failed=%d", purged, failed)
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
