import base64
import hashlib
from datetime import timedelta
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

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

    def sign_url(self, method, key, ttl, **kwargs):
        return "https://fake.invalid/" + key + "?signed"

    def head_object(self, key):
        return SimpleNamespace(
            content_length=len(self.files[key]), content_type="image/jpeg", etag="abc"
        )

    def get_object(self, key, headers):
        return BytesIO(self.files[key])

    def put_object(self, key, data, headers):
        self.files[key] = data

    def delete_object(self, key):
        self.files.pop(key, None)


@override_settings(
    AVATAR_UPLOAD_ENABLED=True, AVATAR_REVIEWER="manual", IM_AVATAR_RESOLVER=""
)
class AvatarTests(Base, TestCase):
    def setUp(self):
        super().setUp()
        self.a.set_password("test")
        self.a.save()
        self.store = MemoryOSS()
        mock = patch("accounts.avatars.bucket", return_value=self.store)
        mock.start()
        self.addCleanup(mock.stop)
        buffer = BytesIO()
        Image.new("RGB", (384, 384), "blue").save(
            buffer, "JPEG", exif=b"Exif\x00\x00hidden"
        )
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
        return AvatarAsset.objects.get(pk=info["upload_id"])

    def verify(self, asset):
        self.store.files[asset.key("source")] = self.data
        path = f"uploads/{asset.pk}/complete/"
        self.write(path, {}, 202)
        self.write(path, {})
        avatars.process(asset.pk)
        avatars.process(asset.pk)

    def publish(self):
        asset = self.allocate()
        self.verify(asset)
        self.assertEqual(self.profile()["pending"]["state"], "reviewing")
        avatars.finish(asset, "reviewing", "active", self.b)
        return asset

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
        for size in (128, 512):
            with Image.open(BytesIO(self.store.files[asset.key(f"s{size}")])) as image:
                self.assertEqual(image.size, (size, size))
                self.assertNotIn("exif", image.info)
        author = self.call(self.msg, public(), status=201)["message"]["author"]
        self.assertEqual(author["avatar_revision"], "1")
        self.login(self.b)
        rows = self.call(
            self.r + "avatar-links/",
            dict(author_ids=[author["id"], str(uuid4())], variant="small"),
        )["items"]
        self.assertTrue(rows[0]["available"])
        self.assertFalse(rows[1]["available"])

    def test_reject_preserves_previous(self):
        asset = self.publish()
        new = self.allocate()
        self.verify(new)
        avatars.finish(new, "reviewing", "rejected", self.b, "REVIEW_REJECTED")
        self.assertIn(asset.pk.hex, self.profile()["current"]["small_url"])
        self.assertEqual(self.profile()["avatar_revision"], "1")

    def test_late_callback_after_delete(self):
        self.publish()
        pending = self.allocate()
        self.verify(pending)
        self.write("", method="delete", expected=428)
        self.write("", method="delete", expected=412, HTTP_IF_MATCH='"0"')
        self.write("", method="delete", HTTP_IF_MATCH='"3"')
        avatars.finish(pending, "reviewing", "active")
        self.assertIsNone(self.profile()["current"])
        self.assertIsNone(self.profile()["pending"])
        AvatarAsset.objects.update(expires_at=now() - timedelta(hours=1))
        avatars.maintenance()
        self.assertFalse(self.store.files)

    def test_superseded_and_cancel(self):
        first = self.allocate()
        self.verify(first)
        second = self.allocate()
        avatars.finish(first, "reviewing", "active")
        self.assertEqual(self.profile()["pending"]["upload_id"], str(second.pk))
        self.write(f"uploads/{second.pk}/", method="delete")
        self.assertIsNone(self.profile()["pending"])

    def test_digest_and_dimensions(self):
        self.write("uploads/", dict(self.meta, width=99999), 422)
        self.meta["sha256"] = "0" * 64
        self.verify(self.allocate())
        self.assertEqual(
            self.profile()["last_result"]["reason_code"], "DIGEST_MISMATCH"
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
        self.assertEqual(files.count(), 3)
        self.assertFalse(user_can_access_file(self.a, files.first()))
        self.assertFalse(
            files_for_business(self.a, "account_avatar_small", asset.pk).exists()
        )
        with override_settings(AVATAR_READ_ENABLED=False):
            self.assertFalse(avatars.public(self.a))
            self.assertNotIn("large_url", self.profile()["current"])

    def test_cleanup_does_not_delete_active(self):
        active = self.publish()
        AvatarAsset.objects.update(expires_at=now() - timedelta(hours=1))
        avatars.maintenance()
        self.assertNotIn(active.key("source"), self.store.files)
        self.assertIn(active.key("s128"), self.store.files)
        self.assertEqual(AvatarProfile.objects.get(user=self.a).current, active)

    def test_admin_preview_and_review_permissions(self):
        from django.contrib.auth.models import Permission
        from django.test import Client
        from django.urls import reverse
        from .models import AvatarEvent

        asset = self.allocate()
        self.verify(asset)
        reviewer = self.b
        reviewer.is_staff = True
        reviewer.save()
        reviewer.user_permissions.add(
            *Permission.objects.filter(
                content_type__app_label="accounts",
                codename__in=["review_avatar", "view_avatarasset"],
            )
        )
        client = Client()
        client.force_login(reviewer)
        url = reverse("admin:accounts_avatarasset_changelist")
        self.assertContains(client.get(url), "审核预览")
        self.assertEqual(
            client.get(
                reverse("admin:accounts_avatarasset_change", args=[asset.pk])
            ).status_code,
            200,
        )
        command = {
            "action": "approve",
            "_selected_action": str(asset.pk),
            "reason_code": "APPROVED",
        }
        self.assertEqual(client.post(url, command).status_code, 302)
        self.assertTrue(
            AvatarEvent.objects.filter(
                asset=asset, actor=reviewer, state="active"
            ).exists()
        )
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
        self.store.files[asset.key("source")] = self.data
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

    def test_expiry_and_late_review(self):
        asset = self.allocate()
        self.verify(asset)
        AvatarAsset.objects.filter(pk=asset.pk).update(
            expires_at=now() - timedelta(seconds=1)
        )
        avatars.finish(asset, "reviewing", "active")
        self.assertIsNone(self.profile()["current"])
        self.assertEqual(self.profile()["last_result"]["state"], "expired")
