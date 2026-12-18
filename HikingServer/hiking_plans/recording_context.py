from datetime import timedelta

from django.db.models import Q

from .models import Participant, Plan


def valid_plan_context(owner, plan_uuid, version_uuid, started_at):
    plan = Plan.objects.filter(trail_session__isnull=True, uuid=plan_uuid, published_at__isnull=False).select_related("route_version").first()
    if plan is None or (plan.cancelled_at and started_at >= plan.cancelled_at):
        return False
    if plan.organizer_id != owner.pk:
        # Fall back to historical membership for eligible recordings that
        # were first synchronized after a member withdrew or was removed.
        eligible = Participant.objects.filter(
            plan=plan, user=owner, joined_at__isnull=False, joined_at__lte=started_at + timedelta(minutes=5),
        ).filter(Q(departed_at__isnull=True) | Q(departed_at__gt=started_at)).exists()
        if not eligible:
            return False
    current_version = str(plan.route_version.uuid) if plan.route_version_id else None
    for revision in plan.revisions.filter(changed_at__gt=started_at).order_by("revision"):
        change = revision.public_diff.get("route_version_id")
        if change:
            current_version = change["from"]
            break
    return current_version == (str(version_uuid) if version_uuid else None)
