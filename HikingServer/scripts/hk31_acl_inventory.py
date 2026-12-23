"""Offline HK31 write-path inventory. No cloud credentials or network access."""
import ast
import logging
import os
import sys
from datetime import timedelta
from hashlib import sha256
from pathlib import Path
from types import SimpleNamespace as Row
from unittest.mock import patch
from uuid import uuid4

BASE = Path(__file__).resolve().parents[1]


def inventory():
    calls = set()
    for package in ("common", "apps/accounts", "apps/file_manager", "apps/hiking_routes", "apps/hiking_records", "apps/map_chat"):
        for path in sorted((BASE / package).rglob("*.py")):
            if path.name.startswith("test") or "migrations" in path.parts:
                continue
            tree = ast.parse(path.read_text())
            for function in ast.walk(tree):
                if not isinstance(function, ast.FunctionDef):
                    continue
                for node in ast.walk(function):
                    if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Attribute):
                        continue
                    method = node.func.attr
                    if method == "sign_url":
                        if not node.args or getattr(node.args[0], "value", None) != "PUT":
                            continue
                    elif method not in ("copy_object", "put_object", "init_multipart_upload"):
                        continue
                    value = next((arg.value for arg in node.keywords if arg.arg == "headers"), None)
                    if isinstance(value, ast.Name):
                        value = next((a.value for a in ast.walk(function) if isinstance(a, ast.Assign)
                                      and any(getattr(t, "id", None) == value.id for t in a.targets)), None)
                    fields = {}
                    if isinstance(value, ast.Dict):
                        fields = {getattr(k, "value", None): getattr(v, "value", None)
                                  for k, v in zip(value.keys, value.values, strict=True)}
                    private = fields.get("x-oss-object-acl") == "private"
                    no_store = "no-store" in (fields.get("Cache-Control") or "")
                    if not private:
                        raise AssertionError(f"Missing ACL: {path.name} {function.name}")
                    calls.add((path.name, function.name, method))
                    print(path.relative_to(BASE), function.name, method, "private", private, "no-store", no_store)
    required = {
        ("oss_direct.py", "sign_put", "sign_url"),
        ("geo_store.py", "store", "put_object"),
        ("publication_files.py", "_write", "put_object"),
        ("photo_assets.py", "_write", "put_object"),
        ("import_hiking_kmz.py", "put", "put_object"),
    }
    if not required.issubset(calls):
        raise AssertionError("Unrecognized ACL or missing write path")
    print("Explicit private declarations", len(calls))


def no_remote(event, args):
    if event in ("socket.connect", "socket.getaddrinfo", "socket.sendto"):
        raise AssertionError("external calls disabled")


def offline():
    sys.addaudithook(no_remote)
    sys.path.insert(0, str(BASE))
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"
    logging.disable(logging.CRITICAL)
    import django

    django.setup()
    from django.conf import settings
    from django.utils.timezone import now

    from accounts import avatars
    from common.exceptions import APIError
    from common.oss_acl import require_private_reuse
    from hiking_records import photo_assets, storage
    from hiking_records.tests import PHOTO, PHOTO_MD5, FakeBucket
    from hiking_routes import publication_files as files
    from map_chat import media

    settings.ALIYUN_ACCESS_KEY_ID = settings.ALIYUN_ACCESS_KEY_SECRET = ""
    settings.ALIYUN_OSS_BUCKET = "local-test"
    pending = Row(pk=1, uuid=uuid4(), state="allocated", expires_at=now() + timedelta(seconds=120),
                  content_md5=PHOTO_MD5, md5=PHOTO_MD5, upload_md5=PHOTO_MD5, mime="image/jpeg", byte_count=len(PHOTO),
                  phase="direct", failure_code="", message_id=None, source_key="source",
                  bucket=settings.ALIYUN_OSS_BUCKET, owner_id=1, activity=Row(uuid=uuid4(), owner_id=1),
                  file_uuid=uuid4(), client_file_uuid=uuid4(), generation=None, mime_type="image/jpeg",
                  final_key="final", size_bytes=len(PHOTO), sha256=sha256(PHOTO).hexdigest(),
                  purpose="activity_photo")
    pending.final_key = storage.original_key(pending.activity.uuid, pending.purpose, pending.mime_type,
                                              pending.file_uuid, pending.client_file_uuid)
    fake = FakeBucket()
    with patch.object(storage, "bucket_for_upload", return_value=fake), \
            patch.object(storage, "worker_bucket", return_value=fake), \
            patch.object(files, "worker_bucket", return_value=fake), \
            patch.object(files, "bucket_for_upload", return_value=fake), \
            patch.object(avatars, "bucket", return_value=fake), patch.object(media, "bucket", return_value=fake):
        with patch.object(fake, "sign_url", wraps=fake.sign_url) as signed:
            replies = [
                storage.sign_put(pending)[1],
                files.sign_gpx(pending, 1, "a"*64)["headers"],
                avatars.operation(pending, 1, issue=True)["upload"]["headers"],
                media.response(pending, issue=True)["upload"]["headers"],
            ]
            if len(signed.call_args_list) != 4:
                raise AssertionError("missing signed request")
            for call, fields in zip(signed.call_args_list, replies, strict=True):
                if (fields["x-oss-object-acl"] != "private" or fields["x-oss-forbid-overwrite"] != "true"
                        or call.kwargs["headers"] != fields):
                    raise AssertionError("private header absent or changed")
        print("PASS four signed upload header pairs")
        fake.add(pending.final_key, PHOTO, "image/jpeg")
        with patch.object(fake, "copy_object") as copy, patch.object(fake, "get_object", wraps=fake.get_object) as get:
            storage.verify_upload(pending)
            get.assert_called_once_with(pending.final_key, process="image/info", params={})
            copy.assert_not_called()
        print("PASS metadata-only private original validation")
        with patch.object(fake, "put_object", create=True) as put:
            for variant in ("thumb.jpg", "display.jpg"):
                photo_assets._write(pending, variant, PHOTO)
            files._write(uuid4(), uuid4(), "track.geojson", "track", True, b"demo")
            assert len(put.call_args_list) == 3
            assert all(c.kwargs["headers"]["x-oss-object-acl"] == "private" for c in put.call_args_list)
        print("PASS display, thumbnail and track creation")
        with patch.object(fake, "get_object_acl", create=True) as acl, \
                patch.object(fake, "copy_object", wraps=fake.copy_object) as copy:
            acl.return_value = Row(acl="default")
            try:
                require_private_reuse(fake, pending.final_key)
            except APIError as error:
                assert error.msg == "OSS_OBJECT_NOT_PRIVATE"
            else:
                raise AssertionError("inherited ACL accepted")
            acl.assert_called_once_with(pending.final_key)
            copy.assert_not_called()
            acl.return_value = Row(acl="private")
            require_private_reuse(fake, pending.final_key)
            copy.assert_not_called()
            print("PASS existing object: default blocked, private recovered, no ACL mutation")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Run without -O")
    inventory()
    offline()
