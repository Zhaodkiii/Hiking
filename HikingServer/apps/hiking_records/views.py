from datetime import timedelta

from django.utils import timezone
from rest_framework.parsers import JSONParser
from rest_framework.permissions import IsAuthenticated
from rest_framework.views import APIView

from common.exceptions import APIError
from common.response import success_response

from .activity_services import revision_files
from .serializers import DownloadRequest, UploadRequest
from .services import complete_upload, ensure_file_visible, open_upload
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
        "processed_metadata": upload.processed_metadata,
    }


def _upload_data(upload, issue_put=False):
    ensure_file_visible(upload)
    data = {
        **_file_metadata(upload),
        "upload_id": upload.uuid,
        "state": "ready" if upload.file_id else "pending",
    }
    if issue_put and not upload.file_id:
        expires_at = timezone.now() + timedelta(seconds=SIGNED_URL_SECONDS)
        url, headers = sign_put(upload)
        data.update(url=url, headers=headers, expires_at=expires_at)
    return data


class Uploads(PrivateJSONView):
    def post(self, request):
        serializer = UploadRequest(data=request.data)
        serializer.is_valid(raise_exception=True)
        upload, created = open_upload(request.user, **serializer.validated_data)
        from .live import archive_track
        upload = archive_track(upload)
        payload = _upload_data(upload, issue_put=True)
        payload["is_new"] = created
        return success_response(payload, status_code=201 if created else 200)


class UploadComplete(PrivateJSONView):
    def post(self, request, upload_id):
        return success_response(_upload_data(complete_upload(request.user, upload_id)))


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
