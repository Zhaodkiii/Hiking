"""HK-27 simulator backend. Each invocation owns an empty, disposable SQLite database."""

import argparse
import json
import os
import secrets
import sys
import tempfile
import threading
import time
from datetime import timedelta
from pathlib import Path
from uuid import uuid4

BASE = "/api/v1/hiking/map-chat/"
ROOT = Path(__file__).resolve().parents[1]


def offline(event, args):
    # This process is a listener only. Even an accidental production setting can't dial out.
    if event == "socket.connect":
        raise PermissionError("Network clients disabled in the HK-27 simulator backend")


def setup(directory):
    sys.addaudithook(offline)
    sys.path.insert(0, str(ROOT))
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"
    os.environ["PYTHON_DOTENV_DISABLED"] = "1"
    from hiking_server import test_settings as settings

    db = directory / "local.sqlite3"
    if db.exists():
        raise SystemExit("Expected a fresh directory")
    settings.DATABASES = {
        "default": dict(
            ENGINE="django.db.backends.sqlite3",
            NAME=db,
            OPTIONS=dict(timeout=20, transaction_mode="IMMEDIATE"),
        )
    }
    settings.ALLOWED_HOSTS = ["127.0.0.1", "testserver"]
    settings.SECRET_KEY = secrets.token_urlsafe(48)
    settings.SIMPLE_JWT.update(SIGNING_KEY=settings.SECRET_KEY, ACCESS_TOKEN_LIFETIME=timedelta(hours=5))
    settings.CACHES = {
        key: dict(BACKEND="django.core.cache.backends.locmem.LocMemCache", LOCATION=key)
        for key in ("default", "map_chat")
    }
    settings.AVATAR_READ_ENABLED = False
    settings.ALIYUN_OSS_BUCKET = settings.ALIYUN_ACCESS_KEY_ID = settings.ALIYUN_ACCESS_KEY_SECRET = ""
    settings.IM_TRAIL_TEAMS = settings.IM_TRAIL_ROUTES = True
    settings.IM_IMAGES = os.environ.get("HK18L_ATTACHMENT_FIXTURE") == "1"
    settings.DEBUG = False
    from django.core.management import call_command
    from django.db import connection

    from hiking_server.asgi import application

    if connection.vendor != "sqlite" or connection.settings_dict["NAME"] != db:
        raise SystemExit("Refusing non-temporary database")
    call_command("migrate", run_syncdb=True, interactive=False, verbosity=0)
    return application


def post(user, path, data, method="post"):
    from rest_framework.test import APIClient
    from rest_framework_simplejwt.tokens import AccessToken

    client = APIClient()
    client.credentials(HTTP_AUTHORIZATION="Bearer " + str(AccessToken.for_user(user)))
    response = getattr(client, method)(
        BASE + path, data, format="json", HTTP_IDEMPOTENCY_KEY=data.get("client_message_id", str(uuid4()))
    )
    if response.status_code >= 400:
        raise RuntimeError(f"Fixture HTTP {response.status_code}")
    return response.json()["data"]


def seed(directory, port, as_leader, recruiting=False):
    from django.conf import settings
    from django.contrib.auth import get_user_model
    from rest_framework_simplejwt.tokens import AccessToken

    from accounts.models import SocialIdentity
    from django.utils.timezone import now
    from hiking_plans.models import Plan, PlanMeeting
    from hiking_routes.geometry import distance
    from hiking_routes.models import (
        Destination,
        DestinationBoundary,
        Route,
        RouteVersion,
    )
    from map_chat.models import Room
    from map_chat.trail import join, new_code

    a, b, c, guide = [
        get_user_model().objects.create_user(username=f"fixture{i}", first_name=name)
        for i, name in enumerate(["山行", "小溪", "阿远", "林间"])
    ]
    for user in (a, b, c, guide):
        SocialIdentity.objects.create(
            user=user,
            provider=SocialIdentity.Provider.EMAIL,
            provider_uid=f"{user.username}@example.invalid",
        )
    from hiking_routes.models import HikingProfile
    for member in (a, b, c, guide):
        HikingProfile.objects.update_or_create(user=member, defaults={"nickname": member.first_name})
    d = Destination.objects.create(
        name="武功山", region_code="CN", center_lon=114.14, center_lat=27.45, status="published"
    )
    d.active_boundary = DestinationBoundary.objects.create(
        destination=d,
        revision=1,
        quality="verified",
        reason="test",
        geometry={
            "type": "Polygon",
            "coordinates": [
                [[114.09, 27.40], [114.19, 27.40], [114.19, 27.50], [114.09, 27.50], [114.09, 27.40]]
            ],
        },
    )
    d.save()
    points = [
        [114.132, 27.443],
        [114.1336, 27.444],
        [114.1351, 27.4451],
        [114.1362, 27.4455],
        [114.1364, 27.4461],
        [114.1372, 27.4472],
        [114.138, 27.448],
        [114.1385, 27.449],
        [114.140, 27.45],
        [114.1409, 27.4508],
        [114.141, 27.4513],
        [114.142, 27.452],
        [114.1438, 27.453],
        [114.1442, 27.454],
        [114.145, 27.455],
        [114.144, 27.456],
        [114.143, 27.457],
        [114.140, 27.458],
        [114.137, 27.456],
        [114.134, 27.4545],
        [114.131, 27.451],
        [114.130, 27.446],
        [114.132, 27.443],
    ]
    r = Route.objects.create(destination=d, status="published")
    v = RouteVersion.objects.create(
        route=r,
        title="金顶环线",
        version_no=1,
        primary_destination=d,
        distance_m=round(sum(distance(x, y) for x, y in zip(points, points[1:]))),
        difficulty="moderate",
        route_type="loop",
        ascent_m=520,
        estimated_duration_s=10800,
        coverage="partial",
        geometry=dict(type="MultiLineString", coordinates=[points[:13], points[13:]]),
    )
    r.published_version = v
    r.save()
    leader, other = (a, b) if as_leader else (b, a)
    def create_plan(owner, title, *, route=None, public=False, capacity=6):
        start = now() + timedelta(hours=1)
        plan = Plan.objects.create(
            organizer=owner, client_uuid=uuid4(), destination=d, title=title,
            starts_at=start, meet_at=start, signup_ends_at=start, ends_eta=start + timedelta(days=1),
            lifecycle="confirmed", visibility="public" if public else "invite", join_state="open",
            published_at=now(), confirmed_at=now(), max_people=capacity,
            route_version=route, route_revision=int(route is not None),
        )
        new_code(plan)
        return plan

    team = create_plan(leader, "云海小队", route=v, public=recruiting, capacity=8)
    PlanMeeting.objects.create(plan=team, address="游客中心")
    join(team, other)
    join(team, c)
    from hiking_plans.extras_models import PlanNotification
    PlanNotification.objects.create(recipient=a, plan=team, kind="updated", plan_revision=team.revision)
    room = Room.objects.get(plan=team)
    for u, msg in [(b, "我在观景台"), (c, "马上到"), (b, "在岔路等你")]:
        post(u, f"rooms/{room.uuid}/messages/", dict(kind="text", client_message_id=str(uuid4()), body=msg))
    post(
        c,
        f"rooms/{Room.objects.get(destination=d).uuid}/messages/",
        dict(
            kind="text",
            client_message_id=str(uuid4()),
            body="山顶有风，记得带外套",
            presence_snapshot=dict(identity="unknown"),
            location=dict(state="omitted"),
        ),
    )
    nearby = create_plan(guide, "金顶日出队", route=v)
    groups = [
        (team, room, [(b, 114.1409, 27.4508), (c, 114.1385, 27.449)], False),
        (nearby, Room.objects.get(plan=nearby), [(guide, 114.138, 27.453)], True),
    ]
    leases = {}
    for group in groups:
        update_positions(*group, leases)
    # One private teammate shares stats and the reference route. The other
    # grants position only. This local fixture never contacts object storage.
    from hiking_records.models import HikingActivity
    HikingActivity.objects.create(
        uuid=uuid4(), owner=b, live_team_session=leases[b]["session_id"], live_at=now(),
        live_summary={"stats": dict(status="recording", distance=2450, seconds=2847, ascent=178,
            altitude=1328, route=v.title, reference=str(v.uuid), count=0, photos=[])},
    )
    items = post(a, "avatar-shares/nearby/", dict(lat=27.45, lon=114.14), "get")["items"]
    if not any(item["avatar"]["team"]["plan_id"] == str(nearby.uuid) for item in items):
        raise RuntimeError("Nearby discovery fixture is unavailable")
    info = dict(
        nearby_plan=str(nearby.uuid),
        nearby_account=guide.pk,
        account=a.pk,
        peer_account=b.pk,
        teammate_session=leases[b]["session_id"],
        plan=str(team.uuid),
        room=str(room.uuid),
        destination=str(d.uuid),
        place=str(Room.objects.get(destination=d).uuid),
        route=str(v.uuid),
        base_url=f"http://127.0.0.1:{port}/api/v1/hiking/",
        latitude=27.45,
        longitude=114.14,
    )
    if os.environ.get("HK31_PLANS_FIXTURE") == "1" or os.environ.get("HK18L_ATTACHMENT_FIXTURE") == "1":
        # The team route intentionally has a gap. Published plans require a complete route.
        full = Route.objects.create(destination=d, status="published")
        full_version = RouteVersion.objects.create(
            route=full, version_no=1, primary_destination=d, title="金顶完整环线",
            coverage="complete", distance_m=v.distance_m, difficulty="moderate",
            route_type="loop", ascent_m=520, estimated_duration_s=10800,
            geometry=dict(type="MultiLineString", coordinates=[points]),
        )
        full.published_version = full_version
        full.save(update_fields=["published_version"])
        info["plan_route"] = str(full_version.uuid)
        if os.environ.get("HK18L_ATTACHMENT_FIXTURE") == "1":
            from hiking_routes.models import RouteFavorite
            RouteFavorite.objects.create(owner=a, route=full)
            create_plan(guide, "金顶云海徒步", route=full_version, public=True, capacity=8)
    if os.environ.get("HK18K_ARCHIVE_FIXTURE") == "1":
        viewer, sender, empty = [
            get_user_model().objects.create_user(username=f"archive{i}", first_name=name)
            for i, name in enumerate(["小鹿", "云杉", "小禾"])
        ]
        for actor in (viewer, sender, empty):
            SocialIdentity.objects.create(
                user=actor, provider=SocialIdentity.Provider.EMAIL,
                provider_uid=f"{actor.username}@example.invalid",
            )
        for title, last in (("西海岸徒步小队", "今天辛苦啦，大家早点休息！"), ("金顶日出队", "下次一起去看云海吧！")):
            ended = create_plan(viewer, title)
            join(ended, sender)
            chat = Room.objects.get(plan=ended)
            for msg in ("大家都到家了吗？", "今天的风景真不错。", "照片已经整理好了。", last):
                post(sender, f"rooms/{chat.uuid}/messages/",
                     dict(kind="text", client_message_id=str(uuid4()), body=msg))
            post(viewer, f"plan-live/{ended.uuid}/", dict(action="end"))
        info.update(archive_account=viewer.pk, empty_account=empty.pk)
        (directory / "archive-token").write_text(str(AccessToken.for_user(viewer)))
        (directory / "empty-token").write_text(str(AccessToken.for_user(empty)))
    (directory / "token").write_text(str(AccessToken.for_user(a)))
    (directory / "peer-token").write_text(str(AccessToken.for_user(b)))
    (directory / "nearby-token").write_text(str(AccessToken.for_user(guide)))
    # This isolated server cannot sign OSS requests. Supply exactly the GeoJSON
    # bytes referenced by the fixture's catalog to the simulator's local cache.
    info["geometry"] = [
        {"kind": "boundary" if "/boundary/" in key else "track",
         "digest": Path(key).stem, "geojson": raw.decode("utf-8")}
        for key, raw in settings.HIKING_TEST_GEO_STORE.items()
    ]
    (directory / "info").write_text(json.dumps(info, indent=2))
    return groups, leases


def update_positions(team, room, peers, visible, leases):
    from django.utils.timezone import now

    root = f"teams/{team.uuid}/live/"
    room.refresh_from_db()
    if room.state != "open":
        return
    for u, x, y in peers:
        try:
            if u not in leases:
                leases[u] = post(
                    u,
                    root,
                    dict(
                        takeover=True,
                        policy_version=1,
                        client_session_id=str(uuid4()),
                        member_revision=room.member_revision,
                        itinerary_revision=1,
                    ),
                )
            lease = leases[u]
            post(
                u,
                root + lease["session_id"] + "/",
                dict(
                    generation=lease["generation"],
                    seq=str(int(time.time())),
                    sampled_at=now().isoformat(),
                    member_revision=room.member_revision,
                    point=dict(lon=x, lat=y),
                    accuracy_m=8,
                ),
                "put",
            )
            if visible and not lease.get("visible"):
                post(u, f"plan-live/{team.uuid}/", dict(action="map_visibility", map_visible=True))
                lease["visible"] = True
            if visible:
                from map_chat.models import Room
                url = f"rooms/{Room.objects.get(destination_id=team.destination_id).uuid}/avatar-shares/"
                if "avatar" not in lease:
                    lease["avatar"] = post(u, url, dict(takeover=True, policy_version=1,
                        client_session_id=str(uuid4()), boundary_revision=1))
                avatar = lease["avatar"]
                post(u, url + avatar["session_id"] + "/", dict(generation=avatar["generation"],
                     seq=str(int(time.time())), sampled_at=now().isoformat(), boundary_revision=1,
                     point=dict(lon=x, lat=y), accuracy_band="good"), "put")
        except RuntimeError:
            leases.pop(u, None)


def refresh(groups, leases, stop):
    from django.db import close_old_connections

    while not stop.wait(10):
        for group in groups:
            update_positions(*group, leases)
        close_old_connections()
    close_old_connections()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", default=18947, type=int)
    parser.add_argument("--leader", action="store_true", help="Start as team leader instead of member")
    parser.add_argument("--recruiting", action="store_true", help="List the team on today's public calendar")
    args = parser.parse_args()
    port = args.port
    if not 1024 <= port <= 65535:
        parser.error("Use an unprivileged TCP port")
    import uvicorn

    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="hiking-hk27-") as tmp:
        directory = Path(tmp)
        app = setup(directory)
        stop = threading.Event()
        worker = threading.Thread(
            target=refresh, args=(*seed(directory, port, args.leader, args.recruiting), stop), daemon=True
        )
        worker.start()
        print(f"HK-27 info: {directory / 'info'}\nHK-27 token file: {directory / 'token'}", flush=True)
        print(f"HK-27 peer token file: {directory / 'peer-token'}", flush=True)
        try:
            uvicorn.run(
                app,
                host="127.0.0.1",
                port=port,
                access_log=False,
                lifespan="off",
                proxy_headers=False,
                loop="asyncio",
            )
        finally:
            stop.set()
            worker.join(timeout=5)


if __name__ == "__main__":
    main()
