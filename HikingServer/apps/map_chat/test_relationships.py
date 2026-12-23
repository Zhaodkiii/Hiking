"""Regression matrix for direct contact authorization and persistent publication facts."""

from unittest.mock import patch
from uuid import uuid4

from django.test import TestCase

from hiking_routes.models import HikingFollow, HikingProfile

from .core import Failure, author_for
from .media import link
from .messages import publish, remove
from .models import DmQuota, DmReservation, Inbox, Media, Message, Pair, Room
from .relationships import lock_pair, reserve
from .test_chat import Base, public, text


class RelationshipTests(Base, TestCase):
    def setUp(self):
        super().setUp()
        self.profiles = {
            u: HikingProfile.objects.get(user=u) for u in (self.a, self.b, self.c)
        }

    def follow(self, user, target, enable=True):
        self.login(user)
        endpoint = f"/api/v1/hiking/profiles/{self.profiles[target].public_id}/follow/"
        response = (self.api.put if enable else self.api.delete)(endpoint)
        self.assertEqual(response.status_code, 200, response.content)
        return response.json()["data"]

    def start(self):
        pair = lock_pair(self.a, self.b)
        self.dm = Room.objects.create(
            type="direct",
            pair=pair,
            state="open",
            timezone="Asia/Shanghai",
            image_enabled=True,
        )
        self.detail = f"rooms/{self.dm.uuid}/"
        self.send = self.detail + "messages/"

    def pending(self, user, outing=False, kind="text"):
        return Message.objects.create(
            room=self.dm,
            author=author_for(self.dm, user),
            client_message_id=uuid4(),
            kind=kind,
            entry_kind="general",
            body="test",
            state="pending",
            extension={"outing": True} if outing else None,
        )

    def mode(self, user):
        self.login(user)
        return self.call(self.detail)["peer"]["chat_mode"]

    def test_follow_project_without_room_and_resolve_only_own_contact(self):
        first = self.follow(self.a, self.b)
        self.assertFalse(first["is_mutual"])
        self.assertIsNone(first["contact_id"])
        self.assertFalse(self.call("friends/")["items"])
        reverse = self.follow(self.b, self.a)
        self.assertTrue(reverse["is_mutual"])
        row = self.call("friends/")["items"][0]
        self.assertEqual(row["contact_id"], reverse["contact_id"])
        self.assertEqual(row["public_id"], str(self.profiles[self.a].public_id))
        self.assertFalse(Room.objects.filter(type="direct").exists())
        self.assertFalse(Inbox.objects.filter(room__type="direct").exists())
        source = "contacts/" + row["contact_id"] + "/profile/"
        self.assertEqual(self.call(source)["profile_state"], "public")
        self.login(self.c)
        self.call(source, status=403)
        self.login(self.a)
        first = self.call("direct/", {"contact_id": row["contact_id"]})
        self.login(self.b)
        second = self.call("direct/", {"contact_id": row["contact_id"]})
        self.assertEqual(first["room_id"], second["room_id"])
        self.assertEqual(first["peer"]["chat_mode"], "mutual")
        self.assertFalse(Inbox.objects.filter(room__type="direct").exists())
        self.assertTrue(self.follow(self.b, self.a, False)["follows_me"])
        self.assertFalse(self.call("friends/")["items"])

    def test_replied_text_burst_keeps_a_bounded_rate(self):
        self.start()
        self.login(self.b)
        self.call(self.send, text(), status=201)
        self.login(self.a)
        for _ in range(12):
            self.call(self.send, text("好"), status=201)
        self.call(self.send, text("好"), status=429)

    def test_mutual_only_one_direction_preserves_saturation_and_manual_mute(self):
        self.start()
        self.follow(self.a, self.b)
        self.follow(self.b, self.a)
        self.login(self.a)
        for _ in range(4):
            self.call(self.send, text(), status=201)
        self.login(self.b)
        self.call(self.detail + "me/", {"muted": False, "pinned": True}, "patch")
        self.follow(self.b, self.a, False)
        self.assertEqual(self.mode(self.a), "waiting")
        row = Inbox.objects.get(room=self.dm, user=self.b)
        self.assertEqual(row.folder, "requests")
        self.assertFalse(row.muted)
        self.assertTrue(row.pinned)
        self.assertEqual(self.mode(self.b), "reply_available")
        self.call(self.send, text(), status=201)
        self.assertEqual(self.mode(self.a), "replied")

    def test_mutual_conversation_survives_unfollow_and_disappears_on_deny(self):
        self.start()
        self.follow(self.a, self.b)
        both = self.follow(self.b, self.a)
        self.call(self.send, text(), status=201)
        self.login(self.a)
        self.call(self.send, text(), status=201)
        self.assertTrue(self.call(self.detail)["peer"]["has_dialogue"])
        contact = both["contact_id"]
        denied = self.call("me/denies/", {"contact_id": contact})
        self.assertFalse(self.call("friends/")["items"])
        self.assertEqual(HikingFollow.objects.count(), 2)
        self.call(self.detail, status=403)
        self.login(self.b)
        self.call("contacts/" + contact + "/profile/", status=403)
        self.assertFalse(self.call("friends/")["items"])
        self.login(self.a)
        self.call("me/denies/" + denied["id"] + "/", method="delete")
        self.assertEqual(self.mode(self.a), "mutual")
        self.follow(self.b, self.a, False)
        self.assertEqual(self.mode(self.b), "replied")

    def test_invite_does_not_unlock_or_prevent_saturated_reply(self):
        self.start()
        publish(self.pending(self.a))
        for _ in range(3):
            publish(self.pending(self.b, outing=True))
        with self.assertRaises(Failure):
            publish(self.pending(self.b, outing=True))
        publish(self.pending(self.a))
        self.assertFalse(Pair.objects.get().dialogue_opened_at)
        self.assertEqual(self.mode(self.b), "reply_available")
        publish(self.pending(self.b))
        self.assertEqual(self.mode(self.a), "replied")
        self.assertEqual(DmQuota.objects.get(sender=self.b).used, 3)

    def test_first_invitation_allows_normal_answer(self):
        self.start()
        publish(self.pending(self.a, outing=True))
        self.assertEqual(self.mode(self.b), "reply_available")
        publish(self.pending(self.b, kind="image_text"))
        self.assertEqual(self.mode(self.a), "replied")

    def test_privacy_cuts_off_existing_one_way_attempt_but_not_reply(self):
        self.start()
        self.call(self.send, text(), status=201)
        for user in (self.a, self.b):
            self.login(user)
            settings = self.call("me/contact-settings/")
            self.call(
                "me/contact-settings/",
                {"allow_stranger_dm": False, "expected_revision": settings["revision"]},
                "patch",
            )
        self.assertEqual(self.mode(self.a), "unavailable")
        self.call(self.send, text(), status=403)
        self.assertEqual(self.mode(self.b), "reply_available")
        self.call(self.send, text(), status=201)
        self.assertEqual(self.mode(self.a), "replied")

    def test_reservations_release_on_cancel_and_recheck_after_mutual(self):
        self.start()
        held = self.pending(self.a, kind="image")
        reserve(held)
        reserve(held)
        self.assertEqual(DmQuota.objects.get(sender=self.a).reserved, 1)
        remove(held, "rejected")
        self.assertEqual(DmQuota.objects.get(sender=self.a).reserved, 0)
        second = self.pending(self.a, kind="image")
        reserve(second)
        self.follow(self.a, self.b)
        self.follow(self.b, self.a)
        self.assertFalse(DmReservation.objects.filter(state="held").exists())
        self.follow(self.b, self.a, False)
        publish(second)
        q = DmQuota.objects.get(sender=self.a)
        self.assertEqual((q.reserved, q.used), (0, 1))

    @patch("map_chat.media.bucket")
    def test_fold_links_and_release_after_reply(self, bucket):
        bucket.return_value.sign_url.return_value = "https://example.com/thumb.jpg"
        self.start()
        image = self.pending(self.a, kind="image")
        publish(image)
        media = Media.objects.create(
            room=self.dm,
            owner=self.a,
            message=image,
            client_media_id=uuid4(),
            state="ready",
            byte_count=1,
            source_key="hiking/im/master/private.jpg", ordinal=0, width=100, height=200,source="camera",
            expires_at=image.expires_at,
        )
        self.assertFalse(link(self.b, media.uuid, "thumb")["available"])
        bucket.assert_not_called()
        self.login(self.b)
        path=self.send+str(image.uuid)+"/context/?before=0&after=0"
        self.assertEqual(self.call(path)["items"][0]["attachments"],[dict(ordinal=0,visibility="folded")])
        self.assertEqual(self.call(path+"&reveal=true")["items"][0]["attachments"][0]["media_id"],str(media.uuid))
        self.assertTrue(self.call(f"media/{media.uuid}/access/",dict(variant="thumb",reveal=True))["available"])
        self.assertFalse(self.call("media/access-batch/",dict(media_ids=[str(media.uuid)]))["items"][0]["available"])
        publish(self.pending(self.b))
        self.assertTrue(link(self.b, media.uuid, "thumb")["available"])
        remove(image)
        self.assertFalse(link(self.b, media.uuid, "thumb")["available"])

    def test_self_and_private_profile_do_not_leak_identity(self):
        author = self.call(self.msg, public(), status=201)["message"]["author"]["id"]
        source = self.r + f"authors/{author}/card/"
        mine = self.call(source)
        self.assertEqual(mine["profile_state"], "self")
        self.assertIsNone(mine["contact_token"])
        self.login(self.b)
        self.assertEqual(
            self.call(source)["public_id"], str(self.profiles[self.a].public_id)
        )
        HikingProfile.objects.filter(user=self.a).update(is_public=False)
        restricted = self.call(source)
        self.assertEqual(restricted["profile_state"], "unavailable")
        self.assertIsNone(restricted["public_id"])

    def test_friend_cursor_does_not_skip_after_unfollow(self):
        for target in [self.b, self.c]:
            self.follow(target, self.a)
            self.follow(self.a, target)
        first = self.call("friends/?limit=1")
        self.assertEqual(len(first["items"]), 1)
        self.follow(self.a, self.c, False)
        second = self.call("friends/?limit=1&cursor=" + first["next_cursor"])
        self.assertEqual(
            second["items"][0]["public_id"], str(self.profiles[self.b].public_id)
        )
        self.assertIsNone(second["next_cursor"])

    def test_change_preference_cancels_held_unanswered_message(self):
        self.start()
        held = self.pending(self.a, kind="image")
        reserve(held)
        self.login(self.b)
        record = self.call("me/contact-settings/")
        self.call(
            "me/contact-settings/",
            {"allow_stranger_dm": False, "expected_revision": record["revision"]},
            "patch",
        )
        held.refresh_from_db()
        self.assertEqual(held.state, "rejected")
        self.assertEqual(DmQuota.objects.get(sender=self.a).reserved, 0)
        self.assertFalse(Pair.objects.get().dialogue_opened_at)
