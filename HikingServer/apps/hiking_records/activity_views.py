import re

from common.exceptions import APIError
from common.response import success_response

from . import activity_services as activity
from .activity_serializers import (
    ActivityDeleteRequest,
    ActivityDestinationRequest,
    ActivityListRequest,
    ActivityShellRequest,
    ChangeListRequest,
)
from .views import PrivateJSONView


def validated(serializer_class, data):
    serializer = serializer_class(data=data)
    serializer.is_valid(raise_exception=True)
    return serializer.validated_data


def request_key(request):
    key = request.headers.get("Idempotency-Key", "")
    if not re.fullmatch(r"[!-~]{1,128}", key):
        raise APIError("INVALID_IDEMPOTENCY_KEY", details={"header": "Idempotency-Key"})
    return key


class ActivityList(PrivateJSONView):
    def get(self, request):
        params = validated(ActivityListRequest, request.query_params)
        return success_response(activity.list_activities(request.user, **params))


class ActivityDetail(PrivateJSONView):
    def put(self, request, activity_id):
        key = request_key(request)
        payload = validated(ActivityShellRequest, request.data)
        result, created = activity.put_activity(request.user, activity_id, payload, key)
        return success_response(result, status_code=201 if created else 200)

    def get(self, request, activity_id):
        return success_response(activity.get_activity(request.user, activity_id))

    def delete(self, request, activity_id):
        key = request_key(request)
        payload = validated(ActivityDeleteRequest, request.data)
        return success_response(activity.delete_activity(request.user, activity_id, payload["base_revision"], key))


class ActivityDestination(PrivateJSONView):
    def patch(self, request, activity_id):
        key = request_key(request)
        payload = validated(ActivityDestinationRequest, request.data)
        return success_response(activity.set_activity_destination(request.user, activity_id, payload, key))


class ActivityRevisionDetail(PrivateJSONView):
    def get(self, request, activity_id, revision):
        return success_response(activity.get_revision(request.user, activity_id, revision))


class ActivityChanges(PrivateJSONView):
    def get(self, request):
        params = validated(ChangeListRequest, request.query_params)
        return success_response(activity.list_changes(request.user, **params))


class Snapshots(PrivateJSONView):
    def put(self, request, activity_id, snapshot_id):
        from .snapshots import SnapshotRequest, commit
        payload = validated(SnapshotRequest, request.data)
        data, created = commit(request.user, activity_id, snapshot_id, payload)
        return success_response(data, status_code=201 if created else 200)
