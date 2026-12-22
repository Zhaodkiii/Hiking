"""Single-resource refresh with independent approval and per-consumer recovery."""

from datetime import timedelta
from random import uniform
from uuid import uuid4

from django.conf import settings
from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone
from django.utils.module_loading import import_string
from rest_framework import serializers
from rest_framework.parsers import JSONParser
from rest_framework.views import APIView

from backoffice.audit import write_audit_log
from common.exceptions import APIError
from common.permissions import SuperAdminOnlyPermission
from common.response import success_response

from .catalog_changes import append_change, event_payload
from .models import (
    CatalogChange,
    CatalogDelivery,
    CatalogRefreshRequest,
    Destination,
    Route,
)
from .services import published_routes, visible_destinations

DELAYS = (5, 30, 120, 600, 1800)


def drain_deliveries(limit=100):
    """Lease then release DB locks before contacting registered adapters."""
    processed = 0
    pending = (
        CatalogDelivery.objects.filter(
            state__in=["queued", "sending"], next_at__lte=timezone.now()
        )
        .order_by("next_at", "id")
        .values_list("id", flat=True)[:limit]
    )
    for pk in list(pending):
        lease = uuid4()
        now = timezone.now()
        with transaction.atomic():
            task = (
                CatalogDelivery.objects.select_for_update()
                .filter(pk=pk, state__in=["queued", "sending"], next_at__lte=now)
                .first()
            )
            if task is None:
                continue
            # A delayed restoration must never arrive after a known denial.
            # Consumers still enforce monotonic revisions for in-flight races.
            if (
                task.event.operation == "restore"
                and CatalogChange.objects.filter(
                    kind=task.event.kind,
                    target=task.event.target,
                    id__gt=task.event_id,
                    operation="deny",
                ).exists()
            ):
                task.state, task.lease, task.error_code = "superseded", None, ""
                task.save()
                processed += 1
                continue
            task.state = "sending"
            task.lease = lease
            task.attempts += 1
            task.next_at = now + timedelta(minutes=2)
            task.save()
        try:
            # The handler must de-duplicate event_id and reject stale revisions.
            handler = import_string(settings.HIKING_CHANGE_CONSUMERS[task.consumer])
            handler(event_payload(task.event))
            task.state, task.error_code = "sent", ""
        except Exception as exc:  # noqa: BLE001 - adapters must fail independently
            task.error_code = type(exc).__name__[:64]
            task.state = "failed"
            if task.attempts <= len(DELAYS):
                task.state = "queued"
                delay = DELAYS[task.attempts - 1] * uniform(0.8, 1.2)
                task.next_at = timezone.now() + timedelta(seconds=delay)
        CatalogDelivery.objects.filter(pk=pk, lease=lease).update(
            state=task.state,
            next_at=task.next_at,
            lease=None,
            error_code=task.error_code,
        )
        processed += 1
    return processed


class Command(serializers.Serializer):
    action = serializers.ChoiceField(choices=("request", "approve", "cancel", "retry"))
    request_id = serializers.UUIDField(required=False)
    id = serializers.IntegerField(min_value=1)

    def validate(self, attrs):
        if set(self.initial_data) != set(attrs) or ("request_id" in attrs) != (
            attrs["action"] == "request"
        ):
            raise serializers.ValidationError("仅允许针对单个资源操作")
        return attrs


class Search(serializers.Serializer):
    target = serializers.UUIDField(required=False)
    before = serializers.IntegerField(required=False, min_value=1)


class CatalogOperations(APIView):
    permission_classes = (SuperAdminOnlyPermission,)
    parser_classes = (JSONParser,)

    def get(self, request):
        query = Search(data=request.query_params)
        query.is_valid(raise_exception=True)
        rows = CatalogChange.objects.order_by("-id").prefetch_related("deliveries")
        reviews = CatalogRefreshRequest.objects.filter(state="pending").select_related(
            "source"
        )
        if target := query.validated_data.get("target"):
            rows = rows.filter(target=target)
            reviews = reviews.filter(source__target=target)
        if before := query.validated_data.get("before"):
            rows = rows.filter(id__lt=before)
        current = list(rows[:50])
        counts = {}
        from django.db.models import Count

        parent_ids = [row.target for row in current if row.kind == "destination"]
        if parent_ids:
            counts = dict(
                Route.objects.filter(destination__uuid__in=parent_ids)
                .values("destination__uuid")
                .annotate(total=Count("pk"))
                .values_list("destination__uuid", "total")
            )
        return success_response(
            {
                "events": [
                    {
                        **event_payload(row),
                        "impact": {
                            "related_routes": counts.get(row.target, 0)
                            if row.kind == "destination"
                            else 1,
                            "consumers": len(settings.HIKING_CHANGE_CONSUMERS),
                            "offline_devices": None,
                        },
                        "deliveries": [
                            {
                                "id": d.pk,
                                "consumer": d.consumer,
                                "region": settings.HIKING_CHANGE_REGIONS.get(
                                    d.consumer, ""
                                ),
                                "state": d.state,
                                "attempts": d.attempts,
                                "error_code": d.error_code,
                            }
                            for d in row.deliveries.all()
                        ],
                    }
                    for row in current
                ],
                "requests": [
                    {
                        "id": r.id,
                        "target": str(r.source.target),
                        "operation": "deny"
                        if r.source.operation == "deny"
                        else "invalidate",
                        "created_at": r.created_at,
                        "can_approve": r.submitted_by_id != request.user.pk,
                    }
                    for r in reviews.order_by("id")[:50]
                ],
                "consumers": sorted(settings.HIKING_CHANGE_CONSUMERS),
                "failed_count": CatalogDelivery.objects.filter(state="failed").count(),
            }
        )

    @transaction.atomic
    def post(self, request):
        command = Command(data=request.data)
        command.is_valid(raise_exception=True)
        fields = command.validated_data
        action, pk = fields["action"], fields["id"]
        if action == "retry":
            task = get_object_or_404(CatalogDelivery.objects.select_for_update(), pk=pk)
            if (
                task.state != "failed"
                or task.consumer not in settings.HIKING_CHANGE_CONSUMERS
            ):
                raise APIError("只有已配置且失败的目标可重试", status_code=409)
            task.state, task.attempts, task.next_at = "queued", 0, timezone.now()
            task.save()
            result = {"delivery_id": task.pk, "state": task.state}
        else:
            if action == "request":
                source = get_object_or_404(CatalogChange, pk=pk)
                review, _ = CatalogRefreshRequest.objects.get_or_create(
                    request_id=fields["request_id"],
                    defaults={"source": source, "submitted_by": request.user},
                )
                if review.source_id != pk or review.submitted_by_id != request.user.pk:
                    raise APIError("请求编号已被使用", status_code=409)
            else:
                review = get_object_or_404(
                    CatalogRefreshRequest.objects.select_for_update(), pk=pk
                )
                if review.state != "pending":
                    raise APIError("工单已处理，请刷新", status_code=409)
                review.reviewed_by, review.reviewed_at = request.user, timezone.now()
                if action == "cancel":
                    review.state = "cancelled"
                else:
                    if review.submitted_by_id == request.user.pk:
                        raise APIError("请另一名管理员复核", status_code=403)
                    source = review.source
                    # Revalidate visibility under the writer lock. A historical
                    # denial must never override a later restoration.
                    destination = source.kind == "destination"
                    model = Destination if destination else Route
                    obj = get_object_or_404(
                        model.objects.select_for_update(), uuid=source.target
                    )
                    if source.operation == "deny":
                        if obj.status == "published":
                            raise APIError(
                                "该资源已恢复，不能重新签发旧限制", status_code=409
                            )
                        operation = "deny"
                    else:
                        objects = (
                            visible_destinations()
                            if destination
                            else published_routes()
                        )
                        if not objects.filter(pk=obj.pk).exists():
                            raise APIError("该资源已限制访问", status_code=409)
                        operation = "invalidate"
                    review.issued = append_change(model, obj, operation, obj._state.db)
                    review.state = "issued"
                review.save()
            result = {"id": review.pk, "state": review.state}
        write_audit_log(
            request,
            action="catalog.refresh." + action,
            resource_type="catalog_change",
            resource_id=str(pk),
            response_payload=result,
        )
        return success_response(result)
