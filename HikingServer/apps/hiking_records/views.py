from datetime import timedelta

from django.utils import timezone
from rest_framework.parsers import JSONParser
from rest_framework.permissions import IsAuthenticated
from rest_framework.views import APIView

from common.exceptions import APIError
from common.response import success_response

from .activity_services import revision_files
from .serializers import DownloadRequest, UploadRequest
from .services import (
    complete_upload,
    ensure_file_visible,
    lookup_upload,
    open_upload,
)
from .storage import SIGNED_URL_SECONDS, sign_get, sign_put


class PrivateJSONView(APIView):
    parser_classes = (JSONParser,)
    permission_classes = (IsAuthenticated,)

    def finalize_response(self, request, response, *args, **kwargs):
        result = super().finalize_response(request, response, *args, **kwargs)
        result["Cache-Control"] = "private, no-store"
        return result


def _file_metadata(upload):
    return {
        "file_id": upload.file_uuid, "client_file_uuid": upload.client_file_uuid,
        "purpose": upload.purpose, "mime_type": upload.mime_type,
        "size_bytes": upload.size_bytes, "sha256": upload.sha256,
        "processed_metadata": {k: v for k, v in upload.processed_metadata.items() if k != "place_profile"},
    }


def _upload_data(upload, issue_put=False, *, is_new=False):
    ensure_file_visible(upload)
    data = {
        **_file_metadata(upload),
        "upload_id": upload.uuid,
        "state": "ready" if upload.file_id else "pending",
    }
    verifying = not upload.file_id and upload.verification_expires_at and upload.verification_expires_at > timezone.now()
    data["retry_after_s"] = 3 if verifying else 0
    if verifying:
        data["state"] = "verifying"
    if upload.purpose == "activity_photo":
        data["variant_state"] = getattr(getattr(upload, "photo_asset", None), "state", "pending")
    if issue_put and not upload.file_id and not verifying:
        expires_at = timezone.now() + timedelta(seconds=SIGNED_URL_SECONDS)
        url, headers = sign_put(upload)
        data.update(url=url, headers=headers, expires_at=expires_at)
        if not is_new:
            from .pending_snapshots import notify_file
            notify_file(upload)
    return data


class Uploads(PrivateJSONView):
    def post(self, request):
        serializer = UploadRequest(data=request.data)
        serializer.is_valid(raise_exception=True)
        upload, created = open_upload(request.user, **serializer.validated_data)
        return success_response({**_upload_data(upload, issue_put=True, is_new=created), "is_new": created},
                                status_code=201 if created else 200)


class UploadDetail(PrivateJSONView):
    def get(self, request, upload_id):
        return success_response(_upload_data(lookup_upload(request.user, upload_id)))


class UploadRenew(PrivateJSONView):
    def post(self, request, upload_id):
        return success_response(_upload_data(lookup_upload(request.user, upload_id), issue_put=True))


class UploadComplete(PrivateJSONView):
    def post(self, request, upload_id):
        try:
            upload = complete_upload(request.user, upload_id)
        except APIError as exc:
            if exc.msg != "UPLOAD_VERIFICATION_IN_PROGRESS":
                raise
            upload = lookup_upload(request.user, upload_id)
        return success_response(_upload_data(upload), status_code=200 if upload.file_id else 202)


class FileLinks(PrivateJSONView):
    def post(self, request):
        serializer = DownloadRequest(data=request.data)
        serializer.is_valid(raise_exception=True)
        activity_id, file_ids = (
            serializer.validated_data["activity_id"], serializer.validated_data["file_ids"]
        )
        revision = serializer.validated_data["server_revision"]
        uploads = revision_files(request.user, activity_id, revision, file_ids).select_related("activity", "file")
        by_file = {upload.file_uuid: upload for upload in uploads}
        if len(by_file) != len(file_ids):
            raise APIError("FILE_NOT_FOUND", status_code=404)
        files = []
        for file_id in file_ids:
            upload = by_file[file_id]
            expires_at = timezone.now() + timedelta(seconds=SIGNED_URL_SECONDS)
            files.append({
                "file_id": file_id, "url": sign_get(upload), "expires_at": expires_at,
                "size": upload.size_bytes, "sha256": upload.sha256,
            })
        return success_response({"files": files})
