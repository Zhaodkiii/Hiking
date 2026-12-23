from datetime import UTC, timedelta
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import serializers
from rest_framework.response import Response

from common.exceptions import APIError
from common.response import success_response
from backoffice.audit import write_audit_log
from backoffice.rbac import has_permission_code
from hiking_records.views import PrivateJSONView
from hiking_routes.serializers import ListInput
from hiking_routes.views import PublicJSONView, page, validated

from .extras import (
    announcement_data, blocked_between, digest, invite_token, record_event, revoke_plan_invites,
)
from .extras_models import InviteRedemption, PlanAnnouncement, PlanBlock, PlanInvite, PlanNotification, PlanReport
from .models import Participant
from .services import can_briefing, get_plan, lock_plan


def request_key(request):
    key = request.headers.get("Idempotency-Key", "").strip()
    if not key or len(key) > 128:
        raise APIError("IDEMPOTENCY_KEY_REQUIRED", status_code=400)
    return digest(key)


def owner_plan(plan_id, user):
    plan = lock_plan(plan_id)
    if plan.organizer_id != user.pk:
        raise APIError("PLAN_UNAVAILABLE", status_code=404)
    return plan


def paged(request, rows, render, serializer=ListInput):
    filters = validated(serializer, request.query_params)
    items, cursor = page(request, rows, {**filters, "owner": str(request.user.pk)})
    return success_response({"items": [render(row) for row in items], "next_cursor": cursor})


class AnnouncementInput(serializers.Serializer):
    title = serializers.CharField(max_length=40,required=False)
    require_ack = serializers.BooleanField(default=False)
    pinned = serializers.BooleanField(default=False)
    body = serializers.CharField(max_length=1000)


class Announcements(PrivateJSONView):
    def get(self, request, plan_id):
        plan = get_plan(plan_id, request.user)
        if not can_briefing(plan, request.user):
            raise APIError("PLAN_UNAVAILABLE", status_code=404)
        return paged(request, PlanAnnouncement.objects.filter(
            plan=plan, withdrawn_at__isnull=True,
        ).order_by("-id"), announcement_data)

    @transaction.atomic
    def post(self, request, plan_id):
        plan = owner_plan(plan_id, request.user)
        fields=validated(AnnouncementInput, request.data)
        text=fields["body"]
        if set(request.data)-set(fields) or ("title" not in fields and set(request.data)!={"body"}):
            raise APIError("INVALID_ARGUMENT",status_code=400)
        key = request_key(request)
        previous = PlanAnnouncement.objects.filter(plan=plan, key_digest=key).first()
        if previous:
            card=getattr(previous,"teamcard",None)
            if text != previous.body or (card and card.payload!=fields) or (not card and "title" in fields):
                raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
            return success_response(announcement_data(previous), status_code=201)
        if plan.lifecycle not in ("scheduled", "confirmed"):
            raise APIError("PLAN_UNAVAILABLE", status_code=409)
        announcement = PlanAnnouncement.objects.create(plan=plan, author=request.user, body=text, key_digest=key)
        if "title" in fields:
            from map_chat.collaboration import create_card, room_for
            from map_chat.core import Failure
            try:
                create_card(room_for(plan.uuid,request.user,True),request.user,"notice",fields,key,announcement)
            except Failure as exc:
                raise APIError(exc.code,status_code=exc.status) from exc
        recipients = Participant.objects.filter(plan=plan, status__in=("accepted", "reconfirm")).exclude(
            user=request.user,
        ).values_list("user_id", flat=True)
        record_event(plan, "announcement", recipients, subject_uuid=announcement.uuid)
        return success_response(announcement_data(announcement), status_code=201)


class InviteInput(serializers.Serializer):
    expires_at = serializers.DateTimeField()


class InviteTokenInput(serializers.Serializer):
    token = serializers.RegexField(r"\A[0-9a-f-]{36}\.[0-9a-f]{64}\Z", max_length=101)


def invite_data(invite, include_token=False):
    data = {"id": str(invite.uuid), "expires_at": invite.expires_at.astimezone(UTC), "revoked_at": invite.revoked_at}
    if include_token:
        token = invite_token(invite.uuid)
        return {**data, "token": token, "deep_link": f"hiking://invite/{token}"}
    return data


class Invites(PrivateJSONView):
    def get(self, request, plan_id, invite_id=None):
        if invite_id:
            raise APIError("METHOD_NOT_ALLOWED", status_code=405)
        plan = get_plan(plan_id, request.user)
        if plan.organizer_id != request.user.pk:
            raise APIError("PLAN_UNAVAILABLE", status_code=404)
        return paged(request, PlanInvite.objects.filter(plan=plan).order_by("-id"), invite_data)

    @transaction.atomic
    def post(self, request, plan_id, invite_id=None):
        if invite_id:
            raise APIError("METHOD_NOT_ALLOWED", status_code=405)
        plan = owner_plan(plan_id, request.user)
        end = validated(InviteInput, request.data)["expires_at"]
        key = request_key(request)
        request_hash = digest(f"{plan.uuid}:{end.astimezone(UTC).isoformat()}")
        previous = PlanInvite.objects.filter(plan=plan, issued_by=request.user, key_digest=key).first()
        if previous:
            if previous.request_hash != request_hash:
                raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
            if previous.revoked_at or previous.expires_at <= timezone.now():
                raise APIError("INVITE_EXPIRED", status_code=410)
            return success_response(invite_data(previous, include_token=True), status_code=201)
        now = timezone.now()
        if (plan.visibility != "invite" or plan.lifecycle not in ("scheduled", "confirmed")
                or plan.join_state != "open" or not plan.signup_ends_at):
            raise APIError("INVITE_UNAVAILABLE", status_code=409)
        if not now < end <= min(plan.signup_ends_at, now + timedelta(days=30)):
            raise APIError("INVALID_INVITE_EXPIRY", status_code=400)
        if PlanInvite.objects.filter(plan=plan, revoked_at__isnull=True, expires_at__gt=now).count() >= 20:
            raise APIError("RATE_LIMITED", status_code=429)
        identity = uuid4()
        invite = PlanInvite.objects.create(
            uuid=identity, plan=plan, issued_by=request.user,
            token_hash=digest(invite_token(identity)), key_digest=key, request_hash=request_hash, expires_at=end,
        )
        return success_response(invite_data(invite, include_token=True), status_code=201)

    @transaction.atomic
    def delete(self, request, plan_id, invite_id=None):
        if invite_id is None:
            raise APIError("METHOD_NOT_ALLOWED", status_code=405)
        plan = owner_plan(plan_id, request.user)
        get_object_or_404(PlanInvite, uuid=invite_id, plan=plan)
        PlanInvite.objects.filter(uuid=invite_id, plan=plan, revoked_at__isnull=True).update(revoked_at=timezone.now())
        return Response(status=204)


class RedeemInvite(PrivateJSONView):
    @transaction.atomic
    def post(self, request):
        token = validated(InviteTokenInput, request.data)["token"]
        row = PlanInvite.objects.filter(token_hash=digest(token)).values_list("plan__uuid", flat=True).first()
        if row is None:
            raise APIError("INVITE_EXPIRED", status_code=410)
        plan = lock_plan(row)
        invite = PlanInvite.objects.get(token_hash=digest(token))
        require_current_invite(invite, plan)
        if blocked_between(plan.organizer, request.user):
            raise APIError("PLAN_UNAVAILABLE", status_code=404)
        InviteRedemption.objects.get_or_create(invite=invite, user=request.user)
        return success_response({"plan_id": str(plan.uuid)})


def require_current_invite(invite, plan):
    now = timezone.now()
    if (plan.hidden_at or invite.revoked_at or invite.expires_at <= now
            or plan.visibility != "invite" or plan.lifecycle not in ("scheduled", "confirmed")
            or plan.join_state != "open" or not plan.signup_ends_at or plan.signup_ends_at <= now):
        raise APIError("INVITE_EXPIRED", status_code=410)


class PreviewInvite(PublicJSONView):
    def post(self, request):
        token = validated(InviteTokenInput, request.data)["token"]
        invite = PlanInvite.objects.filter(token_hash=digest(token)).select_related("plan__route_version").first()
        if invite is None:
            raise APIError("INVITE_EXPIRED", status_code=410)
        plan = invite.plan
        require_current_invite(invite, plan)
        response = success_response({
            "title": plan.title,
            "starts_at": plan.starts_at,
            "timezone": plan.timezone,
            "public_meet_area": plan.public_meet_area,
            "route_title": plan.route_version.title if plan.route_version_id else None,
        })
        response["Cache-Control"] = "private, no-store"
        return response


class BlockInput(serializers.Serializer):
    user_id = serializers.IntegerField(min_value=1)


class Blocks(PrivateJSONView):
    def post(self, request, user_id=None):
        if user_id is not None:
            raise APIError("METHOD_NOT_ALLOWED", status_code=405)
        target = validated(BlockInput, request.data)["user_id"]
        if target == request.user.pk:
            raise APIError("INVALID_BLOCK_TARGET", status_code=400)
        target = get_object_or_404(get_user_model(), pk=target, is_active=True)
        from .direct_pairs import disconnect
        PlanBlock.objects.get_or_create(blocker=request.user, blocked=target)
        disconnect(request.user, target)
        return Response(status=204)

    def delete(self, request, user_id=None):
        if user_id is None:
            raise APIError("METHOD_NOT_ALLOWED", status_code=405)
        PlanBlock.objects.filter(blocker=request.user, blocked_id=user_id).delete()
        return Response(status=204)


class ReportInput(serializers.Serializer):
    category = serializers.ChoiceField(choices=("safety", "misleading", "harassment", "spam", "other"))
    detail = serializers.CharField(max_length=1000, allow_blank=True, default="")


def report_data(report):
    return {"id": str(report.uuid), "category": report.category, "state": report.state, "created_at": report.created_at}


class Reports(PrivateJSONView):
    def get(self, request, plan_id):
        return paged(request, PlanReport.objects.filter(
            plan__uuid=plan_id, reporter=request.user,
        ).order_by("-id"), report_data)

    @transaction.atomic
    def post(self, request, plan_id):
        plan = lock_plan(plan_id)
        get_plan(plan_id, request.user)
        data = validated(ReportInput, request.data)
        existing = PlanReport.objects.filter(
            plan=plan, reporter=request.user, category=data["category"], state="open",
        ).first()
        if existing:
            return success_response(report_data(existing))
        if PlanReport.objects.filter(reporter=request.user, created_at__gte=timezone.now()-timedelta(days=1)).count() >= 10:
            raise APIError("RATE_LIMITED", status_code=429)
        report = PlanReport.objects.create(plan=plan, reporter=request.user, **data)
        return success_response(report_data(report), status_code=201)


NOTICE_TEXT = {
    "application": "有新的同行报名，请查看申请。",
    "application_pending": "有新的同行报名，请查看申请。",
    "application_approved": "你的报名已通过。",
    "application_rejected": "你的报名有新结果。",
    "approved": "你的报名已通过。",
    "rejected": "你的报名有新结果。",
    "confirmed": "活动已确认成行。",
    "itinerary_changed": "行程已变更，请重新确认。",
    "reconfirm": "行程已变更，请重新确认。",
    "cancelled": "活动已取消。",
    "withdrawn": "有成员退出了活动。",
    "removed": "你的参与状态有变更。",
    "announcement": "发起人发布了新的队伍公告。",
    "meet_reminder": "集合时间临近，请核对行前安排。",
    "awaiting_confirmation": "报名结束，请确认活动是否成行。",
}


def notice_data(row):
    return {
        "id": str(row.uuid), "plan_id": str(row.plan.uuid), "kind": row.kind, "title": "同行计划",
        "message": NOTICE_TEXT.get(row.kind, "活动有更新，请查看最新状态。"),
        "created_at": row.created_at, "read_at": row.read_at,
        "deep_link": f"hiking://plan/{row.plan.uuid}",
    }


class NoticeListInput(ListInput):
    unread = serializers.BooleanField(default=False)


class Notices(PrivateJSONView):
    def get(self, request):
        from push_mobile.bridge import visible_plan_notices

        rows = visible_plan_notices(request.user).select_related("plan").order_by("-id")
        if validated(NoticeListInput, request.query_params)["unread"]:
            rows = rows.filter(read_at__isnull=True)
        return paged(request, rows, notice_data, NoticeListInput)


class ReadNotice(PrivateJSONView):
    @transaction.atomic
    def post(self, request, notice_id):
        mine = PlanNotification.objects.filter(recipient=request.user, uuid=notice_id)
        get_object_or_404(mine)
        if mine.filter(read_at__isnull=True).update(read_at=timezone.now()):
            from map_chat.core import notify_user
            from push_core.sources import plan_read
            plan_read(mine.get())
            notify_user(request.user.pk, "services.changed", kind="plan")
        return Response(status=204)


class ReportResolution(serializers.Serializer):
    action = serializers.ChoiceField(choices=("dismiss", "hide"))
    reason = serializers.CharField(max_length=300)


class AdminPlanReportFilters(ListInput):
    state = serializers.ChoiceField(choices=("open", "resolved", "dismissed"), default="open")


class AdminPlanReports(PrivateJSONView):
    def require_moderation(self, user):
        if not (user.is_superuser or has_permission_code(user.pk, "hiking:plans:moderate")):
            raise APIError("ACTION_NOT_ALLOWED", status_code=403)

    def get(self, request, report_id=None):
        self.require_moderation(request.user)
        rows = PlanReport.objects.select_related("plan")
        if report_id is not None:
            return success_response(self.render(get_object_or_404(rows, uuid=report_id)))
        filters = validated(AdminPlanReportFilters, request.query_params)
        return paged(
            request, rows.filter(state=filters["state"]).order_by("-id"),
            self.render, AdminPlanReportFilters,
        )

    @transaction.atomic
    def post(self, request, report_id=None):
        from .services import cancel_plan

        self.require_moderation(request.user)
        if report_id is None:
            raise APIError("METHOD_NOT_ALLOWED", status_code=405)
        values = validated(ReportResolution, request.data)
        plan_uuid = get_object_or_404(PlanReport, uuid=report_id).plan.uuid
        plan = lock_plan(plan_uuid)
        row = get_object_or_404(PlanReport.objects.select_for_update(), uuid=report_id)
        if row.state != "open":
            raise APIError("REPORT_ALREADY_HANDLED", status_code=409)
        if values["action"] == "hide":
            plan.hidden_at = timezone.now()
            plan.save(update_fields=["hidden_at"])
            if plan.lifecycle in ("scheduled", "confirmed"):
                cancel_plan(plan, request.user, values["reason"])
            else:
                revoke_plan_invites(plan)
        row.state = "resolved" if values["action"] == "hide" else "dismissed"
        row.resolution = values["reason"]
        row.handled_by = request.user
        row.handled_at = timezone.now()
        row.save(update_fields=["state", "resolution", "handled_by", "handled_at"])
        write_audit_log(
            request, action="hiking.plan_report." + values["action"],
            resource_type="hiking_plan_report", resource_id=str(row.uuid),
            response_payload={"state": row.state, "plan_lifecycle": plan.lifecycle},
        )
        return success_response(self.render(row))

    @staticmethod
    def render(row):
        return {**report_data(row), "plan_id": str(row.plan.uuid), "plan_title": row.plan.title,
                "detail": row.detail, "resolution": row.resolution, "handled_at": row.handled_at,
                "plan_lifecycle": row.plan.lifecycle}
