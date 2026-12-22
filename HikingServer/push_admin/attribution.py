"""Business conversions. No client event can assert a successful approval or acceptance."""

from datetime import timedelta
from collections import defaultdict

from django.db.models import F
from django.utils import timezone
from push_mobile.models import Observation
from push_core.models import Intent

SOURCES = {
    "plan.application_pending": "approval",
    "plan.application_refreshed": "approval",
    "outing.invited": "invite",
}
RESULTS = {
    "plan.application_approved": "approval",
    "plan.application_rejected": "approval",
    "outing.accepted": "invite",
}
HORIZON = timedelta(days=7)


def identity(kind, source, meta, actor):
    subject = meta.get("subject") if kind == "approval" else source
    if not actor or not subject:
        return None
    return kind, source, subject, actor


def attribute(deliveries, *, minimum=20):
    """Last legitimate open preceding a matching domain fact, never count a tap as conversion."""
    candidates = deliveries.filter(
        accepted_at__isnull=False, notice__intent__scene__in=SOURCES
    )
    now = timezone.now()
    buckets = {
        kind: dict(opened=set(), completed=set(), pending=set())
        for kind in set(SOURCES.values())
    }
    hits = defaultdict(list)
    clicks = Observation.objects.filter(
        notice__delivery__in=candidates,
        endpoint=F("notice__delivery__endpoint"),
        kind="opened",
        user_id=F("notice__user_id"),
        late=False,
        at__gte=F("notice__delivery__accepted_at"),
        at__lt=F("notice__intent__expires_at"),
        at__lte=now,
    ).values_list(
        "user_id",
        "at",
        "notice__intent__scene",
        "notice__intent__source_id",
        "notice__intent__meta",
        "notice__intent__expires_at",
    )
    for actor, stamp, scene, source, meta, until in clicks.iterator():
        kind = SOURCES[scene]
        key = identity(kind, source, meta, actor)
        if not key:
            continue
        end = min(until, stamp + HORIZON)
        hits[key].append((stamp, end))
        buckets[kind]["opened"].add(key)
        if now < end:
            buckets[kind]["pending"].add(key)
    if hits:
        facts = Intent.objects.filter(
            scene__in=RESULTS,
            created_at__lte=now,
            created_at__gte=min(stamp for group in hits.values() for stamp, _ in group),
            source_id__in=candidates.order_by().values("notice__intent__source_id"),
        ).values_list("scene", "source_id", "meta", "created_at")
        for scene, source, meta, completed in facts.iterator():
            kind = RESULTS[scene]
            key = identity(kind, source, meta, meta.get("decision_actor_id"))
            if key not in hits:
                continue
            last = max(
                (open_at for open_at, end in hits[key] if open_at <= completed < end),
                default=None,
            )
            if last is not None:
                buckets[kind]["completed"].add(key)
    rows = []
    for kind, b in sorted(buckets.items()):
        accounts = len({k[-1] for k in b["opened"]})
        if accounts < minimum:
            continue
        pending = len(b["pending"] - b["completed"])
        matured = len(b["opened"]) - pending
        conversions = len(b["completed"])
        rows.append(
            dict(
                kind=kind,
                opened=len(b["opened"]),
                pending=pending,
                completed=conversions,
                rate=conversions / matured if matured else None,
            )
        )
    return rows
