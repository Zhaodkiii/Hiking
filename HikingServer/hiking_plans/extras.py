import hashlib

from django.db.models import Q
from django.utils import timezone
from django.utils.crypto import salted_hmac

from .extras_models import InviteRedemption, PlanAnnouncement, PlanBlock, PlanInvite, PlanNotification


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def invite_token(invite_uuid):
    signature = salted_hmac("hiking.plans.invites.v1", str(invite_uuid), algorithm="sha256").hexdigest()
    return f"{invite_uuid}.{signature}"


def invite_access(plan, user):
    return bool(user.is_authenticated and InviteRedemption.objects.filter(
        user=user, invite__plan=plan, invite__revoked_at__isnull=True, invite__expires_at__gt=timezone.now(),
    ).exists())


def blocked_between(owner, user):
    if not user.is_authenticated or owner.pk == user.pk:
        return False
    return PlanBlock.objects.filter(
        Q(blocker_id=owner.pk, blocked_id=user.pk) | Q(blocker_id=user.pk, blocked_id=owner.pk),
    ).exists()


def revoke_plan_invites(plan):
    PlanInvite.objects.filter(plan=plan, revoked_at__isnull=True).update(revoked_at=timezone.now())


def announcement_data(row):
    return {"id": str(row.uuid), "body": row.body, "created_at": row.created_at}


def announcements_data(plan):
    return [announcement_data(row) for row in PlanAnnouncement.objects.filter(
        plan=plan, withdrawn_at__isnull=True,
    ).order_by("-id")[:20]]


def record_event(plan, kind, recipient_ids, *, subject_uuid=None):
    # Both the event and its in-app delivery live in the same transaction as
    # the plan mutation. Network push may consume these rows separately.
    from map_chat.core import notify_user
    recipients = set(recipient_ids) - {None}
    PlanNotification.objects.bulk_create([
        PlanNotification(plan=plan, recipient_id=recipient_id, kind=kind,
                         subject=str(subject_uuid or ""), plan_revision=plan.revision)
        for recipient_id in recipients
    ], ignore_conflicts=True)
    from map_chat.journal import collect
    with collect():
        for uid in recipients:
            notify_user(uid, "services.changed", kind="plan")
