"""Server owns only T-24h. The separate opt-in two-hour alarm belongs to the device."""

from datetime import timedelta

from django.db import transaction
from django.utils.timezone import now

from hiking_plans.models import Plan

from .models import ReminderJob


def reschedule(plan):
    pending = ReminderJob.objects.filter(plan=plan, state="pending")
    if (
        plan.lifecycle != "confirmed"
        or not plan.meet_at
        or plan.hidden_at
        or plan.meet_at <= now()
    ):
        pending.update(state="superseded", updated_at=now())
        return
    users = {
        plan.organizer_id,
        *plan.participants.filter(
            status="accepted", confirmed_revision=plan.itinerary_revision
        ).values_list("user_id", flat=True),
    }
    pending.exclude(time_rev=plan.itinerary_revision, user_id__in=users).update(
        state="superseded", updated_at=now()
    )
    trigger = plan.meet_at - timedelta(hours=24)
    deadline = min(trigger + timedelta(hours=2), plan.meet_at)
    for uid in sorted(users):
        job, created = ReminderJob.objects.get_or_create(
            plan=plan,
            user_id=uid,
            time_rev=plan.itinerary_revision,
            defaults={"trigger_utc": trigger, "expires_at": deadline},
        )
        if (
            not created
            and job.state == "superseded"
            and job.trigger_utc == trigger
            and deadline > now()
        ):
            job.state = "pending"
            job.save(update_fields=["state", "updated_at"])


@transaction.atomic
def fire(plan_id):
    from hiking_plans.extras import record_event
    from hiking_plans.presentation import route_available

    plan = Plan.objects.select_for_update().filter(pk=plan_id).first()
    if not plan:
        return
    stamp = now()
    due = ReminderJob.objects.select_for_update().filter(
        plan=plan, state="pending", trigger_utc__lte=stamp
    )
    due.filter(expires_at__lte=stamp).update(state="expired", updated_at=stamp)
    if (
        plan.lifecycle != "confirmed"
        or not plan.meet_at
        or plan.hidden_at
        or hasattr(plan, "trail_session")
    ):
        due.update(state="superseded", updated_at=stamp)
        return
    valid = {
        plan.organizer_id,
        *plan.participants.filter(
            status="accepted", confirmed_revision=plan.itinerary_revision
        ).values_list("user_id", flat=True),
    }
    due.exclude(
        time_rev=plan.itinerary_revision,
        user_id__in=valid,
        trigger_utc=plan.meet_at - timedelta(hours=24),
    ).update(state="superseded", updated_at=stamp)
    recipients = list(due.values_list("user_id", flat=True))
    if not recipients:
        return
    if plan.route_version_id and not route_available(plan):
        record_event(plan, "route_unavailable", [plan.organizer_id])
        return
    record_event(plan, "meet_reminder", recipients)
    due.update(state="fired", updated_at=stamp)
