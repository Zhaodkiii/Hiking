"""Transport contract using real V4 presigning with dummy credentials, no external I/O."""
import hashlib
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import Mock, patch
from urllib.parse import parse_qs, urlsplit

import oss2
from django.test import SimpleTestCase, override_settings

from common.exceptions import APIError
from common.oss_direct import bucket_for_upload, checked_head, read_checked, sign_put, worker_bucket

BUCKET = "hk31-test"
ENDPOINT = "https://oss-cn-beijing.aliyuncs.com"
INTERNAL = "https://oss-cn-beijing-internal.aliyuncs.com"


@override_settings(ALIYUN_OSS_ENDPOINT=ENDPOINT, ALIYUN_OSS_REGION="cn-beijing",
                   ALIYUN_OSS_BUCKET=BUCKET, ALIYUN_ACCESS_KEY_ID="test-id",
                   ALIYUN_ACCESS_KEY_SECRET="test-private", ALIYUN_OSS_INTERNAL_ENDPOINT=INTERNAL)
class OSSDirectTests(SimpleTestCase):
    def test_signature_covers_size_privacy_write_once_and_digest(self):
        bucket = bucket_for_upload(BUCKET)
        url, headers = sign_put(bucket, "server/file.jpg", 300, "image/jpeg", md5="placeholder", size=3)
        parts = urlsplit(url)
        self.assertEqual((parts.scheme, parts.hostname), ("https", f"{BUCKET}.oss-cn-beijing.aliyuncs.com"))
        query = parse_qs(parts.query)
        self.assertEqual(query["x-oss-additional-headers"], ["content-length"])
        self.assertEqual(query["x-oss-expires"], ["300"])
        self.assertEqual(headers, {
            "Content-Type": "image/jpeg",
            "Content-Length": "3",
            "Content-MD5": "placeholder",
            "x-oss-forbid-overwrite": "true",
            "x-oss-object-acl": "private",
        })

    def test_worker_uses_internal_transport_never_signs_and_reuses_session(self):
        first, second = worker_bucket(), worker_bucket(BUCKET)
        self.assertEqual(first.endpoint, INTERNAL)
        self.assertIs(first.session, second.session)
        with patch("common.oss_direct.os.getpid", return_value=-1):
            self.assertIsNot(first.session, worker_bucket().session)
        with self.assertRaisesRegex(APIError, "OSS_CLIENT_ENDPOINT_REQUIRED"):
            sign_put(first, "server/file.jpg", 300, "image/jpeg")
        with self.settings(ALIYUN_OSS_INTERNAL_ENDPOINT=""), patch.dict("os.environ", ALIYUN_OSS_INTERNAL_ENDPOINT=""):
            self.assertEqual(worker_bucket().endpoint, ENDPOINT)

    def test_rejects_other_bucket_and_nonregional_or_insecure_endpoint(self):
        with self.assertRaisesRegex(APIError, "OSS_CONFIGURATION_ERROR"):
            worker_bucket("foreign-bucket")
        for url in ("http://oss-cn-beijing.aliyuncs.com", INTERNAL, ENDPOINT + "/nested", ENDPOINT + ".example.org"):
            with self.settings(ALIYUN_OSS_ENDPOINT=url), self.assertRaises(APIError):
                bucket_for_upload(BUCKET)
        with self.settings(ALIYUN_OSS_INTERNAL_ENDPOINT="https://oss-cn-hangzhou-internal.aliyuncs.com"):
            with self.assertRaises(APIError):
                worker_bucket()
            self.assertEqual(bucket_for_upload(BUCKET).endpoint, ENDPOINT)

    def test_checked_read_is_bounded_and_closes_on_rejection(self):
        storage = Mock()
        kw = dict(size=3, mime="image/jpeg", sha256=hashlib.sha256(b"abc").hexdigest())
        for data, content_type in ((b"abc", "image/jpeg"), (b"abcd", "image/jpeg"),
                                   (b"def", "image/jpeg"), (b"abc", "image/png")):
            response = BytesIO(data)
            response.content_length = 3
            response.content_type = content_type
            response.etag = "test-etag"
            storage.get_object.return_value = response
            if data == b"abc" and content_type == "image/jpeg":
                self.assertEqual(read_checked(storage, "a", **kw), b"abc")
            else:
                with self.assertRaisesRegex(APIError, "FILE_VERIFICATION_FAILED"):
                    read_checked(storage, "a", **kw)
            self.assertTrue(response.closed)
        storage.head_object.assert_not_called()

    def test_recovery_pins_head_and_distinguishes_absence_from_oss_failure(self):
        storage = Mock()
        args = dict(size=3, mime="text/plain")
        storage.head_object.side_effect = oss2.exceptions.NoSuchKey(404, {}, b"", {})
        self.assertIsNone(checked_head(storage, "a", **args))
        storage.head_object.side_effect = oss2.exceptions.ServerError(503, {}, b"", {})
        with self.assertRaisesRegex(APIError, "OSS_UNAVAILABLE"):
            checked_head(storage, "a", **args)
        head = SimpleNamespace(content_length=3, content_type="text/plain", etag="test-etag")
        storage.get_object.side_effect = oss2.exceptions.PreconditionFailed(412, {}, b"", {})
        with self.assertRaisesRegex(APIError, "UPLOADED_OBJECT_CHANGED"):
            read_checked(storage, "a", **args, sha256="unused", head=head)
        storage.get_object.assert_called_once_with("a", headers={"If-Match": "test-etag"})
