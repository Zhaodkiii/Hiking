"""Draft -> digest-bound independent review -> single consumption -> immutable deployment."""

import csv, io, secrets
from datetime import timedelta
from django.utils import timezone
from .models import ActiveRule, Change, Review, Suppression, Audit
from .common import alias, digest, get, items, string, uid, ensure, version, cutoff
from .catalog import SCENES
from .operations import window, audit_row, delivery, grouped_report
from push_core.models import Delivery
from push_mobile.models import Endpoint


def changes(c):
    return Change.objects.filter(environment=c.env)


def create(c, kind, scope, document, **kw):
    h = digest([kind, scope, c.env, document])
    c.after = h
    return Change.objects.create(
        kind=kind,
        scope=scope,
        document=document,
        digest=h,
        creator=c.user,
        environment=c.env,
        editors=[c.user.pk],
        **kw,
    )


def describe(row):
    return dict(
        id=str(row.id),
        draft_id=str(row.id),
        kind=row.kind,
        scope=row.scope,
        status=row.status,
        digest=row.digest,
        revision=str(row.revision),
        version=str(row.revision),
        document=row.document,
        creator=alias(row.creator_id),
        created_at=row.created_at,
        expires_at=row.expires_at,
    )


def review_row(row):
    return dict(
        active_rev=ActiveRule.objects.filter(
            environment=row.environment, scope=row.target.scope
        )
        .values_list("revision", flat=True)
        .first()
        or 1,
        id=str(row.pk),
        review_id=str(row.pk),
        target=describe(row.target),
        digest=row.digest,
        reason=row.reason,
        comment=row.comment,
        status=(
            "expired"
            if row.expires_at <= timezone.now()
            and row.status in ("approved", "pending")
            else row.status
        ),
        reviewer=alias(row.reviewer_id) if row.reviewer_id else None,
        creator=alias(row.creator_id),
        expires_at=row.expires_at,
        created_at=row.created_at,
        approval_ref=(
            str(row.id) if row.status == "approved" and not row.consumed_at else None
        ),
    )


def submit(c, row):
    ensure(row.status == "draft", "只能提交当前草稿", 409)
    ensure(c.user.pk in row.editors, "仅编辑人可提交", 403)
    if row.kind == "campaign":
        from .campaigns import current_audience

        ensure(current_audience(row), "受众快照已失效", 409)
        if row.scope == "system.announcement":
            c.check("system.publish")
        ensure(
            row.scheduled_at >= timezone.now() + timedelta(minutes=15),
            "发送时间须晚于提交至少 15 分钟",
        )
    row.status = "pending"
    row.save()
    r = Review.objects.create(
        target=row,
        creator=c.user,
        environment=c.env,
        digest=row.digest,
        reason=string(c.d, "reason", 300, 5),
        expires_at=min(
            timezone.now() + timedelta(hours=24),
            row.expires_at or timezone.now() + timedelta(hours=24),
        ),
    )
    return review_row(r)


def consume(c, kind):
    ref = c.d.get("approval_ref") or c.d.get("review_ref")
    review = get(Review.objects.select_for_update(), environment=c.env, pk=uid(ref))
    row = get(changes(c).select_for_update(), pk=review.target_id)
    ensure(
        row.kind == kind
        and row.status == "approved"
        and row.digest == review.digest
        and review.status == "approved"
        and not review.consumed_at
        and review.expires_at > timezone.now(),
        "审批不匹配、已使用或已过期",
        409,
    )
    review.consumed_at = timezone.now()
    review.save()
    row.status = "consumed"
    row.save()
    c.before = row.digest
    return row


def decision(c):
    d = c.d
    if c.op == "M26":
        q = (
            Review.objects.filter(environment=c.env)
            .select_related("target")
            .order_by("-created_at", "-pk")
        )
        if d.get("mine") in ("true", "1"):
            q = q.filter(creator=c.user)
        if d.get("status"):
            q = q.filter(status=d["status"])
        return items(q, c, review_row)
    if c.op == "M19":
        kind = d.get("target_type")
        if kind in ("restore", "release", "export", "rollback"):
            if kind == "restore":
                c.check("gate.write")
                scope = d.get("target_id")
                rule = get(
                    ActiveRule.objects,
                    scope="gate:" + str(scope),
                    environment=c.env,
                    enabled=False,
                )
                row = create(c, kind, scope, dict(revision=rule.revision))
            elif kind == "release":
                c.check("suppression.release")
                s = get(
                    Suppression.objects,
                    environment=c.env,
                    pk=uid(d.get("target_id")),
                    released_at=None,
                )
                row = create(
                    c,
                    kind,
                    str(s.pk),
                    dict(revision=s.revision, alias=alias(s.user_id), reason=s.reason),
                )
            elif kind == "export":
                c.check("export.create")
                report = d.get("report")
                ensure(report in EXPORT_PERMISSIONS)
                c.check(EXPORT_PERMISSIONS[report])
                filters = d.get("filters", {})
                ensure(isinstance(filters, dict))
                if "days" in filters:
                    days = filters["days"]
                    ensure(
                        set(filters) == {"days"}
                        and type(days) is int
                        and days in (1, 7, 14, 31)
                    )
                    end = timezone.now()
                    dates = dict(
                        created_at__gte=end - timedelta(days=days), created_at__lt=end
                    )
                else:
                    ensure(set(filters) <= {"from", "to"}, "请指定导出的时间范围")
                    dates = window(filters)
                row = create(
                    c,
                    kind,
                    report,
                    dict(
                        report=report,
                        filters={k: v.isoformat() for k, v in dates.items()},
                        columns=columns(report),
                        ticket=string(d, "ticket", 60),
                    ),
                )
            else:
                c.check("version.rollback")
                source = get(
                    changes(c),
                    pk=uid(d.get("target_id")),
                    status="published",
                    kind__in=["template", "scene"],
                )
                row = create(
                    c,
                    kind,
                    source.scope,
                    dict(source=str(source.id), digest=source.digest),
                )
        else:
            row = get(changes(c).select_for_update(), pk=uid(d.get("target_id")))
            ensure(
                row.digest == d.get("digest")
                and row.kind == kind
                and str(d.get("version")) == str(row.revision),
                "送审内容已变化",
                409,
            )
        return submit(c, row)
    review = get(Review.objects.select_for_update(), pk=c.id, environment=c.env)
    row = get(changes(c).select_for_update(), pk=review.target_id)
    ensure(
        review.creator_id != c.user.pk and c.user.pk not in row.editors,
        "申请人与编辑者均不能自审",
        403,
    )
    ensure(
        row.status == "pending"
        and review.status == "pending"
        and review.expires_at > timezone.now()
        and review.digest == row.digest == d.get("digest"),
        "审批已处理、过期或内容不符",
        409,
    )
    ensure(d.get("decision") in ("approve", "reject"))
    review.status = "approved" if d["decision"] == "approve" else "rejected"
    review.comment = string(d, "comment", 300, 5)
    review.reviewer = c.user
    review.save()
    row.status = review.status
    row.save()
    c.after = row.digest
    return review_row(review)


from .rendering import render, variables, SAMPLE, preview


def template(d):
    scene = d.get("scene")
    ensure(
        scene in SCENES and SCENES[scene]["enabled"] and scene != "device.probe",
        "场景不可配置",
    )
    ensure(
        d.get("locale") in ("zh-Hans", "zh-Hant", "en") and d.get("channel") == "apns"
    )
    ensure(d.get("route_kind", "source") == "source", "目标由业务决定")
    title = string(d, "title", 96)
    body = string(d, "body", 240)
    names = variables(title, body)
    ensure(
        not d.get("variables") or set(d["variables"]) == set(names),
        "声明的变量与实际文案不匹配",
    )
    doc = dict(
        scene=scene,
        title=title,
        body=body,
        locale=d["locale"],
        channel="apns",
        route_kind="source",
        variables=names,
    )
    final, _ = render(doc, SAMPLE)
    ensure(
        len(final["title"]) <= 32 and len(final["body"]) <= 90,
        "替换变量后标题最多 32 字，正文最多 90 字",
    )
    return doc


def rule_info(c, scene, rules=None):
    if rules is None:
        rules = {
            r.scope: r
            for r in ActiveRule.objects.filter(
                environment=c.env, scope__in=["gate:" + scene, "scene:" + scene]
            )
        }
    return dict(
        scene=scene,
        **SCENES[scene],
        gate_enabled=getattr(rules.get("gate:" + scene), "enabled", True),
        gate_rev=str(getattr(rules.get("gate:" + scene), "revision", 1)),
        revision=str(getattr(rules.get("scene:" + scene), "revision", 1)),
    )


def publish(c):
    d = c.d
    if c.op == "M22":
        proposal = consume(c, "rollback")
        origin = get(changes(c), pk=uid(d["source_version"]), status="published")
        ensure(
            proposal.document["source"] == str(origin.id)
            and proposal.document["digest"] == origin.digest,
            "回退版本不匹配",
            409,
        )
        row = create(c, origin.kind, origin.scope, origin.document)
        ratio = 100
    else:
        kind = get(changes(c), pk=c.id).kind
        ensure(kind in ("template", "scene"))
        row = consume(c, kind)
        ensure(row.id == c.id and row.digest == d["digest"], "批准的版本不匹配", 409)
        ratio = int(d["rollout"])
        ensure(ratio in (5, 25, 100))
    active, _ = ActiveRule.objects.select_for_update().get_or_create(
        environment=c.env, scope=row.scope, defaults={"creator": c.user}
    )
    if c.op == "M21":
        version(active, d.get("previous_rev"))
    else:
        ensure(active.change_id == c.id, "当前版本已变更", 409)
    if c.env == "production" and c.op == "M21":
        continuing = active.change is not None and active.change.digest == row.digest
        if ratio == 5:
            ensure(not continuing, "相同版本不能重新开启首档灰度", 409)
        else:
            ensure(
                continuing
                and active.rollout == {25: 5, 100: 25}[ratio]
                and timezone.now() - active.updated_at >= timedelta(minutes=30),
                "生产发布须对相同内容逐档复核，按 5%、25%、100% 灰度，每档至少 30 分钟",
                409,
            )
    if not active.change or active.change.digest != row.digest:
        active.previous = active.change
    active.change = row
    active.rollout = ratio
    active.revision += 1
    active.save()
    row.status = "published"
    row.save()
    c.after = row.digest
    return dict(
        describe(row),
        published_rev=str(active.revision),
        effective_at=active.updated_at,
        new_version=str(row.id),
    )


def suppressions(c):
    q = Suppression.objects.filter(environment=c.env)
    d = c.d
    if c.op == "M23":
        return items(
            q.order_by("-created_at", "-pk"),
            c,
            lambda s: dict(
                id=str(s.pk),
                alias=alias(s.user_id),
                channel=s.channel,
                reason=s.reason,
                until=s.until,
                revision=str(s.revision),
                status=(
                    "released"
                    if s.released_at
                    else "active" if s.until > timezone.now() else "expired"
                ),
            ),
        )
    if c.op == "M24":
        string(d, "ticket", 60)
        e = get(Endpoint.objects, pk=uid(d.get("target_ref")), environment=c.env)
        until = cutoff(d.get("until"))
        ensure(
            timezone.now() < until <= timezone.now() + timedelta(days=30)
            and d.get("channel") == "apns",
            "仅支持 APNs 和未来 30 天内",
        )
        s = q.create(
            creator=c.user,
            user_id=e.user_id,
            channel="apns",
            reason=string(d, "reason", 200, 5),
            until=until,
            environment=c.env,
        )
        return dict(suppression_id=str(s.id), effective_at=s.created_at)
    proposal = consume(c, "release")
    s = get(q.select_for_update(), pk=c.id, released_at=None)
    ensure(
        proposal.scope == str(s.pk) and proposal.document["revision"] == s.revision,
        "申请对象不符",
        409,
    )
    version(s, d.get("revision"))
    s.released_at = timezone.now()
    s.revision += 1
    s.save()
    return dict(state="released", effective_at=s.released_at)


EXPORT_PERMISSIONS = {
    "audit": "audit.read",
    "deliveries": "delivery.read",
    "analytics": "analytics.read",
}


def columns(report):
    if report == "analytics":
        return ["label", "accounts", "total", "accepted", "unknown"]
    return (
        ["id", "actor", "action", "request_id", "result", "created_at"]
        if report == "audit"
        else ["id", "scene", "status", "attempts", "accepted_at", "created_at"]
    )


def exports(c):
    if c.op == "M35":
        row = consume(c, "export")
        c.check(EXPORT_PERMISSIONS[row.document["report"]])
        ensure(c.user.pk == row.creator_id, "仅申请人可导出", 403)
        row.status = "ready"
        row.expires_at = timezone.now() + timedelta(hours=24)
        row.save()
        return dict(export_id=str(row.pk), expires_at=row.expires_at)
    row = get(
        changes(c).select_for_update(),
        kind="export",
        creator=c.user,
        pk=c.id,
        status="ready",
    )
    ensure(row.expires_at > timezone.now(), "导出已过期", 410)
    report = row.document["report"]
    c.check(EXPORT_PERMISSIONS[report])
    ref = c.request.headers.get("X-Download-Ref")
    if not ref:
        key = secrets.token_urlsafe(32)
        row.download_hash = digest(key)
        row.download_until = timezone.now() + timedelta(minutes=5)
        row.save()
        return dict(state=row.status, expires_at=row.expires_at, download_ref=key)
    ensure(
        row.download_hash == digest(ref) and row.download_until > timezone.now(),
        "下载引用已失效",
        410,
    )
    row.download_hash = ""
    row.save()
    qs = (
        Audit.objects
        if report == "audit"
        else Delivery.objects.select_related("notice__intent")
    )
    source = qs.filter(environment=c.env, **row.document["filters"]).order_by(
        "-created_at"
    )
    if report == "analytics":
        records = grouped_report(
            source.exclude(notice__intent__scene="device.probe"),
            "notice__intent__scene",
        )
    else:
        ensure(source.count() <= 10000, "超过 10,000 行，请缩小范围")
        encode = audit_row if report == "audit" else delivery
        records = (encode(record) for record in source.iterator())
    output = io.StringIO()
    writer = csv.writer(output)
    cols = columns(report)
    writer.writerow(cols)
    for data in records:
        vals = [str(data[k]) if data[k] is not None else "" for k in cols]
        writer.writerow(
            [
                "'" + v if v.startswith(("=", "-", "+", "@", "\n", "\t", "\r")) else v
                for v in vals
            ]
        )
    return dict(csv=output.getvalue())


def workflow(c):
    op, d = c.op, c.d
    if op in ("M19", "M20", "M26"):
        return decision(c)
    if op in ("M21", "M22"):
        return publish(c)
    if op in ("M23", "M24", "M25"):
        return suppressions(c)
    if op in ("M35", "M36"):
        return exports(c)
    if op == "M12":
        rows = [
            s for s in SCENES if not d.get("domain") or s.startswith(d["domain"] + ".")
        ]
        rules = {r.scope: r for r in ActiveRule.objects.filter(environment=c.env)}
        gate = rules.get("gate:apns")
        return dict(
            items(rows, c, lambda x: rule_info(c, x, rules)),
            gate=dict(
                scene="apns",
                gate_enabled=gate.enabled if gate else True,
                gate_rev=str(gate.revision if gate else 1),
            ),
        )
    if op in ("M13", "M14"):
        key = c.path["key"]
        ensure(key in SCENES, "未知场景", 404)
        info = rule_info(c, key)
        if op == "M13":
            q = changes(c).filter(scope="scene:" + key).order_by("-created_at")
            return dict(
                rule=info,
                versions=[describe(v) for v in q[:50]],
                template_refs=[
                    str(x.pk)
                    for x in changes(c).filter(
                        kind="template", scope__startswith="template:" + key + ":"
                    )[:50]
                ],
                dependencies=[key.split(".")[0]],
            )
        ensure(info["enabled"] and key != "device.probe", "只读场景")
        ensure(str(c.match).strip('"') == info["revision"], "版本已改变", 412)
        policy = d.get("policy", {})
        string(d, "ticket", 60)
        ensure(
            set(policy) == {"ttl", "enabled"}
            and type(policy["enabled"]) == bool
            and 0 < int(policy["ttl"]) <= info["ttl"],
            "仅允许收紧时效或关闭",
        )
        row = create(
            c,
            "scene",
            "scene:" + key,
            dict(scene=key, enabled=policy["enabled"], ttl=int(policy["ttl"])),
        )
        return dict(describe(row), diff=row.document, risk="tighten")
    q = changes(c).filter(kind="template")
    if op == "M15":
        if d.get("scene"):
            q = q.filter(scope__startswith="template:" + d["scene"] + ":")
        if d.get("status"):
            q = q.filter(status=d["status"])
        return items(q.order_by("-created_at", "-pk"), c, describe)
    if op == "M16":
        doc = template(d)
        row = create(c, "template", f"template:{doc['scene']}:{doc['locale']}", doc)
    elif op == "M17":
        row = get(q.select_for_update(), pk=c.id, status="draft")
        version(row, c.match)
        ensure(set(d["fields"]) <= {"title", "body"})
        c.before = row.digest
        row.document = template({**row.document, **d["fields"], "variables": []})
        row.revision += 1
        row.digest = digest([row.kind, row.scope, c.env, row.document])
        row.editors = list(set([*row.editors, c.user.pk]))
        row.save()
        c.after = row.digest
    else:
        row = get(q, pk=uid(d.get("draft_id")))
        return preview(
            row.document, d.get("privacy", "generic"), d.get("fixture", "synthetic")
        )
    return dict(
        describe(row), byte_size=preview(row.document, "type", "synthetic")["byte_size"]
    )
