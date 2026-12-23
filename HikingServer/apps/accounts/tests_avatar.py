import base64
import hashlib
import json
from datetime import timedelta
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

import oss2
from django.test import TestCase, override_settings
from django.utils.timezone import now
from PIL import Image

from map_chat.test_chat import Base, public

from . import avatars
from .models import AvatarAsset, AvatarProfile, SocialIdentity

ROOT = "/api/v1/accounts/me/avatar/"


class MemoryOSS:
    def __init__(self):
        self.files = {}
        self.deleted = []
        self.version = ""
        self.gets = self.heads = 0

    def sign_url(self, method, key, ttl, **kwargs):
        transform = kwargs.get("params", {}).get("x-oss-process", "")
        return "https://fake.invalid/" + key + "?signed&transform=" + transform + "&version=" + kwargs.get("params", {}).get("versionId", "")

    def head_object(self, key):
        self.heads += 1
        if key not in self.files:
            raise oss2.exceptions.NoSuchKey(404, {}, b"", {})
        return SimpleNamespace(
            content_length=len(self.files[key]), content_type="image/jpeg", etag="abc"
        )

    def get_object(self, key, *, process, params):
        if process != "image/info":
            raise AssertionError("An avatar worker must never download image bytes")
        self.gets += 1
        if key not in self.files:
            raise oss2.exceptions.NoSuchKey(404, {}, b"", {})
        raw = self.files[key]
        with Image.open(BytesIO(raw)) as image:
            metadata = {
                "Format": {"value": image.format},
                "ImageWidth": {"value": str(image.width)},
                "ImageHeight": {"value": str(image.height)},
                "FileSize": {"value": str(len(raw))},
            }
            if image.getexif().get(0x8825):
                metadata["GPSLatitude"] = {"value": "mock"}
        result = BytesIO(json.dumps(metadata).encode())
        result.etag = "abc"
        result.headers = {"x-oss-version-id": self.version}
        result.content_type = "application/json"
        return result

    def put_object(self, key, data, headers):
        raise AssertionError("Worker must not reupload image variants")

    def delete_object(self, key, params=None):
        self.deleted.append((key, params))
        self.files.pop(key, None)


@override_settings(AVATAR_UPLOAD_ENABLED=True, IM_AVATAR_RESOLVER="")
class AvatarTests(Base, TestCase):
    def setUp(self):
        super().setUp()
        from django.core.cache.backends.locmem import LocMemCache
        from .avatar_views import AvatarThrottle

        # Each TestCase reuses the same primary keys. Keep real rates, isolate counters.
        self.enterContext(patch.object(AvatarThrottle, "cache", LocMemCache(self.id(), {})))
        self.a.set_password("test")
        self.a.save()
        self.store = MemoryOSS()
        self.enterContext(patch("accounts.avatars.worker_bucket", return_value=self.store))
        mock = patch("accounts.avatars.bucket", return_value=self.store)
        mock.start()
        self.addCleanup(mock.stop)
        buffer = BytesIO()
        Image.new("RGB", (384, 384), "blue").save(buffer, "JPEG")
        self.data = buffer.getvalue()
        self.meta = dict(
            expected_revision="0",
            mime="image/jpeg",
            byte_count=len(self.data),
            width=384,
            height=384,
            sha256=hashlib.sha256(self.data).hexdigest(),
            md5_base64=base64.b64encode(hashlib.md5(self.data).digest()).decode(),
        )

    def write(self, path, body=None, expected=200, key=None, method="post", **headers):
        res = getattr(self.api, method)(
            ROOT + path,
            body,
            format="json",
            HTTP_IDEMPOTENCY_KEY=key or str(uuid4()),
            **headers,
        )
        self.assertEqual(res.status_code, expected, res.content[:200])
        return res.json()["data"]

    def profile(self):
        return self.api.get(ROOT).json()["data"]

    def allocate(self, key=None):
        self.meta["expected_revision"] = self.profile()["revision"]
        info = self.write("uploads/", self.meta, 201, key)
        self.assertEqual(
            info["upload"]["headers"]["Content-MD5"], self.meta["md5_base64"]
        )
        self.assertEqual(info["upload"]["headers"]["Content-Length"], str(self.meta["byte_count"]))
        self.assertEqual(info["upload"]["headers"]["x-oss-object-acl"], "private")
        self.assertEqual(info["upload"]["headers"]["x-oss-forbid-overwrite"], "true")
        return AvatarAsset.objects.get(pk=info["upload_id"])

    def submit(self, asset):
        self.store.files[asset.source_key] = self.data
        path = f"uploads/{asset.pk}/complete/"
        self.write(path, {}, 202)
        self.write(path, {})

    def verify(self, asset):
        self.submit(asset)
        avatars.process(asset.pk)
        avatars.process(asset.pk)

    def publish(self):
        asset = self.allocate()
        self.verify(asset)
        self.assertIsNone(self.profile()["pending"])
        self.assertEqual(self.profile()["last_result"]["state"], "active")
        return asset

    def test_t035_stale_or_weak_mutation_cannot_delete_newer_avatar(self):
        self.publish()
        AvatarProfile.objects.filter(user=self.a).update(revision=17)
        old = self.api.get(ROOT)["ETag"]
        AvatarProfile.objects.filter(user=self.a).update(revision=18)
        current = AvatarProfile.objects.get(user=self.a).current_id
        for tag in (old, 'W/"18"', '*', '"17",W/"18"'):
            self.write("", expected=412, method="delete", HTTP_IF_MATCH=tag)
            row = AvatarProfile.objects.get(user=self.a)
            self.assertEqual((row.revision, row.current_id), (18, current))

    def test_replay_conflict_and_ownership(self):
        key = str(uuid4())
        asset = self.allocate(key)
        self.assertEqual(
            self.write("uploads/", self.meta, key=key)["upload_id"], str(asset.pk)
        )
        self.write("uploads/", dict(self.meta, width=256), 409, key)
        self.write("uploads/", self.meta, 409)
        self.login(self.b)
        self.assertEqual(self.api.get(ROOT + f"uploads/{asset.pk}/").status_code, 404)
        self.write(f"uploads/{asset.pk}/", expected=404, method="delete")
        self.write("uploads/", self.meta, 403)

    def test_publication_and_chat(self):
        asset = self.publish()
        self.assertEqual(set(self.store.files), {asset.source_key})
        snapshot = self.profile()["current"]
        self.assertIn("image/auto-orient,1/resize,l_128,limit_0", snapshot["small_url"])
        self.assertIn("image/auto-orient,1/resize,l_512,limit_0", snapshot["large_url"])
        author = self.call(self.msg, public(), status=201)["message"]["author"]
        self.assertEqual(author["avatar_revision"], "1")
        self.login(self.b)
        rows = self.call(
            self.r + "avatar-links/",
            dict(author_ids=[author["id"], str(uuid4())], variant="small"),
        )["items"]
        self.assertTrue(rows[0]["available"])
        self.assertFalse(rows[1]["available"])

    def test_active_preview_receipt_is_owner_only(self):
        asset = self.publish()
        current = self.profile()["current"]
        self.assertEqual(current["owner_preview"], {
            "upload_id": str(asset.pk), "sha256": self.meta["sha256"],
            "byte_count": len(self.data),
        })
        self.assertNotIn("owner_preview", avatars.public(self.a))
        self.assertNotIn(asset.sha256, str(avatars.public(self.a)))
        with override_settings(AVATAR_READ_ENABLED=False):
            self.assertNotIn("owner_preview", self.profile()["current"])
        self.login(self.b)
        self.assertIsNone(self.profile()["current"])
        avatars.remove(self.a.pk)
        self.login(self.a)
        self.assertIsNone(self.profile()["current"])

    def test_reject_preserves_previous(self):
        asset = self.publish()
        self.meta["width"] = self.meta["height"] = 1024
        new = self.allocate()
        self.verify(new)
        self.assertEqual(self.profile()["last_result"]["state"], "rejected")
        self.assertIn(asset.pk.hex, self.profile()["current"]["small_url"])
        self.assertEqual(self.profile()["avatar_revision"], "1")

    def test_late_callback_after_delete(self):
        self.publish()
        pending = self.allocate()
        self.submit(pending)
        self.write("", method="delete", expected=428)
        self.write("", method="delete", expected=412, HTTP_IF_MATCH='"0"')
        self.write("", method="delete", HTTP_IF_MATCH='"3"')
        avatars.process(pending.pk)
        self.assertIsNone(self.profile()["current"])
        self.assertIsNone(self.profile()["pending"])
        AvatarAsset.objects.update(expires_at=now() - timedelta(hours=1))
        avatars.maintenance()
        self.assertFalse(self.store.files)

    def test_superseded_and_cancel(self):
        first = self.allocate()
        self.submit(first)
        second = self.allocate()
        avatars.process(first.pk)
        self.assertEqual(self.profile()["pending"]["upload_id"], str(second.pk))
        self.write(f"uploads/{second.pk}/", method="delete")
        self.assertIsNone(self.profile()["pending"])

    def test_digest_and_dimensions(self):
        self.write("uploads/", dict(self.meta, width=99999), 422)
        self.write("uploads/", dict(self.meta, sha256="invalid"), 422)
        self.write("uploads/", dict(self.meta, md5_base64="invalid"), 422)
        self.meta["byte_count"] += 1
        asset = self.allocate()
        self.store.files[asset.source_key] = self.data
        self.write(f"uploads/{asset.pk}/complete/", {"uploaded": True}, 202)
        avatars.process(asset.pk)
        self.assertEqual(
            self.profile()["last_result"]["reason_code"], "FILE_VERIFICATION_FAILED"
        )

    def test_device_identity_cannot_upload(self):
        SocialIdentity.objects.create(
            user=self.a, provider="device", provider_uid=str(uuid4())
        )
        self.write("uploads/", self.meta, 403)

    def test_private_inventory(self):
        from file_manager.business_relations import (
            files_for_business,
            user_can_access_file,
        )
        from file_manager.models import ManagedFile

        asset = self.publish()
        files = ManagedFile.objects.filter(user=self.a)
        self.assertEqual(files.count(), 1)
        self.assertFalse(user_can_access_file(self.a, files.first()))
        self.assertFalse(
            files_for_business(self.a, "account_avatar_source", asset.pk).exists()
        )
        with override_settings(AVATAR_READ_ENABLED=False):
            self.assertFalse(avatars.public(self.a))
            self.assertNotIn("large_url", self.profile()["current"])

    def test_cleanup_does_not_delete_active(self):
        active = self.publish()
        AvatarAsset.objects.update(expires_at=now() - timedelta(hours=1))
        avatars.maintenance()
        self.assertIn(active.source_key, self.store.files)
        self.assertEqual(AvatarProfile.objects.get(user=self.a).current, active)

    def test_cleanup_retires_one_pinned_master_once(self):
        self.store.version = "v1"
        retired = self.publish()
        self.store.version = "v2"
        active = self.publish()
        AvatarAsset.objects.update(expires_at=now() - timedelta(hours=1))
        avatars.maintenance()
        avatars.maintenance()
        self.assertEqual(self.store.deleted, [(retired.source_key, {"versionId": "v1"})])
        self.assertEqual(set(self.store.files), {active.source_key})
        retired.refresh_from_db()
        active.refresh_from_db()
        self.assertTrue(retired.cleaned)
        self.assertFalse(active.cleaned)
        self.assertEqual(active.object_version, "v2")
        self.assertEqual(list(active.avatarevent_set.order_by("pk").values_list("state", flat=True)),
                         ["allocated", "verifying", "active"])

    def test_admin_preview_and_removal_permissions(self):
        from django.contrib.auth.models import Permission
        from django.test import Client
        from django.urls import reverse

        asset = self.allocate()
        self.verify(asset)
        reviewer = self.b
        reviewer.is_staff = True
        reviewer.save()
        reviewer.user_permissions.add(
            *Permission.objects.filter(
                content_type__app_label="accounts",
                codename__in=["view_avatarasset"],
            )
        )
        client = Client()
        client.force_login(reviewer)
        url = reverse("admin:accounts_avatarasset_changelist")
        self.assertContains(client.get(url), "头像预览")
        self.assertNotContains(client.get(url), "通过头像审核")
        self.assertEqual(
            client.get(
                reverse("admin:accounts_avatarasset_change", args=[asset.pk])
            ).status_code,
            200,
        )
        command = {"_selected_action": str(asset.pk)}
        client.post(url, dict(command, action="take_down", reason_code="SPAM"))
        self.assertIsNotNone(self.profile()["current"])
        reviewer.user_permissions.add(
            Permission.objects.get(
                content_type__app_label="accounts", codename="remove_avatar"
            )
        )
        client.post(url, dict(command, action="take_down", reason_code="SPAM"))
        self.assertIsNone(self.profile()["current"])

    def test_project_queue_and_commit(self):
        from hiking_server.celery import app
        from .tasks import verify_avatar

        self.assertIs(verify_avatar.app, app)
        asset = self.allocate()
        self.store.files[asset.source_key] = self.data
        with patch("accounts.avatar_views.verify_avatar.delay") as enqueue:
            with self.captureOnCommitCallbacks(execute=True):
                self.write(f"uploads/{asset.pk}/complete/", {}, 202)
                self.assertFalse(enqueue.called)
            enqueue.assert_called_once_with(str(asset.pk))

    def test_disabled_upload_still_allows_delete(self):
        self.publish()
        with override_settings(AVATAR_UPLOAD_ENABLED=False):
            self.write("uploads/", self.meta, 403)
            self.write("", method="delete", HTTP_IF_MATCH='"2"')
            self.assertIsNone(self.profile()["current"])

    def test_expiry_and_late_validation(self):
        asset = self.allocate()
        self.submit(asset)
        AvatarAsset.objects.filter(pk=asset.pk).update(
            expires_at=now() - timedelta(seconds=1)
        )
        avatars.process(asset.pk)
        self.assertIsNone(self.profile()["current"])
        self.assertEqual(self.profile()["last_result"]["state"], "expired")

    def test_upload_ack_avoids_head_and_publishes_only_verified_master(self):
        asset = self.allocate()
        path = f"uploads/{asset.pk}/complete/"
        key = str(uuid4())
        self.store.files[asset.source_key] = self.data
        self.assertEqual(self.write(path, {"uploaded": True}, 202, key)["state"], "verifying")
        self.assertEqual(self.write(path, {}, key=key)["state"], "verifying")
        self.assertEqual((self.store.heads, self.store.gets), (0, 0))
        self.assertIsNone(self.profile()["current"])
        avatars.process(asset.pk)
        avatars.process(asset.pk)
        self.assertEqual((self.store.heads, self.store.gets), (0, 1))
        self.assertEqual(self.profile()["avatar_revision"], "1")
        asset.refresh_from_db()
        with self.assertRaises(avatars.Problem):
            avatars.sign(asset, "source")

    def test_missing_recovery_can_renew_and_false_ack_never_publishes(self):
        asset = self.allocate()
        path = f"uploads/{asset.pk}/"
        self.write(path + "complete/", {"uploaded": 1}, 400)
        self.write(path + "complete/", {}, 409)
        self.assertIn("upload", self.write(path + "renew/", {}))
        self.write(path + "complete/", {"uploaded": True}, 202)
        avatars.process(asset.pk)
        self.assertIsNone(self.profile()["current"])
        self.assertEqual(self.profile()["last_result"]["reason_code"], "OBJECT_MISSING")

    def test_version_pinned_and_location_metadata_rejected(self):
        self.store.version = "pinned-v1"
        old = self.publish()
        self.assertIn("version=pinned-v1", self.profile()["current"]["small_url"])
        buf = BytesIO()
        exif = Image.Exif()
        exif[0x8825] = {1: "N"}
        Image.new("RGB", (384, 384), "blue").save(buf, "JPEG", exif=exif)
        self.data = buf.getvalue()
        self.meta.update(byte_count=len(self.data), sha256=hashlib.sha256(self.data).hexdigest(),
                         md5_base64=base64.b64encode(hashlib.md5(self.data).digest()).decode())
        self.verify(self.allocate())
        self.assertEqual(self.profile()["last_result"]["reason_code"], "INVALID_IMAGE")
        self.assertIn(old.pk.hex, self.profile()["current"]["small_url"])

    def test_replacement_publishes_without_approval(self):
        first = self.publish()
        second = self.publish()
        first.refresh_from_db()
        self.assertEqual(first.state, "retired")
        self.assertIn(second.pk.hex, self.profile()["current"]["small_url"])
        self.assertEqual(self.profile()["avatar_revision"], "2")
