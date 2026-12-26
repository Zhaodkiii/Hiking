"""HTTP contract for the attachment panel and the room it sends to."""

from datetime import timedelta

from django.test import TestCase, override_settings
from django.utils.timezone import now

from hiking_plans.models import Plan
from hiking_routes.models import Destination, DestinationBoundary, Route, RouteFavorite, RouteVersion

from .models import Message, Place, Room
from .test_chat import Base, public, uid


class AttachmentPanelTests(Base, TestCase):
    def setUp(self):
        super().setUp()
        self.dest.active_boundary = DestinationBoundary.objects.create(
            destination=self.dest, revision=1, quality="verified", reason="test",
            geometry={"type": "Polygon", "coordinates": [
                [[110, 30], [111, 30], [111, 31], [110, 31], [110, 30]]
            ]},
        )
        self.dest.save()

    def read(self, path):
        response = self.api.get("/api/v1/hiking/" + path)
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["code"], 0)
        return response.json()["data"]

    def test_mentionable_places_are_sendable_in_this_room_only(self):
        def place(room, status, rank):
            return Place.objects.create(
                room=room, state=status, sort_order=rank, name=f"入口{rank}",
                public_lat=30.5, public_lon=110.5,
            )

        self.assertEqual(self.call(self.r)["places"], [])
        enabled = place(self.room, "enabled", 2)
        active = place(self.room, "active", 1)
        disabled = place(self.room, "disabled", 3)
        other = Destination.objects.create(name="其他地点", region_code="CN", status="published")
        foreign = place(Room.objects.get(destination=other), "active", 1)
        rows = self.call(self.r)["places"]
        self.assertEqual([row["id"] for row in rows], [str(active.uuid), str(enabled.uuid)])
        for row in rows:
            result = self.call(self.msg, dict(public("提到 " + row["name"]), topic_place_id=row["id"]), status=201)
            self.assertEqual(result["message"]["topic"], {"name": row["name"], "id": row["id"]})
        enabled.state = "disabled"
        enabled.save(update_fields=["state"])
        for invalid in (disabled, foreign, enabled):
            self.call(self.msg, dict(public(), topic_place_id=str(invalid.uuid)), status=404)
        self.assertEqual(Message.objects.filter(room=self.room).count(), 2)

    def test_location_attachment_destination_then_coarse_preview(self):
        room = self.call(self.r)
        self.login(None)
        destination = self.read(f"destinations/{room['destination_id']}/")
        self.assertEqual(destination["quality"], "verified")
        self.assertEqual(destination["boundary_revision"], room["boundary_revision"])
        self.assertIsNone(destination["geometry"])
        self.assertTrue(destination["boundary_object"])
        path = self.r + "location-preview/"
        preview = dict(
            area_key="a:44001:12001", accuracy_band="medium",
            sampled_at=now().strftime("%Y-%m-%dT%H:%M:%SZ"), boundary_revision=room["boundary_revision"],
        )
        self.call(path, preview, status=401)
        self.login(self.a)
        token = self.call(path, preview)
        self.assertEqual(set(token), {"level", "label", "preview_id", "expires_at"})
        self.call(path, dict(preview, boundary_revision=2), status=409)
        self.call(path, dict(preview, area_key="a:0:0"), status=422)
        with override_settings(IM_PRESENCE=False):
            self.call(path, preview, status=403)
        self.assertFalse(Message.objects.filter(room=self.room).exists())
        command = public("分享大致位置")
        command.update(
            presence_snapshot=dict(
                identity="onsite", boundary_revision=1, consent_version=1, sampled_at=preview["sampled_at"],
            ),
            location=dict(state="attached", preview_id=token["preview_id"]),
        )
        sent = self.call(self.msg, command, status=201)
        self.login(self.b)
        received = self.call(self.msg)["items"][0]
        self.assertEqual(received["id"], sent["message_id"])
        self.assertEqual(received["location"], {"label": self.dest.name, "level": "destination"})

    def test_attachment_favorites_public_routes_and_plans(self):
        route = Route.objects.create(destination=self.dest, status="published")
        version = RouteVersion.objects.create(
            route=route, title="山顶路线", version_no=1, primary_destination=self.dest,
            distance_m=231, ascent_m=41, geometry=dict(type="MultiLineString", coordinates=[[[110, 30], [110, 31]]]),
        )
        route.published_version = version
        route.save()
        RouteFavorite.objects.create(owner=self.a, route=route)
        start = now() + timedelta(days=1)
        plan = Plan.objects.create(
            organizer=self.a, client_uuid=uid(), title="公开行程", destination=self.dest,
            route_version=version, visibility="public", lifecycle="confirmed", confirmed_at=now(),
            published_at=now(), max_people=9, starts_at=start, meet_at=start, ends_eta=start + timedelta(hours=4),
        )
        self.assertEqual(self.read("me/favorites/")["items"][0]["route"]["id"], str(route.uuid))
        self.login(self.b)
        self.assertEqual(self.read("me/favorites/")["items"], [])
        self.login(None)
        self.assertEqual(self.api.get("/api/v1/hiking/me/favorites/").status_code, 401)
        self.assertEqual(self.read("routes/?limit=30")["items"][0]["version_id"], str(version.uuid))
        self.assertEqual(self.read("plans/")["items"][0]["id"], str(plan.uuid))
        self.login(self.b)
        for resource, title in (
            (dict(type="route", route_id=str(route.uuid), version_id=str(version.uuid)), version.title),
            (dict(type="plan", plan_id=str(plan.uuid)), plan.title),
            (dict(type="destination", destination_id=str(self.dest.uuid)), self.dest.name),
        ):
            command = public()
            command.pop("body")
            command.update(kind="resource", resource=resource)
            sent = self.call(self.msg, command, status=201)
            self.assertEqual(sent["message"]["resource"]["title"], title)
        self.login(None)
        with override_settings(HIKING_CATALOG_AUTHORITY_READY=False):
            response = self.api.get("/api/v1/hiking/routes/?limit=30")
            self.assertEqual(response.status_code, 503)
            self.assertIn("no-store", response["Cache-Control"])
