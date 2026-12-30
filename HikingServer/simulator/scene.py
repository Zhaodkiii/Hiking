"""Durable test identities, plus temporary plans and mobile sharing sessions."""

from datetime import timedelta
from math import floor
from random import choice, randint, uniform
from secrets import token_urlsafe
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.db import transaction
from django.utils.timezone import now
from hiking_plans.models import Participant, Plan
from hiking_routes.models import HikingProfile
from map_chat.models import Room

from .client import Rejected
from .motion import Walker, trails

CHAT = "map-chat/"


@transaction.atomic
def identity(scene, slot):
    actor = scene.fieldactor_set.select_related("user").filter(slot=slot).first()
    if actor:
        return actor
    user = get_user_model().objects.create_user(username="field_" + uuid4().hex, password=token_urlsafe(36))
    look = {
        k: randint(0, limit)
        for k, limit in {"hair": 2, "hat": 2, "coat": 5, "gear": 3, "skill": 5, "style": 6}.items()
    }
    HikingProfile.objects.update_or_create(
        user=user,
        defaults={
            "is_public": True,
            "plaza_look": look,
            "bio": choice(["喜欢晨登和山顶日出", "周末在山里", "慢慢走，沿途拍照"]) + " · 模拟测试",
        },
    )
    return scene.fieldactor_set.create(user=user, slot=slot)


def cleanup(scene, api):
    actors = {a.pk: a for a in scene.fieldactor_set.select_related("user")}
    pending = []
    for pk, path in reversed(scene.sessions):
        try:
            if path.startswith(CHAT + "plan-live/"):
                api.call(actors[pk], "POST", path, action="end")
            else:
                api.call(actors[pk], "DELETE", path)
        except Rejected as error:
            if error.status != 404 and "TEAM_ENDED" not in str(error):
                pending.append([pk, path])
        except (OSError, ValueError, KeyError):
            pending.append([pk, path])
    scene.sessions = pending[::-1]
    scene.save(update_fields=["sessions"])
    if pending:
        raise RuntimeError("仍有共享待撤销")


class Scene:
    def __init__(self, config, api):
        self.config, self.api = config, api
        dest = config.destination
        self.room = Room.objects.get(destination=dest, state="open", operator_disabled=False)
        self.revision = dest.active_boundary.revision
        self.paths = trails(dest)
        self.walkers = []
        self.groups = []
        self.errors = {}
        self.portraits = []
        self.portrait_errors = 0
        self.started = now()

    def remember(self, actor, path):
        entry = [actor.pk, path]
        if entry not in self.config.sessions:
            self.config.sessions.append(entry)
            self.config.save(update_fields=["sessions"])

    def populate(self, cancelled=lambda: False):
        c = self.config
        for kind, count in [("visitor", c.visitors), ("hiker", c.hikers), ("anonymous", c.anonymous)]:
            for i in range(count):
                if cancelled():
                    return
                actor = identity(c, f"{kind}-{i}")
                path = self.paths[i % len(self.paths)]
                offset = uniform(0, path.length)
                if kind == "anonymous":
                    # Groups large enough for the existing privacy threshold.
                    path = self.paths[0]
                    offset = path.length * (0.25 if i < count // 2 else 0.75)
                self.walkers.append(
                    Walker(actor, kind, path, offset, choice([-1, 1]) * uniform(0.6, 1.5), uniform(0, 750))
                )
        for i in range(c.teams):
            if cancelled():
                return
            actors = [identity(c, f"team-{i}-{j}") for j in range(randint(3, 6))]
            path = self.paths[i % len(self.paths)]
            with transaction.atomic():
                plan = Plan.objects.create(
                    organizer=actors[0].user,
                    client_uuid=uuid4(),
                    destination=c.destination,
                    title=f"{c.destination.name[:36]} · {choice(['追风', '晨光', '山野', '云海'])}小队 {i + 1}",
                    visibility="invite",
                    lifecycle="confirmed",
                    confirmed_at=now(),
                    published_at=now(),
                    max_people=20,
                    starts_at=now(),
                    meet_at=now(),
                    ends_eta=now() + timedelta(hours=24),
                )
                self.remember(actors[0], f"{CHAT}plan-live/{plan.uuid}/")
                for actor in actors[1:]:
                    Participant.objects.create(
                        plan=plan,
                        user=actor.user,
                        status="accepted",
                        confirmed_revision=1,
                        requested_at=now(),
                    )
            team = {"id": str(plan.uuid), "leader": actors[0], "revision": None, "due": 0, "visible": False}
            self.groups.append(team)
            offset, pace, phase = path.length * (i + 1) / (c.teams + 1), uniform(0.8, 1.3), uniform(0, 750)
            for j, actor in enumerate(actors):
                self.walkers.append(Walker(actor, "team", path, offset, pace, phase, team, j))

        self.portraits = [w.actor for w in self.walkers if w.kind != "anonymous"]

    def refresh(self, team, elapsed):
        path = f"{CHAT}plan-live/{team['id']}/"
        leader = team["leader"]
        info = self.api.call(leader, "GET", path)
        if info["requests"]:
            info = self.api.call(leader, "POST", path, action="approve", target_id=info["requests"][0]["id"])
        if team["revision"] != info["member_revision"]:
            for w in self.walkers:
                if w.team is team:
                    w.next_update = 0
        team.update(revision=info["member_revision"], visible=info["map_visible"], due=elapsed + 10)

    def share(self, w, channel, point, stamp):
        start = {"policy_version": 1, "takeover": True, "client_session_id": str(uuid4())}
        sample = {"sampled_at": stamp}
        if channel == "team":
            path = f"{CHAT}teams/{w.team['id']}/live/"
            start.update(member_revision=w.team["revision"], itinerary_revision=w.team.get("itinerary", 1))
            sample.update(member_revision=w.team["revision"], point=point, accuracy_m=6)
            if w.kind == "teammate":
                sample.update(progress=w.route_fraction, stationary=w.paused)
        else:
            start.update(boundary_revision=self.revision)
            sample.update(boundary_revision=self.revision, accuracy_band="good")
            if channel == "anonymous":
                path = CHAT + "presence/sessions/"
                start.update(room_id=str(self.room.uuid))
                sample.update(area_key=f"g:{floor(point['lon'] * 100)}:{floor(point['lat'] * 100)}")
            else:
                path = f"{CHAT}rooms/{self.room.uuid}/avatar-shares/"
                sample.update(point=point)
        if channel not in w.leases:
            lease = self.api.call(w.actor, "POST", path, **start)
            lease.update(seq=0, path=path + lease["session_id"] + "/")
            w.leases[channel] = lease
            self.remember(w.actor, lease["path"])
        lease = w.leases[channel]
        lease["seq"] += 1
        try:
            self.api.call(
                w.actor, "PUT", lease["path"], generation=lease["generation"], seq=str(lease["seq"]), **sample
            )
        except Rejected as error:
            if error.status in (404, 409):
                w.leases.pop(channel)
            raise
        return lease

    def update(self, w, elapsed):
        if elapsed >= w.offline_at and (not w.team or w.rank):
            w.resume = elapsed + uniform(125, 190)
            w.offline_at = elapsed + uniform(950, 2000)
            if choice([True, False]):
                for lease in w.leases.values():
                    self.api.call(w.actor, "DELETE", lease["path"])
            w.leases.clear()
            return
        stamp = now().isoformat()
        point = w.move(elapsed, stamp)
        if w.kind == "anonymous":
            self.share(w, "anonymous", point, stamp)
            w.next_update = elapsed + 30
            return
        lease = self.share(w, "avatar", point, stamp)
        if w.team:
            self.share(w, "team", point, stamp)
            if not w.rank and not w.team["visible"]:
                self.api.call(
                    w.actor,
                    "POST",
                    f"{CHAT}plan-live/{w.team['id']}/",
                    action="map_visibility",
                    map_visible=True,
                )
                w.team["visible"] = True
        w.next_update = elapsed + lease["interval_seconds"]
        if w.kind in ("team", "hiker"):
            self.remember(w.actor, f"activities/{w.activity}/live/")
            self.api.broadcast(w, lease["session_id"])

    def tick(self, cancelled=lambda: False):
        elapsed = (now() - self.started).total_seconds()
        for team in self.groups:
            if team["due"] <= elapsed:
                try:
                    self.refresh(team, elapsed)
                    self.errors.pop(team["id"], None)
                except (Rejected, OSError) as error:
                    team["due"] = elapsed + 10
                    self.errors[team["id"]] = (
                        str(error) if isinstance(error, Rejected) else type(error).__name__
                    )
        for w in self.walkers:
            if cancelled():
                return
            elapsed = (now() - self.started).total_seconds()
            if elapsed < max(w.resume, w.next_update):
                continue
            try:
                self.update(w, elapsed)
                self.errors.pop(w.actor.slot, None)
            except Exception as exc:  # noqa: BLE001 - one failed client must not stall other leases
                w.next_update = max(w.next_update, elapsed + 12)
                self.errors[w.actor.slot] = str(exc) if isinstance(exc, Rejected) else type(exc).__name__

        if self.portraits and not cancelled():
            try:
                self.api.portrait(self.portraits.pop())
            except (OSError, Rejected, ValueError, KeyError):
                self.portrait_errors += 1

    def status(self):
        offline = sum(w.resume > (now() - self.started).total_seconds() for w in self.walkers)
        summary = f"{len(self.walkers)} 人 · {len(self.groups)} 队 · {offline} 人离线"
        if not self.paths[0].title:
            summary += " · 无可用线路，范围内散步"
        if self.portrait_errors:
            summary += f" · {self.portrait_errors} 个头像失败"
        if self.errors:
            summary += f" · {len(self.errors)} 人异常 {next(iter(self.errors.values()))}"
        return summary
