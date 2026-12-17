from collections import Counter, defaultdict
from datetime import timedelta

from django.contrib.auth import get_user_model
from django.contrib.auth.models import AnonymousUser
from django.core.paginator import Paginator
from django.db import transaction
from django.db.models import Count, Q
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import serializers
from rest_framework.exceptions import PermissionDenied
from rest_framework.permissions import AllowAny

from accounts import avatars
from accounts.models import LoginAudit
from backoffice.audit import write_audit_log
from backoffice.rbac import has_permission_code
from common.exceptions import APIError
from common.permissions import AdminOnlyPermission
from common.response import success_response
from hiking_records.views import PrivateJSONView

from .community_rules import active, medals
from .models import (
    CommunityAction,
    CommunityReport,
    HikingFollow,
    HikingMedal,
    HikingProfile,
    Route,
    RouteFavorite,
)
from .profiles import require_formal, summary, visible_profiles
from .services import capabilities, operator_regions, route_queryset
from .views import validated

User = get_user_model()


def allowed(user, key):
    return user.is_superuser or (
        user.is_staff and has_permission_code(user.pk, "community:" + key)
    )


def require(user, key):
    if not allowed(user, key):
        raise PermissionDenied()


def scoped(user, qs):
    regions = operator_regions(user)
    return qs.filter(destination__region_code__in=regions) if regions else qs


def counts(qs, field):
    return {
        r[field]: r["n"] for r in qs.values(field).annotate(n=Count("pk")).order_by()
    }


def cards(operator, users):
    users = list(users)
    ids = [u.pk for u in users]
    profiles = {p.user_id: p for p in HikingProfile.objects.filter(user_id__in=ids)}
    visible = set(
        visible_profiles(AnonymousUser())
        .filter(user_id__in=ids)
        .values_list("user_id", flat=True)
    )
    public = scoped(operator, route_queryset()).filter(owner_id__in=ids)
    works = counts(public, "owner_id")
    likes = counts(RouteFavorite.objects.filter(route__in=public), "route__owner_id")
    fans = counts(HikingFollow.objects.filter(target_id__in=ids), "target_id")
    follows = counts(HikingFollow.objects.filter(follower_id__in=ids), "follower_id")
    images = avatars.public_many(users)
    violations = (
        counts(
            CommunityReport.objects.filter(subject_id__in=ids, status="confirm"),
            "subject_id",
        )
        if allowed(operator, "moderate")
        else {}
    )
    access = allowed(operator, "moderate") and not operator_regions(operator)
    return [
        dict(
            id=u.pk,
            nickname=(
                p.nickname
                if p and (access or u.pk in visible)
                else "用户 #" + str(u.pk)
            ),
            violations=violations.get(u.pk, 0) if access else None,
            active=u.is_active,
            avatar=(
                images.get(u.pk, {}).get("avatar_url")
                if access or u.pk in visible
                else None
            ),
            visible=u.pk in visible,
            requested=bool(p and p.is_public),
            verified=bool(p and p.verified),
            recommended=bool(p and p.recommended),
            works=works.get(u.pk, 0),
            likes=likes.get(u.pk, 0),
            fans=fans.get(u.pk, 0),
            follows=follows.get(u.pk, 0),
            joined=u.date_joined,
        )
        for u in users
        for p in [profiles.get(u.pk)]
    ]


class ReportInput(serializers.Serializer):
    category = serializers.ChoiceField(
        choices=["profile", "avatar", "nickname", "bio", "route", "photo"]
    )
    target = serializers.UUIDField()
    photo = serializers.UUIDField(required=False)
    reason = serializers.CharField(max_length=500)


class Report(PrivateJSONView):
    @transaction.atomic
    def post(self, request):
        require_formal(request.user)
        data = validated(ReportInput, request.data)
        kind, key = data["category"], data["target"]
        resource = str(key)
        if kind in ("route", "photo"):
            route = get_object_or_404(route_queryset(), uuid=key, owner__isnull=False)
            owner = route.owner_id
            if kind == "photo":
                v = route.published_version
                files = v.public_photos + [
                    f for w in v.public_waypoints for f in w.get("photos", [])
                ]
                if not data.get("photo") or not any(
                    f.get("file_id") == str(data["photo"]) for f in files
                ):
                    raise APIError("INVALID_PHOTO", status_code=400)
                resource += "/" + str(data["photo"])
        else:
            owner = get_object_or_404(
                visible_profiles(request.user), public_id=key
            ).user_id
        if owner == request.user.pk:
            raise APIError("SELF_REPORT", status_code=400)
        User.objects.select_for_update().get(pk=request.user.pk)
        row, _ = CommunityReport.objects.get_or_create(
            reporter=request.user,
            subject_id=owner,
            category=kind,
            resource=resource,
            status="pending",
            defaults={"reason": data["reason"]},
        )
        return success_response({"id": row.pk})


class Recommendations(PrivateJSONView):
    permission_classes = (AllowAny,)

    def get(self, request):
        qs = (
            visible_profiles(request.user)
            .filter(recommended=True, user_id__in=route_queryset().values("owner_id"))
            .exclude(user_id=request.user.pk)
        )
        return success_response(
            {
                "items": [
                    summary(request.user, p)
                    for p in qs.select_related("user").order_by("-pk")[:10]
                ]
            }
        )


def analytics(operator):
    today = timezone.localdate()
    start = today - timedelta(days=59)
    users = User.objects.filter(date_joined__date__gte=start).values_list(
        "pk", "date_joined"
    )
    cohorts = defaultdict(set)
    visits = defaultdict(set)
    for uid, at in users.iterator():
        cohorts[timezone.localtime(at).date()].add(uid)
    for uid, at in (
        LoginAudit.objects.filter(
            outcome="success", user__isnull=False, created_at__date__gte=start
        )
        .values_list("user_id", "created_at")
        .iterator()
    ):
        visits[timezone.localtime(at).date()].add(uid)
    public = scoped(operator, route_queryset()).filter(owner__isnull=False)
    daily = Counter(
        timezone.localtime(t).date()
        for t in public.filter(updated_at__date__gte=start).values_list(
            "updated_at", flat=True
        )
    )
    rows = []
    for n in range(60):
        day = today - timedelta(days=n)
        group = cohorts[day]
        values = {}
        for lag in [1, 7, 30]:
            later = day + timedelta(days=lag)
            values[f"d{lag}"] = (
                round(100 * len(group & visits[later]) / len(group), 1)
                if group and later < today
                else None
            )
        rows.append(
            dict(
                date=day,
                joined=len(group),
                logins=len(visits[day]),
                routes=daily[day],
                **values,
            )
        )
    leaders = (
        public.values("owner_id")
        .annotate(total=Count("pk"))
        .order_by("-total", "owner_id")[:10]
    )
    lookup = User.objects.in_bulk([r["owner_id"] for r in leaders])
    return dict(
        items=rows,
        total=User.objects.count(),
        creators=public.values("owner_id").order_by().distinct().count(),
        leaders=cards(operator, [lookup[r["owner_id"]] for r in leaders]),
    )


class Mutation(serializers.Serializer):
    action = serializers.ChoiceField(
        choices=[
            "hide",
            "social",
            "publish",
            "revoke",
            "creator",
            "medal",
            "dismiss",
            "confirm",
        ]
    )
    reason = serializers.CharField(max_length=500)
    revision = serializers.IntegerField(min_value=1, required=False)
    days = serializers.IntegerField(min_value=1, max_value=365, required=False)
    enabled = serializers.BooleanField(required=False)
    verified = serializers.BooleanField(required=False)
    recommended = serializers.BooleanField(required=False)
    threshold = serializers.IntegerField(min_value=1, max_value=1000000, required=False)
    title = serializers.CharField(max_length=12, required=False)


class CommunityAdmin(PrivateJSONView):
    permission_classes = [AdminOnlyPermission]

    def get(self, request, section, pk=None):
        user = request.user
        require(user, "view")
        if allowed(user, "moderate") and section in ("creators", "members"):
            write_audit_log(
                request, action="community.directory", resource_type=section
            )
        query = request.query_params

        def paginate(rows, transform=list):
            page = Paginator(rows, 20).get_page(query.get("page", 1))
            return success_response(
                dict(items=transform(page.object_list), total=page.paginator.count)
            )

        if section == "reports" and operator_regions(user):
            raise PermissionDenied()
        if section == "analytics":
            require(user, "analytics")
            return success_response(analytics(user))
        if section == "medals":
            require(user, "operate")
            return success_response({"items": medals()})
        if section == "reports":
            require(user, "moderate")
            if operator_regions(user):
                raise PermissionDenied()
            rows = CommunityReport.objects.order_by("-id")
            if query.get("status"):
                rows = rows.filter(status=query["status"])
            return paginate(
                rows.values(
                    "id",
                    "subject_id",
                    "category",
                    "resource",
                    "reason",
                    "created_at",
                    "status",
                    "resolution",
                    "reviewer_id",
                    "closed_at",
                )
            )
        if section in ("members", "creators"):
            rows = User.objects.order_by("-id")
            routes = scoped(user, Route.objects.all())
            if query.get("provider"):
                rows = rows.filter(
                    social_identities__provider=query["provider"]
                ).distinct()
            if section == "creators":
                rows = rows.filter(
                    pk__in=routes.filter(published_version__isnull=False).values(
                        "owner_id"
                    )
                )
            q = query.get("q", "").strip()
            if q:
                profile_match = Q(hikingprofile__nickname__icontains=q)
                if not allowed(user, "moderate") or operator_regions(user):
                    profile_match &= Q(
                        pk__in=visible_profiles(AnonymousUser()).values("user_id")
                    )
                match = profile_match | Q(
                    pk__in=routes.filter(published_version__title__icontains=q).values(
                        "owner_id"
                    )
                )
                if q.isdecimal() and len(q) < 19:
                    match |= Q(pk=int(q))
                rows = rows.filter(match)
            if query.get("filter") == "public":
                rows = rows.filter(
                    pk__in=visible_profiles(AnonymousUser()).values("user_id")
                )
            if query.get("filter") == "recommended":
                rows = rows.filter(hikingprofile__recommended=True)
            if query.get("filter") == "restricted":
                rows = rows.filter(pk__in=active().values("subject_id"))
            return paginate(rows, lambda qs: cards(user, qs))
        member = get_object_or_404(User, pk=pk)
        if section in ("followers", "following"):
            require(user, "relations")
            if operator_regions(user):
                raise PermissionDenied()
            write_audit_log(
                request,
                action="community." + section,
                resource_type="user",
                resource_id=str(pk),
            )
            ids = (
                HikingFollow.objects.filter(target=member).values("follower_id")
                if section == "followers"
                else HikingFollow.objects.filter(follower=member).values("target_id")
            )
            return paginate(
                User.objects.filter(pk__in=ids).order_by("-id"),
                lambda qs: cards(user, qs),
            )
        if section != "detail":
            raise APIError("NOT_FOUND", status_code=404)
        p = HikingProfile.objects.filter(user=member).first()
        data = cards(user, [member])[0]
        data.update(
            bio=(
                p.bio
                if p
                and (
                    data["visible"]
                    or (allowed(user, "moderate") and not operator_regions(user))
                )
                else ""
            ),
            revision=p.revision if p else None,
        )
        if allowed(user, "moderate") and not operator_regions(user):
            write_audit_log(
                request,
                action="community.detail",
                resource_type="user",
                resource_id=str(pk),
            )
            data["history"] = list(
                CommunityAction.objects.filter(subject=member)
                .order_by("-pk")
                .values(
                    "id",
                    "kind",
                    "reason",
                    "actor_id",
                    "created_at",
                    "expires",
                    "revoked",
                )[:100]
            )
        if "view" in capabilities(user):
            catalog = scoped(
                user,
                Route.objects.filter(owner=member, published_version__isnull=False),
            )
            data["works_list"] = list(
                catalog.order_by("-updated_at").values(
                    "uuid",
                    "status",
                    "published_version__title",
                    "published_version__distance_m",
                    "updated_at",
                )[:20]
            )
            public = scoped(user, route_queryset()).filter(owner=member)
            data["preview"] = (
                list(
                    public.values(
                        "uuid",
                        "published_version__title",
                        "published_version__distance_m",
                    )[:20]
                )
                if data["visible"]
                else []
            )
            data["photos"] = sum(
                len(
                    {
                        f.get("file_id")
                        for f in v.public_photos
                        + [a for w in v.public_waypoints for a in w.get("photos", [])]
                    }
                )
                for v in (r.published_version for r in public.iterator())
            )
        return success_response(data)

    @transaction.atomic
    def post(self, request, section, pk):
        actor = request.user
        require(actor, "view")
        d = validated(Mutation, request.data)
        kind, reason = d["action"], d["reason"]
        require(actor, "operate" if kind in ("creator", "medal") else "moderate")
        if operator_regions(actor):
            raise PermissionDenied()

        def check(condition):
            if not condition:
                raise APIError("INVALID_OPERATION", status_code=400)

        if kind == "medal":
            check(
                section == "medals"
                and pk in range(3)
                and {"threshold", "title", "enabled"} <= d.keys()
            )
            HikingMedal.objects.update_or_create(
                slot=pk, defaults={k: d[k] for k in ("title", "threshold", "enabled")}
            )
        else:
            expires = None
            if kind in ("confirm", "dismiss"):
                check(section == "reports")
                report = get_object_or_404(
                    CommunityReport.objects.select_for_update(), pk=pk, status="pending"
                )
                check(report.reporter_id != actor.pk and report.subject_id != actor.pk)
                report.status, report.resolution = kind, reason
                report.reviewer, report.closed_at = actor, timezone.now()
                report.save()
                member = report.subject
                reason = f"#{pk} " + reason[:470]
            else:
                check(section == "members")
                member = get_object_or_404(User.objects.select_for_update(), pk=pk)
                if not actor.is_superuser and (member.is_staff or member.is_superuser):
                    raise PermissionDenied()
                if kind == "creator":
                    p = get_object_or_404(
                        HikingProfile.objects.select_for_update(), user=member
                    )
                    if p.revision != d.get("revision"):
                        raise APIError("STALE_PROFILE", status_code=409)
                    check({"verified", "recommended"} <= d.keys())
                    if d["verified"] or d["recommended"]:
                        check(route_queryset().filter(owner=member).exists())
                    if d["recommended"]:
                        check(visible_profiles(AnonymousUser()).filter(pk=p.pk).exists())
                    p.verified, p.recommended = d["verified"], d["recommended"]
                    p.revision += 1
                    p.save()
                elif kind == "revoke":
                    item = get_object_or_404(
                        active().select_for_update(),
                        subject=member,
                        pk=d.get("revision"),
                    )
                    item.revoked = timezone.now()
                    item.save(update_fields=["revoked"])
                    reason = f"#{item.pk} {item.kind} " + reason[:460]
                else:
                    check("days" in d and member != actor)
                    CommunityAction.objects.filter(
                        subject=member,
                        kind=kind,
                        revoked=None,
                        expires__gt=timezone.now(),
                    ).update(revoked=timezone.now())
                    expires = timezone.now() + timedelta(days=d["days"])
            CommunityAction.objects.create(
                actor=actor, subject=member, kind=kind, reason=reason, expires=expires
            )
        write_audit_log(
            request,
            action="community." + kind,
            resource_type=section,
            resource_id=str(pk),
        )
        return success_response({"ok": True})
