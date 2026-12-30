"""Drive synthetic members inside a human-owned plan. Never act as its organizer."""

import logging
from math import sin
from random import uniform
from time import monotonic

from django.db import close_old_connections, connections, transaction
from django.utils.timezone import now
from hiking_plans.models import Plan
from hiking_plans.presentation import effective_lifecycle, occupied
from hiking_plans.services import clear_live_membership
from hiking_routes.models import TeamSimulation
from map_chat.models import Room
from map_chat.trail import join
from shapely.geometry import LineString

from .client import BackgroundMobile, Rejected
from .motion import Trail, Walker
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
    withdraw(plan, config.fieldactor_set.filter(pk__in=enrolled - wanted))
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
    version = plan.route_version
    if not version:
        return None
    legs = [
        Trail(version.title, LineString([p[:2] for p in leg]))
        for leg in version.geometry["coordinates"]
        if len(leg) > 1
    ]
    return max((leg for leg in legs if leg.length > 0), key=lambda leg: leg.length, default=None)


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
        self.leader = None
        self.last_motion = 0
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
        self.waiting = sample is None
        if sample:
            self.set_leader(self.trail.nearest(sample["point"]))

    def set_leader(self, metres):
        if self.leader is None or abs(self.leader - metres) > 5:
            self.last_motion = (now() - self.started).total_seconds()
            if self.leader is None:
                for w in self.walkers:
                    w.next_update = 0
            self.leader = metres

    def update(self, w, elapsed):
        if self.config.dropout and w.rank % 6 == 5 and elapsed >= w.offline_at:
            w.resume = elapsed + uniform(320, 365)
            w.offline_at = w.resume + uniform(420, 900)
            return
        dt = max(0, elapsed - w.elapsed)
        previous = w.progress
        if self.config.mode == "auto":
            w.advance(elapsed)
            position = self.trail.length - abs(
                (w.progress + w.rank * 9) % (2 * self.trail.length) - self.trail.length
            )
        else:
            position = min(self.trail.length, w.rank * 4)
            if self.leader is not None:
                rest = max(0, elapsed - self.last_motion - 60)
                gap = w.offset if w.offset >= 0 else min(-w.rank * 3, w.offset + rest * w.pace)
                target = max(0, min(self.trail.length, self.leader + gap + 4 * sin(elapsed / 70 + w.rank)))
                step = dt * w.pace * 1.55
                position = target if not w.points else previous + max(-step, min(step, target - previous))
                if self.config.dropout and w.rank % 6 == 4 and (elapsed + w.phase) % 480 < 90 and w.points:
                    position = previous
            w.paused = self.leader is None or (bool(w.points) and abs(position - previous) < 1)
            if w.points:
                w.metres += abs(position - previous)
            w.elapsed, w.progress = elapsed, position
        point = self.trail.point(position)
        stamp = now().isoformat()
        recording = self.config.mode == "auto" or self.leader is not None
        if recording:
            w.points.append(dict(seq=len(w.points), time=stamp, horizontal_accuracy_m=6, **point))
        w.route_fraction = position / self.trail.length
        lease = self.share(w, "team", point, stamp)
        w.next_update = elapsed + lease["interval_seconds"]
        if not recording:
            return
        self.remember(w.actor, f"activities/{w.activity}/live/")
        self.api.broadcast(w, lease["session_id"])

    def status(self):
        count = len(self.walkers)
        if not count:
            return "暂无模拟队员，检查名额或重新开启"
        label = "自主徒步" if self.config.mode == "auto" else "跟随队长"
        if self.config.mode == "follow" and self.waiting:
            label = "等待队长共享，起点集合" if self.leader is None else "队长暂时离线"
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
                    plan.route_version_id,
                    plan.itinerary_revision,
                    plan.organizer_id,
                )
                done = not running(plan)
                if key != updated or done or not config.enabled:
                    api.drain()
                    if config.sessions:
                        cleanup(config, api)
                    if done or not config.enabled:
                        reconcile(config, [])
                        current.update(enabled=False, message="队伍已结束" if done else "", heartbeat=now())
                        return
                    trail = plan_trail(plan)
                    if not trail:
                        reconcile(config, [])
                        current.update(message="等待队长发布队伍线路", heartbeat=now())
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
                    refresh = monotonic() + 8
                active.tick(stop.is_set)
                current.update(message=(active.status() + api.collect())[:250], heartbeat=now())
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
