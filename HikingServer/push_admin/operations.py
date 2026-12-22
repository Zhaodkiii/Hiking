"""Read models contain only opaque diagnostic references and allowlisted metadata."""

import json, os, re
from datetime import timedelta
from django.conf import settings
from django.utils import timezone
from django.db.models import Count, Q, F
from push_core.models import Intent, Delivery, Attempt
from push_mobile.models import Endpoint, Observation
from notification_center.models import NotificationMessage
from .models import Probe, Audit, ActiveRule, RecordRef
from .catalog import SCENES
from .common import ensure, alias, cutoff, items, get, string, uid, version, digest


def allowed():
    try:
        spec = getattr(settings, "PUSH_PROBE_WHITELIST", None) or json.loads(
            os.getenv("PUSH_PROBE_WHITELIST", "{}")
        )
        return {
            uid(k): cutoff(v)
            for k, v in spec.items()
            if timezone.now() < cutoff(v) <= timezone.now() + timedelta(days=1)
        }
    except Exception:
        return {}


def checks():
    path = settings.APNS_AUTH_KEY_PATH
    result = dict(
        key_file=bool(
            path
            and os.path.isfile(path)
            and os.access(path, os.R_OK)
            and os.stat(path).st_mode & 0o077 == 0
        ),
        issuer=bool(settings.APNS_KEY_ID and settings.APNS_TEAM_ID),
        topic=settings.APNS_TOPIC == "cn.zhaodk.DreamHua",
    )
    from accounts.infrastructure.apns_provider import APNsProvider

    try:
        result["signature"] = bool(APNsProvider._build_jwt())
    except Exception:
        result["signature"] = False
    return result


def probes(c):
    now = timezone.now()
    allow = allowed()
    eps = Endpoint.objects.filter(
        environment=c.env,
        id__in=allow,
        active=True,
        disabled=False,
        lease_until__gt=now,
        permission__in=("authorized", "provisional"),
    )
    qs = Probe.objects.filter(environment=c.env)
    if c.op == "M01":
        valid = checks()
        last = qs.order_by("-created_at").first()
        return dict(
            external_enabled=settings.PUSH_EXTERNAL_ENABLED,
            provider="APNs",
            env=c.env,
            topic=settings.APNS_TOPIC,
            checks=valid,
            state="configured" if all(valid.values()) else "incomplete",
            last_probe=str(last.id) if last else None,
            last_accepted=Delivery.objects.filter(
                environment=c.env, accepted_at__isnull=False
            )
            .order_by("-accepted_at")
            .values_list("accepted_at", flat=True)
            .first(),
            items=(
                [
                    dict(
                        endpoint_ref=str(e.id),
                        alias="测试机 " + str(e.id)[:8],
                        build=e.client_build,
                        last_seen=e.last_seen,
                        expires_at=allow[e.id],
                    )
                    for e in eps
                ]
                if c.env == "sandbox"
                else []
            ),
        )
    ensure(c.env == "sandbox", "仅限开发沙盒", 403)
    if c.op == "M02":
        string(c.d, "ticket", 60)
        ensure(settings.PUSH_EXTERNAL_ENABLED, "环境总闸关闭", 409)
        ensure(all(checks().values()), "沙盒配置未就绪", 503)
        from push_mobile.bridge import endpoints

        ep = get(
            eps.select_for_update().filter(pk__in=endpoints().values("pk")),
            pk=uid(c.d.get("endpoint_ref")),
        )
        nonce = uid(c.d.get("nonce"))
        ensure(not qs.filter(nonce=nonce).exists(), "重复探测编号", 409)
        ensure(
            not qs.filter(
                endpoint=ep.id, created_at__gte=now - timedelta(minutes=1)
            ).exists()
            and qs.filter(
                creator=c.user, created_at__gte=now - timedelta(hours=1)
            ).count()
            < 10,
            "探测过于频繁",
            429,
        )
        p = Probe.objects.create(
            environment=c.env,
            creator=c.user,
            endpoint=ep.id,
            nonce=nonce,
            expires_at=now + timedelta(seconds=120),
        )
        from push_core.events import emit

        n = emit(
            "device.probe",
            key=f"probe:{p.id}",
            user_id=ep.user_id,
            source_type="probe",
            source_id=str(p.id),
            endpoint_id=ep.id,
            title="推送测试",
            summary="测试编号 " + str(p.id)[:8],
        )
        ensure(n, "探测未建立", 503)
        p.notice = n.pk
        p.save()
        return dict(
            probe_id=str(p.pk), trace_id=str(n.intent_id), expires_at=p.expires_at
        )
    p = get(qs.select_for_update(), pk=c.id)
    if c.op == "M04":
        ensure(not p.observation, "已登记观察结果", 409)
        ensure(type(c.d.get("observed")) == bool)
        p.observation = dict(
            observed=c.d["observed"],
            auditor=c.actor,
            at=now.isoformat(),
            build=string(c.d, "build"),
            test_case=string(c.d, "test_case"),
            proof_ref=string(c.d, "proof_ref"),
        )
        p.save()
        return dict(p.observation, result="recorded")
    ds = Delivery.objects.filter(notice_id=p.notice, environment=c.env)
    d = ds.first()
    return dict(
        id=str(p.pk),
        state=d.status if d else "pending",
        attempts=d.attempts if d else 0,
        accepted_at=d.accepted_at if d else None,
        observation=p.observation or None,
        expired=p.expires_at < now,
    )


def window(d):
    end = cutoff(d["to"]) if d.get("to") else timezone.now()
    start = cutoff(d["from"]) if d.get("from") else end - timedelta(days=1)
    ensure(start < end <= start + timedelta(days=31), "最多查询连续 31 天")
    return dict(created_at__gte=start, created_at__lt=end)


def safe(code):
    return code if re.fullmatch(r"[a-zA-Z0-9_.:-]{0,70}", code or "") else "other"


def delivery(d):
    return dict(
        id=str(d.id),
        trace_id=str(d.notice.intent_id),
        scene=d.notice.intent.scene,
        channel="apns",
        environment=d.environment,
        alias=alias(d.notice.user_id),
        generation=str(d.token_generation),
        status=d.status,
        reason=safe(d.reason),
        attempts=d.attempts,
        accepted_at=d.accepted_at,
        created_at=d.created_at,
        revision=str(int(d.updated_at.timestamp() * 1000000)),
        expires_at=d.notice.intent.expires_at,
    )


def message(m):
    ref, _ = RecordRef.objects.get_or_create(message=m)
    return dict(
        id=str(ref.id),
        channel=m.channel,
        status=m.status,
        created_at=m.created_at,
        alias=alias(m.user_id) if m.user_id else "验证渠道",
        provider_status=safe(m.provider_status),
    )


def audit_row(a):
    return dict(
        id=str(a.pk),
        actor=a.actor,
        request_id=str(a.request_id),
        action=a.action,
        target=a.target,
        result=a.result,
        ticket=a.ticket,
        reason=a.reason,
        created_at=a.created_at,
        before=a.before,
        after=a.after,
    )


def controls(c):
    d = c.d
    scope = c.path["scope"]
    ensure(scope == "apns" or scope in SCENES)
    rule, _ = ActiveRule.objects.select_for_update().get_or_create(
        scope="gate:" + scope, environment=c.env, defaults=dict(creator=c.user)
    )
    version(rule, d.get("expected_rev"))
    ensure(type(d.get("enabled")) == bool)
    string(d, "reason", 200, 10)
    if d["enabled"] and c.env == "production":
        from .workflows import consume

        proposal = consume(c, "restore")
        ensure(
            proposal.scope == scope and proposal.document["revision"] == rule.revision,
            "批准的范围或版本不符",
            409,
        )
    c.before = digest([scope, rule.enabled, rule.revision])
    rule.enabled = d["enabled"]
    rule.revision += 1
    rule.save()
    c.after = digest([scope, rule.enabled, rule.revision])
    return dict(
        state="enabled" if rule.enabled else "stopped",
        revision=str(rule.revision),
        effective_at=rule.updated_at,
    )


def totals(ds):
    counts = {
        r["status"]: r["n"]
        for r in ds.order_by().values("status").annotate(n=Count("pk"))
    }
    ids = ds.values("pk")
    requests = Attempt.objects.filter(delivery_id__in=ids).aggregate(
        total=Count("pk"), success=Count("pk", filter=Q(code=200))
    )
    pending = (
        ds.filter(
            status__in=["ready", "waiting", "retry_wait"], next_at__lte=timezone.now()
        )
        .order_by("next_at")
        .first()
    )
    lag = int((timezone.now() - pending.next_at).total_seconds()) if pending else 0
    return dict(
        counts=counts,
        lag=lag,
        health="delayed" if lag > 60 else ("normal" if counts else "unknown"),
        denominators=requests,
        acceptance=(
            requests["success"] / requests["total"] if requests["total"] else None
        ),
        freshness=timezone.now(),
    )


def grouped_report(ds, field):
    """Combine low-count buckets with a neighbour and count actual distinct accounts."""
    measures = dict(
        accounts=Count("notice__user_id", distinct=True),
        total=Count("pk"),
        accepted=Count("pk", filter=Q(status="accepted")),
        unknown=Count("pk", filter=Q(status="unknown")),
    )
    series, small = [], []
    for row in (
        ds.order_by().values(field).annotate(**measures).order_by("accounts", field)
    ):
        label = row.pop(field)
        if row["accounts"] < 20:
            small.append(label)
        else:
            series.append(dict(label=label, **row))
    if small:
        if series:
            small.append(series.pop(0)["label"])
        combined = ds.filter(**{field + "__in": small}).aggregate(**measures)
        if combined["accounts"] >= 20:
            series.append(dict(label="合并分组", **combined))
    return series


def operate(c):
    op, d = c.op, c.d
    if op in ("M01", "M02", "M03", "M04"):
        return probes(c)
    if op == "M10":
        return controls(c)
    when = window(d)
    if op == "M34":
        q = Audit.objects.filter(environment=c.env, **when)
        for k in ["actor", "target", "request_id", "action"]:
            if d.get(k):
                q = q.filter(**{k: d[k]})
        return items(q.order_by("-created_at", "-id"), c, audit_row)
    ds = Delivery.objects.filter(environment=c.env).select_related("notice__intent")
    if op in ("M05", "M06"):
        q = Intent.objects.filter(notice__delivery__environment=c.env).distinct()
        if op == "M05":
            q = q.filter(**when)
            if d.get("scene"):
                q = q.filter(scene=d["scene"])
            if d.get("trace_id"):
                q = q.filter(pk=uid(d["trace_id"]))
            if d.get("status"):
                q = q.filter(notice__delivery__status=d["status"])
            return items(
                q.order_by("-created_at", "-pk"),
                c,
                lambda x: dict(
                    id=str(x.id),
                    trace_id=str(x.id),
                    scene=x.scene,
                    created_at=x.created_at,
                    expires_at=x.expires_at,
                    revision=x.revision,
                ),
            )
        row = get(q, pk=c.id)
        recipients = ds.filter(notice__intent=row)
        timeline = [delivery(x) for x in recipients[:100]]
        return dict(
            scene=row.scene,
            created_at=row.created_at,
            timeline=timeline,
            decision=list(
                recipients.order_by().values("status").annotate(count=Count("pk"))
            ),
            redacted_targets=[i["alias"] for i in timeline],
            attempts=Attempt.objects.filter(delivery__in=recipients).count(),
            observations=list(
                Observation.objects.filter(notice__intent=row).values("kind", "at")[
                    :100
                ]
            ),
        )
    if op == "M37" or (op == "M08" and RecordRef.objects.filter(pk=c.id).exists()):
        record = get(RecordRef.objects.select_related("message"), pk=c.id)
        m = record.message
        if op == "M37":
            string(d, "ticket", 60)
            ensure(m.channel == "sms")
            from notification_center.services import NotificationCenterService

            m = NotificationCenterService.query_sms_send_details_for_message(
                message_id=m.id, request_id=str(c.ref), operator_user_id=c.user.id
            )
            return dict(
                masked_provider_status=safe(m.provider_status),
                observed_at=timezone.now(),
            )
        return message(m)
    if op == "M08":
        row = get(ds, pk=c.id)
        return dict(
            delivery(row),
            timeline=[
                dict(
                    number=x.number,
                    status_code=x.code,
                    reason=safe(x.reason),
                    apns_id=x.apns_id,
                    duration_ms=x.duration_ms,
                    created_at=x.created_at,
                )
                for x in Attempt.objects.filter(delivery=row).order_by("number")
            ],
        )
    if op == "M09":
        string(d, "ticket", 60)
        string(d, "reason", 200, 10)
        row = get(ds.select_for_update(), pk=c.id)
        ensure(
            delivery(row)["revision"] == str(d.get("expected_rev")), "记录已更新", 409
        )
        from push_core.dispatch import retry

        ensure(retry(row.pk), "当前投递不允许重试", 409)
        return dict(job_id=str(c.id), state="queued")
    ds = ds.filter(**when)
    if d.get("scene"):
        ds = ds.filter(notice__intent__scene=d["scene"])
    if d.get("status"):
        ds = ds.filter(status=d["status"])
    if d.get("trace_id"):
        ds = ds.filter(notice__intent_id=uid(d["trace_id"]))
    if op == "M07":
        channel = c.path["channel"]
        ensure(channel in ("all", "apns", "email", "sms"))
        ms = NotificationMessage.objects.filter(channel__in=["email", "sms"], **when)
        if d.get("status"):
            ms = ms.filter(status=d["status"])
        if d.get("scene") or d.get("trace_id"):
            ms = ms.none()
        if channel in ("email", "sms"):
            result = items(
                ms.filter(channel=channel).order_by("-created_at", "-pk"), c, message
            )
        elif channel == "all":
            from django.db.models import Value, CharField
            from django.db.models.functions import Cast

            def source(q, k):
                return (
                    q.order_by()
                    .annotate(src=Value(k), ref=Cast("pk", CharField()))
                    .values("src", "ref", "created_at")
                )

            combined = (
                source(ds, "push")
                .union(source(ms, "auth"), all=True)
                .order_by("-created_at", "-src", "-ref")
            )
            result = items(
                combined,
                c,
                lambda r: (
                    delivery(ds.get(pk=r["ref"]))
                    if r["src"] == "push"
                    else message(ms.get(pk=int(r["ref"])))
                ),
            )
        else:
            result = items(ds.order_by("-created_at", "-pk"), c, delivery)
        return dict(result, summary=dict(total=result["pagination"]["total"]))
    if op == "M11":
        return dict(
            totals(ds),
            items=list(
                dict(row, reason=safe(row["reason"]))
                for row in ds.values("status", "reason")
                .annotate(count=Count("pk"))
                .order_by("-count")[:5]
            ),
        )
    ds = ds.exclude(notice__intent__scene="device.probe")
    ensure(d.get("dimension", "scene") in ("scene", "status", "environment"))
    field = {
        "scene": "notice__intent__scene",
        "status": "status",
        "environment": "environment",
    }[d.get("dimension", "scene")]
    series = grouped_report(ds, field)
    report = (
        totals(ds)
        if ds.values("notice__user_id").distinct().count() >= 20
        else {"denominators": None, "freshness": timezone.now()}
    )
    if report["denominators"]:
        eligible = ds.filter(
            accepted_at__isnull=False,
            accepted_at__lte=timezone.now() - timedelta(hours=24),
        )
        observed = Observation.objects.filter(
            notice__delivery__in=eligible,
            endpoint=F("notice__delivery__endpoint"),
            at__gte=F("notice__delivery__accepted_at"),
            at__lt=F("notice__delivery__accepted_at") + timedelta(hours=24),
        )
        from .attribution import attribute

        report["attribution"] = attribute(ds)
        report["matured"] = eligible.count()
        report["opened"] = (
            observed.filter(kind="opened")
            .values("notice", "endpoint")
            .distinct()
            .count()
        )
        report["presented"] = (
            observed.filter(kind="foreground_presented")
            .values("notice", "endpoint")
            .distinct()
            .count()
        )
    return dict(report, series=series, items=series)
