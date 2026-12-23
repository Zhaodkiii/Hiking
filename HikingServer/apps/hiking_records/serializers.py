import base64

from rest_framework import serializers

from .models import HikingUploadSession


PHOTO_EXTENSIONS = {
    "image/jpeg": "jpg",
    "image/png": "png",
    "image/heic": "heic",
    "image/heif": "heif",
    "image/webp": "webp",
}


class UploadRequest(serializers.Serializer):
    activity_id = serializers.UUIDField()
    client_file_uuid = serializers.UUIDField()
    purpose = serializers.ChoiceField(choices=HikingUploadSession.Purpose.choices)
    mime_type = serializers.CharField(max_length=32)
    size_bytes = serializers.IntegerField(min_value=1)
    sha256 = serializers.RegexField(r"\A[0-9a-f]{64}\Z")
    content_md5 = serializers.CharField(max_length=24, required=False, trim_whitespace=False)

    def validate(self, attrs):
        track = attrs["purpose"] == HikingUploadSession.Purpose.TRACK
        allowed = {"application/gzip"} if track else PHOTO_EXTENSIONS
        if attrs["mime_type"] not in allowed:
            raise serializers.ValidationError({"mime_type": "UNSUPPORTED_MIME_TYPE"})
        size_limit = (50 if track else 15) * 1024 * 1024
        if attrs["size_bytes"] > size_limit:
            raise serializers.ValidationError({"size_bytes": "FILE_TOO_LARGE"})
        if track:
            if "content_md5" in attrs:
                raise serializers.ValidationError({"content_md5": "NOT_ALLOWED_FOR_TRACK"})
        else:
            value = attrs.get("content_md5", "")
            try:
                checksum = base64.b64decode(value, validate=True)
                if len(checksum) != 16 or base64.b64encode(checksum).decode("ascii") != value:
                    raise ValueError
            except ValueError:
                raise serializers.ValidationError({"content_md5": "INVALID_CONTENT_MD5"}) from None
        return attrs


class DownloadRequest(serializers.Serializer):
    activity_id = serializers.UUIDField()
    server_revision = serializers.IntegerField(min_value=1, max_value=2**63 - 1)
    file_ids = serializers.ListField(
        child=serializers.UUIDField(), min_length=1, max_length=50,
    )

    def validate_file_ids(self, ids):
        if len(set(ids)) != len(ids):
            raise serializers.ValidationError("DUPLICATE_FILE_ID")
        return ids
