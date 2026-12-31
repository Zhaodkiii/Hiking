"""Local-only controls. Never expose private teams through the public plans listing."""

from datetime import timedelta
from uuid import UUID, uuid4

from django.conf import settings
from django.db import transaction
from django.db.models import Count, Q
from django.shortcuts import get_object_or_404
from django.utils.timezone import now
from hiking_plans.models import Plan
from hiking_plans.presentation import occupied_filter
from hiking_routes.models import TeamSimulation
from hiking_routes.serializers import ListInput
from hiking_routes.services import operator_regions
from hiking_routes.views import ManagementJSONView, page, validated
from map_chat.core import name
from map_chat.models import Room
from rest_framework import serializers

from common.exceptions import APIError
from common.response import success_response

from .hiking_views import require_action


class TeamInput(serializers.Serializer):
    enabled = serializers.BooleanField()
    mode = serializers.ChoiceField(["follow", "auto"], required=False)


def accessible(request):
    require_action(request, "hiking:outings:view")
    if not getattr(settings, "FIELD_SIMULATOR", False):
        raise APIError("SIMULATION_DISABLED", status_code=403)
    plans = Plan.objects.filter(organizer__fieldactor__isnull=True, organizer__teamactor__isnull=True)
    regions = operator_regions(request.user)
    if regions:
        plans = plans.filter(destination__region_code__in=regions)
    return plans


def available():
    stamp = now()
    rooms = Room.objects.filter(state="open", operator_disabled=False, type="team").values("plan_id")
    return (Q(lifecycle="confirmed") | Q(lifecycle="scheduled", meet_at__gt=stamp)) & Q(
        ends_eta__gt=stamp, hidden_at=None, max_people__gte=2, pk__in=rooms
    )


def describe(plan):
    scene = getattr(plan, "simulation", None) or TeamSimulation()
    choice = getattr(plan, "teamrecommendation", None)
    if choice and choice.private_id:
        route = choice.title
    else:
        version = choice.version if choice else plan.route_version
        route = version.title if version else ""
    message = scene.message if scene.enabled else ""
    if scene.enabled and not route:
        message = "等待队长发布线路"
    elif scene.enabled and (not scene.heartbeat or now() - scene.heartbeat > timedelta(seconds=90)):
        message = "等待模拟器响应"
    return {
        "id": str(plan.uuid),
        "title": plan.title,
        "leader": name(plan.organizer),
        "destination": plan.destination.name if plan.destination else "",
        "route": route,
        "needs_confirmation": plan.lifecycle == Plan.Lifecycle.SCHEDULED,
        "capacity": plan.max_people,
        "real": 1 + plan.occupied_count - plan.synthetic,
        "simulated": plan.synthetic,
        "enabled": scene.enabled,
        "mode": scene.mode,
        "message": message,
    }


class AdminTeamSimulation(ManagementJSONView):
    def get(self, request):
        self.require(request, "edit")
        query = accessible(request).filter(available() | Q(simulation__enabled=True))
        filters = validated(ListInput, request.query_params)
        if term := filters["q"]:
            match = (
                Q(title__icontains=term)
                | Q(organizer__hikingprofile__nickname__icontains=term)
                | Q(destination__name__icontains=term)
                | Q(teamrecommendation__isnull=True, route_version__title__icontains=term)
                | Q(teamrecommendation__version__title__icontains=term)
                | Q(teamrecommendation__title__icontains=term)
            )
            try:
                match |= Q(uuid=UUID(term))
            except ValueError:
                pass
            query = query.filter(match)
        occupied = occupied_filter(now(), "participants__")
        query = (
            query.select_related(
                "simulation",
                "organizer__hikingprofile",
                "destination",
                "route_version",
                "teamrecommendation__version",
            )
            .defer(
                "simulation__sessions",
                "route_version__geometry",
                "teamrecommendation__snapshot",
                "teamrecommendation__version__geometry",
            )
            .annotate(
                occupied_count=Count("participants", filter=occupied),
                synthetic=Count(
                    "participants", filter=occupied & Q(participants__user__teamactor__isnull=False)
                ),
            )
            .order_by("-pk")
        )
        rows, cursor = page(request, query, filters)
        return success_response({"items": [describe(row) for row in rows], "next_cursor": cursor})

    @transaction.atomic
    def post(self, request, plan_id):
        self.require(request, "edit")
        plan = get_object_or_404(accessible(request).select_for_update(), uuid=plan_id)
        data = validated(TeamInput, request.data)
        if data["enabled"] and not Plan.objects.filter(available(), pk=plan.pk).exists():
            raise APIError("TEAM_UNAVAILABLE", status_code=409)
        scene, _ = TeamSimulation.objects.get_or_create(plan=plan)
        data.update(count=6, speed=1.0, dropout=True)
        if any(getattr(scene, k) != v for k, v in data.items()):
            TeamSimulation.objects.filter(pk=scene.pk).update(
                **data,
                generation=uuid4(),
                changed_by=request.user,
                heartbeat=None,
                message="等待启动" if data["enabled"] else "等待清理",
            )
        return success_response({"enabled": data["enabled"]})
