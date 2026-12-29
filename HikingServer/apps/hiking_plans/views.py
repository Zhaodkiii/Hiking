from django.db.models import F, Q
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework.permissions import AllowAny, IsAuthenticated

from common.exceptions import APIError
from common.response import success_response
from hiking_records.activity_views import request_key, validated
from hiking_records.views import PrivateJSONView
from hiking_routes.views import page

from . import serializers as inputs
from . import services as s
from .extras import blocked_between
from .home import home_plan_data, home_plans
from .models import Participant, Plan
from .presentation import (
    MEMBER_STATUSES, application_data, current_participation, member_status, occupied_filter, plan_data,
    plan_query, public_plans, time_value,
)


class PlanList(PrivateJSONView):
    permission_classes = [AllowAny]

    def get_permissions(self):
        if self.request.method == "POST":
            return [IsAuthenticated()]
        return super().get_permissions()

    def get(self, request):
        filters = validated(inputs.DiscoveryInput, request.query_params)
        now = timezone.now()
        query = public_plans(now)
        for key, field in (
            ("destination_id", "destination__uuid"), ("route_id", "route_version__route__uuid"),
            ("region", "destination__region_code"), ("difficulty", "route_version__difficulty"),
            ("from", "starts_at__gte"), ("to", "starts_at__lt"),
        ):
            if filters.get(key):
                query = query.filter(**{field: filters[key]})
        if filters["seats_available"] is not None:
            ready = Q(join_state=Plan.JoinState.OPEN, signup_ends_at__gt=now, max_people__gt=F("occupied_member_count") + 1)
            query = query.filter(ready) if filters["seats_available"] else query.exclude(ready)
        scope = s.wire({**filters, "actor": request.user.pk})
        rows, cursor = page(request, query, scope)
        return success_response({
            "items": [plan_data(plan, request.user, now=now) for plan in rows], "next_cursor": cursor,
        })

    def post(self, request):
        values = validated(inputs.DraftInput, request.data)
        data = s.mutate(request.user, "plan.create", request_key(request), values,
                        lambda: s.create_draft(request.user, values))
        return success_response(data, status_code=201)


class MyPlans(PrivateJSONView):
    def get(self, request):
        filters = validated(inputs.MineInput, request.query_params)
        user = request.user
        now = timezone.now()
        query = plan_query()
        scope = filters["scope"]
        if scope == "drafts":
            query = query.filter(organizer=user, lifecycle=Plan.Lifecycle.DRAFT)
        elif scope == "created_teams":
            # A transferred leader owns the plan but did not create it.
            query = query.filter(
                organizer=user, revisions__revision=1, revisions__changed_by=user,
                visibility__in=(Plan.Visibility.PUBLIC, Plan.Visibility.INVITE),
                lifecycle__in=(Plan.Lifecycle.SCHEDULED, Plan.Lifecycle.CONFIRMED),
            )
        elif scope == "organized":
            query = query.filter(organizer=user).exclude(lifecycle=Plan.Lifecycle.DRAFT)
        elif scope == "joined":
            query = query.filter(Q(participants__user=user) & occupied_filter(now, "participants__"))
        elif scope == "applications":
            active_ids = Participant.objects.filter(Q(user=user) & occupied_filter(now)).values("plan_id")
            query = query.filter(participants__user=user).exclude(pk__in=active_ids)
        else:
            query = query.filter(Q(organizer=user) | Q(participants__user=user)).distinct()
        if filters.get("view") == "home" or scope == "created_teams":
            rows, cursor = page(request, home_plans(query, user, now), {**filters, "owner": user.pk})
            return success_response({
                "items": [home_plan_data(plan, user, now) for plan in rows],
                "next_cursor": cursor,
                "server_time": time_value(now),
            })
        rows, cursor = page(request, query.order_by("-updated_at", "-id"), {**filters, "owner": user.pk})
        return success_response({"items": [plan_data(plan, user, now=now) for plan in rows], "next_cursor": cursor})


class PlanDetail(PrivateJSONView):
    permission_classes = [AllowAny]

    def get_permissions(self):
        if self.request.method == "PATCH":
            return [IsAuthenticated()]
        return super().get_permissions()

    def get(self, request, plan_id):
        return success_response(plan_data(s.get_plan(plan_id, request.user), request.user, detail=True))

    def patch(self, request, plan_id):
        return _write(request, "plan.edit", plan_id, inputs.EditInput, s.edit)


def _write(request, operation, plan_id, serializer, work, *, subject=None, status_code=200):
    values = validated(serializer, request.data)
    call = (lambda: work(plan_id, request.user, values)) if subject is None else (
        lambda: work(plan_id, subject, request.user, values)
    )
    data = s.mutate(request.user, operation, request_key(request), {"plan": plan_id, "subject": subject, **values}, call)
    return success_response(data, status_code=status_code)


class Publish(PrivateJSONView):
    def post(self, request, plan_id):
        return _write(request, "plan.publish", plan_id, inputs.PublishInput, s.publish)


class Confirm(PrivateJSONView):
    def post(self, request, plan_id):
        return _write(request, "plan.confirm", plan_id, inputs.OwnerActionInput, s.confirm)


class CloseSignup(PrivateJSONView):
    def post(self, request, plan_id):
        return _write(request, "plan.close", plan_id, inputs.OwnerActionInput, s.close_signup)


class Cancel(PrivateJSONView):
    def post(self, request, plan_id):
        return _write(request, "plan.cancel", plan_id, inputs.ReasonInput, s.cancel)


class Applications(PrivateJSONView):
    def get(self, request, plan_id):
        plan = get_object_or_404(plan_query(), uuid=plan_id)
        s.require_owner(plan, request.user)
        now = timezone.now()
        filters = validated(inputs.ApplicationsInput, request.query_params)
        query = plan.participants.select_related("user__hikingprofile")
        status = filters.get("status")
        if status == Participant.Status.EXPIRED:
            query = query.filter(
                Q(status=status) | Q(status=Participant.Status.RECONFIRM, reconfirm_due_at__lte=now)
                | Q(status=Participant.Status.PENDING, application_expires_at__lte=now)
            )
        elif status == Participant.Status.PENDING:
            query = query.filter(status=status).exclude(application_expires_at__lte=now)
        elif status == Participant.Status.RECONFIRM:
            query = query.filter(status=status, reconfirm_due_at__gt=now)
        elif status:
            query = query.filter(status=status)
        rows, cursor = page(request, query.order_by("-requested_at", "-id"), {**filters, "owner": request.user.pk})
        return success_response({
            "items": [self._organizer_row(plan, person, now) for person in rows],
            "next_cursor": cursor,
        })

    def post(self, request, plan_id):
        return _write(request, "plan.apply", plan_id, inputs.ApplyInput, s.submit_application, status_code=201)

    @staticmethod
    def _organizer_row(plan, person, now):
        row = application_data(plan, person, now=now)
        actions = []
        if not plan.hidden_at and s.effective_lifecycle(plan, now) in s.ACTIVE_TRIPS:
            status = member_status(person, now)
            if status == Participant.Status.PENDING and (person.application_source != "plan" or not plan.starts_at or now < plan.starts_at):
                if (
                    person.application_revision == plan.itinerary_revision and row["seats_remaining"] > 0
                    and (person.application_source != "plan" or s.itinerary_available(plan)) and not blocked_between(plan.organizer, person.user)
                ):
                    actions.append("approve")
                actions.append("reject")
            elif status in MEMBER_STATUSES:
                actions.append("remove")
        row["allowed_actions"] = actions
        return row


class MyApplication(PrivateJSONView):
    def get(self, request, plan_id):
        plan = get_object_or_404(plan_query(), uuid=plan_id)
        member = current_participation(plan, request.user)
        if member is None:
            raise APIError("APPLICATION_NOT_FOUND", status_code=404)
        return success_response(application_data(plan, member))


class Decide(PrivateJSONView):
    def post(self, request, plan_id, application_id):
        return _write(request, "plan.decision", plan_id, inputs.DecisionInput, s.decide, subject=application_id)


class Withdraw(PrivateJSONView):
    def post(self, request, plan_id):
        keep = validated(inputs.WithdrawInput, request.data)["keep_solo"]
        body = {"plan": plan_id, **({"keep_solo": True} if keep else {})}
        data = s.mutate(request.user, "plan.withdraw", request_key(request), body,
                        lambda: s.withdraw(plan_id, request.user, keep_solo=keep))
        return success_response(data)


class Reconfirm(PrivateJSONView):
    def post(self, request, plan_id):
        return _write(request, "plan.reconfirm", plan_id, inputs.ReconfirmInput, s.reconfirm)


class Refresh(PrivateJSONView):
    def post(self, request, plan_id):
        return _write(request, "plan.refresh", plan_id, inputs.RefreshInput, s.refresh)


class Remove(PrivateJSONView):
    def post(self, request, plan_id, participant_id):
        return _write(request, "plan.remove", plan_id, inputs.ReasonInput, s.remove, subject=participant_id)


class Briefing(PrivateJSONView):
    def get(self, request, plan_id):
        plan = s.get_plan(plan_id, request.user)
        return success_response(s.briefing(plan, request.user))
