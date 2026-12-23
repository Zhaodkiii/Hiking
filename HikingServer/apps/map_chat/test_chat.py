import json
import base64
from hashlib import md5, sha256
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

from asgiref.sync import async_to_sync, sync_to_async
from asgiref.testing import ApplicationCommunicator
from django.contrib.auth import get_user_model
from django.core.cache.backends.locmem import LocMemCache
from django.core.cache import caches
from django.test import TestCase, TransactionTestCase, override_settings
from django.utils.timezone import now
from PIL import Image
from rest_framework.test import APIClient

from hiking_plans.models import Participant, Plan
from hiking_routes.models import Destination

from .models import Inbox, Media, Room, TeamMember
from .socket import Socket, validators
from .tasks import cleanup_locations, process_media
from .urls import spec, validate

BASE = "/api/v1/hiking/map-chat/"


def image_info(size, width, height):
    import json
    data = dict(FileSize=size, ImageWidth=width, ImageHeight=height, Format="jpg", FrameCount=1)
    stream = BytesIO(json.dumps({k: {"value": str(v)} for k, v in data.items()}).encode())
    stream.content_type, stream.etag, stream.headers = "application/json", "info", {}
    return stream


def uid():
    return str(uuid4())


def text(body="山顶天气"):
    return dict(client_message_id=uid(), kind="text", body=body)


def public(body="山顶天气"):
    return dict(**text(body), presence_snapshot={"identity": "unknown"}, location={"state": "omitted"})


class Base:
    def setUp(self):
        self.assertIsInstance(caches["map_chat"], LocMemCache, "请使用 hiking_server.test_settings，避免清空共享 Redis")
        caches["map_chat"].clear()
        self.a, self.b, self.c = [
            get_user_model().objects.create_user(username=n, first_name=n) for n in ("a", "b", "c")
        ]
        self.dest = Destination.objects.create(name="武功山", region_code="CN", status="published")
        self.room = Room.objects.get(destination=self.dest)
        self.r = f"rooms/{self.room.uuid}/"
        self.msg = self.r + "messages/"
        self.api = APIClient()
        self.login(self.a)

    def live_plan(self, title="同行测试计划", max_people=20):
        from datetime import timedelta
        from django.utils.timezone import now
        from hiking_plans.models import Plan
        plan = Plan.objects.create(
            organizer=self.a, client_uuid=uid(), title=title, destination=self.dest,
            visibility="invite", lifecycle="confirmed", confirmed_at=now(), published_at=now(),
            max_people=max_people, starts_at=now(), meet_at=now(), ends_eta=now() + timedelta(days=1),
        )
        self.login(self.a)
        return self.call(f"plan-live/{plan.uuid}/", {"action": "refresh_code"})

    def login(self, u):
        self.api.force_authenticate(user=u)

    def call(self, path, body=None, method=None, status=200, key=None):
        method = method or ("post" if body is not None else "get")
        body = body or {}
        headers = {}
        if method in ("post", "patch", "put", "delete"):
            headers["HTTP_IDEMPOTENCY_KEY"] = key or next(
                (body[k] for k in ("client_message_id", "client_request_id", "client_media_id") if k in body),
                uid(),
            )
        response = getattr(self.api, method)(BASE + path, data=body, format="json", **headers)
        self.assertEqual(response.status_code, status, response.content[:500])
        if status < 300:
            actual = next(
                v[method]
                for k, v in spec["paths"].items()
                if method in v
                and response.resolver_match.route.strip("/").split("/")
                == __import__("map_chat.urls", fromlist=["route"]).route(k).strip("/").split("/")
            )
            validate(
                response.json(), actual["responses"][str(status)]["content"]["application/json"]["schema"]
            )
        return response.json()["data"]


class ChatTests(Base, TestCase):
    def test_history_receipts_withdraw_replay(self):
        self.login(None)
        self.assertNotIn("preview", self.call(f"rooms/?destination_id={self.dest.uuid}")["items"][0])
        self.call(self.r, status=401)
        self.login(self.a)
        command = public()
        reply = self.call(self.msg, command, status=201)
        mid = reply["message_id"]
        self.assertEqual(self.call(self.msg, command), reply)
        self.call(self.msg, {**command, "body": "不同"}, status=409)
        self.assertEqual(self.call(self.r + "receipts/" + command["client_message_id"] + "/"), reply)
        self.login(self.b)
        self.call(self.r + "me/", dict(followed=True), "patch")
        self.assertNotIn("client_message_id", self.call(self.msg)["items"][0])
        self.assertEqual(self.call("inbox/")["badge"], 1)
        self.assertEqual(self.call(self.r + "me/", dict(read_through="1"), "patch")["unread"], 0)
        self.call(self.msg + mid + "/reactions/like/", {}, "put")
        self.call(self.msg + mid + "/reactions/like/", method="delete")
        self.call(self.msg + mid + "/context/")
        self.call(self.msg + mid + "/", method="delete", status=404)
        self.login(self.a)
        self.call(self.msg + mid + "/", method="delete")
        self.assertEqual(self.call(self.msg, command)["state"], "withdrawn")
        replay = self.call(self.r + "events/?after=0&visibility_revision=1")
        self.assertEqual([e["kind"] for e in replay["events"]], ["message.removed"])
        self.assertEqual(self.call(self.msg)["items"], [])

    def test_room_changes_and_strict_validation(self):
        self.call(self.msg, text(), status=422)
        self.call(self.msg, {**public(), "sender_id": 1}, status=400)
        self.call(self.msg, public("🧗" * 501), status=422)
        self.call(self.msg, public(), key=uid(), status=409)
        self.call(self.r + "events/?after=9223372036854775808&visibility_revision=1", status=400)
        self.dest.status = "hidden"
        self.dest.save()
        self.call(self.r, status=404)
        self.dest.status = "published"
        self.dest.save()
        self.call(self.r)
        self.assertEqual(Room.objects.count(), 1)

    def test_direct_limit_reply_deny(self):
        author = self.call(self.msg, public(), status=201)["message"]["author"]["id"]
        self.login(self.b)
        token = self.call(self.r + f"authors/{author}/card/")["contact_token"]
        direct = self.call("direct/", dict(contact_token=token))
        path = "rooms/" + direct["room_id"] + "/messages/"
        self.assertFalse(Inbox.objects.filter(user=self.a, room__type="direct").exists())
        for i in range(3):
            self.assertEqual(self.call(path, text(), status=201)["remaining"], 2 - i)
        self.call(path, text(), status=403)
        detail = "rooms/" + direct["room_id"] + "/"
        self.assertEqual(self.call(detail)["peer"]["chat_mode"], "waiting")
        self.login(self.c)
        self.call(path, status=404)
        self.login(self.a)
        self.assertEqual(self.call("inbox/?folder=requests")["items"][0]["unread"], 3)
        self.assertEqual(self.call(detail)["peer"]["chat_mode"], "reply_available")
        reply = self.call(path, text("🙂"), status=201)
        self.assertFalse(self.call("friends/")["items"])
        self.assertFalse(self.call("inbox/?folder=requests")["items"])
        self.call(path+reply["message_id"]+"/", method="delete")
        self.login(self.b)
        self.assertEqual(self.call(detail)["peer"]["chat_mode"], "replied")
        self.call(path, text(), status=201)
        self.call("me/denies/", dict(contact_token=token))
        self.login(self.a)
        self.call(path, status=403)

        self.login(self.b)
        deny = self.call("me/denies/")["items"][0]
        self.call("me/denies/" + deny["id"] + "/", method="delete")
        self.assertFalse(self.call("me/denies/")["items"])
        self.call(path, text(), status=201)
        options = self.call("me/contact-settings/")
        changed = self.call(
            "me/contact-settings/",
            dict(expected_revision=options["revision"], allow_stranger_dm=False),
            "patch",
        )
        self.assertFalse(changed["allow_stranger_dm"])

    def test_team_epoch(self):
        plan = Plan.objects.create(
            organizer=self.a, client_uuid=uuid4(), lifecycle="scheduled", max_people=4, title="同行"
        )
        detail = self.call(f"teams/{plan.uuid}/room/")
        path = "rooms/" + detail["room_id"] + "/messages/"
        self.call(path, text(), status=201)
        self.login(self.b)
        self.call(path, status=403)
        member = Participant.objects.create(
            plan=plan, user=self.b, requested_at=now(), status="accepted", confirmed_revision=1
        )
        self.assertEqual(self.call(path)["items"], [])
        self.call(path, text(), status=201)
        member.status = "withdrawn"
        member.save()
        self.call(path, status=403)
        member.status = "accepted"
        member.save()
        self.assertEqual(self.call(path)["items"], [])
        self.assertEqual(TeamMember.objects.get(user=self.b).membership_epoch, 2)
        plan.lifecycle = "completed"
        plan.save()
        self.call(path)
        self.call(path, text(), status=403)

    def test_location_cleanup_and_filter(self):
        self.call(self.msg, public(), status=201)
        preview = self.call("me/location-cleanups/preview/")
        job = self.call(
            "me/location-cleanups/",
            dict(confirmation_token=preview["confirmation_token"], client_request_id=uid()),
            status=202,
        )
        from .models import LocationCleanup

        cleanup_locations(LocationCleanup.objects.get().pk)
        self.assertEqual(self.call("me/location-cleanups/" + job["job_id"] + "/")["affected_count"], 1)
        self.login(self.b)
        author = self.call(self.msg)["items"][0]["author"]["id"]
        self.call("me/blocks/", dict(room_id=str(self.room.uuid), public_author_id=author))
        self.assertEqual(self.call(self.msg)["items"], [])
        self.call(self.r + "events/?after=0&visibility_revision=1", status=410)
        self.assertEqual(self.call(self.r + "events/?after=0&visibility_revision=2")["events"], [])

        block = self.call("me/blocks/")["items"][0]
        self.call("me/blocks/" + block["id"] + "/", method="delete")
        self.assertFalse(self.call("me/blocks/")["items"])

    @patch("map_chat.media.bucket")
    def test_image_upload_and_links(self, mock_bucket):
        oss = mock_bucket.return_value
        oss.sign_url.return_value = "https://test.invalid/fake"
        buf = BytesIO()
        Image.new("RGB", (40, 60), "blue").save(buf, "JPEG")
        data = buf.getvalue()
        digest = sha256(data).hexdigest()
        media = self.call(
            self.r + "media/",
            dict(client_media_id=uid(), mime="image/jpeg", source="album", bytes=len(data), sha256=digest, content_md5=base64.b64encode(md5(data).digest()).decode(), width=40,height=60,quality="standard"),
        )
        command = public()
        command.update(kind="image_text", media_ids=[media["media_id"]])
        self.call(self.msg, command, status=409)
        self.assertIsNone(Media.objects.get().message_id)
        self.assertFalse(self.call(self.msg)["items"])
        path = "media/" + media["media_id"] + "/"
        oss.head_object.return_value = SimpleNamespace(
            etag="etag", headers={}, content_type="image/jpeg", content_length=len(data)
        )
        oss.get_object.return_value = image_info(len(data), 40, 60)
        confirmed = self.call(path + "renew/", {})
        self.assertEqual(confirmed["state"], "uploaded")
        self.assertNotIn("message_id", confirmed)
        self.assertFalse(self.call(path + "access/", dict(variant="display"))["available"])
        self.call(self.msg,command,status=409)
        item = Media.objects.get()
        process_media(item.pk, item.generation)
        receipt=self.call(self.msg,command,status=201)
        self.assertEqual(receipt["state"],"published")
        self.assertEqual(self.call(self.msg, command)["message_id"], receipt["message_id"])
        self.call(self.msg, dict(command, client_message_id=uid()), status=409)
        item = Media.objects.get()
        process_media(item.pk, item.generation)
        self.assertEqual(self.call(path)["state"], "ready")
        self.assertTrue(self.call(path + "access/", dict(variant="thumb"))["available"])
        files = self.call("media/access-batch/", dict(media_ids=[media["media_id"], uid()]))["items"]
        self.assertEqual([f["available"] for f in files], [True, False])
        unused = self.call(
            self.r + "media/",
            dict(client_media_id=uid(), mime="image/jpeg", source="album", bytes=len(data), sha256=digest, content_md5=base64.b64encode(md5(data).digest()).decode(), width=40,height=60,quality="standard"),
        )
        other = "media/" + unused["media_id"] + "/"
        oss.head_object.return_value = None
        old = Media.objects.get(uuid=unused["media_id"])
        self.assertIn("upload", self.call(other + "renew/", {}))
        renewed = Media.objects.get(pk=old.pk)
        self.assertNotEqual(renewed.source_key, old.source_key)
        self.assertGreater(renewed.generation, old.generation)
        self.assertEqual(self.call(other, method="delete")["state"], "cancelled")
        self.call(self.msg + receipt["message_id"] + "/", method="delete")
        self.assertFalse(self.call(path + "access/", dict(variant="thumb"))["available"])

    def test_bbox_handles_holes_touch_crossing_and_center_fallback(self):
        from hiking_routes.models import DestinationBoundary

        self.dest.active_boundary = DestinationBoundary.objects.create(
            destination=self.dest,
            revision=1,
            quality="verified",
            reason="test",
            geometry={
                "type": "MultiPolygon",
                "coordinates": [
                    [
                        [[110, 30], [111, 30], [111, 31], [110, 31], [110, 30]],
                        [[110.3, 30.3], [110.3, 30.7], [110.7, 30.7], [110.7, 30.3], [110.3, 30.3]],
                    ]
                ],
            },
        )
        self.dest.center_lon, self.dest.center_lat = 110.5, 30.5
        self.dest.save()
        self.login(None)

        def matches(bounds):
            return [item["match"] for item in self.call("rooms/?bbox=" + bounds)["items"]]

        self.assertEqual(matches("110.4,30.4,110.6,30.6"), [])
        self.assertEqual(matches("111,30.2,111.1,30.3"), ["touch"])
        self.assertEqual(matches("109.9,30.1,111.1,30.2"), ["intersects"])
        Destination.objects.create(
            name="中心点", status="published", region_code="CN", center_lon=110.5, center_lat=30.5
        )
        self.assertEqual(matches("110.4,30.4,110.6,30.6"), ["center"])

    def test_disable_preserves_privacy_paths(self):
        mid = self.call(self.msg, public(), status=201)["message_id"]
        with override_settings(IM_ENABLED=False):
            self.call(self.msg, public(), status=503)
            self.call(self.msg + mid + "/location/", method="delete")
            self.call("me/location-cleanups/preview/")
            self.call(self.msg + mid + "/", method="delete")
        self.assertEqual(self.call(self.msg)["items"], [])

    def test_deactivation_removes_only_subject(self):
        from .lifecycle import deactivate_account

        self.call(self.msg, public(), status=201)
        self.login(self.b)
        self.call(self.msg, public("同行"), status=201)
        self.assertEqual(deactivate_account(self.a), 1)
        self.assertEqual([m["body"] for m in self.call(self.msg)["items"]], ["同行"])

    def test_old_event_cursor_and_empty_tombstone(self):
        self.call(self.msg, public(), status=201)
        Room.objects.filter(pk=self.room.pk).update(min_after=1)
        self.call(self.r + "events/?after=0&visibility_revision=1", status=410)
        self.assertEqual(self.call(self.r + "events/?after=1&visibility_revision=1")["scanned_through"], "1")

    def test_ticket_single_use(self):
        from .core import Failure
        from .socket import consume_ticket

        ticket = self.call("realtime-tickets/", dict(room_id=str(self.room.uuid)))["ticket"]
        self.assertEqual(consume_ticket(ticket)[:2], (self.a.pk, str(self.room.uuid)))
        with self.assertRaises(Failure):
            consume_ticket(ticket)

    @patch("map_chat.media.bucket")
    def test_master_read_retry_then_cancel(self, mock_bucket):
        oss = mock_bucket.return_value
        oss.sign_url.return_value = "https://test.invalid/upload"
        buf = BytesIO()
        Image.new("RGB", (32, 32), "red").save(buf, "JPEG")
        data = buf.getvalue()
        digest = sha256(data).hexdigest()
        media = self.call(
            self.r + "media/",
            dict(client_media_id=uid(), mime="image/jpeg", source="album", bytes=len(data), sha256=digest, content_md5=base64.b64encode(md5(data).digest()).decode(), width=32,height=32,quality="standard"),
        )
        oss.head_object.return_value = SimpleNamespace(
            etag="etag", headers={}, content_type="image/jpeg", content_length=len(data)
        )
        oss.get_object.return_value = BytesIO(data)
        oss.get_object.side_effect = OSError("network interruption")
        self.call("media/" + media["media_id"] + "/renew/", {})
        self.call(
            self.msg, dict(public(), kind="image_text", media_ids=[media["media_id"]]), status=409
        )
        item = Media.objects.get()
        process_media(item.pk, item.generation)
        oss.delete_object.assert_not_called()
        oss.put_object.assert_not_called()
        self.assertEqual(Media.objects.get(pk=item.pk).state, "uploaded")
        self.assertFalse(self.call(self.msg)["items"])
        self.call("media/"+media["media_id"]+"/", method="delete")
        process_media(item.pk, item.generation)
        self.assertFalse(self.call(self.msg)["items"])

    def test_avatar_card_is_valid_only_while_shared(self):
        from hiking_routes.models import DestinationBoundary

        boundary = DestinationBoundary.objects.create(
            destination=self.dest,
            revision=1,
            quality="verified",
            reason="test",
            geometry={
                "type": "Polygon",
                "coordinates": [[[110, 30], [111, 30], [111, 31], [110, 31], [110, 30]]],
            },
        )
        self.dest.active_boundary = boundary
        self.dest.save()
        path = self.r + "avatar-shares/"
        lease = self.call(
            path,
            dict(
                client_session_id=uid(),
                takeover=False,
                boundary_revision=1,
                policy_version=1,
                duration_minutes=15,
            ),
        )
        sid = path + lease["session_id"] + "/"
        self.call(
            sid,
            dict(
                generation=lease["generation"],
                seq="1",
                boundary_revision=1,
                sampled_at=now().isoformat(),
                area_key="a:44001:12001",
                accuracy_band="good",
            ),
            "put",
        )
        self.login(self.b)
        aid = self.call(path)["items"][0]["author"]["id"]
        card = self.call(self.r + "authors/" + aid + "/card/")
        self.login(self.a)
        self.call(sid, method="delete")
        self.login(self.b)
        self.call("direct/", dict(contact_token=card["contact_token"]), status=403)


class SocketTests(Base, TransactionTestCase):
    def test_socket(self):
        ticket = self.call("realtime-tickets/", {})
        async_to_sync(self.exercise)(ticket["ticket"])

    async def exercise(self, ticket):
        socket = ApplicationCommunicator(
            Socket.as_asgi(), {"type": "websocket", "path": "/ws/v1/hiking/map-chat/"}
        )

        async def frame(kind, **data):
            await socket.send_input(
                dict(type="websocket.receive", text=json.dumps(dict(type=kind, id=uid(), **data)))
            )

        async def read(kind):
            result = json.loads((await socket.receive_output(timeout=3))["text"])
            self.assertEqual(result["type"], kind)
            validators[kind].validate(result)
            return result

        await socket.send_input(dict(type="websocket.connect"))
        self.assertEqual((await socket.receive_output())["type"], "websocket.accept")
        await frame("auth", ticket=ticket)
        await read("ready")
        rid = str(self.room.uuid)
        await frame("subscribe", room_id=rid, visibility_revision=1, after="0")
        await read("subscribed")
        await sync_to_async(self.login)(self.b)
        await sync_to_async(self.call)(self.msg, public(), status=201)
        event = await read("room.event")
        self.assertNotIn("client_message_id", event["event"]["message"])
        await frame("ping", room_id=rid, after="1")
        await read("pong")
        await socket.send_input(dict(type="websocket.disconnect", code=1000))
        await socket.wait()
