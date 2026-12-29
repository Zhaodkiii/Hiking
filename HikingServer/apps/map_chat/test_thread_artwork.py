"""Contract tests for the three presentation cases on the Messages tab."""
from datetime import timedelta
from unittest.mock import patch

from django.test import TestCase, override_settings
from django.utils.timezone import now

from .test_chat import Base, public, text


@override_settings(HIKING_GUIDE_IMAGE_HOSTS={"images.example.org"})
class ThreadArtworkTests(Base, TestCase):
    def test_cover_uses_only_published_public_guide_and_inbox_sender(self):
        photo = "https://images.example.org/wugong.jpg"
        self.dest.guide = {
            "photos": [
                "http://images.example.org/unsafe.jpg",
                "https://images.example.org/signed.jpg?signature=test",
                "https://untrusted.example.org/invalid.jpg",
                photo,
            ]
        }
        self.dest.save()
        self.a.hikingprofile.nickname = "阿远"
        self.a.hikingprofile.save(update_fields=["nickname"])
        self.call(self.msg, public("起雾了"), status=201)
        path = f"/api/v1/hiking/spatial-catalog/rooms/?ids={self.room.uuid}"
        own = self.api.get(path).json()["data"]["items"][0]
        self.assertEqual(own["preview"]["latest_visible_message"], "阿远：起雾了")
        self.login(self.b)
        followed = self.call(self.r + "me/", dict(followed=True), "patch")
        self.assertEqual(followed["cover_url"], photo)
        item = self.call("inbox/")["items"][0]
        self.assertEqual(item["cover_url"], photo)
        self.assertNotIn("avatar_url", item)
        self.assertEqual(item["preview"], "阿远：起雾了")
        discovery = self.api.get(path).json()["data"]["items"][0]
        self.assertEqual(discovery["preview"]["latest_visible_message"], "阿远：起雾了")

        self.dest.guide = {"sights": [{"photo_url": "https://images.example.org/ridge.webp"}]}
        self.dest.save()
        self.assertEqual(self.call("inbox/")["items"][0]["cover_url"], "https://images.example.org/ridge.webp")
        self.dest.guide = {"photos": ["http://images.example.org/unsafe.jpg"]}
        self.dest.save()
        self.assertNotIn("cover_url", self.call("inbox/")["items"][0])

    def test_private_thread_only_uses_peers_valid_short_lived_https_avatar(self):
        author = self.call(self.msg, public(), status=201)["message"]["author"]["id"]
        self.login(self.b)
        token = self.call(self.r + f"authors/{author}/card/")["contact_token"]
        direct = self.call("direct/", dict(contact_token=token))
        self.call("rooms/" + direct["room_id"] + "/messages/", text("明早出发吗？"), status=201)
        self.login(self.a)
        request_inbox = "inbox/?folder=requests"
        valid_url = "https://images.example.org/avatar.jpg?signature=temporary"
        with override_settings(IM_AVATAR_RESOLVER="example.resolve"), patch("map_chat.core.import_string") as load:
            resolver = load.return_value
            resolver.return_value = (valid_url, now() + timedelta(minutes=3))
            item = self.call(request_inbox)["items"][0]
            resolver.assert_called_once_with(self.b)
            self.assertEqual(item["avatar_url"], valid_url)
            self.assertEqual(item["preview"], "明早出发吗？")
            self.assertNotIn("cover_url", item)
            for value in (
                ("http://images.example.org/avatar.jpg", now() + timedelta(minutes=3)),
                (valid_url, now() - timedelta(seconds=1)),
                (valid_url, now() + timedelta(hours=1)),
                ("https://user@images.example.org/avatar.jpg", now() + timedelta(minutes=3)),
                None,
            ):
                resolver.return_value = value
                self.assertNotIn("avatar_url", self.call(request_inbox)["items"][0])

    def test_batch_avatar_links_limit_to_visible_authors_and_deduplicate(self):
        from .models import Block
        author = self.call(self.msg, public(), status=201)["message"]["author"]["id"]
        self.login(self.b)
        data = dict(author_ids=[author, author], variant="small")
        with patch("map_chat.social.avatar_page", return_value={self.a.pk: {"avatar_url":"https://images.example.org/a.jpg"}}):
            page = self.call(self.r + "avatar-links/", data)
            self.assertEqual(len(page["items"]), 1)
            self.assertTrue(page["items"][0]["available"])
            Block.objects.create(actor=self.b, target=self.a)
            page = self.call(self.r + "avatar-links/", data)
            self.assertEqual(page["items"], [{"author_id":author, "available":False}])
