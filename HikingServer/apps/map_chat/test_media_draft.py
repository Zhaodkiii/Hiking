"""HK-24 strict draft / explicit publish boundary. No provider traffic."""

from datetime import timedelta
import base64
from hashlib import md5, sha256
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import patch

from django.test import TestCase, override_settings
from django.utils.timezone import now
from PIL import Image

from hiking_routes.models import Destination

from .models import DmQuota, Event, Media, Message, Receipt, Room
from .tasks import maintain, process_media
from .test_chat import BASE, Base, public, uid, image_info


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
        self.md5 = base64.b64encode(md5(self.data).digest()).decode()
        self.oss.head_object.return_value = SimpleNamespace(
            etag="e", headers={}, content_type="image/jpeg", content_length=len(self.data)
        )
        self.oss.get_object.side_effect = lambda *a, **kw: image_info(len(self.data), 100, 200)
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
                "sha256": self.digest, "content_md5": self.md5,
            },
        )

    def recover_upload(self):
        return self.call(self.target + "renew/", {})

    def reject(self, reason, status=409):
        response = self.api.post(
            BASE + self.msg, self.packet, format="json", HTTP_IDEMPOTENCY_KEY=self.packet["client_message_id"]
        )
        self.assertEqual(response.status_code, status)
        self.assertEqual(response.json()["msg"], reason)

    def test_sender_preview_is_bound_to_verified_upload_and_reader(self):
        from django.utils.dateparse import parse_datetime

        self.render(self.mid)
        media = Media.objects.get(uuid=self.mid)
        self.oss.get_object.assert_called_once_with(media.source_key, process="image/info", params={})
        self.oss.sign_url.reset_mock()
        ack = self.call(self.msg, self.packet, status=201)
        attachment = ack["message"]["attachments"][0]
        lease = attachment["sender_preview"]
        self.assertEqual(set(lease), {"client_media_id", "sha256", "byte_count", "read_valid_until"})
        self.assertEqual(lease["client_media_id"], str(media.client_media_id))
        self.assertEqual(lease["sha256"], self.digest)
        self.assertEqual(lease["byte_count"], len(self.data))
        expiry = parse_datetime(lease["read_valid_until"])
        self.assertGreater(expiry, now())
        self.assertLessEqual(expiry, now() + timedelta(minutes=5))
        mine = self.call(self.msg)["items"][0]["attachments"][0]
        self.assertEqual(mine["sender_preview"], lease)
        self.assertEqual(mine["version"], media.generation)
        with override_settings(IM_SENDER_PREVIEW=False):
            self.assertNotIn("sender_preview", self.call(self.msg)["items"][0]["attachments"][0])
        self.login(self.b)
        peer = self.call(self.msg)["items"][0]["attachments"][0]
        self.assertNotIn("sender_preview", peer)
        self.assertNotIn(self.digest, str(peer))
        self.oss.sign_url.assert_not_called()

    def test_sender_preview_requires_native_fresh_owner_resource(self):
        from .messages import _sender_preview

        self.render(self.mid)
        self.call(self.msg, self.packet, status=201)
        media = Media.objects.get(uuid=self.mid)
        message = media.message
        self.assertFalse(_sender_preview(media, message, self.b))
        message.extension = {"forward_source": uid()}
        self.assertFalse(_sender_preview(media, message, self.a))
        message.extension = {}
        for field, value in (("state", "cancelled"), ("upload_md5", ""), ("expires_at", now()),
                             ("mime", "image/png"), ("source_key", "private/file")):
            with patch.object(media, field, value):
                self.assertFalse(_sender_preview(media, message, self.a))
        self.assertTrue(_sender_preview(media, message, self.a))
        with patch("map_chat.messages.now", return_value=message.published_at + timedelta(minutes=6)):
            renewed = _sender_preview(media, message, self.a)["sender_preview"]
            self.assertEqual(renewed["read_valid_until"], message.published_at + timedelta(minutes=9))
            with patch.object(message, "expires_at", message.published_at + timedelta(minutes=7)):
                limited = _sender_preview(media, message, self.a)["sender_preview"]
                self.assertEqual(limited["read_valid_until"], message.expires_at)
        self.call(self.msg + str(message.uuid) + "/", method="delete")
        message.refresh_from_db()
        self.assertFalse(_sender_preview(media, message, self.a))

    def test_confirmation_is_not_submission(self):
        self.assertLess(self.grant["upload"]["expires_at"], self.grant["expires_at"])
        self.reject("MEDIA_NOT_READY")
        self.assertFalse(Receipt.objects.filter(operation="send").exists())
        self.assertEqual(self.recover_upload()["state"], "uploaded")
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
        self.recover_upload()
        key = Media.objects.get().source_key
        for _ in range(2):
            self.assertEqual(self.call(self.target, method="delete")["state"], "cancelled")
        self.call(self.msg, self.packet, status=410)
        maintain()
        self.oss.delete_object.assert_called_once_with(key)
        self.assertEqual(Media.objects.get().phase, "purged")
        self.assertFalse(Message.objects.exists())

    def test_expired_even_before_beat_and_bad_length(self):
        self.oss.head_object.return_value.content_length += 1
        self.call(self.target + "renew/", {}, status=422)
        self.oss.head_object.return_value.content_length -= 1
        self.recover_upload()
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
                sha256=self.digest, content_md5=self.md5,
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
        self.call(f"media/{mid}/renew/", {})
        item = Media.objects.get(uuid=mid)
        process_media(item.pk, item.generation)

    def test_missing_upload_rejected_and_no_bypass(self):
        import oss2

        self.oss.head_object.side_effect = oss2.exceptions.NotFound(404, {}, b"", {})
        self.assertIn("upload", self.recover_upload())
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
            self.assertIn("hiking/im/master/", self.oss.sign_url.call_args.args[1])
        self.login(self.a)
        self.call(self.msg + result["message_id"] + "/", method="delete")
        self.assertEqual(Media.objects.filter(state="cancelled").count(), 2)

    def test_cache_permission_only_on_authorized_derivative_get(self):
        from .media import _links
        self.render(self.mid)
        self.call(self.msg, self.packet, status=201)
        self.oss.put_object.assert_not_called()
        self.oss.delete_object.assert_not_called()
        for variant in ("thumb", "display"):
            grant = _links(self.b, [self.mid], variant)[0]
            self.assertTrue(grant["available"])
            signed = self.oss.sign_url.call_args
            method, key, ttl = signed.args
            self.assertEqual(method, "GET")
            self.assertTrue(key.startswith("hiking/im/master/"))
            self.assertLessEqual(ttl, 60)
            self.assertIn("resize,l_", signed.kwargs["params"]["x-oss-process"])
            self.assertTrue(signed.kwargs["params"]["x-oss-process"].endswith("/format,jpg"))
            self.assertEqual(signed.kwargs["params"]["response-cache-control"],
                             f"private, max-age={ttl}, must-revalidate")
            self.assertLessEqual(grant["read_valid_until"], now() + timedelta(minutes=5))
        _links(self.b, [self.mid], "display", reveal=True)
        self.assertEqual(self.oss.sign_url.call_args.kwargs["params"]["response-cache-control"],
                         "private, no-store")

    def test_batch_grants_share_room_checks_and_bound_deadlines(self):
        from django.db import connection
        from django.test.utils import CaptureQueriesContext

        from .media import _links

        second = self.allocate()["media_id"]
        for mid in [self.mid, second]:
            self.render(mid)
        self.packet.update(kind="album", media_ids=[self.mid, second], presentation="stack")
        self.call(self.msg, self.packet, status=201)
        first = Media.objects.get(uuid=self.mid)
        deadline = now() + timedelta(seconds=37)
        Media.objects.filter(pk=first.pk).update(expires_at=deadline, generation=4)
        self.oss.get_object.reset_mock()
        self.oss.head_object.reset_mock()
        with CaptureQueriesContext(connection) as one:
            single = _links(self.a, [self.mid], "thumb")[0]
        self.oss.sign_url.reset_mock()
        missing = uid()
        with CaptureQueriesContext(connection) as many:
            links = _links(self.a, [second, missing, self.mid], "thumb")
        self.assertEqual(len(one), len(many))
        self.assertEqual([row["media_id"] for row in links], [second, missing, self.mid])
        self.assertEqual([row["available"] for row in links], [True, False, True])
        self.assertNotIn("url", links[1])
        self.assertEqual(links[2]["resource_rev"], 4)
        self.assertEqual(links[2]["read_valid_until"], deadline)
        self.assertEqual(single["read_valid_until"], deadline)
        self.assertLessEqual(links[2]["expires_at"], deadline)
        self.assertNotIn("etag", links[2])
        self.assertEqual(self.oss.sign_url.call_count, 2)
        self.oss.get_object.assert_not_called()
        self.oss.head_object.assert_not_called()
        Media.objects.filter(pk=first.pk).update(expires_at=now())
        self.assertFalse(self.call(self.target + "access/", {"variant": "thumb"})["available"])
        self.assertEqual(self.oss.sign_url.call_count, 2)

    def test_forwarded_thumbnail_uses_target_revision_and_shorter_lease(self):
        from .media import link

        self.render(self.mid)
        self.call(self.msg, self.packet, status=201)
        source = Media.objects.get(uuid=self.mid)
        message = Message.objects.get(pk=source.message_id)
        message.pk = None
        message.uuid = uid()
        message.client_message_id = uid()
        message.extension = {"forward_source": str(source.message.uuid)}
        message.publish_seq += 1
        message.expires_at = now() + timedelta(seconds=43)
        message.save(force_insert=True)
        proxy = Media.objects.create(
            room=self.room, owner=self.a, client_media_id=uid(), message=message,
            ordinal=source.ordinal, state="ready", phase="reference", generation=7,
            byte_count=source.byte_count, expires_at=message.expires_at,
        )
        result = link(self.a, proxy.uuid, "thumb")
        self.assertTrue(result["available"])
        self.assertEqual(result["resource_rev"], 7)
        self.assertEqual(result["read_valid_until"], message.expires_at)
        self.assertLessEqual(result["expires_at"], message.expires_at)
        self.assertEqual(self.oss.sign_url.call_args.args[1], source.source_key)
        Media.objects.filter(pk=source.pk).update(state="cancelled")
        self.assertFalse(link(self.a, proxy.uuid, "thumb")["available"])

    def test_worker_rejects_unprocessed_or_malformed_info(self):
        self.recover_upload()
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
        self.recover_upload()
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

    def test_expired_upload_and_retry_purge(self):
        self.recover_upload()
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
            sha256=self.digest, content_md5=self.md5,
        )
        high = self.call(self.r + "media/", blocked)["media_id"]
        self.call(self.r + "media/", dict(blocked, client_media_id=uid()), status=429)
        self.render(self.mid)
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
        self.oss.put_object.assert_not_called()
        self.assertEqual(self.oss.get_object.call_count, 9)
        event = self.call(self.r + "events/?after=0&visibility_revision=1")["events"][-1]
        frame = dict(
            type="room.event", id=uid(), room_id=str(self.room.uuid), visibility_revision=1, event=event
        )
        validators["room.event"].validate(json.loads(json.dumps(frame)))
        self.assertEqual(event["message"]["attachments"], files)

    def test_stale_media_generation_and_quality_conflict(self):
        self.call(self.msg, dict(self.packet, upload_generations=[2]), status=409)
        existing = Media.objects.get()
        data = dict(
            client_media_id=str(existing.client_media_id),
            mime="image/jpeg",
            source="album",
            width=100,
            height=200,
            quality="high",
            bytes=len(self.data),
            sha256=self.digest, content_md5=self.md5,
        )
        self.call(self.r + "media/", data, status=409)
        self.assertEqual(Media.objects.get().state, "allocated")

    def test_direct_batch_async_publish_once_and_no_raw_read(self):
        from .media import finish_intent
        parts = [dict(client_media_id=uid(), mime="image/jpeg", source="album",
                      width=100, height=200, quality="high", bytes=len(self.data), sha256=self.digest, content_md5=self.md5)
                 for _ in range(2)]
        grants = self.call(self.r + "media-batch/", {"items": parts})["items"]
        ids = [x["media_id"] for x in grants]
        self.assertEqual(len(set(ids)), 2)
        self.packet.update(kind="album", presentation="stack", media_ids=ids, upload_generations=[1,1])
        receipt = self.call(self.msg, self.packet, status=202)
        self.assertEqual(receipt["state"], "pending")
        self.assertEqual(self.call(self.msg, self.packet)["message_id"], receipt["message_id"])
        self.assertFalse(self.call(self.msg)["items"])
        self.assertFalse(self.call(f"media/{ids[0]}/access/", {"variant": "high"})["available"])
        self.oss.head_object.assert_not_called()
        rows = [Media.objects.get(uuid=i) for i in ids]
        process_media(rows[1].pk, 1)
        self.assertFalse(self.call(self.msg)["items"])
        process_media(rows[0].pk, 1)
        process_media(rows[0].pk, 1)
        finish_intent(rows[0].message_id)
        self.assertEqual(self.oss.get_object.call_count, 2)
        self.oss.put_object.assert_not_called()
        self.assertEqual(Event.objects.filter(kind="message.published").count(), 1)
        ready = self.call(self.msg, self.packet)
        self.assertEqual(ready["state"], "published")
        self.assertEqual([p["media_id"] for p in ready["message"]["attachments"]], ids)
        self.assertTrue(self.call(f"media/{ids[0]}/access/", {"variant": "high"})["available"])
        self.assertIn("quality,Q_95", self.oss.sign_url.call_args.kwargs["params"]["x-oss-process"])

    def test_pending_cancel_fences_late_worker(self):
        self.packet.update(upload_generations=[1])
        result = self.call(self.msg, self.packet, status=202)
        self.call(self.msg + result["message_id"] + "/", method="delete")
        process_media(Media.objects.get(uuid=self.mid).pk, 1)
        self.oss.get_object.assert_not_called()
        self.assertFalse(Event.objects.filter(kind="message.published").exists())

    def test_direct_rejects_mismatched_size_and_wrong_generation(self):
        self.packet.update(upload_generations=[2])
        self.reject("STALE_GENERATION")
        self.packet.update(upload_generations=[1])
        self.call(self.msg, self.packet, status=202)
        self.oss.get_object.side_effect = None
        bad = image_info(len(self.data) + 1, 100, 200)
        self.oss.get_object.return_value = bad
        process_media(Media.objects.get(uuid=self.mid).pk, 1)
        self.assertEqual(self.call(self.msg, self.packet)["state"], "rejected")
        self.assertFalse(self.call(self.msg)["items"])
        self.oss.put_object.assert_not_called()
