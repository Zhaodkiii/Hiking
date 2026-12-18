from celery import shared_task
from django.db import transaction
from django.utils import timezone

from .extras import record_event
from .home import MEETING_REMINDER_WINDOW
from .models import Participant, Plan
from .presentation import route_available


@shared_task
def scan_plan_reminders():
    now = timezone.now()
    candidates = Plan.objects.filter(
        trail_session__isnull=True,
        lifecycle__in=("scheduled", "confirmed"), hidden_at__isnull=True,
        meet_at__gt=now, meet_at__lte=now + MEETING_REMINDER_WINDOW,
    ).order_by("pk").values_list("pk", flat=True)
    for plan_id in candidates.iterator():
        with transaction.atomic():
            plan = Plan.objects.select_for_update().get(pk=plan_id)
            if plan.hidden_at or plan.meet_at is None or not now < plan.meet_at <= now + MEETING_REMINDER_WINDOW:
                continue
            if plan.lifecycle == "confirmed":
                if plan.route_version_id and not route_available(plan):
                    record_event(plan, "route_unavailable", [plan.organizer_id])
                else:
                    joined = Participant.objects.filter(plan=plan, status="accepted").values_list("user_id", flat=True)
                    record_event(plan, "meet_reminder", [plan.organizer_id, *joined])
            elif plan.lifecycle == "scheduled" and plan.signup_ends_at and plan.signup_ends_at <= now:
                record_event(plan, "awaiting_confirmation", [plan.organizer_id])
