import asyncio
import json
import os
from datetime import timedelta
from unittest import skipUnless

from asgiref.sync import async_to_sync, sync_to_async
from asgiref.testing import ApplicationCommunicator
from django.contrib.auth import get_user_model
from django.test import TransactionTestCase
from django.utils.timezone import now

from hiking_plans.models import Participant

from .models import Author, Block, Room, TeamMember
from .sharing import CACHE, _index, _owner
from .socket import Socket, validators
from .test_chat import Base, uid


class PositionSocketTests(Base, TransactionTestCase):
    def test_two_hikers(self):
        team = self.live_plan()
        self.detail = "plan-live/" + team["plan_id"] + "/"
        self.rid = team["room_id"]
        self.root = "teams/" + team["plan_id"] + "/live/"
        self.login(self.c)
        self.call("realtime-tickets/", {"room_id": self.rid}, status=403)
        self.login(self.b)
        self.call("plan-live/join/", {"code": team["code"], "action": "apply"})
        self.login(self.a)
        pending = self.call(self.detail)["requests"][0]
        self.rev = self.call(
            self.detail, {"action": "approve", "target_id": pending["id"]}
        )["member_revision"]
        async_to_sync(self.exercise)()

    def ticket(self, user):
        self.login(user)
        return self.call("realtime-tickets/", {"room_id": self.rid})["ticket"]

    def upload(self, user, lon):
        self.login(user)
        lease = self.call(
            self.root,
            {
                "takeover": False,
                "policy_version": 1,
                "client_session_id": uid(),
                "member_revision": self.rev,
                "itinerary_revision": 1,
            },
        )
        self.assertEqual(lease["interval_seconds"], 60)
        path = self.root + lease["session_id"] + "/"
        self.call(
            path,
            {
                "generation": lease["generation"],
                "seq": "1",
                "sampled_at": now().isoformat(),
                "member_revision": self.rev,
                "point": {"lon": lon, "lat": 30},
                "accuracy_m": 10,
            },
            "put",
        )
        return path

    async def read(self, socket, kind):
        message = json.loads((await socket.receive_output(timeout=35))["text"])
        validators[kind].validate(message)
        return message

    async def connect(self, account):
        socket = ApplicationCommunicator(
            Socket.as_asgi(), {"type": "websocket", "path": "/ws/v1/hiking/map-chat/"}
        )
        await socket.send_input({"type": "websocket.connect"})
        self.assertEqual((await socket.receive_output())["type"], "websocket.accept")
        auth = {
            "type": "auth",
            "id": uid(),
            "ticket": await sync_to_async(self.ticket)(account),
            "positions_only": True,
        }
        await socket.send_input({"type": "websocket.receive", "text": json.dumps(auth)})
        self.assertNotIn("private_revision", await self.read(socket, "ready"))
        return socket

    async def expect(self, socket, longitudes):
        frame = await self.read(socket, "team.positions")
        self.assertEqual(frame["room_id"], self.rid)
        self.assertFalse(frame["more"])
        if frame["reset"]:
            socket.points = {}
        for sid in frame["removed"]:
            socket.points.pop(sid, None)
        if not frame["reset"]:
            self.assertLessEqual(len(frame["positions"]["items"]), 1)
        for row in frame["positions"]["items"]:
            socket.points[row["session_id"]] = row["point"]["lon"]
        self.assertEqual(sorted(socket.points.values()), longitudes)

    async def close(self, socket):
        await socket.send_input({"type": "websocket.disconnect", "code": 1000})
        await socket.wait()

    async def exercise(self):
        a, b = await self.connect(self.a), await self.connect(self.b)
        for socket in (a, b):
            await self.expect(socket, [])
        await sync_to_async(self.upload)(self.a, 110)
        for socket in (a, b):
            await self.expect(socket, [110])
        path = await sync_to_async(self.upload)(self.b, 111)
        for socket in (a, b):
            await self.expect(socket, [110, 111])
        ping = {"type": "ping", "id": uid(), "room_id": self.rid}
        await a.send_input({"type": "websocket.receive", "text": json.dumps(ping)})
        await self.read(a, "pong")
        await self.close(a)
        block = await sync_to_async(Block.objects.create)(actor=self.a, target=self.b)
        a = await self.connect(self.a)
        await self.expect(a, [110])
        await self.close(a)
        await sync_to_async(block.delete)()
        a = await self.connect(self.a)
        await self.expect(a, [110, 111])
        await sync_to_async(self.login)(self.b)
        await sync_to_async(self.call)(path, method="delete")
        for socket in (a, b):
            await self.expect(socket, [110])
        await sync_to_async(self.call)(self.detail, {"action": "leave"})
        await self.read(b, "access.revoked")
        await self.expect(a, [])
        await self.close(a)
        await self.close(b)

    def setup_destination(self):
        from hiking_routes.models import DestinationBoundary

        self.dest.active_boundary = DestinationBoundary.objects.create(
            destination=self.dest,
            revision=1,
            quality="verified",
            reason="test",
            geometry={
                "type": "Polygon",
                "coordinates": [
                    [[110, 30], [111, 30], [111, 31], [110, 31], [110, 30]]
                ],
            },
        )
        self.dest.save()
        self.rid = str(self.room.uuid)

    def test_destination_shows_only_coarse_peer(self):
        self.setup_destination()
        async_to_sync(self.destination)()

    async def destination(self):
        socket = await self.connect(self.b)
        first = await self.read(socket, "avatar.positions")
        self.assertTrue(first["reset"])
        self.assertEqual(first["avatars"]["items"], [])
        path, lease = await sync_to_async(self.upload_avatar)()
        frame = await self.read(socket, "avatar.positions")
        self.assertFalse(frame["reset"])
        (row,) = frame["avatars"]["items"]
        self.assertIn("center", row)
        self.assertNotIn("point", row)
        await sync_to_async(self.call)(path, method="delete")
        self.assertEqual(
            (await self.read(socket, "avatar.positions"))["removed"],
            [lease["session_id"]],
        )
        await self.close(socket)

    def participants(self, prefix, count):
        # MySQL bulk_create does not populate auto-increment PKs on the returned objects.
        model = get_user_model()
        names = [f"{prefix}-{i}" for i in range(count)]
        model.objects.bulk_create([model(username=name) for name in names])
        saved = model.objects.in_bulk(names, field_name="username")
        return [saved[name] for name in names]

    def large_team(self):
        team = self.live_plan(max_people=1000)
        self.rid = team["room_id"]
        self.root = "teams/" + team["plan_id"] + "/live/"
        room = Room.objects.get(uuid=self.rid)
        self.rev = room.member_revision
        users = self.participants("hiker", 999)
        Participant.objects.bulk_create(
            [
                Participant(
                    plan=room.plan,
                    user=u,
                    status="accepted",
                    requested_at=now(),
                    confirmed_revision=room.plan.itinerary_revision,
                )
                for u in users
            ]
        )
        TeamMember.objects.bulk_create(
            [
                TeamMember(
                    room=room,
                    user=u,
                    membership_epoch=1,
                    visible_from_seq=1,
                    itinerary_revision=room.plan.itinerary_revision,
                )
                for u in users
            ]
        )
        Author.objects.bulk_create([Author(room=room, user=u) for u in users])
        self.assertEqual(
            len(self.call("plan-live/" + team["plan_id"] + "/")["members"]), 1000
        )
        return room, [self.a, *users]

    def test_thousand_points_chunk_and_single_change(self):
        from unittest.mock import patch

        from rest_framework.renderers import JSONRenderer

        from .sharing import position_changes
        from .socket import position_frames

        room, users = self.large_team()
        stamp = now()
        expiry = stamp + timedelta(seconds=120)
        index = {}
        with patch.object(CACHE, "_max_entries", 12000):
            for user in users:
                sid = uid()
                index[sid] = expiry.timestamp()
                CACHE.set(_owner("team", user.pk), sid, 120)
                CACHE.set(
                    "im:point:" + sid,
                    {
                        "session_id": sid,
                        "uid": user.pk,
                        "room_rev": room.revision,
                        "version": self.rev,
                        "sampled_at": stamp,
                        "expires_at": expiry,
                        "point": {"lon": 110, "lat": 30},
                        "accuracy_m": 5,
                    },
                    120,
                )
            CACHE.set(_index(room, "team"), index, 120)
            _, page, reset, removed, state = position_changes(room, self.a, None)
            frames = list(position_frames(page, reset, removed, "positions"))
            self.assertGreater(len(frames), 1)
            self.assertEqual(sum(len(f["positions"]["items"]) for f in frames), 1000)
            for i, frame in enumerate(frames):
                self.assertEqual(frame["more"], i < len(frames) - 1)
                self.assertEqual(frame["reset"], i == 0)
                payload = dict(
                    type="team.positions", room_id=self.rid, id=uid(), **frame
                )
                wire = JSONRenderer().render(payload)
                self.assertLessEqual(len(wire), 65536)
                validators["team.positions"].validate(json.loads(wire))
            index[sid] += 1
            CACHE.set(_index(room, "team"), index, 120)
            _, delta, reset, removed, _ = position_changes(room, self.a, state)
            self.assertFalse(reset)
            self.assertEqual(removed, [])
            self.assertEqual([row["session_id"] for row in delta["items"]], [sid])

    @skipUnless(
        os.environ.get("HK_POSITION_FANOUT") == "1", "opt-in 1000 ASGI connections"
    )
    def test_thousand_subscribers(self):
        from unittest.mock import patch

        _, users = self.large_team()
        with patch.object(CACHE, "_max_entries", 12000):
            async_to_sync(self.fanout)(users)

    async def fanout(self, users, avatar=False):
        sockets = []
        try:
            for i in range(0, len(users), 50):
                batch = await asyncio.gather(
                    *(self.connect(u) for u in users[i : i + 50])
                )
                sockets.extend(batch)
                if avatar:
                    await asyncio.gather(*(self.expect_avatar(s, 0) for s in batch))
                else:
                    await asyncio.gather(*(self.expect(s, []) for s in batch))
            self.assertEqual(len(sockets), 1000)
            if avatar:
                await sync_to_async(self.upload_avatar)()
                await asyncio.gather(*(self.expect_avatar(s, 1) for s in sockets))
            else:
                await sync_to_async(self.upload)(self.a, 110)
                await asyncio.gather(*(self.expect(s, [110]) for s in sockets))
        finally:
            await asyncio.gather(*(self.close(s) for s in sockets))

    def upload_avatar(self):
        self.login(self.a)
        path = self.r + "avatar-shares/"
        lease = self.call(
            path,
            {
                "takeover": False,
                "policy_version": 1,
                "client_session_id": uid(),
                "boundary_revision": 1,
            },
        )
        self.assertEqual(lease["interval_seconds"], 60)
        path += lease["session_id"] + "/"
        self.call(
            path,
            {
                "generation": lease["generation"],
                "seq": "1",
                "sampled_at": now().isoformat(),
                "boundary_revision": 1,
                "point": {"lon": 110.003456, "lat": 30.004321},
                "accuracy_band": "good",
            },
            "put",
        )
        return path, lease

    @skipUnless(
        os.environ.get("HK_POSITION_FANOUT") == "1", "opt-in 1000 ASGI connections"
    )
    def test_thousand_destination_subscribers(self):
        from unittest.mock import patch

        self.setup_destination()
        users = self.participants("viewer", 1000)
        with patch.object(CACHE, "_max_entries", 12000):
            async_to_sync(self.fanout)(users, avatar=True)

    async def expect_avatar(self, socket, count):
        frame = await self.read(socket, "avatar.positions")
        self.assertEqual(len(frame["avatars"]["items"]), count)
        for row in frame["avatars"]["items"]:
            self.assertIn("center", row)
            self.assertNotIn("point", row)

    def test_batch_delivers_latest_and_removals(self):
        room, users = self.large_team()
        # Exercise the actual trailing-edge timer with multiple changes in one window.
        deadline = (now() + timedelta(seconds=100)).timestamp()
        CACHE.set(_index(room, "team"), {uid(): deadline for _ in range(33)}, 100)
        async_to_sync(self.batch)(users)

    async def batch(self, users):
        socket = await self.connect(self.a)
        await self.expect(socket, [])
        await sync_to_async(self.upload)(users[1], 110)
        path = await sync_to_async(self.upload)(users[2], 111)
        await sync_to_async(self.call)(path, method="delete")
        await self.expect(socket, [110])
        await self.close(socket)
