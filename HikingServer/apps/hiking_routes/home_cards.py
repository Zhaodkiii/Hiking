"""Bounded, on-demand home card aggregates. Never return people or positions."""
from datetime import timedelta

from django.conf import settings
from django.core.cache import cache
from django.db.models import Avg, Count, Max, Min, Q
from django.shortcuts import get_object_or_404
from django.utils.timezone import now
from redis.exceptions import RedisError
from rest_framework import serializers
from rest_framework.permissions import AllowAny

from common.response import success_response
from hiking_plans.presentation import recruitment_scope
from hiking_records.views import PrivateJSONView
from map_chat import sharing
from map_chat.core import formal_account
from map_chat.rooms import discoverable_rooms
from .models import Destination, HomeRating
from .profiles import require_formal
from .services import published_routes
from .views import JSONView, validated


class Card(serializers.Serializer):
    kind = serializers.ChoiceField(choices=("destination", "route"))
    id = serializers.UUIDField()


class Batch(serializers.Serializer):
    cards = Card(many=True, allow_empty=False, max_length=20)


class Vote(Card):
    stars = serializers.IntegerField(min_value=1, max_value=5)


def visible(kind):
    if kind == "route":
        return published_routes()
    return Destination.objects.filter(status=Destination.Status.PUBLISHED)


def cache_key(kind, uid):
    return f"home-card:v1:{kind}:{uid}"


def live_counts(user, ids):
    if not (ids and settings.IM_ENABLED and settings.IM_AVATARS and user.is_authenticated
            and formal_account(user)):
        return {}
    rooms = list(discoverable_rooms().filter(
        destination_id__in=ids, state="open", operator_disabled=False, avatar_enabled=True,
        destination__active_boundary__quality="verified"
    ).select_related(None).select_related("destination").only("id", "revision", "destination__active_boundary_id"))
    try:
        counts = sharing.visible_avatar_counts(user, rooms)
    except RedisError:
        # A temporary presence-store outage must not break route summaries.
        return {}
    return {room.destination_id: counts.get(room.pk, 0) for room in rooms}


def summaries(kind, ids):
    if not ids:
        return {}
    field = kind + "_id"
    stamp = now()
    since = stamp - timedelta(days=7)
    result = {pk: {"rating_count": 0, "activity_count": 0} for pk in ids}
    ratings = HomeRating.objects.filter(user__is_active=True, **{field + "__in": ids})
    for row in ratings.values(field).annotate(
        score=Avg("stars"), votes=Count("id"), recent=Count("id", filter=Q(created_at__gte=since))
    ):
        result[row[field]].update(rating=round(row["score"], 1), rating_count=row["votes"],
                                  activity_count=row["recent"] if kind == "route" else 0)
    if kind == "route":
        plans = recruitment_scope(stamp).filter(route_version__route_id__in=ids, published_at__gte=since)
        for row in plans.order_by().values("route_version__route_id").annotate(n=Count("pk", distinct=True)):
            result[row["route_version__route_id"]]["activity_count"] += row["n"]
    else:
        routes = published_routes().filter(destination_id__in=ids).order_by()
        for row in routes.values("destination_id", "published_version__difficulty").annotate(
            shortest=Min("published_version__distance_m"), longest=Max("published_version__distance_m")
        ):
            item = result[row["destination_id"]]
            item.setdefault("difficulties", []).append(row["published_version__difficulty"])
            item["min_distance_m"] = min(item.get("min_distance_m", row["shortest"]), row["shortest"])
            item["max_distance_m"] = max(item.get("max_distance_m", row["longest"]), row["longest"])
    return result


class HomeCards(JSONView):
    permission_classes = [AllowAny]
    requires_catalog_authority = True

    def post(self, request):
        cards = validated(Batch, request.data)["cards"]
        items = []
        for kind in ("destination", "route"):
            ids = {c["id"] for c in cards if c["kind"] == kind}
            if not ids:
                continue
            # Recheck publication before serving even a warm cache hit.
            rows = dict(visible(kind).filter(uuid__in=ids).values_list("pk", "uuid"))
            keys = {pk: cache_key(kind, uid) for pk, uid in rows.items()}
            hits = cache.get_many(list(keys.values())) if keys else {}
            missing = [pk for pk, key in keys.items() if key not in hits]
            fresh = summaries(kind, missing) if missing else {}
            if fresh:
                cache.set_many({keys[pk]: data for pk, data in fresh.items()}, 120)
            live = live_counts(request.user, rows) if kind == "destination" else {}
            for pk, uid in rows.items():
                items.append(dict(kind=kind, id=str(uid), live_count=live.get(pk, 0),
                                  **(fresh[pk] if pk in fresh else hits[keys[pk]])))
        response = success_response({"items": items})
        response["Cache-Control"] = "private, no-store"
        return response


class RateCard(PrivateJSONView):
    requires_catalog_authority = True

    def put(self, request):
        require_formal(request.user)
        vote = validated(Vote, request.data)
        kind = vote["kind"]
        target = get_object_or_404(visible(kind).values("pk"), uuid=vote["id"])
        _, created = HomeRating.objects.update_or_create(
            user=request.user, **{kind + "_id": target["pk"]}, defaults={"stars": vote["stars"]}
        )
        cache.delete(cache_key(kind, vote["id"]))
        result = HomeRating.objects.filter(
            user__is_active=True, **{kind + "_id": target["pk"]}
        ).aggregate(score=Avg("stars"), votes=Count("id"))
        return success_response({
            "rating": round(result["score"], 1), "rating_count": result["votes"],
            "new_activity": kind == "route" and created,
        })
