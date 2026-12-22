"""Frozen audiences, append-only review and execution controls."""

from datetime import timedelta
from zoneinfo import ZoneInfo
from django.utils import timezone
from django.contrib.auth import get_user_model
from django.db.models import Q, Count
from push_mobile.bridge import endpoints, effective
from push_mobile.models import Endpoint, Consent
from push_core.models import Intent, Delivery
from .models import Audience, Member, Suppression
from .common import items, uid, ensure, version, alias, get, string, digest, cutoff
from .workflows import changes, create, describe, consume


def blocked(user, topic, env, at):
    p = effective(user)
    if topic not in p["consent_topics"]:
        return "no_consent"
    if not p["push_enabled"] or not endpoints(user).exists():
        return "unreachable"
    if Suppression.objects.filter(
        user_id=user, environment=env, channel="apns", until__gt=at, released_at=None
    ).exists():
        return "suppressed"
    zone = ZoneInfo(p["timezone"])
    local = at.astimezone(zone)
    minute = local.strftime("%H:%M")
    if not "09:00" <= minute < "20:00":
        return "time_window"
    q = p["quiet"]
    a, b = q["start"], q["end"]
    if q["enabled"] and (a <= minute < b if a < b else minute >= a or minute < b):
        return "quiet"
    recent = Intent.objects.filter(
        notice__user_id=user,
        scene__startswith="operation.",
        created_at__gte=at - timedelta(days=7),
    )
    if (
        recent.count() >= 2
        or recent.filter(
            created_at__gte=local.replace(hour=0, minute=0, second=0, microsecond=0)
        ).exists()
    ):
        return "frequency"
    return ""


def users(c):
    q = Endpoint.objects.filter(environment=c.env).select_related("session")
    d = c.d
    if d.get("query"):
        q = q.filter(pk=uid(d["query"]))
    active = endpoints()
    if d.get("enabled") == "true":
        q = q.filter(pk__in=active.values("pk"))

    def public(e):
        return dict(
            id=str(e.pk),
            alias=alias(e.user_id),
            permission=e.permission,
            state=e.state,
            enabled=active.filter(pk=e.pk).exists(),
            last_seen=e.last_seen,
            build=e.client_build,
            subscribed=list(
                Consent.objects.filter(user_id=e.user_id, granted=True).values_list(
                    "topic", flat=True
                )
            ),
        )

    page = items(q.order_by("-last_seen", "-id"), c, public)
    return dict(
        page,
        masked_items=page["items"],
        capability_counts=dict(
            registered=q.count(),
            authorized=q.filter(permission__in=["authorized", "provisional"]).count(),
            reachable=q.filter(pk__in=active.values("pk")).count(),
            accounts=q.values("user").distinct().count(),
        ),
    )


def estimate(c):
    d = c.d
    topic = d.get("topic")
    ensure(topic in ("campaign", "route", "announcement"))
    if topic == "announcement":
        c.check("system.publish")
    schedule = cutoff(d.get("schedule"))
    now = timezone.now()
    ensure(
        now + timedelta(minutes=15) <= schedule < now + timedelta(hours=24),
        "开始时间限未来 15 分钟至 24 小时",
    )
    filters = d.get("filters") or [{}]
    if isinstance(filters, dict):
        filters = [filters]
    ensure(1 <= len(filters) <= 5)
    condition = Q()
    for group in filters:
        ensure(
            isinstance(group, dict)
            and set(group) <= {"language", "build", "active_days"},
            "筛选条件不支持",
        )
        term = Q()
        if group.get("language"):
            term &= Q(
                session__trusted_device__language_code=string(group, "language", 16)
            )
        if group.get("build"):
            term &= Q(client_build=string(group, "build", 64))
        if group.get("active_days"):
            days = int(group["active_days"])
            ensure(days in (7, 30, 90))
            term &= Q(last_seen__gte=now - timedelta(days=days))
        condition |= term
    candidates = (
        Endpoint.objects.filter(condition, environment=c.env, user__is_active=True)
        .order_by()
        .values_list("user_id", flat=True)
        .distinct()
    )
    if topic == "announcement":
        ensure(not condition, "公告必须为全员服务消息，不能按人群定向")
        candidates = (
            get_user_model()
            .objects.filter(is_active=True)
            .order_by()
            .values_list("pk", flat=True)
        )
    matches = []
    counts = {}
    for user in candidates.iterator(chunk_size=500):
        code = "" if topic == "announcement" else blocked(user, topic, c.env, schedule)
        if code:
            counts[code] = counts.get(code, 0) + 1
        else:
            matches.append(user)
    h = digest([c.env, topic, schedule, filters, sorted(matches)])
    audience = Audience.objects.create(
        environment=c.env,
        creator=c.user,
        topic=topic,
        schedule=schedule,
        digest=h,
        filters=filters,
        expires_at=now + timedelta(minutes=15),
    )
    Member.objects.bulk_create(
        [Member(audience=audience, user_id=i) for i in matches], batch_size=500
    )
    return dict(
        estimate_id=str(audience.pk),
        candidate=sum(counts.values()) + len(matches),
        eligible=len(matches),
        excluded_by_reason=counts,
        filter_hash=h,
        expires_at=audience.expires_at,
    )


def current_audience(row):
    return Audience.objects.filter(
        pk=row.document["snapshot_id"],
        environment=row.environment,
        frozen=True,
        digest=row.document["snapshot_digest"],
        expires_at__gt=timezone.now(),
        schedule=row.scheduled_at,
    ).exists()


def campaign(c):
    op, d = c.op, c.d
    if op == "M27":
        return users(c)
    if op == "M28":
        return estimate(c)
    now = timezone.now()
    existing = Audience.objects.select_for_update().filter(
        creator=c.user, environment=c.env, expires_at__gt=now
    )
    if op == "M29":
        aud = get(existing, pk=uid(d.get("estimate_id")), frozen=False)
        ensure(
            aud.digest == d.get("filter_hash")
            and aud.topic == d.get("topic")
            and aud.members.exists(),
            "受众为空或筛选摘要变化",
            409,
        )
        aud.frozen = True
        aud.expires_at = now + timedelta(hours=24)
        aud.save()
        return dict(
            snapshot_id=str(aud.pk),
            count=aud.members.count(),
            digest=aud.digest,
            expires_at=aud.expires_at,
            schedule=aud.schedule,
        )
    q = changes(c).filter(kind="campaign")
    if op == "M30":
        if d.get("status"):
            q = q.filter(status=d["status"])
        return items(q.order_by("-created_at", "-pk"), c, detail)
    if op == "M31":
        aud = get(existing, pk=uid(d.get("snapshot_id")), frozen=True)
        ensure(
            aud.schedule == cutoff(d["schedule"])
            and aud.schedule >= now + timedelta(minutes=15),
            "请重新估算发送时间",
        )
        template = get(
            changes(c),
            kind="template",
            pk=uid(d.get("template_rev")),
            status="published",
        )
        if aud.topic == "announcement":
            c.check("system.publish")
        scene = (
            "system.announcement"
            if aud.topic == "announcement"
            else "operation." + aud.topic
        )
        from .models import ActiveRule

        ensure(
            ActiveRule.objects.filter(
                environment=c.env, change=template, rollout=100
            ).exists(),
            "活动须引用当前全量生效的已发布模板",
            409,
        )
        ensure(template.document["scene"] == scene, "模板与订阅主题不符")
        size = aud.members.count()
        budget = d.get("budget")
        ensure(
            isinstance(budget, dict)
            and set(budget) == {"accounts", "requests"}
            and size > 0
            and all(type(x) == int and size <= x <= 1000000 for x in budget.values()),
            "请求与账号预算均须覆盖人群",
        )
        doc = dict(
            name=string(d, "name", 60, 2),
            snapshot_id=str(aud.pk),
            snapshot_digest=aud.digest,
            content=template.document,
            template_rev=str(template.pk),
            size=size,
            scene=scene,
            schedule=aud.schedule.isoformat(),
            budget=budget,
        )
        if aud.topic == "route":
            from hiking_routes.services import published_routes

            doc["route_id"] = str(
                get(published_routes(), uuid=uid(d.get("route_id"))).uuid
            )
        else:
            ensure(not d.get("route_id"), "只有路线推荐可选择目标路线")
        row = create(
            c,
            "campaign",
            scene,
            doc,
            scheduled_at=aud.schedule,
            expires_at=min(aud.expires_at, aud.schedule + timedelta(hours=6)),
        )
        return detail(row)
    if op == "M38":
        return detail(get(q, pk=c.id))
    ensure(
        set(d)
        <= {
            "env",
            "environment",
            "action",
            "reason",
            "expected_rev",
            "approval_ref",
            "review_ref",
        },
        "执行命令不能修改已审批的预算、人群或内容",
    )
    action = d.get("action")
    string(d, "reason", 200, 5)
    if get(q, pk=c.id).scope == "system.announcement":
        c.check("system.publish")
    if action == "start":
        row = consume(c, "campaign")
        ensure(row.id == c.id and row.scheduled_at > now, "活动过期或审批不符", 409)
        ensure(current_audience(row), "受众快照已失效", 409)
        row.status = "scheduled"
    else:
        row = get(q.select_for_update(), pk=c.id)
        if action == "terminate" and row.status == "terminated":
            return detail(row)
        transitions = {
            "pause": ({"running", "scheduled"}, "paused"),
            "resume": ({"paused"}, "scheduled"),
            "terminate": ({"running", "scheduled", "paused"}, "terminated"),
        }
        ensure(
            action in transitions and row.status in transitions[action][0],
            "当前状态不能执行此操作",
            409,
        )
        if action == "resume":
            ensure(
                current_audience(row)
                and row.request_count < row.document["budget"]["requests"]
                and row.dispatched < row.document["budget"]["accounts"]
                and row.expires_at > now
                and row.reviews.filter(
                    consumed_at__isnull=False, expires_at__gt=now
                ).exists(),
                "批准过期",
                409,
            )
        row.status = transitions[action][1]
        if action == "terminate":
            from push_core.events import cancel

            cancel("campaign", str(row.pk), reason="campaign_terminated")
    version(row, d.get("expected_rev"))
    row.revision += 1
    row.save()
    return detail(row)


def detail(row):
    return dict(
        describe(row),
        snapshot_digest=row.document["snapshot_digest"],
        batches=row.batches,
        processed=row.processed,
        requests=row.request_count,
        remaining=row.document["size"] - row.processed,
        excluded=row.processed - row.dispatched,
        totals=list(
            Delivery.objects.filter(
                notice__intent__source_type="campaign",
                notice__intent__source_id=str(row.pk),
            )
            .values("status")
            .annotate(count=Count("pk"))
        ),
    )
