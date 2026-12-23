"""Offline HK31 write-path inventory. No cloud credentials or network access."""
import ast
import logging
import os
import sys
from datetime import timedelta
from hashlib import sha256
from pathlib import Path
from types import SimpleNamespace as Row
from unittest.mock import Mock, patch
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
        ("catalog_package.py", "_write", "put_object"),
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
    from hiking_records import storage
    from hiking_records.tests import PHOTO, PHOTO_MD5
    from hiking_routes import publication_files as files
    from map_chat import media

    settings.ALIYUN_ACCESS_KEY_ID = settings.ALIYUN_ACCESS_KEY_SECRET = ""
    settings.ALIYUN_OSS_BUCKET = "local-test"
    pending = Row(pk=1, uuid=uuid4(), state="allocated", expires_at=now() + timedelta(seconds=120),
                  content_md5=PHOTO_MD5, md5=PHOTO_MD5, upload_md5=PHOTO_MD5, mime="image/jpeg", byte_count=len(PHOTO),
                  message_id=None, source_key="source",
                  bucket=settings.ALIYUN_OSS_BUCKET, owner_id=1, activity=Row(uuid=uuid4(), owner_id=1),
                  file_uuid=uuid4(), client_file_uuid=uuid4(), generation=None, mime_type="image/jpeg",
                  final_key="final", size_bytes=len(PHOTO), sha256=sha256(PHOTO).hexdigest(),
                  purpose="activity_photo")
    pending.final_key = storage.original_key(pending.activity.uuid, pending.purpose, pending.mime_type,
                                              pending.file_uuid, pending.client_file_uuid)
    from hiking_routes.models import Route, RouteVersion
    fake = Mock()
    fake.sign_url.return_value = "https://local-test.invalid/test"
    from contextlib import ExitStack
    with ExitStack() as stack:
        for mod, name in ((storage, "bucket_for_upload"), (avatars, "bucket"),
                          (files, "bucket_for_upload"), (media, "bucket")):
            stack.enter_context(patch.object(mod, name, return_value=fake))
        for cls in (Route, RouteVersion):
            objects = stack.enter_context(patch.object(cls, "objects"))
            objects.filter.return_value.exists.return_value = False
            objects.filter.return_value.exclude.return_value.exists.return_value = False
        with patch.object(fake, "sign_url", wraps=fake.sign_url) as signed:
            package = {"route_id": uuid4(), "version_id": uuid4(), "files": [
                dict(file_id=uuid4(), path="photos/1/thumb.jpg", content_md5=PHOTO_MD5,
                     sha256=pending.sha256, size=len(PHOTO))]}
            replies = [
                storage.sign_put(pending)[1],
                files.grants(Row(pk=1), package)["items"][0]["headers"],
                avatars.operation(pending, 1, issue=True)["upload"]["headers"],
                media.response(pending, issue=True)["upload"]["headers"],
            ]
            assert len(signed.call_args_list) == 4
            for call, fields in zip(signed.call_args_list, replies, strict=True):
                assert fields["x-oss-object-acl"] == "private" and fields["x-oss-forbid-overwrite"] == "true"
                assert fields["Content-MD5"] == PHOTO_MD5 and fields["Content-Length"] == str(len(PHOTO))
                assert call.kwargs["headers"] == fields
        fake.get_object.assert_not_called()
        fake.head_object.assert_not_called()
        fake.put_object.assert_not_called()
        print("PASS four private, write-once, size and digest-bound grants")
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
