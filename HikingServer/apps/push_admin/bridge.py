"""Last-mile policy hook. Called once in the delivery reservation transaction."""

from uuid import UUID

from django.db import transaction
from django.utils import timezone
from .catalog import SCENES
from .common import digest
from .models import ActiveRule, Change, Suppression, Probe
from .operations import allowed


def _campaign_reference(intent):
    if intent.source_type != "campaign":
        return None
    try:
        ref = UUID(str(intent.meta.get("campaign_id")))
    except ValueError:
        return None
    return ref if str(ref) == intent.source_id else None


def lock_campaign(intent):
    """Follow the same Change → Delivery order as M32 termination."""
    ref = _campaign_reference(intent)
    if ref:
        Change.objects.select_for_update().filter(pk=ref, kind="campaign").exists()


@transaction.atomic
def decision(delivery):
    notice = delivery.notice
    intent = notice.intent
    scene, env, user = intent.scene, delivery.environment, notice.user_id
    now = timezone.now()
    if scene not in SCENES or not SCENES[scene]["enabled"]:
        return {"deny": "inactive_scene"}
    if scene == "device.probe":
        if (
            env != "sandbox"
            or delivery.endpoint_id not in allowed()
            or not Probe.objects.filter(
                notice=notice.pk, endpoint=delivery.endpoint_id, expires_at__gt=now
            ).exists()
        ):
            return {"deny": "probe_not_allowed"}
    if Suppression.objects.filter(
        environment=env, user_id=user, channel="apns", released_at=None, until__gt=now
    ).exists():
        return {"deny": "manual_suppression"}
    language = (
        getattr(delivery.endpoint.session.trusted_device, "language_code", "")
        if delivery.endpoint
        else ""
    )
    lang = (
        "en"
        if language.startswith("en")
        else "zh-Hant" if "Hant" in language else "zh-Hans"
    )
    template = f"template:{scene}:"
    keys = [
        "gate:apns",
        "gate:" + scene,
        "scene:" + scene,
        template + lang,
        template + "zh-Hans",
    ]
    result = {}
    for rule in ActiveRule.objects.filter(
        environment=env, scope__in=keys
    ).select_related("change", "previous"):
        if not rule.enabled:
            return {"deny": "gate_closed"}
        chosen = (
            rule.change
            if int(digest([user, rule.scope])[:8], 16) % 100 < rule.rollout
            else rule.previous
        )
        if chosen:
            result[rule.scope] = chosen.document
    policy = result.get("scene:" + scene, {})
    if not policy.get("enabled", True):
        return {"deny": "scene_closed"}
    ttl = policy.get("ttl", SCENES[scene]["ttl"])
    if (now - intent.created_at).total_seconds() >= ttl:
        return {"deny": "policy_expired"}
    document = result.get(template + lang, result.get(template + "zh-Hans", {}))
    if scene.startswith("operation.") or intent.source_type == "campaign":
        ref = _campaign_reference(intent)
        if not ref:
            return {"deny": "unapproved_campaign"}
        campaign = (
            Change.objects.select_for_update()
            .filter(
                pk=ref,
                kind="campaign",
                environment=env,
                status__in=["running", "completed"],
                expires_at__gt=now,
            )
            .first()
        )
        if (
            not campaign
            or campaign.document["scene"] != scene
            or not campaign.reviews.filter(consumed_at__isnull=False).exists()
        ):
            return {"deny": "inactive_campaign"}
        if not ActiveRule.objects.filter(
            environment=env, change_id=campaign.document["template_rev"], rollout=100
        ).exists():
            return {"deny": "template_replaced"}
        if campaign.document.get("route_id"):
            from hiking_routes.services import published_routes

            if (
                not published_routes()
                .filter(uuid=campaign.document["route_id"])
                .exists()
            ):
                return {"deny": "route_unavailable"}
        if campaign.request_count >= campaign.document["budget"]["requests"]:
            return {"deny": "campaign_budget"}
        campaign.request_count += 1
        campaign.save(update_fields=["request_count"])
        document = campaign.document["content"]
    if document:
        from push_mobile.bridge import effective
        from .rendering import render

        values, _ = render(document, intent.created_at, effective(user)["timezone"])
        return {"ttl": ttl, **values}
    return {"ttl": ttl}
