from django.db import transaction
from django.db.models import F
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import serializers
from rest_framework.permissions import AllowAny

from accounts import avatars
from accounts.services.device_login_service import DeviceLoginService
from common.exceptions import APIError
from common.response import success_response
from hiking_records.models import HikingActivityRevision
from hiking_records.views import PrivateJSONView
from map_chat.core import denied
from map_chat.models import Block, Deny
from map_chat.relationships import lock_pair, projection, refresh_relationship

from .community_rules import active, enforce, medals
from .models import HikingFollow, HikingProfile
from .publication_files import visible_versions
from .serializers import ListInput
from .services import route_data, route_queryset
from .views import page, validated


class ProfileInput(serializers.Serializer):
    nickname = serializers.CharField(max_length=24)
    bio = serializers.CharField(max_length=120, allow_blank=True)
    is_public = serializers.BooleanField(required=False)


def blocked_ids(user):
    return (
        Block.objects.filter(actor=user).values_list("target_id", flat=True),
        Block.objects.filter(target=user).values_list("actor_id", flat=True),
    )


def visible_profiles(user):
    qs = (
        HikingProfile.objects.filter(is_public=True, user__is_active=True)
        .exclude(user_id__in=active().filter(kind="hide").values("subject_id"))
    )
    if user.is_authenticated:
        outgoing, incoming = blocked_ids(user)
        qs = qs.exclude(user_id__in=outgoing).exclude(user_id__in=incoming)
        qs = qs.exclude(user_id__in=Deny.objects.filter(actor=user).values("target_id"))
        qs = qs.exclude(user_id__in=Deny.objects.filter(target=user).values("actor_id"))
    return qs


def routes(profile):
    qs = route_queryset().order_by("-updated_at", "-id")
    if profile is None:
        return qs.filter(owner=None, published_version__demo=True)
    return qs.filter(owner_id=profile.user_id)


def summary(user, profile):
    if profile is None:
        return dict(
            public_id="demo",
            nickname="示例线路",
            bio="用于体验线路浏览的演示数据",
            is_public=True,
            is_self=False,
            following=False,
            route_count=routes(None).count(),
        )
    mine = user.pk == profile.user_id
    photo = avatars.public(profile.user).get("avatar_url")
    manual = bool(photo) or avatars.AvatarProfile.objects.filter(user_id=profile.user_id, current__isnull=False).exists()
    return dict(
        public_id=str(profile.public_id),
        verified=profile.verified,
        nickname=profile.nickname,
        bio=profile.bio,
        avatar_url=photo,
        has_custom_avatar=manual,
        avatar_look=None if manual else profile.plaza_look or None,
        is_public=profile.is_public,
        is_self=mine,
        **projection(user, profile.user),
        route_count=routes(profile).count(),
    )


def annual(user):
    year = timezone.localdate().year
    entries = HikingActivityRevision.objects.filter(
        owner=user,
        activity__owner=user,
        activity__deleted_at__isnull=True,
        activity__status="finished",
        revision=F("activity__sync_revision"),
        kind="upsert",
        activity__started_at__year=year,
        activity__activity_type__in=["hiking", "徒步"],
    ).values_list("activity__started_at", "manifest", "activity__uuid")
    months = [0.0] * 12
    count = ascent = seconds = 0
    activity_ids = []
    for date, data, uuid in entries.iterator():
        activity_ids.append(str(uuid))
        months[timezone.localtime(date).month - 1] += data.get("distance_m") or 0
        count += 1
        ascent += data.get("ascent_m") or 0
        seconds += (
            data.get("active_s")
            if data.get("active_s") is not None
            else data.get("elapsed_s") or 0
        )
    return dict(year=year, activity_ids=activity_ids, months=months, count=count, ascent=ascent, seconds=seconds)


def own_data(user, profile):
    outgoing, incoming = blocked_ids(user)
    return success_response(
        dict(
            profile=summary(user, profile),
            medals=medals(),
            visible=visible_profiles(user).filter(pk=profile.pk).exists(),
            annual=annual(user),
            following_count=HikingFollow.objects.filter(
                follower=user,
                target_id__in=visible_profiles(user).values("user_id"),
                target__is_active=True,
            )
            .exclude(target_id__in=outgoing)
            .exclude(target_id__in=incoming)
            .count(),
            follower_count=HikingFollow.objects.filter(
                target=user, follower__is_active=True
            )
            .exclude(follower_id__in=outgoing)
            .exclude(follower_id__in=incoming)
            .count(),
        )
    )


def require_formal(user):
    if DeviceLoginService.is_device_account(user=user):
        raise APIError("LOGIN_REQUIRED", status_code=403)


class PlazaLookInput(serializers.Serializer):
    style = serializers.IntegerField(min_value=0, max_value=6, required=False)
    character = serializers.ChoiceField(choices=("Carl", "Russell", "Dug", "Kevin"), required=False)
    hair = serializers.IntegerField(min_value=0, max_value=2)
    hat = serializers.IntegerField(min_value=0, max_value=2)
    coat = serializers.IntegerField(min_value=0, max_value=5)
    gear = serializers.IntegerField(min_value=0, max_value=3)
    skill = serializers.IntegerField(min_value=0, max_value=5)


class MyPlazaLook(PrivateJSONView):
    def get(self, request):
        look = HikingProfile.objects.filter(user=request.user).values_list("plaza_look", flat=True).first()
        return success_response({"look": look or None})

    def put(self, request):
        require_formal(request.user)
        look = validated(PlazaLookInput, request.data)
        HikingProfile.objects.update_or_create(user=request.user, defaults={"plaza_look": look})
        return success_response({"look": look})


class MyProfile(PrivateJSONView):
    def get(self, request):
        profile, _ = HikingProfile.objects.get_or_create(user=request.user)
        return own_data(request.user, profile)

    def put(self, request):
        require_formal(request.user)
        fields = validated(ProfileInput, request.data)
        with transaction.atomic():
            profile, _ = HikingProfile.objects.select_for_update().get_or_create(
                user=request.user
            )
            profile.revision += 1
            for key, value in fields.items():
                setattr(profile, key, value)
            profile.save()
        return own_data(request.user, profile)


class Publisher(PrivateJSONView):
    permission_classes = (AllowAny,)

    def get(self, request, version_id):
        version = get_object_or_404(visible_versions(), uuid=version_id)
        owner = version.route.owner_id
        profile = (
            visible_profiles(request.user).filter(user_id=owner).first()
            if owner
            else None
        )
        demo = not owner and version.demo
        return success_response(
            dict(
                profile=summary(request.user, profile) if profile or demo else None,
                updated=timezone.localtime(version.assignment_confirmed_at)
                .date()
                .isoformat(),
            )
        )


class PublicProfile(PrivateJSONView):
    permission_classes = (AllowAny,)

    def get(self, request, public_id=None):
        profile = (
            get_object_or_404(visible_profiles(request.user), public_id=public_id)
            if public_id
            else None
        )
        published = routes(profile)
        items, cursor = page(
            request, published, validated(ListInput, request.query_params)
        )
        photo_count = None
        if not request.query_params.get("cursor"):
            files = set()
            for photos, points in published.values_list(
                "published_version__public_photos",
                "published_version__public_waypoints",
            ).iterator():
                files.update(item["file_id"] for item in photos if item.get("file_id"))
                files.update(
                    item["file_id"]
                    for point in points
                    for item in point.get("photos", [])
                    if item.get("file_id")
                )
            photo_count = len(files)
        return success_response(
            dict(
                profile=summary(request.user, profile),
                photo_count=photo_count,
                items=[
                    route_data(row.published_version, compact=True) for row in items
                ],
                next_cursor=cursor,
            )
        )


class Follow(PrivateJSONView):
    @transaction.atomic
    def put(self, request, public_id):
        require_formal(request.user)
        enforce(request.user, "social")
        profile = get_object_or_404(
            visible_profiles(request.user), public_id=public_id
        )
        if profile.user_id == request.user.pk:
            raise APIError("SELF_FOLLOW", status_code=400)
        target = profile.user
        pair = lock_pair(request.user, target)
        get_object_or_404(visible_profiles(request.user).select_for_update(), pk=profile.pk)
        edge, created = HikingFollow.objects.get_or_create(follower=request.user, target=target)
        if created:
            refresh_relationship(pair)
            from push_core.sources import follow
            follow(edge)
        return success_response(projection(request.user,target))

    @transaction.atomic
    def delete(self, request, public_id):
        require_formal(request.user)
        profile = HikingProfile.objects.filter(public_id=public_id,user__is_active=True).first()
        if not profile or profile.user_id == request.user.pk or denied(request.user,profile.user):
            return success_response(dict(following=False))
        target = profile.user
        pair = lock_pair(request.user,target)
        if denied(request.user,target):
            return success_response(dict(following=False))
        removed,_ = HikingFollow.objects.filter(follower=request.user, target=target).delete()
        if removed:
            refresh_relationship(pair)
            from push_core.sources import unfollow
            unfollow(request.user,target)
        return success_response(projection(request.user,target))
