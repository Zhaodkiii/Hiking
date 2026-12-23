"""HK-24 strict draft / explicit publish boundary. No provider traffic."""

from datetime import timedelta
from hashlib import sha256
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import patch

from django.test import TestCase, override_settings
from django.utils.timezone import now
from PIL import Image

from hiking_routes.models import Destination

from .models import DmQuota, Event, Media, Message, Receipt, Room
from .tasks import maintain, process_media
from .test_chat import BASE, Base, public, uid


@override_settings(IM_REQUIRE_MEDIA_V2=False)
class MediaDraftTests(Base, TestCase):
    def setUp(self):
        super().setUp()
        bucket = patch("map_chat.media.bucket")
        self.oss = bucket.start().return_value
        self.addCleanup(bucket.stop)
        self.oss.sign_url.return_value = "https://test.invalid/grant"
        buf = BytesIO()
        Image.new("RGB", (100, 200)).save(buf, "JPEG")
        self.data = buf.getvalue()
        self.digest = sha256(self.data).hexdigest()
        self.oss.head_object.return_value = SimpleNamespace(
            etag="e", headers={}, content_type="image/jpeg", content_length=len(self.data)
        )
        self.oss.get_object.side_effect = lambda *a, **kw: BytesIO(self.data)
        self.grant = self.allocate()
        self.mid = self.grant["media_id"]
        self.target = f"media/{self.mid}/"
        self.packet = public()
        del self.packet["body"]
        self.packet.update(kind="image", media_ids=[self.mid])

    def allocate(self, prefix=None):
        return self.call(
            (prefix or self.r) + "media/",
            {
                "client_media_id": uid(),
                "mime": "image/jpeg",
                "source": "album",
                "quality": "standard",
                "width": 100,
                "height": 200,
                "bytes": len(self.data),
                "sha256": self.digest,
            },
        )

    def complete(self):
        return self.call(self.target + "complete/", {"generation": 1, "checksum": self.digest}, status=202)

    def reject(self, reason, status=409):
        response = self.api.post(
            BASE + self.msg, self.packet, format="json", HTTP_IDEMPOTENCY_KEY=self.packet["client_message_id"]
        )
        self.assertEqual(response.status_code, status)
        self.assertEqual(response.json()["msg"], reason)

    def test_confirmation_is_not_submission(self):
        self.assertLess(self.grant["upload"]["expires_at"], self.grant["expires_at"])
        self.reject("MEDIA_NOT_READY")
        self.assertFalse(Receipt.objects.filter(operation="send").exists())
        self.assertEqual(self.complete()["state"], "uploaded")
        self.assertEqual(self.call(self.target + "renew/", {})["state"], "uploaded")
        self.assertFalse(self.call(self.target + "access/", {"variant": "thumb"})["available"])
        media = Media.objects.get()
        process_media(media.pk, media.generation)
        self.assertFalse(Message.objects.exists())
        self.assertFalse(Event.objects.exists())
        self.login(self.b)
        self.call(self.target, status=404)
        self.reject("MEDIA_UNAVAILABLE")
        self.assertFalse(self.call(self.target + "access/", {"variant": "display"})["available"])
        self.login(self.a)
        destination = Destination.objects.create(name="另一处", region_code="CN", status="published")
        other = Room.objects.get(destination=destination)
        self.call(f"rooms/{other.uuid}/messages/", self.packet, status=409)
        receipt = self.call(self.msg, self.packet, status=201)
        self.call(self.target, method="delete", status=409)
        self.login(self.b)
        self.assertTrue(self.call(self.target + "access/", {"variant": "display"})["available"])
        process_media(media.pk, media.generation)
        self.assertEqual(len(self.call(self.msg)["items"]), 1)
        self.login(self.a)
        with override_settings(IM_IMAGES=False):
            self.assertEqual(self.call(self.msg, self.packet)["message_id"], receipt["message_id"])
        self.packet["client_message_id"] = uid()
        self.reject("MEDIA_BOUND")
        self.assertEqual(Message.objects.count(), 1)
        self.assertEqual(Event.objects.filter(kind="message.published").count(), 1)

    def test_delete_before_bind_and_cleanup(self):
        self.complete()
        key = Media.objects.get().source_key
        for _ in range(2):
            self.assertEqual(self.call(self.target, method="delete")["state"], "cancelled")
        self.call(self.msg, self.packet, status=410)
        maintain()
        self.oss.delete_object.assert_called_once_with(key)
        self.assertEqual(Media.objects.get().phase, "purged")
        self.assertFalse(Message.objects.exists())

    def test_expired_even_before_beat_and_bad_checksum(self):
        self.call(self.target + "complete/", {"generation": 1, "checksum": "0" * 64}, status=422)
        self.oss.head_object.return_value.content_length += 1
        self.call(self.target + "complete/", {"generation": 1, "checksum": self.digest}, status=422)
        self.oss.head_object.return_value.content_length -= 1
        self.complete()
        Media.objects.update(expires_at=now() - timedelta(seconds=5))
        self.assertEqual(self.call(self.target)["state"], "expired")
        self.call(self.target + "renew/", {}, status=410)
        self.reject("MEDIA_EXPIRED", 410)

    def test_friend_photo_is_visible_only_after_worker(self):
        author = self.call(self.msg, public(), status=201)["message"]["author"]["id"]
        self.login(self.b)
        token = self.call(self.r + f"authors/{author}/card/")["contact_token"]
        room = self.call("direct/", dict(contact_token=token))["room_id"]
        for actor, peer in ((self.b, self.a), (self.a, self.b)):
            self.login(actor)
            route = f"/api/v1/hiking/profiles/{peer.hikingprofile.public_id}/follow/"
            self.assertEqual(self.api.put(route).status_code, 200)
        path = f"rooms/{room}/"
        grant = self.call(
            path + "media/",
            dict(
                client_media_id=uid(),
                mime="image/jpeg",
                source="camera",
                bytes=len(self.data),
                sha256=self.digest,
                quality="standard",
                width=100,
                height=200,
            ),
        )
        packet = dict(kind="image", client_message_id=uid(), media_ids=[grant["media_id"]])
        self.call(path + "messages/", packet, status=409)
        self.render(grant["media_id"])
        ack = self.call(path + "messages/", packet, status=201)
        self.assertEqual(ack["state"], "published")
        self.login(self.b)
        self.assertEqual(
            self.call(path + "messages/")["items"][0]["attachments"][0]["media_id"], grant["media_id"]
        )
        self.assertTrue(self.call(f"media/{grant['media_id']}/access/", {"variant": "thumb"})["available"])
        self.login(self.c)
        self.assertFalse(self.call(f"media/{grant['media_id']}/access/", {"variant": "thumb"})["available"])

    def render(self, mid):
        self.call(f"media/{mid}/complete/", dict(checksum=self.digest, generation=1), status=202)
        item = Media.objects.get(uuid=mid)
        process_media(item.pk, item.generation)

    def test_missing_upload_rejected_and_no_bypass(self):
        import oss2

        self.oss.head_object.side_effect = oss2.exceptions.NotFound(404, {}, b"", {})
        self.call(self.target + "complete/", dict(checksum=self.digest, generation=1), status=409)
        self.reject("MEDIA_NOT_READY")
        self.assertFalse(Message.objects.exists())
        self.assertFalse(Event.objects.exists())

    def test_album_order_atomic_binding_and_replay(self):
        second = self.allocate()["media_id"]
        self.render(second)
        self.packet.update(kind="album", media_ids=[second, self.mid], presentation="stack")
        self.reject("MEDIA_NOT_READY")
        self.assertFalse(Media.objects.filter(message__isnull=False).exists())
        self.render(self.mid)
        result = self.call(self.msg, self.packet, status=201)
        self.assertEqual([v["media_id"] for v in result["message"]["attachments"]], [second, self.mid])
        self.assertEqual(self.call(self.msg, self.packet)["message_id"], result["message_id"])
        self.assertEqual(Event.objects.filter(kind="message.published").count(), 1)
        self.login(self.b)
        self.assertEqual(len(self.call(self.msg)["items"][0]["attachments"]), 2)
        for variant in ("thumb", "display"):
            self.assertTrue(self.call(self.target + "access/", dict(variant=variant))["available"])
            self.assertIn("hiking/im/rendered/", self.oss.sign_url.call_args.args[1])
        self.login(self.a)
        self.call(self.msg + result["message_id"] + "/", method="delete")
        self.assertEqual(Media.objects.filter(state="cancelled").count(), 2)

    def test_worker_hash_guard_even_if_oss_metadata_passes(self):
        self.complete()
        self.call(self.msg, self.packet, status=409)
        item = Media.objects.get()
        self.oss.get_object.side_effect = lambda *a, **kw: BytesIO(b"x" * len(self.data))
        process_media(item.pk, item.generation)
        item.refresh_from_db()
        self.assertEqual(item.state, "rejected")
        self.assertEqual(item.failure_code, "FILE_VERIFICATION_FAILED")
        self.oss.put_object.assert_not_called()
        self.login(self.b)
        self.assertFalse(self.call(self.msg)["items"])
        self.assertFalse(self.call(self.target + "access/", {"variant": "display"})["available"])

    def test_published_image_links_follow_block_and_disable(self):
        self.complete()
        self.call(self.msg, self.packet, status=409)
        item = Media.objects.get()
        process_media(item.pk, item.generation)
        self.call(self.msg, self.packet, status=201)
        self.login(self.b)
        author = self.call(self.msg)["items"][0]["author"]["id"]
        with override_settings(IM_IMAGES=False):
            self.assertTrue(self.call(self.target + "access/", {"variant": "display"})["available"])
        self.call("me/blocks/", {"room_id": str(self.room.uuid), "public_author_id": author})
        self.assertFalse(self.call(self.target + "access/", {"variant": "thumb"})["available"])
        self.assertFalse(self.call(self.target + "access/", {"variant": "display"})["available"])

    def test_no_stranger_quota_spent_by_unconfirmed_message(self):
        author = self.call(self.msg, public(), status=201)["message"]["author"]["id"]
        self.login(self.b)
        token = self.call(self.r + f"authors/{author}/card/")["contact_token"]
        direct = self.call("direct/", {"contact_token": token})
        prefix = "rooms/" + direct["room_id"] + "/"
        media = self.allocate(prefix)
        self.call(
            prefix + "messages/",
            {"kind": "image", "media_ids": [media["media_id"]], "client_message_id": uid()},
            status=409,
        )
        quota = DmQuota.objects.get(sender=self.b)
        self.assertEqual((quota.used, quota.reserved), (0, 0))

    def test_expired_legacy_render_and_retry_purge(self):
        self.complete()
        self.call(self.msg, self.packet, status=409)
        Media.objects.update(expires_at=now() - timedelta(seconds=1))
        self.oss.delete_object.side_effect = OSError("unavailable")
        maintain()
        self.assertFalse(Message.objects.exists())
        self.assertNotEqual(Media.objects.get().phase, "purged")
        self.oss.delete_object.side_effect = None
        maintain()
        self.assertEqual(Media.objects.get().phase, "purged")
        self.assertFalse(Event.objects.filter(kind="message.published").exists())

    def test_legacy_gate_and_bound_work_drain(self):
        self.complete()
        with override_settings(IM_REQUIRE_MEDIA_V2=True):
            self.reject("IMAGE_UPDATE_REQUIRED", 403)
            self.call(self.msg, public(), status=201)
            self.api.credentials(HTTP_X_IM_MEDIA_PROTOCOL="2")
            self.call(self.msg, self.packet, status=409)
            self.api.credentials()
            item = Media.objects.get()
            process_media(item.pk, item.generation)
            self.assertEqual(self.call(self.target)["state"], "ready")

    def test_nine_images_processed_before_binding_ordinal_and_ws_contract(self):
        import json
        from .socket import validators

        ids = [self.mid] + [self.allocate()["media_id"] for _ in range(7)]
        blocked = dict(
            client_media_id=uid(),
            mime="image/jpeg",
            source="album",
            width=100,
            height=200,
            quality="high",
            bytes=len(self.data),
            sha256=self.digest,
        )
        self.call(self.r + "media/", blocked, status=429)
        self.render(self.mid)
        high = self.call(self.r + "media/", blocked)["media_id"]
        ids.append(high)
        for mid in ids[1:]:
            self.render(mid)
        self.assertEqual(Media.objects.filter(state="ready", message=None).count(), 9)
        self.assertFalse(self.call(f"media/{high}/access/", dict(variant="high"))["available"])
        self.packet.update(kind="album", presentation="rows", media_ids=ids[::-1])
        receipt = self.call(self.msg, self.packet, status=201)
        files = receipt["message"]["attachments"]
        self.assertEqual([f["media_id"] for f in files], ids[::-1])
        self.assertEqual([f["ordinal"] for f in files], list(range(9)))
        self.assertIn("high", files[0]["available_variants"])
        self.assertTrue(self.call(f"media/{high}/access/", dict(variant="high"))["available"])
        self.assertFalse(self.call(self.target + "access/", dict(variant="high"))["available"])
        self.assertEqual(self.oss.put_object.call_count, 19)
        for call in self.oss.put_object.call_args_list:
            self.assertIn("hiking/im/rendered/", call.args[0])
            self.assertEqual(call.kwargs["headers"]["x-oss-object-acl"], "private")
            with Image.open(BytesIO(call.args[1])) as decoded:
                self.assertEqual(decoded.getexif(), {})
        event = self.call(self.r + "events/?after=0&visibility_revision=1")["events"][-1]
        frame = dict(
            type="room.event", id=uid(), room_id=str(self.room.uuid), visibility_revision=1, event=event
        )
        validators["room.event"].validate(json.loads(json.dumps(frame)))
        self.assertEqual(event["message"]["attachments"], files)

    def test_stale_media_generation_and_quality_conflict(self):
        self.call(self.target + "complete/", dict(generation=2, checksum=self.digest), status=409)
        existing = Media.objects.get()
        data = dict(
            client_media_id=str(existing.client_media_id),
            mime="image/jpeg",
            source="album",
            width=100,
            height=200,
            quality="high",
            bytes=len(self.data),
            sha256=self.digest,
        )
        self.call(self.r + "media/", data, status=409)
        self.assertEqual(Media.objects.get().state, "allocated")
