import logging
from datetime import timedelta

from celery import shared_task
from django.conf import settings
from django.utils.timezone import now

from . import dispatch
from .models import Delivery, Intent, PlaceFanout, RateSlot
from .sources import expand

log = logging.getLogger(__name__)


def _drain(lane=None):
    due = Delivery.objects.filter(
        environment=settings.PUSH_ENVIRONMENT,
        status__in=dispatch.PENDING,
        next_at__lte=now(),
    ).order_by("next_at", "pk")
    if lane:
        due = due.filter(lane=lane)
    for pk in list(due.values_list("pk", flat=True)[:100]):
        try:
            dispatch.process(pk)
        except Exception as exc:
            # Do not include exception text or request locals containing private metadata.
            log.error(
                "push processing failure delivery=%s class=%s", pk, type(exc).__name__
            )


@shared_task(ignore_result=True)
def pump():
    dispatch.recover()
    _drain("urgent")
    _drain("transactional")


@shared_task(ignore_result=True)
def pump_chat():
    _drain("chat")


@shared_task(ignore_result=True)
def pump_bulk():
    _drain("bulk")


@shared_task(ignore_result=True)
def expand_places():
    for pk in list(
        PlaceFanout.objects.filter(done=False)
        .order_by("created_at")
        .values_list("pk", flat=True)[:8]
    ):
        try:
            expand(pk)
        except Exception as exc:
            log.error("subscription expansion failure class=%s", type(exc).__name__)


@shared_task(ignore_result=True)
def maintain():
    from push_mobile.bridge import cleanup

    stamp = now()
    cleanup()
    for model, days in ((PlaceFanout, 7), (RateSlot, 8), (Delivery, 30), (Intent, 90)):
        keys = list(
            model.objects.filter(
                created_at__lt=stamp - timedelta(days=days)
            ).values_list("pk", flat=True)[:2000]
        )
        model.objects.filter(pk__in=keys).delete()


@shared_task(ignore_result=True)
def fire_reminders():
    from .health import observe

    observe()
    from .models import ReminderJob
    from .reminders import fire

    from django.db.models import Min

    ids = (
        ReminderJob.objects.filter(state="pending", trigger_utc__lte=now())
        .values("plan_id")
        .annotate(first_due=Min("trigger_utc"))
        .order_by("first_due", "plan_id")
        .values_list("plan_id", flat=True)
    )
    for pk in list(ids[:1000]):
        try:
            fire(pk)
        except Exception as exc:
            log.error("reminder scheduling failure class=%s", type(exc).__name__)
