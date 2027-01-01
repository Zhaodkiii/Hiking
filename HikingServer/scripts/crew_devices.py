"""Run via manage.py shell on the local field simulator only. Device IDs in CREW_DEVICES."""
import json
import os
import subprocess
from datetime import timedelta
from pathlib import Path
from uuid import uuid4

from django.conf import settings
from django.contrib.auth import get_user_model
from django.db import transaction
from django.utils.timezone import now
from hiking_plans.models import Plan
from hiking_routes.models import TeamSimulation
from map_chat.models import TeamMember
from map_chat.trail import join
from rest_framework_simplejwt.tokens import AccessToken
from simulator.team import plan_trail

devices = os.environ["CREW_DEVICES"].split()
if (len(set(devices)) != 3 or len(devices) != 3 or not settings.FIELD_SIMULATOR
        or settings.DATABASES["default"]["NAME"] != "hiking_local" or settings.HIKING_OSS_ENV != "dev"):
    raise RuntimeError("Requires three local devices and development storage")


def sim(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True).strip()


caches = [Path(sim("get_app_container", d, "cn.zhaodk.DreamHua", "data")) / "Library/Caches" for d in devices]
template = TeamSimulation.objects.filter(plan__title="武功山徒步计划", enabled=True).latest("pk").plan
trail = plan_trail(template)
if repeat := os.environ.get("CREW_REPEAT"):
    plan = Plan.objects.get(uuid=repeat, title__startswith="武功山三机联测 ", visibility="invite")
    users = [m.user for m in TeamMember.objects.filter(room__plan=plan, revoked_at=None).order_by("user_id")]
    assert len(users) == 3 and all(user.username.startswith("crew_") for user in users)
else:
    with transaction.atomic():
        users = [get_user_model().objects.create_user(username="crew_" + uuid4().hex[:12]) for _ in devices]
        plan = Plan.objects.create(
            organizer=users[0], client_uuid=uuid4(), destination=template.destination,
            route_version=template.route_version, title="武功山三机联测 " + now().strftime("%H%M%S"),
            visibility="invite", lifecycle="confirmed", max_people=3, starts_at=now(),
            ends_eta=now() + timedelta(hours=3), itinerary_revision=1)
        for user in users[1:]:
            join(plan, user)
        assert TeamMember.objects.filter(room__plan=plan, revoked_at=None).count() == 3
print(plan.title, plan.uuid, [u.pk for u in users], flush=True)
for i, (device, user, cache) in enumerate(zip(devices, users, caches)):
    cache.mkdir(exist_ok=True, parents=True)
    descriptor = cache / "crew-device.json"
    descriptor.write_text(json.dumps(dict(endpoint="http://127.0.0.1:18642", token=str(AccessToken.for_user(user)),
                                          plan=str(plan.uuid), slot=i)))
    descriptor.chmod(0o600)
    fixes = [trail.point(2000 + j * 5 + i * 3) for j in range(100)]
    sim("location", device, "start", "--speed=" + str(1.5 + i * 0.15), "--interval=1",
        *[f'{p["lat"]},{p["lon"]}' for p in fixes])
