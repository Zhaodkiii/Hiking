from django.test import TestCase
from django.utils.timezone import now
from map_chat.models import TeamMember
from map_chat.test_chat import Base, uid

from .models import CrewReplay, HikingActivity


class CrewTests(Base, TestCase):
    def setUp(self):
        super().setUp()
        team = self.live_plan()
        self.plan = team["plan_id"]
        self.login(self.b)
        self.call("plan-live/join/", {"code": team["code"], "action": "apply"})
        self.login(self.a)
        path = "plan-live/" + self.plan + "/"
        self.call(path, {"action": "approve", "target_id": self.call(path)["requests"][0]["id"]})
        self.url = f"/api/v1/hiking/activities/{uid()}/crew/"
        self.peer = f"/api/v1/hiking/activities/{uid()}/crew/"
        self.data = {"plan": self.plan, "grant": uid(), "look": {"coat": 3}, "finished": False, "markers": [],
                         "points": [[now().timestamp()+i, 27.4, 114+i/10000, 300, 0] for i in range(3)]}
        self.assertEqual(self.api.post(self.url, self.data, format="json").status_code, 200)
        self.login(self.b)
        self.assertEqual(self.api.post(self.peer, self.data, format="json").status_code, 200)

    def test_increment_and_snapshot(self):
        self.data["look"]["coat"] = 1
        self.data["points"].append([now().timestamp()+5, 27.4, 114.01, 300, 0])
        self.api.post(self.peer, self.data, format="json")
        self.login(self.a)
        item = self.api.get(self.url).json()["data"]["items"][0]
        self.assertEqual(len(item["points"]), 4)
        self.assertEqual(item["look"]["coat"], 3)
        cache = self.api.get(self.url, {"known": f'{item["id"]}:{item["version"]}'}).json()
        self.assertNotIn("points", cache["data"]["items"][0])

    def test_revocation_and_late_retry(self):
        self.api.delete(self.peer)
        self.assertEqual(self.api.post(self.peer, self.data, format="json").status_code, 403)
        self.login(self.a)
        self.assertFalse(self.api.get(self.url).json()["data"]["items"])
        self.assertFalse(CrewReplay.objects.get(revoked=True).samples)

    def test_foreign_and_rejoined(self):
        self.login(self.c)
        self.assertFalse(self.api.get(self.url).json()["data"]["active"])
        self.assertEqual(self.api.post(self.peer, self.data, format="json").status_code, 403)
        TeamMember.objects.filter(user=self.b).update(membership_epoch=9)
        self.login(self.a)
        self.assertFalse(self.api.get(self.url).json()["data"]["items"])

    def test_membership_cutoff_and_photo_access(self):
        team = TeamMember.objects.get(user=self.a)
        from datetime import timedelta
        team.joined_at = now() + timedelta(seconds=1.5)
        team.save()
        self.login(self.a)
        page = self.api.get(self.url).json()["data"]
        self.assertEqual(len(page["items"][0]["points"]), 1)
        key = page["items"][0]["id"]
        self.assertEqual(self.api.get(f"{self.url}{key}/{uid()}/").status_code, 404)

    def test_invalid_batch_is_atomic(self):
        self.data["points"].reverse()
        self.assertEqual(self.api.post(self.peer, self.data, format="json").status_code, 400)
        self.login(self.a)
        self.assertEqual(self.api.get(self.url).json()["data"]["items"][0]["version"], 1)

    def test_expired_and_deleted_tracks_not_visible(self):
        from .tasks import clean_archived_live_files
        CrewReplay.objects.filter(activity__owner=self.b).update(expires=now())
        self.login(self.a)
        self.assertEqual(self.api.get(self.url).json()["data"]["items"], [])
        clean_archived_live_files()
        self.assertEqual(CrewReplay.objects.count(), 1)
        HikingActivity.objects.filter(owner=self.a).update(deleted_at=now())
        self.assertFalse(self.api.get(self.url).json()["data"]["active"])

    def test_live_delta_archive_and_revoke(self):
        from datetime import timedelta
        from io import BytesIO
        from unittest.mock import patch

        from .crew_storage import maintain

        self.login(self.a)
        initial = self.api.get(self.url).json()["data"]["items"][0]
        cursor = f'{initial["id"]}:1:{initial["points"][-1][0]}'
        self.login(self.b)
        new = [now().timestamp()+6, 27.4, 114.01, 300, 0]
        self.data["points"].append(new)
        self.data["finished"] = True
        self.assertEqual(self.api.post(self.peer, self.data, format="json").status_code, 200)
        row = CrewReplay.objects.get(activity__owner=self.b)
        self.assertEqual(row.chunks.count(), 2)
        self.login(self.a)
        def delta():
            item = self.api.get(self.url, {"known": cursor}).json()["data"]["items"][0]
            self.assertEqual(item["base"], 1)
            self.assertEqual(item["points"], [new])
            self.assertTrue(item["finished"])
        delta()
        CrewReplay.objects.filter(pk=row.pk).update(finished_at=now()-timedelta(minutes=20))
        with patch("hiking_records.crew_storage.worker_bucket") as factory:
            bucket = factory.return_value
            objects = {}
            bucket.put_object.side_effect = lambda path, data, headers: objects.update({path: data})
            bucket.get_object.side_effect = lambda path: BytesIO(objects[path])
            maintain()
            self.assertFalse(row.chunks.exists())
            delta()
            self.login(self.b)
            self.api.delete(self.peer)
            self.login(self.a)
            self.assertEqual(self.api.get(self.url).json()["data"]["items"], [])
            maintain()
            bucket.delete_object.assert_called_once()

    def test_legacy_prefix_retry_and_delta(self):
        from .crew_storage import pack
        row = CrewReplay.objects.get(activity__owner=self.b)
        row.chunks.all().delete()
        CrewReplay.objects.filter(pk=row.pk).update(samples=pack(self.data["points"]), sample_count=0, last_stamp=0)
        duplicate = self.api.post(self.peer, self.data, format="json")
        self.assertEqual(duplicate.json()["data"]["last"], self.data["points"][-1][0])
        self.assertEqual(CrewReplay.objects.get(pk=row.pk).version, 1)
        self.data["points"].append([now().timestamp()+10, 27.4, 114.02, 300, 0])
        self.api.post(self.peer, self.data, format="json")
        self.login(self.a)
        peer = self.api.get(self.url).json()["data"]["items"][0]
        self.assertEqual(peer["points"], self.data["points"])
        self.assertEqual(row.chunks.count(), 1)

    def test_archive_failure_keeps_live_chunks(self):
        from datetime import timedelta
        from unittest.mock import patch

        from .crew_storage import maintain
        row = CrewReplay.objects.get(activity__owner=self.b)
        CrewReplay.objects.filter(pk=row.pk).update(finished=True, finished_at=now()-timedelta(minutes=20))
        with patch("hiking_records.crew_storage.worker_bucket") as factory:
            factory.return_value.get_object.return_value.read.return_value = b"truncated"
            with self.assertLogs("hiking_records.crew_storage", level="ERROR"):
                maintain()
        row.refresh_from_db()
        self.assertFalse(row.archived)
        self.assertEqual(row.chunks.count(), 1)
        self.login(self.a)
        self.assertEqual(self.api.get(self.url).json()["data"]["items"][0]["points"], self.data["points"])
        CrewReplay.objects.filter(pk=row.pk).update(expires=now())
        with patch("hiking_records.crew_storage.worker_bucket") as factory:
            maintain()
            factory.return_value.delete_object.assert_called_once()
        self.assertFalse(CrewReplay.objects.filter(pk=row.pk).exists())

    def test_direct_snapshot_grant_commit_and_revoke(self):
        from unittest.mock import patch
        from base64 import b64encode

        body = dict(self.data, points=[], first=now().timestamp(),
                    blob=dict(size=125, sha="a"*64, md5=b64encode(b"x"*16).decode()))
        with patch("hiking_records.crew.bucket_for_upload") as bucket:
            bucket.return_value.sign_url.return_value = "https://example.org/test"
            grant = self.api.post(self.peer, body, format="json").json()["data"]
            self.assertEqual(grant["headers"]["x-oss-object-acl"], "private")
            self.assertEqual(self.api.post(self.peer, dict(body, receipt="bad"), format="json").status_code, 409)
            body["receipt"] = grant["receipt"]
            self.assertEqual(self.api.post(self.peer, body, format="json").status_code, 200)
            self.login(self.a)
            item = self.api.get(self.url).json()["data"]["items"][0]
            self.assertNotIn("points", item)
            self.assertEqual(item["link"]["sha"], body["blob"]["sha"])
            known = f'{item["id"]}:{item["version"]}:0'
            self.assertNotIn("link", self.api.get(self.url, {"known": known}).json()["data"]["items"][0])
            self.login(self.b)
            self.api.delete(self.peer)
            self.login(self.a)
            self.assertFalse(self.api.get(self.url).json()["data"]["items"])

    def test_empty_consent_then_interrupted_direct_upload(self):
        from unittest.mock import patch
        from base64 import b64encode
        url = f"/api/v1/hiking/activities/{uid()}/crew/"
        body = dict(self.data, points=[], grant=uid())
        self.assertEqual(self.api.post(url, body, format="json").status_code, 200)
        body.update(first=now().timestamp(),
                    blob=dict(size=125, sha="a"*64, md5=b64encode(b"x"*16).decode()))
        with patch("hiking_records.crew.bucket_for_upload") as bucket:
            bucket.return_value.sign_url.return_value = "https://example.org/test"
            result = self.api.post(url, body, format="json")
            self.assertEqual(result.status_code, 200)
            self.assertEqual(CrewReplay.objects.get(grant=body["grant"]).direct, {"pending": True})
            self.login(self.a)
            self.assertEqual(len(self.api.get(self.url).json()["data"]["items"]), 1)
