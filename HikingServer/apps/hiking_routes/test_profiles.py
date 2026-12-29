from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.test import TestCase
from rest_framework.test import APIClient

from map_chat.models import Block
from .models import HikingFollow, Route


class ProfileTests(TestCase):
    base = "/api/v1/hiking/"

    def setUp(self):
        call_command("seed_hiking_routes", "--demo")
        self.owner = get_user_model().objects.create_user("owner")
        self.reader = get_user_model().objects.create_user("visitor")
        self.client = APIClient()
        self.client.force_authenticate(self.owner)
        route = Route.objects.filter(published_version__isnull=False).first()
        route.owner = self.owner
        route.save()
        self.publisher = self.base + f"route-versions/{route.published_version.uuid}/publisher/"
        self.mine = self.base + "me/profile/"

    def publish(self, visible=True):
        data = self.client.put(self.mine, dict(nickname="林野", bio="山间", is_public=visible), format="json")
        self.assertEqual(data.status_code, 200, data.content)
        return self.base + "profiles/" + data.json()["data"]["profile"]["public_id"] + "/"

    def test_plaza_equipment(self):
        url = self.base + "me/plaza-look/"
        look = dict(hair=1, hat=2, coat=5, gear=3, skill=1)
        self.assertEqual(self.client.put(url, look, format="json").status_code, 200)
        self.assertEqual(self.client.get(url).json()["data"]["look"], look)
        for style in range(7):
            selected = dict(look, style=style)
            self.assertEqual(self.client.put(url, selected, format="json").status_code, 200)
            self.assertEqual(self.client.get(url).json()["data"]["look"], selected)
        self.assertEqual(self.client.put(url, dict(look, style=7), format="json").status_code, 400)
        for name in ("Carl", "Russell", "Dug", "Kevin"):
            selected = dict(look, character=name)
            self.assertEqual(self.client.put(url, selected, format="json").status_code, 200)
            self.assertEqual(self.client.get(url).json()["data"]["look"], selected)
        self.assertEqual(self.client.put(url, dict(look, character="unknown"), format="json").status_code, 400)
        self.assertEqual(self.client.put(url, look, format="json").status_code, 200)
        self.assertEqual(self.client.get(url).json()["data"]["look"], look)
        self.assertEqual(self.client.put(url, dict(look, gear=999), format="json").status_code, 400)
        self.assertNotEqual(APIClient().get(url).status_code, 200)

    def test_portrait_priority_and_visibility(self):
        from accounts.models import AvatarAsset, AvatarProfile
        from django.utils.timezone import now
        from map_chat.core import avatar_page

        look = dict(hair=2, hat=0, coat=4, gear=3, skill=2, style=4)
        self.publish(False)
        self.client.put(self.base+"me/plaza-look/",look,format="json")
        def peer_look():
            return avatar_page([self.owner], viewer=self.reader).get(self.owner.pk, {}).get("avatar_look")
        def profile():
            return self.client.get(self.mine).json()["data"]["profile"]
        self.assertEqual(profile()["avatar_look"],look)
        self.assertIsNone(peer_look())
        self.publish()
        self.assertEqual(peer_look(),look)
        asset = AvatarAsset.objects.create(user=self.owner, byte_count=12, width=32, expires_at=now(), state="active")
        AvatarProfile.objects.update_or_create(user=self.owner, defaults={"current":asset})
        with self.settings(AVATAR_READ_ENABLED=False):
            self.assertTrue(profile()["has_custom_avatar"])
            self.assertIsNone(profile()["avatar_look"])
            self.assertIsNone(peer_look())
        AvatarProfile.objects.filter(user=self.owner).update(current=None)
        self.assertEqual(peer_look(),look)
        Block.objects.create(actor=self.owner,target=self.reader)
        self.assertIsNone(peer_look())

    def test_visibility(self):
        self.assertTrue(self.client.get(self.mine).json()["data"]["profile"]["is_public"])
        self.assertIsNotNone(self.client.get(self.publisher).json()["data"]["profile"])
        url = self.publish()
        guest = APIClient()
        self.assertEqual(guest.get(self.publisher).json()["data"]["profile"]["nickname"], "林野")
        result = guest.get(url).json()["data"]
        self.assertEqual(len(result["items"]), 1)
        self.assertNotIn("annual", result)
        self.assertNotIn("user_id", result["profile"])
        self.assertIn(guest.get(self.mine).status_code, (401, 403))
        self.publish(False)
        self.assertEqual(guest.get(url).status_code, 404)

    def test_follow(self):
        url = self.publish()
        follow = url + "follow/"
        self.assertEqual(self.client.put(follow).status_code, 400)
        self.client.force_authenticate(self.reader)
        for _ in range(2):
            self.assertEqual(self.client.put(follow).status_code, 200)
        self.assertEqual(HikingFollow.objects.count(), 1)
        self.assertEqual(self.client.get(self.mine).json()["data"]["following_count"], 1)
        Block.objects.create(actor=self.owner, target=self.reader)
        self.assertEqual(self.client.get(url).status_code, 404)
        self.assertEqual(self.client.put(follow).status_code, 404)
        self.assertIsNone(self.client.get(self.publisher).json()["data"]["profile"])
        self.client.delete(follow)
        self.assertFalse(HikingFollow.objects.exists())

    def test_annual_only_counts_current_finished_owned_hikes(self):
        from uuid import uuid4
        from django.utils import timezone
        from hiking_records.models import HikingActivity, HikingActivityRevision
        for index, (owner, status, activity_type, deleted) in enumerate([
            (self.owner, "finished", "hiking", None), (self.owner, "finished", "徒步", None),
            (self.reader, "finished", "hiking", None), (self.owner, "draft", "hiking", None),
            (self.owner, "finished", "hiking", timezone.now()), (self.owner, "finished", "running", None),
        ]):
            activity = HikingActivity.objects.create(owner=owner, uuid=uuid4(), status=status,
                activity_type=activity_type, deleted_at=deleted, started_at=timezone.now(), sync_revision=2)
            for revision in [1, 2]:
                HikingActivityRevision.objects.create(activity=activity, owner=owner, revision=revision, base_revision=revision-1,
                    kind="upsert", change_cursor=2*index+revision, manifest_hash="a"*64,
                    manifest={"distance_m": 1050, "ascent_m": 30, "active_s": 60})
        stats = self.client.get(self.mine).json()["data"]["annual"]
        self.assertEqual(stats["count"], 2)
        self.assertEqual(sum(stats["months"]), 2100)
        self.assertEqual(stats["ascent"], 60)
        self.assertEqual(stats["seconds"], 120)

    def test_public_album_and_withdrawal(self):
        url = self.publish()
        route = Route.objects.get(owner=self.owner)
        version = route.published_version
        version.public_photos = [{"file_id": "a"}]
        version.public_waypoints = [{"photos": [{"file_id": "a"}, {"file_id": "b"}]}]
        version.save(update_fields=["public_photos", "public_waypoints"])
        self.assertEqual(self.client.get(url).json()["data"]["photo_count"], 2)
        Route.objects.filter(pk=route.pk).update(status=Route.Status.WITHDRAWN)
        self.assertEqual(self.client.get(self.publisher).status_code, 404)
        result = self.client.get(url).json()["data"]
        self.assertEqual(result["items"], [])
        self.assertEqual(result["photo_count"], 0)

    def test_unfollow_and_validation(self):
        url = self.publish()
        self.assertEqual(self.client.put(self.mine, {"nickname": "  ", "bio": "", "is_public": True},
                                          format="json").status_code, 400)
        self.client.force_authenticate(self.reader)
        self.client.put(url + "follow/")
        self.assertTrue(self.client.get(self.publisher).json()["data"]["profile"]["following"])
        self.client.delete(url + "follow/")
        self.assertFalse(self.client.get(url).json()["data"]["profile"]["following"])

    def test_private_choice_survives_edit(self):
        url = self.publish(False)
        result = self.client.put(self.mine, {"nickname":"新名称","bio":"简介"}, format="json")
        self.assertFalse(result.json()["data"]["profile"]["is_public"])
        self.assertEqual(APIClient().get(url).status_code, 404)
        self.publish(True)
        self.assertEqual(APIClient().get(url).status_code, 200)
