from datetime import timedelta
from uuid import uuid4
from zoneinfo import ZoneInfo

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from hiking_routes.models import Destination, Route, RouteVersion
from .models import Plan
from .tasks import scan_plan_reminders


BASE = "/api/v1/hiking/"


def finishable_route():
    destination = Destination.objects.create(
        name="武功山验收地点", region_code="CN-JX-PX", status="published",
    )
    route = Route.objects.create(destination=destination, status="published")
    version = RouteVersion.objects.create(
        route=route, version_no=1, title="武功山验收线路", difficulty="moderate", coverage="complete",
        distance_m=2400, geometry={"type": "MultiLineString", "coordinates": [[[114.17, 27.45], [114.18, 27.46]]]},
        primary_destination=destination,
    )
    route.published_version = version
    route.save(update_fields=["published_version"])
    return destination, version


def future_input(destination, version, **overrides):
    now = timezone.now().astimezone(ZoneInfo("Asia/Shanghai"))
    meet = now + timedelta(days=3)
    return {
        "client_uuid": str(uuid4()), "destination_id": str(destination.uuid), "route_version_id": str(version.uuid),
        "title": "周末武功山同行", "timezone": "Asia/Shanghai", "public_meet_area": "东侧服务区域",
        "meet_at": meet.isoformat(), "starts_at": (meet + timedelta(minutes=30)).isoformat(),
        "ends_eta": (meet + timedelta(hours=6)).isoformat(), "signup_ends_at": (meet - timedelta(days=1)).isoformat(),
        "min_people": 2, "max_people": 2, "requirements": "带饮水", "equipment": "徒步鞋",
        "meeting": {"lon": 114.17, "lat": 27.45, "address": "精确地址仅队员可见"},
        **overrides,
    }


def client(user=None):
    instance = APIClient()
    if user is not None:
        instance.force_authenticate(user)
    return instance


class PlanExtrasAcceptance(TestCase):
    def setUp(self):
        users = get_user_model()
        self.organizer = users.objects.create_user(username="extra-organizer")
        self.member = users.objects.create_user(username="extra-member")
        self.other = users.objects.create_user(username="extra-other")
        self.operator = users.objects.create_superuser(username="extra-moderator", password="test-only")
        self.owner = client(self.organizer)
        self.member_api = client(self.member)
        self.other_api = client(self.other)
        self.public = client()
        self.place, self.version = finishable_route()

    def data(self, reply, status=200):
        self.assertEqual(reply.status_code, status, reply.content)
        return reply.json()["data"]

    def post(self, api, path, body=None, key=None):
        return api.post(BASE + path, body or {}, format="json", HTTP_IDEMPOTENCY_KEY=key or str(uuid4()))

    def publish(self, visibility):
        draft = self.data(self.post(self.owner, "plans/", future_input(self.place, self.version)), 201)
        path = f"plans/{draft['id']}/"
        plan = self.data(self.post(self.owner, path + "publish/", {"revision": draft["revision"], "visibility": visibility}))
        return path, plan

    def test_invitation_preview_redemption_approval_announcements_and_report(self):
        path, plan = self.publish("invite")
        self.assertEqual(self.public.get(BASE + path).status_code, 404)
        self.assertEqual(self.other_api.get(BASE + path).status_code, 404)
        end = (timezone.now() + timedelta(days=1)).isoformat()
        key = str(uuid4())
        invite = self.data(self.post(self.owner, path + "invites/", {"expires_at": end}, key), 201)
        self.assertEqual(self.data(self.post(self.owner, path + "invites/", {"expires_at": end}, key), 201), invite)
        self.assertNotIn("token", self.data(self.owner.get(BASE + path + "invites/"))["items"][0])
        preview = self.data(self.post(self.public, "invites/preview/", {"token": invite["token"]}))
        self.assertEqual(preview["title"], plan["title"])
        self.assertNotIn("meeting", preview)
        self.assertNotIn("精确地址", str(preview))
        self.assertEqual(self.data(self.post(self.member_api, "invites/redeem/", {"token": invite["token"]}))["plan_id"], plan["id"])
        application = self.data(self.post(self.member_api, path + "applications/", {
            "itinerary_revision": plan["itinerary_revision"], "rules_accepted": True, "note": "报名备注",
        }), 201)
        self.assertEqual(self.member_api.get(BASE + path + "briefing/").status_code, 404)
        self.assertNotIn("meeting", self.data(self.member_api.get(BASE + path)))
        current = self.data(self.owner.get(BASE + path))
        self.data(self.post(self.owner, path + f"applications/{application['application_id']}/decision/",
                            {"revision": current["revision"], "decision": "approve"}))
        deleted = self.owner.delete(BASE + path + f"invites/{invite['id']}/")
        self.assertEqual(deleted.status_code, 204)
        self.assertEqual(self.post(self.other_api, "invites/redeem/", {"token": invite["token"]}).status_code, 410)
        briefing = self.data(self.member_api.get(BASE + path + "briefing/"))
        self.assertEqual(briefing["meeting"]["address"], "精确地址仅队员可见")
        key = str(uuid4())
        for _ in range(2):
            self.data(self.post(self.owner, path + "announcements/", {"body": "提醒带雨具"}, key), 201)
        self.assertEqual(len(self.data(self.member_api.get(BASE + path + "announcements/"))["items"]), 1)
        self.assertEqual(self.other_api.get(BASE + path + "announcements/").status_code, 404)
        notices = self.data(self.member_api.get(BASE + "me/plan-notifications/?unread=true"))["items"]
        announcement = [row for row in notices if row["kind"] == "announcement"]
        self.assertEqual(len(announcement), 1)
        self.assertNotIn("报名备注", str(notices))
        self.assertEqual(self.post(self.member_api, f"me/plan-notifications/{announcement[0]['id']}/read/").status_code, 204)
        self.assertEqual(self.post(self.other_api, f"me/plan-notifications/{announcement[0]['id']}/read/").status_code, 404)
        report = self.data(self.post(self.member_api, path + "reports/", {"category": "safety", "detail": "需要复核"}), 201)
        self.assertEqual(self.other_api.get(BASE + path + "reports/").json()["data"]["items"], [])
        admin_path = f"/api/admin/v1/hiking-plan-reports/{report['id']}/"
        self.assertEqual(self.member_api.get(admin_path).status_code, 403)
        self.data(client(self.operator).post(admin_path, {"action": "hide", "reason": "运营复核"}, format="json"))
        self.assertEqual(self.member_api.get(BASE + path + "briefing/").status_code, 404)
        self.assertIsNotNone(Plan.objects.get(uuid=plan["id"]).hidden_at)

    def test_block_prohibits_application_and_reminder_is_idempotent(self):
        path, plan = self.publish("public")
        self.assertEqual(self.post(self.owner, "me/blocks/", {"user_id": str(self.member.pk)}).status_code, 204)
        rejected = self.post(self.member_api, path + "applications/", {
            "itinerary_revision": plan["itinerary_revision"], "rules_accepted": True,
        })
        self.assertIn(rejected.status_code, (403, 404), rejected.content)
        self.assertEqual(self.owner.delete(BASE + f"me/blocks/{self.member.pk}/").status_code, 204)
        Plan.objects.filter(uuid=plan["id"]).update(
            meet_at=timezone.now()+timedelta(hours=2), signup_ends_at=timezone.now()-timedelta(minutes=1),
        )
        scan_plan_reminders()
        scan_plan_reminders()
        notices = self.data(self.owner.get(BASE + "me/plan-notifications/"))["items"]
        self.assertEqual([row["kind"] for row in notices], ["awaiting_confirmation"])
