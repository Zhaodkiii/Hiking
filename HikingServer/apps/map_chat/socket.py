"""User and single-room subscriptions. Nothing secret appears in the request URL."""

import asyncio
import hashlib
import json
import secrets
from datetime import datetime, timedelta, timezone
from pathlib import Path
from uuid import uuid4

from channels.db import database_sync_to_async
from channels.generic.websocket import AsyncWebsocketConsumer
from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.cache import caches
from django.utils.timezone import now
from jsonschema import Draft202012Validator, FormatChecker
from rest_framework.exceptions import AuthenticationFailed
from rest_framework.renderers import JSONRenderer

from accounts.services.device_session_service import DeviceSessionService
from accounts.services.web_session_service import WebSessionService

from .photo_timing import mark as photo_mark
from .core import Failure, fail, get_room, prefs
from .messages import event_for
from .models import Event, Inbox, PrivateChange
from .urls import spec

SOCKET_PATH = "/ws/v1/hiking/map-chat/"
schema = json.loads(Path(__file__).with_name("ws.schema.json").read_text())
schema["components"] = spec["components"]
validators = {
    v["properties"]["type"]["const"]: Draft202012Validator(
        {**v, "components": schema["components"]}, format_checker=FormatChecker()
    )
    for v in schema["oneOf"]
}


def ticket_key(raw):
    return "ticket:" + hashlib.sha256(raw.encode()).hexdigest()


def ticket(request, body):
    rid = body.get("room_id")
    if rid:
        rid = str(get_room(request.user, rid).uuid)
    raw = secrets.token_urlsafe(40)
    claims = DeviceSessionService._claims_from_validated_token(request.auth or {})
    # Only session claims needed for revalidation, never a reusable Bearer token.
    claims = {
        k: claims[k]
        for k in (
            "exp",
            "device_session_id",
            "web_session_id",
            "session_class",
            "session_version",
            "bundle_id",
            "device_id",
            "user_id",
            "web_session_version",
        )
        if k in claims
    }
    caches["map_chat"].set(ticket_key(raw), (request.user.pk, rid, claims), 30)
    return dict(ticket=raw, expires_at=now() + timedelta(seconds=30), socket_path=SOCKET_PATH)


def consume_ticket(raw):
    cache = caches["map_chat"]
    key = ticket_key(raw)
    data = cache.get(key)
    if not data or not cache.add(key + ":spent", 1, timeout=35):
        fail("TICKET_EXPIRED", 401)
    cache.delete(key)
    return data


def position_frames(page, reset, removed, field):
    """Keep each frame below the 64 KiB transport limit, even for long avatar URLs."""
    base = {k: v for k, v in page.items() if k != "items"}
    renderer = JSONRenderer()
    size, rows = 0, []
    while len(removed) > 1000 or (removed and page["items"]):
        yield {field: dict(base, items=[]), "reset": reset, "more": True, "removed": removed[:1000]}
        reset, removed = False, removed[1000:]
    for row in page["items"]:
        length = len(renderer.render(row)) + 1
        if rows and size + length > 60000:
            yield {field: dict(base, items=rows), "reset": reset, "more": True, "removed": []}
            reset, size, rows = False, 0, []
        rows.append(row)
        size += length
    yield {field: dict(base, items=rows), "reset": reset, "more": False, "removed": removed}


class Socket(AsyncWebsocketConsumer):
    async def connect(self):
        if self.scope.get("query_string") or not settings.IM_ENABLED:
            await self.close(code=4400)
            return
        self.positions_only = False
        self.position_state = None
        self.pending_batches = set()
        self.inboxes = set()
        self.uid = self.rid = self.version = None
        self.expiry = now() + timedelta(seconds=5)
        self.last = now()
        await self.accept()
        self.timer = asyncio.create_task(self.watch())

    async def watch(self):
        while True:
            await asyncio.sleep(5 if not self.uid else 15)
            if not self.uid or now() - self.last > timedelta(seconds=55):
                await self.close(code=4408)
                return
            try:
                await self.check(self.rid)
            except Failure as exc:
                await self.revoke(exc)
                return

    async def disconnect(self, code):
        if not hasattr(self,"timer"):
            return
        self.timer.cancel()
        for pending in self.pending_batches:
            pending.cancel()
        for group in self.inboxes:
            await self.channel_layer.group_discard(group, self.channel_name)
        if self.uid:
            await self.channel_layer.group_discard(f"u.{self.uid}", self.channel_name)
        await self.leave()

    @database_sync_to_async
    def inbox_groups(self):
        return {
            f"i.{rid}"
            for rid in Inbox.objects.filter(user_id=self.uid, room__type="destination")
            .order_by("-pinned", "-updated_at")
            .values_list("room__uuid", flat=True)[:50]
        }

    @database_sync_to_async
    def private_revision(self):
        head = PrivateChange.objects.filter(user_id=self.uid).order_by("-pk").values_list("pk", flat=True).first()
        return str(head or 0)

    async def join_inboxes(self):
        groups = await self.inbox_groups()
        for group in self.inboxes - groups:
            await self.channel_layer.group_discard(group, self.channel_name)
        for group in groups - self.inboxes:
            await self.channel_layer.group_add(group, self.channel_name)
        self.inboxes = groups

    async def leave(self):
        if self.rid:
            await self.channel_layer.group_discard(f"r.{self.rid}", self.channel_name)
            self.rid = None

    async def revoke(self, exc):
        # Expiry of a socket ticket is not a room-membership revocation.
        # Closing alone lets clients refresh credentials and resume the feed.
        if self.rid and not (exc.status == 401 and self.expiry <= now()):
            await self.frame("access.revoked", room_id=self.rid)
        await self.close(code={401: 4401, 410: 4409}.get(exc.status, 4403))

    async def frame(self, event_type, **data):
        data.setdefault("id", str(uuid4()))
        data["type"] = event_type
        payload = JSONRenderer().render(data)
        if len(payload) > 65536:
            return await self.frame("resync_required", room_id=self.rid, reason="OVERSIZE")
        await self.send(text_data=payload.decode())

    @database_sync_to_async
    def check(self, rid=None, version=None, after=None, seq=None, *, positions=False):
        account = get_user_model().objects.filter(pk=self.uid, is_active=True).first()
        if not settings.IM_ENABLED or not account or self.expiry <= now():
            fail("AUTH_REQUIRED", 401)
        service = (
            WebSessionService
            if WebSessionService.claims_require_web_session(self.claims)
            else DeviceSessionService
        )
        try:
            service.validate_access_claims(user=account, validated_token=self.claims)
        except AuthenticationFailed:
            fail("AUTH_REQUIRED", 401)
        if rid is None:
            return {}
        if self.bound and self.bound != rid:
            fail("ROOM_UNAVAILABLE", 403)
        room = get_room(account, rid)
        if positions:
            from .sharing import position_changes
            return position_changes(room, account, self.position_state)
        revision = prefs(account).visibility_revision
        if (version is not None and revision != version) or (
            after is not None and not room.min_after <= int(after) <= room.last_seq
        ):
            fail("CURSOR_EXPIRED", 410)
        if seq is not None:
            event = Event.objects.filter(room=room, seq=seq).first()
            projected = event_for(event, room, account) if event else None
            if projected:
                return dict(room_id=rid, event=projected, visibility_revision=revision)
            return {}
        return dict(room_id=rid, watermark=str(room.last_seq), visibility_revision=revision)

    async def receive(self, text_data=None, bytes_data=None):
        if not text_data or len(text_data.encode()) > 65536:
            return await self.close(code=4400)
        try:
            data = json.loads(text_data)
            kind = data.get("type")
            if kind not in ("auth", "ping", "subscribe", "unsubscribe") or not validators[kind].is_valid(
                data
            ):
                return await self.close(code=4400)
            self.last = now()
            rid = data.get("room_id")
            if not self.uid:
                if kind != "auth":
                    return await self.close(code=4401)
                self.uid, self.bound, self.claims = await database_sync_to_async(consume_ticket)(
                    data["ticket"]
                )
                self.expiry = min(
                    now() + timedelta(hours=1),
                    datetime.fromtimestamp(self.claims.get("exp", now().timestamp() + 3600), timezone.utc),
                )
                self.positions_only = data.get("positions_only", False)
                await self.check()
                await self.channel_layer.group_add(f"u.{self.uid}", self.channel_name)
                # Join before sampling so a concurrent write is either in the head
                # or queued as personal.changed on this connection.
                hints = {}
                if self.positions_only:
                    if not self.bound:
                        fail("ROOM_UNAVAILABLE", 403)
                    await self.check(self.bound)
                    self.rid = self.bound
                    await self.channel_layer.group_add(f"r.{self.rid}", self.channel_name)
                else:
                    await self.join_inboxes()
                    hints["private_revision"] = await self.private_revision()
                await self.frame(
                    "ready",
                    id=data["id"],
                    connection_id=str(uuid4()),
                    expires_at=self.expiry,
                    heartbeat_seconds=25,
                    **hints,
                )
                if self.positions_only:
                    await self.send_positions()
                return
            if self.positions_only and kind != "ping":
                return await self.close(code=4400)
            if kind == "subscribe":
                await self.leave()
                await self.check(rid, data["visibility_revision"], data["after"])
                await self.channel_layer.group_add(f"r.{rid}", self.channel_name)
                self.rid = rid
                self.version = data["visibility_revision"]
                result = await self.check(rid, self.version, data["after"])
                return await self.frame("subscribed", id=data["id"], **result)
            if kind == "unsubscribe" and rid == self.rid:
                await self.leave()
                return await self.frame("unsubscribed", id=data["id"], room_id=rid)
            if kind == "ping" and rid == self.rid:
                result = await self.check(rid, self.version, data.get("after"))
                result.pop("visibility_revision", None)
                return await self.frame("pong", id=data["id"], server_time=now(), **result)
            await self.close(code=4400)
        except (ValueError, TypeError, AttributeError, RecursionError):
            await self.close(code=4400)
        except Failure as exc:
            await self.revoke(exc)

    async def send_positions(self):
        kind, page, reset, removed, state = await self.check(self.rid, positions=True)
        name, field = ("team.positions", "positions") if kind == "team" else ("avatar.positions", "avatars")
        for part in position_frames(page, reset, removed, field):
            await self.frame(name, room_id=self.rid, **part)
        self.position_state = state

    async def flush_positions(self, event):
        # Dispatch on the normal consumer queue to serialize deltas with revocations.
        try:
            await self.send_positions()
        except Failure as exc:
            await self.revoke(exc)

    async def wake_positions(self, delay):
        await asyncio.sleep(delay)
        await self.channel_layer.send(self.channel_name, {"type": "flush.positions"})

    async def im_frame(self, event):
        data = event["payload"].copy()
        kind = data.pop("type")
        rid = data.get("room_id")
        delay = data.pop("batch_delay", 0)
        try:
            if self.positions_only:
                if rid == self.rid and kind in {"team.position_changed", "avatar.changed"}:
                    if delay:
                        # Adjacent windows may overlap due to delivery jitter.
                        pending = asyncio.create_task(self.wake_positions(delay))
                        self.pending_batches.add(pending)
                        pending.add_done_callback(self.pending_batches.discard)
                    else:
                        await self.send_positions()
                elif (rid == self.rid and kind in {"room.closed", "access.revoked"}) or kind in {
                    "permission.changed", "relationship.changed"
                }:
                    self.position_state = None
                    await self.send_positions()
                return
            if kind in ("notice.changed","notice.removed","counter.changed","policy.changed","endpoint.revoked"):
                if self.bound:
                    return
                await self.check()
            elif kind == "room.event":
                if self.rid != rid:
                    return
                data = await self.check(rid, self.version, seq=data["seq"])
                if not data:
                    return
            elif kind in {"access.revoked", "room.closed", "permission.changed", "relationship.changed"}:
                await self.check()
            else:
                await self.check(rid)
            if kind == "inbox.changed" and rid and "i." + rid not in self.inboxes:
                await self.join_inboxes()
            await self.frame(kind, **data)
            if kind == "room.event" and data.get("event", {}).get("kind") == "message.published":
                photo_mark("socket_write", data["event"].get("subject_id"))
        except Failure as exc:
            await self.revoke(exc)
