import re

from rest_framework.response import Response

from common.exceptions import APIError
from common.response import success_response
from . import activity_services as activity
from .activity_serializers import (
    ActivityDeleteRequest,
    ActivityDestinationRequest,
    ActivityListRequest,
    ActivityShellRequest,
    AttachmentRequest,
    ChangeListRequest,
    RevisionRequest,
    StagedObjectDeleteRequest,
    WaypointDeleteRequest,
    WaypointRequest,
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


class ActivityRevisions(PrivateJSONView):
    def post(self, request, activity_id):
        key = request_key(request)
        payload = validated(RevisionRequest, request.data)
        return success_response(activity.commit_revision(request.user, activity_id, payload, key))


class RevisionBySnapshot(PrivateJSONView):
    def get(self, request, activity_id, snapshot_id):
        return success_response(activity.get_revision_by_snapshot(request.user, activity_id, snapshot_id))


class ActivityRevisionDetail(PrivateJSONView):
    def get(self, request, activity_id, revision):
        return success_response(activity.get_revision(request.user, activity_id, revision))


class ActivityWaypoints(PrivateJSONView):
    def put(self, request, activity_id, waypoint_id):
        key = request_key(request)
        payload = validated(WaypointRequest, request.data)
        return success_response(activity.put_waypoint(request.user, activity_id, waypoint_id, payload, key))

    def delete(self, request, activity_id, waypoint_id):
        key = request_key(request)
        payload = validated(WaypointDeleteRequest, request.data)
        activity.delete_waypoint(
            request.user, activity_id, waypoint_id, payload["snapshot_id"],
            payload["object_revision"], key, photos_action=payload["photos_action"],
        )
        return Response(status=204)


class ActivityAttachments(PrivateJSONView):
    def put(self, request, activity_id, attachment_id):
        key = request_key(request)
        payload = validated(AttachmentRequest, request.data)
        return success_response(activity.put_attachment(request.user, activity_id, attachment_id, payload, key))

    def delete(self, request, activity_id, attachment_id):
        key = request_key(request)
        payload = validated(StagedObjectDeleteRequest, request.data)
        activity.delete_attachment(
            request.user, activity_id, attachment_id, payload["snapshot_id"], payload["object_revision"], key,
        )
        return Response(status=204)


class ActivityChanges(PrivateJSONView):
    def get(self, request):
        params = validated(ChangeListRequest, request.query_params)
        return success_response(activity.list_changes(request.user, **params))
