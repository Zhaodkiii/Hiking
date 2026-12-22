"""Anonymous public change feed and explicit revalidation of installed versions."""

from django.conf import settings
from django.core import signing
from django.db import transaction
from django.db.models import Q
from django.utils import timezone
from rest_framework import serializers
from rest_framework.parsers import JSONParser
from rest_framework.permissions import AllowAny
from rest_framework.renderers import JSONRenderer
from rest_framework.views import APIView

from common.response import error_response, success_response

from .models import (
    CatalogChange,
    CatalogDelivery,
    CatalogStreamPartition,
    Destination,
    Route,
)

STRIPES = 16
SALT = "hk31.public-changes.v1"


def remember_status(sender, instance, raw, using, **kwargs):
    if not raw and not instance._state.adding:
        instance._catalog_status = (
            sender.objects.using(using)
            .select_for_update()
            .filter(pk=instance.pk)
            .values_list("status", flat=True)
            .first()
        )
    else:
        instance._catalog_status = None


def publish_change(
    sender, instance, raw=False, using="default", update_fields=None, **kwargs
):
    if raw:
        return
    old = instance._catalog_status
    if update_fields and set(update_fields) <= {
        "draft",
        "draft_revision",
        "updated_at",
    }:
        return
    if instance.status == "published":
        if sender is Route:
            from .services import published_routes

            if not published_routes().using(using).filter(pk=instance.pk).exists():
                return
        operation = (
            "restore" if old in ("withdrawn", "hidden", "merged") else "invalidate"
        )
    elif old == "published":
        operation = "deny"
    else:
        return
    append_change(sender, instance, operation, using)


def removed(sender, instance, using, **kwargs):
    if instance.status == "published":
        append_change(sender, instance, "deny", using)


def append_change(sender, instance, operation, using):
    partition = instance.uuid.int % STRIPES
    # Auto-increment IDs alone can commit out of order. Hold a partition lock
    # before allocating an ID and give each partition its own cursor offset.
    with transaction.atomic(using=using, savepoint=False):
        CatalogStreamPartition.objects.using(using).select_for_update().get_or_create(
            pk=partition
        )
        change = CatalogChange.objects.using(using).create(
            partition=partition,
            target=instance.uuid,
            operation=operation,
            kind="destination" if sender is Destination else "route",
        )
        CatalogStreamPartition.objects.using(using).filter(pk=partition).update(
            head=change.id
        )
        if settings.HIKING_CHANGE_CONSUMERS:
            CatalogDelivery.objects.using(using).bulk_create(
                [
                    CatalogDelivery(
                        event=change, consumer=name, next_at=change.occurred_at
                    )
                    for name in settings.HIKING_CHANGE_CONSUMERS
                ]
            )
        return change


def event_payload(change):
    return {
        "event_id": str(change.id),
        "type": f"{change.kind}.{change.operation}",
        "target": {"kind": change.kind, "id": str(change.target)},
        "content_revision": change.id,
        "visibility_revision": change.id,
        "operation": change.operation,
        "occurred_at": change.occurred_at,
    }


class ChangeQuery(serializers.Serializer):
    limit = serializers.IntegerField(default=100, min_value=1, max_value=500)
    cursor = serializers.CharField(max_length=2048, required=False)


class VersionCheck(serializers.Serializer):
    version_ids = serializers.ListField(
        child=serializers.UUIDField(), min_length=1, max_length=100
    )


class PublicChanges(APIView):
    requires_catalog_authority = True
    permission_classes = (AllowAny,)
    authentication_classes = ()
    renderer_classes = (JSONRenderer,)
    parser_classes = (JSONParser,)

    def get(self, request):
        if set(request.query_params) - {"cursor", "limit"}:
            return error_response("INVALID_CHANGE_QUERY", status_code=400)
        query = ChangeQuery(data=request.query_params)
        query.is_valid(raise_exception=True)
        values = query.validated_data
        limit = values["limit"]
        cursor = values.get("cursor")
        # Fixed snapshot on each traversal. New changes committed during
        # pagination wait for the next traversal and cannot starve older pages.
        floors, heads = [0] * STRIPES, [0] * STRIPES
        for stripe, floor, head in CatalogStreamPartition.objects.values_list(
            "id", "floor", "head"
        ):
            floors[stripe], heads[stripe] = floor, head
        offsets = floors.copy()
        reset = False
        bootstrap = True
        ceiling = heads
        if cursor:
            try:
                offsets, frozen, bootstrap = signing.loads(
                    cursor, salt=SALT, max_age=30 * 86400
                )
                ceiling = frozen or heads
                reset = any(
                    lo < floor or hi > head
                    for lo, floor, hi, head in zip(
                        offsets, floors, ceiling, heads, strict=True
                    )
                )
            except (signing.BadSignature, ValueError, TypeError):
                reset = True
        if reset:
            offsets, ceiling, bootstrap = floors.copy(), heads, True
        rows = []
        if offsets != ceiling:
            pending = Q()
            for stripe, offset in enumerate(offsets):
                if offset < ceiling[stripe]:
                    pending |= Q(
                        partition=stripe, id__gt=offset, id__lte=ceiling[stripe]
                    )
            events = CatalogChange.objects.filter(pending)
            if bootstrap:
                # For a new installation, historical refreshes add no value.
                # Preserve denials/restores; the client also reconciles its packages.
                events = events.filter(operation__in=("deny", "restore"))
            rows = list(events.order_by("id")[: limit + 1])
        for row in rows[:limit]:
            offsets[row.partition] = row.id
        token = (
            (offsets, ceiling, bootstrap)
            if len(rows) > limit
            else (ceiling, None, False)
        )
        return success_response(
            {
                "events": [event_payload(row) for row in rows[:limit]],
                "next_cursor": signing.dumps(token, salt=SALT, compress=True),
                "has_more": len(rows) > limit,
                "reset_required": reset,
                "server_time": timezone.now(),
            }
        )

    def post(self, request):
        from .publication_files import visible_versions

        if not isinstance(request.data, dict) or set(request.data) != {"version_ids"}:
            return error_response("INVALID_VERSION_QUERY", status_code=400)
        query = VersionCheck(data=request.data)
        query.is_valid(raise_exception=True)
        versions = query.validated_data["version_ids"]
        allowed = (
            visible_versions().filter(uuid__in=versions).values_list("uuid", flat=True)
        )
        return success_response(
            {"visible_version_ids": list(allowed), "server_time": timezone.now()}
        )
