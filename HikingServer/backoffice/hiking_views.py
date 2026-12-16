"""Operations read models for authorized hiking staff."""
from datetime import timedelta

from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import serializers

from backoffice.audit import write_audit_log
from backoffice.rbac import has_permission_code
from common.exceptions import APIError
from common.response import success_response
from hiking_records.models import HikingActivity
from hiking_routes.models import Destination, RoutePublicationJob
from hiking_routes.serializers import ListInput
from hiking_routes.services import operator_regions
from hiking_routes.views import ManagementJSONView, page, validated


def require_action(request, code):
    user = request.user
    if not (user.is_superuser or (user.is_staff and has_permission_code(user.pk, code))):
        raise APIError("ACTION_NOT_ALLOWED", status_code=403)


def authorized_places(user):
    places = Destination.objects.all()
    regions = operator_regions(user)
    return places.filter(region_code__in=regions) if regions else places


class DiagnosticInput(serializers.Serializer):
    activity_id = serializers.UUIDField()
    case_reference = serializers.CharField(max_length=80)


def publication_summary(job):
    progress = job.progress
    return {
        "id": str(job.uuid), "state": job.state, "attempts": job.attempts,
        "seq": job.seq, "next_at": job.next_at, "updated_at": job.updated_at,
        "error_code": job.error_code,
        "progress": {key: progress[key] for key in ("uploaded", "ready", "total") if key in progress},
    }


def upload_summary(upload):
    photo = getattr(upload, "photo_asset", None)
    return {
        "id": str(upload.uuid), "purpose": upload.purpose,
        "state": photo.state if photo else ("ready" if upload.ready_at else "unconfirmed"),
        "error_code": photo.error_code if photo else "", "created_at": upload.created_at,
    }


class HikingDiagnostics(ManagementJSONView):
    def post(self, request):
        require_action(request, "hiking:sync:diagnose")
        values = validated(DiagnosticInput, request.data)
        activities = HikingActivity.objects.all()
        if operator_regions(request.user):
            activities = activities.filter(destination_id__in=authorized_places(request.user).values("uuid"))
        activity = get_object_or_404(activities, uuid=values["activity_id"])
        write_audit_log(
            request, action="hiking.sync.diagnose", resource_type="hiking_activity",
            resource_id=str(activity.uuid), response_payload={"case_reference": values["case_reference"]},
        )
        uploads = activity.uploads.order_by("-pk").select_related("photo_asset")[:100]
        snapshots = activity.pending_snapshots.order_by("-pk").values(
            "snapshot_uuid", "state", "base_revision", "updated_at", "ready_count", "total_count", "error_code",
        )[:30]
        jobs = RoutePublicationJob.objects.filter(activity=activity).order_by("-pk")[:30]
        return success_response({
            "id": str(activity.uuid), "status": activity.status, "revision": activity.sync_revision,
            "deleted": activity.deleted_at is not None, "updated_at": activity.updated_at,
            "snapshots": list(snapshots), "jobs": [publication_summary(job) for job in jobs],
            "uploads": [upload_summary(upload) for upload in uploads],
        })


class PublicationFilters(ListInput):
    state = serializers.ChoiceField(choices=(
        "waiting_source", "waiting_media", "building", "retry_wait", "needs_review", "published", "cancelled",
    ), required=False)
    job_id = serializers.UUIDField(required=False)


class HikingPublicationJobs(ManagementJSONView):
    def get(self, request):
        require_action(request, "hiking:sync:diagnose")
        filters = validated(PublicationFilters, request.query_params)
        jobs = RoutePublicationJob.objects.all()
        if operator_regions(request.user):
            jobs = jobs.filter(activity__destination_id__in=authorized_places(request.user).values("uuid"))
        if filters.get("state"):
            jobs = jobs.filter(state=filters["state"])
        if filters.get("job_id"):
            jobs = jobs.filter(uuid=filters["job_id"])
        scope = {**filters, "job_id": str(filters.get("job_id", "")), "operator": request.user.pk}
        rows, cursor = page(request, jobs.order_by("-updated_at", "-pk"), scope)
        return success_response({"items": [publication_summary(row) for row in rows], "next_cursor": cursor})


class HikingOutingCalendar(ManagementJSONView):
    def get(self, request):
        from django.contrib.auth.models import AnonymousUser
        from hiking_plans.outings import Range, calendar_data

        require_action(request, "hiking:outings:view")
        values = validated(Range, request.query_params)
        place = get_object_or_404(authorized_places(request.user), uuid=values["destination_id"], status="published")
        return success_response(calendar_data(values, place, AnonymousUser(), admin=True))


class PublicPlanFilters(ListInput):
    upcoming = serializers.IntegerField(min_value=1, max_value=30, required=False)


class HikingPublicPlans(ManagementJSONView):
    def get(self, request):
        from hiking_plans.presentation import public_plans

        require_action(request, "hiking:outings:view")
        filters = validated(PublicPlanFilters, request.query_params)
        now = timezone.now()
        plans = public_plans(now).filter(
            destination__in=authorized_places(request.user).filter(status="published"),
            calendar_team=False,
        )
        if filters.get("upcoming"):
            plans = plans.filter(starts_at__lt=now + timedelta(days=filters["upcoming"]))
        if filters["q"]:
            plans = plans.filter(title__icontains=filters["q"])
        if filters["region"]:
            plans = plans.filter(destination__region_code=filters["region"])
        rows, cursor = page(request, plans, filters)
        return success_response({"items": [{
            "id": str(plan.uuid), "title": plan.title, "starts_at": plan.starts_at,
            "destination": plan.destination.name, "route": plan.route_title_snapshot,
            "lifecycle": plan.lifecycle, "join_state": plan.join_state,
            "size": plan.occupied_member_count + 1, "capacity": plan.max_people,
        } for plan in rows], "next_cursor": cursor})


class HikingWorkbench(ManagementJSONView):
    def get(self, request):
        from hiking_plans.extras_models import PlanReport
        from hiking_plans.presentation import public_plans
        from map_chat.models import Report

        require_action(request, "menu:dashboard")
        user = request.user
        def allowed(code):
            return user.is_superuser or has_permission_code(user.pk, code)
        now = timezone.now()
        places = authorized_places(user)
        data = {"updated_at": now}
        if allowed("hiking:plans:moderate"):
            reports = PlanReport.objects.filter(state="open")
            if operator_regions(user):
                reports = reports.filter(plan__destination__in=places)
            data["pending_plan_reports"] = reports.count()
        if allowed("map_chat.moderate"):
            data["pending_chat_reports"] = Report.objects.filter(state__in=("pending", "appealed")).count()
        if allowed("hiking:sync:diagnose"):
            jobs = RoutePublicationJob.objects.filter(state="needs_review")
            if operator_regions(user):
                jobs = jobs.filter(activity__destination_id__in=places.values("uuid"))
            data["publication_reviews"] = jobs.count()
        if allowed("hiking:outings:view"):
            data["upcoming_plans"] = public_plans(now).filter(
                destination__in=places.filter(status="published"), calendar_team=False,
                starts_at__lt=now + timedelta(days=7),
            ).count()
        return success_response(data)
