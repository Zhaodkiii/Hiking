"""Durable route preview and GPX publication. The broker receives only a database PK."""
from datetime import timedelta
from uuid import uuid4

from django.db import transaction
from django.db.models import F
from django.http import Http404
from django.utils import timezone

from common.exceptions import APIError
from common.response import success_response
from hiking_records.activity_services import _lock_owner

from . import publication
from .models import RouteFileOperation, RoutePublicationRequest
from .publication_inputs import UserRoutePreviewInput
from .services import fingerprint


@transaction.atomic
def accept(owner, kind, key, request_data, *, preview=None):
    from .tasks import execute_file_operation

    _lock_owner(owner)
    digest, request_hash = fingerprint(key), fingerprint(request_data)
    if kind == "publish" and RoutePublicationRequest.objects.filter(owner=owner, key_digest=digest).exists():
        raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
    operations = RouteFileOperation.objects.filter(owner=owner, kind=kind)
    previous = operations.filter(digest=digest).first()
    if previous:
        if previous.request_hash != request_hash:
            raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
        if kind != "publish" or previous.state != "failed" or previous.error_status < 500:
            return previous
    if operations.filter(state="pending").count() >= 20:
        raise APIError("TOO_MANY_OPERATIONS", status_code=429)
    if previous:
        # A deliberate retry after transient failures uses the same publication
        # receipt, even when an earlier worker lost its connection after commit.
        operations.filter(pk=previous.pk).update(
            state="pending", attempts=0, next_at=timezone.now(), token=None, error_status=None,
            error_code="", error_details=None,
        )
        previous.refresh_from_db()
        operation = previous
    else:
        operation = operations.create(
            owner=owner, kind=kind, digest=digest, request_hash=request_hash,
            request_data=request_data if kind == "preview" else {}, next_at=timezone.now(), preview=preview,
        )
    transaction.on_commit(lambda: execute_file_operation.apply_async(args=(operation.pk,), retry=False), robust=True)
    return operation


def response(operation):
    if operation.state == "failed":
        raise APIError(operation.error_code, status_code=operation.error_status, details=operation.error_details)
    if operation.state == "pending":
        return success_response({
            "operation_id": operation.uuid, "state": "pending", "retry_after_seconds": 1,
        }, status_code=202)
    preview = operation.preview
    if operation.kind == "preview":
        if preview.expires_at <= timezone.now() or preview.published_version_id:
            raise APIError("ROUTE_PREVIEW_EXPIRED", status_code=410)
        if preview.source_revision_id:
            publication._check_source(preview.source_revision)
        return success_response(publication.preview_data(preview))
    result = publication._receipt(operation.owner, operation.digest, fingerprint(str(preview.uuid)))
    if result is None:
        raise APIError("RECEIPT_EXPIRED", status_code=410)
    return success_response(result)


def process(pk):
    now, token = timezone.now(), uuid4()
    rows = RouteFileOperation.objects.filter(pk=pk, state="pending")
    if not rows.filter(next_at__lte=now).update(
        token=token, next_at=now + timedelta(minutes=5), attempts=F("attempts") + 1,
    ):
        return
    claimed = rows.filter(token=token)
    op = claimed.select_related("owner", "preview").first()
    if op is None:
        return
    try:
        if not op.owner.is_active:
            raise APIError("ACCOUNT_DISABLED", status_code=403)
        if op.kind == "preview":
            values = UserRoutePreviewInput(data=op.request_data)
            if not values.is_valid():
                raise APIError("INVALID_PREVIEW_INPUT", status_code=400)
            publication.make_preview(op.owner, values.validated_data, claim=claimed)
        else:
            # The write and publication receipt commit together. A crash between
            # receipt and operation completion replays the existing receipt.
            publication.publish_gpx_preview(op.owner, op.preview.uuid, op.digest)
            claimed.update(state="ready", token=None, request_data={})
        return
    except APIError as exc:
        status, code, details = exc.status_code, exc.msg, exc.details
    except Http404:
        status, code, details = 404, "ROUTE_SOURCE_NOT_FOUND", None
    except Exception as exc:
        import logging
        logging.getLogger(__name__).warning("Route operation failed pk=%s class=%s", pk, type(exc).__name__)
        status, code, details = 503, "ROUTE_PROCESSING_UNAVAILABLE", None
    if status >= 500 and op.attempts < 5:
        claimed.update(token=None, next_at=timezone.now() + timedelta(seconds=2 ** op.attempts))
        return
    if status >= 500 and op.kind == "preview":
        # A terminal preview has no retained GPX grant. Tell the client to
        # discard the resume key and start a fresh attempt on explicit retry.
        status, code, details = 409, "ROUTE_OPERATION_RETRY_REQUIRED", None
    claimed.update(state="failed", token=None, request_data={}, error_code=code, error_status=status,
                   error_details=details)
