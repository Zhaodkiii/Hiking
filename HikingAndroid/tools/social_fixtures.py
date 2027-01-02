"""Social QA through the actual REST views, scoped to demo_server's disposable SQLite DB."""
from datetime import timedelta
from pathlib import Path
from uuid import uuid4


def seed():
    from django.conf import settings
    from django.contrib.auth import get_user_model
    from django.db import connection
    from django.core.cache.backends.locmem import LocMemCache
    from django.core.cache import caches
    from accounts.models import SocialIdentity
    from accounts.services.identity_scope_service import IdentityScopeService
    from hiking_routes.models import Destination, HikingProfile
    from hiking_plans.outings import today, instant
    from map_chat.models import Room
    from rest_framework.test import APIClient

    db = Path(connection.settings_dict["NAME"])
    phones = ["+8613800000000", "+8613800000001"]
    if not (settings.SETTINGS_MODULE == "hiking_server.settings.testing"
            and connection.vendor == "sqlite" and db.name == "qa.sqlite3"
            and db.parent.name.startswith("ontrail-android-")
            and all(isinstance(caches[k], LocMemCache) for k in ("default", "map_chat"))
            and settings.OTP_WHITELIST_PHONES == phones
            and not settings.PUSH_EXTERNAL_ENABLED):
        raise RuntimeError("Run tools/demo_server.py --fixtures with the isolated test settings")

    place = Destination.objects.get(seed_key="demo-wugongshan")
    scope = IdentityScopeService.resolve("cn.zhaodk.DreamHua")
    people = []
    looks = ["00023", "12211", "21332", "21100", "20432", "10500", "00123"]

    def hiker(name, style):
        i = len(people)
        user = get_user_model().objects.create_user(username=f"qa-hiker-{i}", first_name=name)
        if i < len(phones):
            SocialIdentity.objects.create(
                provider=SocialIdentity.Provider.PHONE, user=user, bundle_id=scope, provider_uid=phones[i])
        look = dict(zip(["hair", "hat", "coat", "gear", "skill"], map(int, looks[style])))
        HikingProfile.objects.update_or_create(user=user, defaults=dict(
            is_public=True, nickname=name, plaza_look=dict(look, style=style),
            bio="喜欢山野、摄影和结伴徒步。", recommended=i in (1, 2, 3)))
        people.append(user)
        return user

    def call(user, path, body=None, method=None):
        client = APIClient(HTTP_HOST="localhost")
        client.force_authenticate(user)
        method = method or ("get" if body is None else "post")
        headers = {} if body is None else dict(HTTP_IDEMPOTENCY_KEY=body.get("client_message_id", str(uuid4())))
        result = getattr(client, method)("/api/v1/hiking/" + path, data=body, format="json", **headers)
        if not 200 <= result.status_code < 300:
            raise RuntimeError(f"{path}: {result.status_code} {result.content[:260].decode(errors='replace')}")
        return result.json()["data"]

    def message(user, room, text, public=False):
        body = dict(client_message_id=str(uuid4()), kind="text", body=text)
        if public:
            body.update(presence_snapshot={"identity": "unknown"}, location={"state": "omitted"})
        return call(user, room + "messages/", body)

    me, friend = hiker("山岚", 0), hiker("小林", 1)
    names = ["晨光摄影", "云海晨走", "金顶小队", "草甸慢行", "山谷徒步", "山野寻秋"]
    for i, title in enumerate(names):
        day = today() + timedelta(days=i+1)
        d = instant(day) + timedelta(hours=7, minutes=30)
        host = me if i == 2 else hiker(["阿远","林木","山岚","海棠","风铃","南山"][i],i)
        draft = call(host, "plans/", dict(
            client_uuid=str(uuid4()), destination_id=str(place.uuid), route_version_id=None,
            title=title, visibility="public", meet_at=(d-timedelta(minutes=30)).isoformat(),
            starts_at=d.isoformat(), signup_ends_at=(d-timedelta(hours=2)).isoformat(),
            ends_eta=(d+timedelta(hours=7)).isoformat(), timezone="Asia/Shanghai",
            public_meet_area="游客中心周边", min_people=2, max_people=5,
            requirements="愿意结伴慢走，沿途拍照", equipment="徒步鞋、防雨外套",
            meeting={"address":"游客中心集合点", "lon":114.13, "lat":27.41}))
        plan = "plans/" + draft["id"] + "/"
        live = "map-chat/plan-live/" + draft["id"] + "/"
        call(host, plan+"publish/", dict(revision=draft["revision"]))
        for j in range(2+i%2):
            member = friend if i==2 and j==0 else hiker(["小雨","微风","阿舟"][j]+str(i+1), (i+j+1)%7)
            call(member, plan+"applications/", dict(itinerary_revision=1, rules_accepted=True, note="一起出发"))
            target = call(host, live)["requests"][0]["id"]
            call(host, live, dict(action="approve", target_id=target))
        if i == 2:
            room = "map-chat/rooms/" + call(host, live)["room_id"] + "/"
            message(me, room, "早上七点在游客中心集合，大家记得带好装备。")
            message(friend, room, "收到，我会提前十分钟到。")
        solo = hiker(["小林","阿远","小禾","晴天","稻田","夏木"][i], (3+i)%7)
        call(solo, "outings/solo/", dict(destination_id=str(place.uuid), day=str(day), departure="16:30",
            visible=True, invites=True, note="边走边拍"))

    place_room = "map-chat/rooms/" + str(Room.objects.get(destination=place).uuid) + "/"
    call(me, place_room + "me/", {"followed": True}, "patch")
    author = message(me, place_room, "周末一起去看云海吗？", True)["message"]["author"]["id"]
    message(friend, place_room, "我计划早上出发。", True)
    for peer in [friend, solo]:
        token = call(peer, place_room + f"authors/{author}/card/")["contact_token"]
        direct = call(peer, "map-chat/direct/", {"contact_token":token})
        chat = "map-chat/rooms/" + direct["room_id"] + "/"
        message(peer, chat, "你好，想和你一起去武功山。")
        if peer == friend:
            message(me, chat, "好呀，我们一起拍照吧。")
            message(friend, chat, "好，我带上相机。")


def start_scene(port=18290):
    """Use the production scene engine with local avatars and positions only, no OSS writes."""
    from threading import Event, Thread

    from django.conf import settings
    from django.db import connection
    from hiking_routes.models import Destination, FieldSimulation
    from simulator.client import Mobile
    from simulator.scene import Scene

    db = Path(connection.settings_dict["NAME"])
    if not (settings.SETTINGS_MODULE == "hiking_server.settings.testing"
            and connection.vendor == "sqlite" and db.name == "qa.sqlite3"
            and db.parent.name.startswith("ontrail-android-") and not settings.PUSH_EXTERNAL_ENABLED):
        raise RuntimeError("Local demo database required")

    class LocalWalkers(Mobile):
        # Keep the real discovery, membership, position leases and expiry. Avatar
        # uploads and live activity files need a separate object storage service.
        def portrait(self, actor):
            pass

        def broadcast(self, walker, session):
            walker.points.clear()

    destination = Destination.objects.get(seed_key="demo-wugongshan")
    # Match SharingTests' verified-boundary fixture only in the disposable database.
    # The seed uses an approximate boundary and otherwise rejects all presence samples.
    boundary = destination.active_boundary
    type(boundary).objects.filter(pk=boundary.pk).update(quality="verified")
    config = FieldSimulation.objects.create(
        destination=destination,
        enabled=True, visitors=2, hikers=2, teams=2, anonymous=10,
    )
    stop = Event()

    def run():
        client = LocalWalkers(f"http://127.0.0.1:{int(port)}")
        try:
            scene = Scene(config, client)
            scene.populate(stop.is_set)
            last_errors = None
            while not stop.wait(2):
                scene.tick(stop.is_set)
                if scene.errors != last_errors:
                    last_errors = dict(scene.errors)
                    print(f"Local scene: {len(scene.walkers)} walkers, {len(scene.groups)} teams, "
                          f"{len(last_errors)} errors", flush=True)
        finally:
            client.http.close()
            connection.close()

    thread = Thread(target=run, daemon=True, name="hiking-demo-scene")
    thread.start()

    def finish():
        stop.set()
        thread.join(timeout=12)

    return finish
