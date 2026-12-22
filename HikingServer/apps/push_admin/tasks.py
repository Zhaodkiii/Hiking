from datetime import timedelta
from celery import shared_task
from django.db import transaction
from django.utils import timezone
from .models import ActiveRule, Audience, Audit, Change, Member, WriteReceipt
from .common import environment
from .campaigns import blocked
from push_core.events import emit
from push_mobile.models import Consent


@transaction.atomic
def batch(pk, now):
    row = (
        Change.objects.select_for_update()
        .filter(
            pk=pk,
            kind="campaign",
            environment=environment(),
            status__in=["scheduled", "running"],
            scheduled_at__lte=now,
        )
        .first()
    )
    if not row:
        return
    doc = row.document
    if row.expires_at <= now:
        row.status = "expired"
    elif row.last_batch and row.last_batch > now - timedelta(seconds=5):
        return
    else:
        row.status = "running"
        row.last_batch = now
        size = 100 if row.batches else 50
        topic = doc["scene"].split(".")[1]
        members = Member.objects.filter(audience_id=doc["snapshot_id"]).order_by(
            "user_id"
        )
        from hiking_routes.services import published_routes

        if (
            not ActiveRule.objects.filter(
                environment=row.environment, change_id=doc["template_rev"], rollout=100
            ).exists()
            or members.count() != doc["size"]
            or (
                doc.get("route_id")
                and not published_routes().filter(uuid=doc["route_id"]).exists()
            )
        ):
            row.status = "terminated"
        else:
            for member in members[row.processed : row.processed + size]:
                row.processed += 1
                if topic == "announcement":
                    if not member.user.is_active:
                        continue
                else:
                    # Frequency caps are shared across route and campaign. Lock
                    # the same account's subscriptions in stable order before
                    # the live quota check and the inbox/outbox projection.
                    grants = dict(
                        Consent.objects.select_for_update()
                        .filter(user_id=member.user_id)
                        .order_by("topic")
                        .values_list("topic", "granted")
                    )
                    if not grants.get(topic):
                        continue
                    if blocked(member.user_id, topic, row.environment, now):
                        continue
                from push_mobile.bridge import effective
                from .rendering import render

                content, _ = render(
                    doc["content"], now, effective(member.user_id)["timezone"]
                )
                notice = emit(
                    doc["scene"],
                    key="campaign:" + str(row.id),
                    source_type="campaign",
                    source_id=str(row.id),
                    user_id=member.user_id,
                    meta={
                        "campaign_id": str(row.id),
                        "topic": topic,
                        "route_id": doc.get("route_id"),
                    },
                    title=content["title"],
                    summary=content["body"],
                    expires_at=row.expires_at,
                )
                if notice:
                    row.dispatched += 1
            row.batches += 1
            if row.processed >= doc["size"]:
                row.status = "completed"
    row.revision += 1
    row.save()


@shared_task
def dispatch_campaigns():
    now = timezone.now()
    ids = (
        Change.objects.filter(
            environment=environment(),
            kind="campaign",
            status__in=["scheduled", "running"],
            scheduled_at__lte=now,
        )
        .order_by("scheduled_at")
        .values_list("pk", flat=True)
    )
    for pk in ids[:1]:
        batch(pk, now)
    if now.minute == 0:
        Audience.objects.filter(expires_at__lt=now).delete()
        WriteReceipt.objects.filter(created_at__lt=now - timedelta(days=1)).delete()
        Audit.objects.filter(created_at__lt=now - timedelta(days=365)).delete()
