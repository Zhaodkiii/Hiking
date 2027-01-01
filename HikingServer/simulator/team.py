"""Drive synthetic members inside a human-owned plan. Never act as its organizer."""

import logging
from random import uniform
from time import monotonic

from django.core.cache import caches
from django.db import close_old_connections, connections, transaction
from django.utils.timezone import now
from hiking_plans.models import Plan
from hiking_plans.presentation import effective_lifecycle, occupied
from hiking_plans.services import clear_live_membership
from hiking_records.models import CrewReplay
from hiking_routes.geo_store import PublicTrace, load, route_reference
from hiking_routes.models import TeamSimulation
from map_chat import team_routes
from map_chat.models import Room, TeamRecommendation
from map_chat.trail import join
from shapely.geometry import LineString

from .client import BackgroundMobile, Rejected
from .motion import Trail, Walker
from .playback import PlaybackTrail, advance
from .scene import CHAT, Scene, cleanup, identity

log = logging.getLogger(__name__)


def running(plan):
    return (
        not plan.hidden_at
        and plan.ends_eta
        and plan.ends_eta > now()
        and effective_lifecycle(plan, now()) in ("scheduled", "confirmed")
    )


def withdraw(plan, actors):
    # A normal leader/member leave can end a plan. Only retire our own participants.
    changed = False
    for member in plan.participants.filter(
        user_id__in=[a.user_id for a in actors], status__in=["accepted", "reconfirm"]
    ).exclude(user=plan.organizer):
        member.status = "withdrawn"
        member.departed_at = now()
        member.reconfirm_due_at = None
        member.save()
        clear_live_membership(plan, member.user_id)
        changed = True
    if changed:
        plan.save(update_fields=["transfer_to", "attendance", "adopted"])


@transaction.atomic
def reconcile(config, actors):
    plan = Plan.objects.select_for_update().get(pk=config.plan_id)
    if not TeamSimulation.objects.filter(pk=config.pk, generation=config.generation).exists():
        return []
    enrolled = set(config.enrolled)
    wanted = {a.pk for a in actors} if config.enabled and running(plan) else set()
    retiring = config.fieldactor_set.filter(pk__in=enrolled - wanted)
    if effective_lifecycle(plan, now()) == "completed":
        # Closed teams must retain historical membership for the normal seven-day replay ACL.
        archived = CrewReplay.objects.filter(
            member__room__plan=plan, finished=True, revoked=False, expires__gt=now()
        ).values("member__user_id")
        retiring = retiring.exclude(user_id__in=archived)
    withdraw(plan, retiring)
    enrolled &= wanted
    # A removed actor leaves a vacancy for a human, even after worker restart.
    removed = plan.participants.filter(
        user__teamactor__pk__in=enrolled, status__in=["removed", "withdrawn"]
    ).count()
    free = plan.max_people - occupied(plan, now()) - removed
    for actor in actors:
        if actor.pk in wanted - enrolled and free > 0:
            join(plan, actor.user)
            enrolled.add(actor.pk)
            free -= 1
    config.enrolled = sorted(enrolled)
    config.save(update_fields=["enrolled"])
    accepted = set(
        plan.participants.filter(status="accepted", confirmed_revision=plan.itinerary_revision).values_list(
            "user_id", flat=True
        )
    )
    return [a for a in actors if a.pk in enrolled and a.user_id in accepted]


def plan_trail(plan):
    # Same priority as the team map. An empty recommendation explicitly clears the route.
    choice = TeamRecommendation.objects.filter(plan=plan).first()
    if choice and choice.private_id:
        title, geometry = choice.title, choice.snapshot["geometry"]
        profile = choice.snapshot.get("elevation_profile")
    else:
        version = team_routes.resolve(pk=team_routes.public_id(plan, choice))
        if not version:
            return None
        title, geometry = version.title, version.geometry
        profile = version.elevation_profile
        if isinstance(geometry, PublicTrace):
            # The database only stores a simplified preview for mobile publications.
            ref = route_reference(version)
            if not ref:
                return None
            geometry = load(ref)
    legs = [Trail(title, LineString([p[:2] for p in leg])) for leg in geometry["coordinates"] if len(leg) > 1]
    legs = [leg for leg in legs if leg.length > 0]
    return PlaybackTrail(legs, profile) if legs else None


class TeamScene(Scene):
    def __init__(self, config, api, trail, actors):
        self.config, self.api, self.trail = config, api, trail
        self.started = now()
        self.groups, self.errors = [], {}
        self.portraits = actors.copy()
        self.portrait_errors = 0
        self.team = {
            "id": str(config.plan.uuid),
            "itinerary": config.plan.itinerary_revision,
            "revision": None,
        }
        self.leader_finished = False
        self.leader = None
        self.waiting = True
        self.walkers = []
        for actor in actors:
            i = int(actor.slot)
            offset = (100, 50, 0, -100, -300, -420)[i % 6] - (i // 6) * 35
            w = Walker(
                actor,
                "teammate",
                trail,
                offset,
                config.speed * uniform(0.82, 1.18),
                uniform(0, 750),
                self.team,
                i,
            )
            if i % 6 == 5:
                w.offline_at = uniform(100, 180)
            self.walkers.append(w)

    def refresh_members(self):
        plan = self.config.plan
        room = Room.objects.get(plan=plan)
        if self.team["revision"] != room.member_revision:
            active = set(
                plan.participants.filter(
                    status="accepted", confirmed_revision=plan.itinerary_revision
                ).values_list("user_id", flat=True)
            )
            self.walkers = [w for w in self.walkers if w.actor.user_id in active]
            self.team["revision"] = room.member_revision
            for w in self.walkers:
                w.next_update = 0
        if not self.walkers or self.config.mode == "auto":
            return
        actor = self.walkers[0].actor
        detail = self.api.call(actor, "GET", f"{CHAT}plan-live/{plan.uuid}/")
        leader = next(m["id"] for m in detail["members"] if m["role"] == "leader")
        positions = self.api.call(actor, "GET", f"{CHAT}teams/{plan.uuid}/positions/")
        sample = next((p for p in positions["items"] if p["author"]["id"] == leader), None)
        self.waiting = True
        if sample:
            offset = self.trail.nearest(sample["point"], sample.get("progress"))
            if offset is not None:
                self.waiting = False
                self.set_leader(offset)
        # A save closes the leader's lease. A pause or lost fix alone never ends a hike.
        report = Plan.objects.values_list("attendance", flat=True).get(pk=plan.pk)
        if self.leader is not None and report.get(str(plan.organizer_id), {}).get("finished"):
            self.leader_finished = True
            for w in self.walkers:
                w.resume = w.next_update = 0

    def set_leader(self, metres):
        if self.leader is None or metres > self.leader + 2 or metres >= self.trail.length:
            for w in self.walkers:
                w.next_update = 0
            self.leader = min(metres, self.trail.length)

    def update(self, w, elapsed):
        if self.config.mode == "follow" and self.leader is None:
            w.route_fraction, w.paused = 0, True
            lease = self.share(w, "team", self.trail.point(0), now().isoformat())
            w.next_update = elapsed + lease["interval_seconds"]
            return
        if not getattr(w, "reported", False):
            self.api.call(
                w.actor,
                "POST",
                f"{CHAT}plan-live/{self.team['id']}/",
                action="resume_activity",
                activity_id=w.activity,
            )
            w.reported = True
        advance(self, w, elapsed)

    def status(self):
        count = len(self.walkers)
        if not count:
            return "暂无模拟队员，检查名额或重新开启"
        label = "自主徒步" if self.config.mode == "auto" else "跟随队长"
        if self.config.mode == "follow" and self.waiting:
            label = "等待队长在线路上共享位置" if self.leader is None else "队长暂时离线"
        else:
            label += f" · {sum(w.metres for w in self.walkers) / count / self.trail.length:.0%}"
        offline = sum(w.resume > (now() - self.started).total_seconds() for w in self.walkers)
        if offline:
            label += f" · {offline} 人掉队"
        if self.errors:
            label += " · " + next(iter(self.errors.values()))
        if self.portrait_errors:
            label += " · 头像上传异常"
        return f"{count}/{self.config.count} 人 · {label}"


def serve_team(pk, origin, stop):
    rows = TeamSimulation.objects.filter(pk=pk)
    api = BackgroundMobile(origin)
    active = key = None
    try:
        while not stop.is_set():
            close_old_connections()
            config = rows.select_related("plan").get()
            plan = config.plan
            current = rows.filter(generation=config.generation)
            try:
                updated = (
                    config.generation,
                    plan.route_revision,
                    plan.route_version_id,
                    plan.itinerary_revision,
                    plan.organizer_id,
                )
                receipt = "sim:archived:" + ":".join(map(str, updated))
                done = not running(plan)
                if key != updated or done or not config.enabled:
                    api.drain()
                    if config.sessions:
                        cleanup(config, api)
                    if done or not config.enabled:
                        reconcile(config, [])
                        current.update(
                            enabled=False,
                            message="队伍已结束" if done else "",
                            heartbeat=now(),
                        )
                        return
                    if caches["map_chat"].get(receipt):
                        current.update(heartbeat=now())
                        stop.wait(3)
                        continue
                    trail = plan_trail(plan)
                    if not trail:
                        reconcile(config, [])
                        current.update(message="等待队长发布线路", heartbeat=now())
                        stop.wait(5)
                        continue
                    actors = [identity(config, str(i)) for i in range(config.count)]
                    if not current.filter(enabled=True).exists():
                        continue
                    active = TeamScene(config, api, trail, reconcile(config, actors))
                    key = updated
                    refresh = 0
                if monotonic() >= refresh:
                    active.refresh_members()
                    refresh = monotonic() + 3
                active.tick(stop.is_set)
                message = active.status() + api.collect()
                if active.walkers and all(getattr(w, "uploaded", {}).get("finished") for w in active.walkers):
                    if config.sessions:
                        cleanup(config, api)
                    caches["map_chat"].set(
                        receipt, True, max(60, int((plan.ends_eta - now()).total_seconds()))
                    )
                    message = f"已归档 · {len(active.walkers)} 人"
                    current.update(message=message, heartbeat=now())
                    key = active = None
                    continue
                current.update(message=message[:250], heartbeat=now())
                stop.wait(2)
            except Exception as error:  # noqa: BLE001 - isolate the affected team
                reason = str(error) if isinstance(error, Rejected) else type(error).__name__
                log.warning("模拟队员 %s 重试 %s", pk, reason)
                current.update(message=f"重试中 · {reason}", heartbeat=now())
                stop.wait(6)
    finally:
        api.pool.shutdown(cancel_futures=True)
        api.http.close()
        connections.close_all()
