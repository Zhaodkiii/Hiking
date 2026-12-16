"""Destination-local calendar. Plan/Participant remain authoritative for teams."""
from collections import defaultdict
from datetime import datetime, time, timedelta
from uuid import uuid4
from zoneinfo import ZoneInfo

from django.core.cache import caches
from django.db.models import Prefetch, Q, F
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import serializers as fields
from rest_framework.permissions import AllowAny
from rest_framework.exceptions import MethodNotAllowed

from common.exceptions import APIError
from common.response import success_response
from hiking_records.activity_views import request_key, validated
from hiking_records.views import PrivateJSONView
from hiking_routes.models import RouteVersion
from hiking_routes.services import visible_destinations
from map_chat.core import avatar_page, blocked_ids
from map_chat.models import Block

from . import direct_pairs as pairs, services as s
from map_chat.core import Failure
from .models import Outing, OutingInvite, Participant, Plan, PlanBlock
from .presentation import (ACTIVE_TRIPS, available_route_filter, effective_join_state,
                           effective_lifecycle, plan_data, plan_query, profile)

ZONE = ZoneInfo("Asia/Shanghai")


def today():
    return timezone.localdate(timezone=ZONE)


def instant(day, clock=time.min):
    return datetime.combine(day, clock, ZONE)


def require(ok, code="OUTING_CHANGED"):
    if not ok:
        raise APIError(code, status_code=409)


def excluded(user):
    if not user.is_authenticated:
        return set()
    return (blocked_ids(user) | set(Block.objects.filter(target=user).values_list("actor_id", flat=True))
            | set(PlanBlock.objects.filter(blocker=user).values_list("blocked_id", flat=True))
            | set(PlanBlock.objects.filter(blocked=user).values_list("blocker_id", flat=True)))


def expire(row):
    outgoing = Q(sender_id=row.user_id, destination_id=row.destination_id, day=row.day, plan=None)
    pairs.expire_pending(OutingInvite.objects.filter(Q(target=row) | outgoing))


def retire_solo(plan, user):
    if not plan.starts_at or not plan.destination_id:
        return
    day = plan.starts_at.astimezone(ZONE).date()
    require(not pairs.active().filter(pairs.involved(user), destination_id=plan.destination_id,
                                      day=day).exists(), "ALREADY_IN_TEAM")
    pairs.expire_pending(OutingInvite.objects.filter(sender=user, destination_id=plan.destination_id,
                                                     day=day, plan=None))
    for row in Outing.objects.select_for_update().filter(destination_id=plan.destination_id, day=day, user=user):
        expire(row)
        row.delete()


def solo_data(row, user, portraits):
    return dict(id=str(row.uuid), name=profile(row.user)["display_name"], day=row.day,
                destination_id=str(row.destination.uuid), destination=row.destination.name,
                mine=user.pk == row.user_id, note=row.note, departure=row.departure,
                visible=row.visible, invites=row.invites, revision=row.revision,
                route_id=str(row.route_version.uuid) if row.route_version else None,
                route=row.route_version.title if row.route_version else None,
                avatar_url=portraits.get(row.user_id, {}).get("avatar_url"))


def routes(place):
    return RouteVersion.objects.filter(primary_destination=place, coverage="complete", demo=False,
                                       route__status="published", route__published_version_id=F("pk"))


class Range(fields.Serializer):
    destination_id = fields.UUIDField()
    day = fields.DateField()
    days = fields.IntegerField(min_value=1, max_value=42, default=1)


def active_teams(place, start, end):
    return plan_query().filter(
        available_route_filter(), Q(visibility="public") | Q(calendar_team=True, visibility="invite"),
        destination=place, hidden_at=None, organizer__is_active=True, lifecycle__in=ACTIVE_TRIPS,
        starts_at__gte=instant(start), starts_at__lt=instant(end), max_people__gt=1,
    ).order_by("starts_at", "pk")


def joined(place, day, user):
    if pairs.active().filter(pairs.involved(user), destination=place, day=day).exists():
        return True
    return active_teams(place, day, day + timedelta(days=1)).filter(
        Q(organizer=user) | Q(participants__user=user, participants__status="accepted")
    ).filter(Q(lifecycle="confirmed", ends_eta__gt=timezone.now()) |
             Q(lifecycle="scheduled", meet_at__gt=timezone.now())).exists()


class Calendar(PrivateJSONView):
    permission_classes = [AllowAny]

    def get(self, request):
        v = validated(Range, request.query_params)
        place = get_object_or_404(visible_destinations(), uuid=v["destination_id"])
        return success_response(calendar_data(v, place, request.user))


def calendar_data(v, place, user, *, admin=False):
    start, now = v["day"], timezone.now()
    require(today() - timedelta(days=42) <= start <= today() + timedelta(days=366), "DATE_RANGE")
    end = start + timedelta(days=v["days"])
    detail = v["days"] == 1
    hidden = excluded(user)
    counts = defaultdict(set)
    totals = defaultdict(int)
    singles = defaultdict(int)
    teams, people = [], []
    my_teams = defaultdict(list)
    faces = defaultdict(list)
    accepted = Participant.objects.filter(status="accepted", user__is_active=True)
    plans = active_teams(place, start, end).exclude(organizer_id__in=hidden).prefetch_related(
        Prefetch("participants", queryset=accepted, to_attr="enrolled"))
    for plan in plans:
        if effective_lifecycle(plan, now) not in ACTIVE_TRIPS:
            continue
        day = plan.starts_at.astimezone(ZONE).date()
        ids = {plan.organizer_id, *(m.user_id for m in plan.enrolled)}
        counts[day].update(ids)
        if user.pk in ids:
            my_teams[day].append(dict(id=str(plan.uuid), title=plan.title, size=len(ids),
                                      organizer=plan.organizer_id == user.pk))
        if plan.visibility == "public" or user.pk in ids:
            totals[day] += 1
            if user.is_authenticated and len(faces[day]) < 4:
                faces[day].append(plan.organizer)
            if detail:
                if admin:
                    teams.append(dict(id=str(plan.uuid), title=plan.title, starts_at=plan.starts_at,
                                      lifecycle=plan.lifecycle, size=len(ids), capacity=plan.max_people))
                else:
                    teams.append(plan_data(plan, user, now=now))
    my_pairs = {}
    for pair in pairs.active().filter(destination=place, day__gte=start, day__lt=end).select_related(
            "room", "sender", "recipient", "destination"):
        ids = {pair.sender_id, pair.recipient_id}
        counts[pair.day].update(ids - hidden)
        if user.pk in ids:
            my_pairs[pair.day] = pairs.summary(pair, user)
    rows = Outing.objects.filter(destination=place, day__gte=start, day__lt=end,
                                 user__is_active=True).exclude(user_id__in=hidden)
    if detail:
        rows = rows.select_related("user", "destination", "route_version").order_by("departure", "pk")
    else:
        rows = rows.select_related("user") if user.is_authenticated else rows.only("user_id", "day", "visible")
    for row in rows:
        if row.user_id in counts[row.day]:
            continue
        counts[row.day].add(row.user_id)
        if row.visible or row.user_id == user.pk:
            singles[row.day] += 1
            if user.is_authenticated and len(faces[row.day]) < 4:
                faces[row.day].append(row.user)
            if detail and (user.is_authenticated or admin):
                people.append(row)
    if admin:
        return dict(
            days=[dict(day=day, count=len(ids), teams=totals[day], singles=singles[day])
                  for day, ids in sorted(counts.items())],
            teams=teams, people=[dict(id=str(row.uuid), name=profile(row.user)["display_name"],
                                     departure=row.departure, note=row.note,
                                     route=row.route_version.title if row.route_version else None) for row in people],
        )
    portraits = avatar_page([r.user for r in people] + [u for group in faces.values() for u in group])
    teams.sort(key=lambda p: "apply" not in p["allowed_actions"])
    return dict(
        days=[dict(day=d, count=len(ids), teams=totals[d], singles=singles[d], mine=user.pk in ids, my_teams=my_teams[d], my_pair=my_pairs.get(d),
                   faces=[dict(initial=profile(u)["display_name"][:1], avatar_url=portraits.get(u.pk, {}).get("avatar_url"))
                          for u in dict.fromkeys(faces[d])])
              for d, ids in sorted(counts.items())],
        teams=teams, people=[solo_data(r, user, portraits) for r in people],
        routes=[dict(id=str(r.uuid), title=r.title) for r in routes(place)] if detail else [],
    )


class SoloInput(fields.Serializer):
    id = fields.UUIDField(required=False)
    revision = fields.IntegerField(required=False)
    destination_id = fields.UUIDField()
    day = fields.DateField()
    departure = fields.TimeField(required=False)
    route_id = fields.UUIDField(required=False)
    note = fields.CharField(max_length=200, allow_blank=True, default="")
    visible = fields.BooleanField(default=False)
    invites = fields.BooleanField(default=False)


class TeamInput(fields.Serializer):
    destination_id = fields.UUIDField()
    day = fields.DateField()
    departure = fields.TimeField()
    route_id = fields.UUIDField(required=False)
    title = fields.CharField(min_length=4, max_length=60)
    area = fields.CharField(max_length=160)
    capacity = fields.IntegerField(min_value=2, max_value=12)
    listed = fields.BooleanField(default=True)
    review = fields.BooleanField(default=True)
    hours = fields.IntegerField(min_value=1, max_value=48, default=8)


class ObjectInput(fields.Serializer):
    id = fields.UUIDField()


class CancelInput(ObjectInput):
    revision = fields.IntegerField()


class InviteInput(ObjectInput):
    room_id = fields.UUIDField(required=False)
    plan_id = fields.UUIDField(required=False)
    departure = fields.TimeField(required=False)
    revision = fields.IntegerField()


def save_solo(user, v):
    place = get_object_or_404(visible_destinations().select_for_update(), uuid=v["destination_id"])
    day = v["day"]
    require(not joined(place, day, user), "ALREADY_IN_TEAM")
    rows = Outing.objects.select_for_update().filter(user=user, destination=place)
    if v.get("id"):
        row = get_object_or_404(rows, uuid=v["id"])
        require(row.revision == v.get("revision"))
        changed = (row.day != day or row.departure != v.get("departure") or
                   (row.route_version.uuid if row.route_version else None) != v.get("route_id"))
        if changed:
            expire(row)
        elif row.note == v["note"] and row.visible == v["visible"] and row.invites == (v["visible"] and v["invites"]):
            return dict(id=str(row.uuid))
        elif row.invites and not (v["visible"] and v["invites"]):
            pairs.expire_pending(OutingInvite.objects.filter(target=row))
        require(not pairs.active().filter(pairs.involved(user), destination=place, day=row.day).exists(),
                "ALREADY_IN_TEAM")
        row.revision += 1
    else:
        row = Outing(user=user, destination=place)
    require(not rows.filter(day=day).exclude(pk=row.pk).exists(), "ALREADY_REGISTERED")
    row.day, row.note, row.departure = day, v["note"], v.get("departure")
    row.visible, row.invites = v["visible"], v["invites"] and v["visible"]
    row.route_version = get_object_or_404(routes(place), uuid=v["route_id"]) if v.get("route_id") else None
    row.save()
    return dict(id=str(row.uuid))


def team(user, v):
    start = instant(v["day"], v["departure"])
    require(start > timezone.now(), "DEPARTURE_PASSED")
    plan = Plan(organizer=user, client_uuid=uuid4(), calendar_team=True, auto_accept=not v["review"])
    s._apply_fields(plan, dict(destination_id=v["destination_id"], route_version_id=v.get("route_id"),
                               title=v["title"], public_meet_area=v["area"], max_people=v["capacity"],
                               visibility="public" if v["listed"] else "invite", starts_at=start,
                               meet_at=start, ends_eta=start + timedelta(hours=v.get("hours", 8)),
                               signup_ends_at=start))
    plan.save()
    s._record_revision(plan, user)
    s._save_meeting(plan, dict(s.EMPTY_MEETING, address=v["area"]))
    published = s.publish(plan.uuid, user, {"revision": plan.revision})
    s.confirm(plan.uuid, user, {"revision": published["revision"]})
    return s.lock_plan(plan.uuid)


def contact(user, uid, lock=False):
    query = Outing.objects.filter(visible=True, user__is_active=True, destination__status="published",
                                  day__gte=today()).exclude(user=user).exclude(user_id__in=excluded(user))
    if lock:
        query = query.select_for_update()
    return get_object_or_404(query, uuid=uid)


def invite(user, v):
    plan = s.lock_plan(v["plan_id"]) if v.get("plan_id") else None
    row = contact(user, v["id"], True)
    require(row.invites and row.revision == v["revision"])
    if plan:
        s.require_owner(plan, user)
        require(not plan.hidden_at and plan.destination_id == row.destination_id and plan.starts_at and
                plan.starts_at.astimezone(ZONE).date() == row.day and
                effective_join_state(plan, timezone.now()) == "open" and s.occupied(plan, timezone.now()) < plan.max_people)
        clock = plan.starts_at.astimezone(ZONE).time()
    else:
        clock = row.departure or v.get("departure")
        require(clock and instant(row.day, clock) > timezone.now(), "DEPARTURE_PASSED")
        require(not joined(row.destination, row.day, user), "ALREADY_IN_TEAM")
    pending = OutingInvite.objects.filter(sender=user, state="pending", target=row, plan=plan)
    if plan:
        pending.exclude(itinerary_revision=plan.itinerary_revision).update(state="expired")
    if not pending.exists():
        OutingInvite.objects.create(sender=user, recipient=row.user, target=row, destination=row.destination,
                                    day=row.day, departure=clock, plan=plan,
                                    itinerary_revision=plan.itinerary_revision if plan else None)
    return dict(ok=True)


def respond(user, uid, accept):
    query = OutingInvite.objects.filter(recipient=user)
    original = get_object_or_404(query, uuid=uid)
    if accept:
        s.lock_catalog()
    plan = s.lock_plan(original.plan.uuid) if original.plan_id else None
    row = Outing.objects.select_for_update().filter(pk=original.target_id).first()
    item = get_object_or_404(query.select_for_update(), pk=original.pk)
    require(item.state == "pending" and item.plan_id == original.plan_id)
    if not accept:
        item.state = "declined"
        item.save()
        return dict(ok=True)
    require(row and row.invites and row.visible and row.user_id == user.pk and item.sender.is_active
            and item.sender_id not in excluded(user) and item.destination.status == "published"
            and instant(item.day, item.departure) > timezone.now())
    require(not joined(item.destination, item.day, user), "ALREADY_IN_TEAM")
    if plan:
        require(plan.organizer_id == item.sender_id and plan.itinerary_revision == item.itinerary_revision
                and not plan.hidden_at and effective_join_state(plan, timezone.now()) == "open"
                and s.occupied(plan, timezone.now()) < plan.max_people)
    else:
        require(not joined(item.destination, item.day, item.sender))
        plan = team(item.sender, dict(day=item.day, departure=item.departure, destination_id=item.destination.uuid,
                    route_id=row.route_version.uuid if row.route_version else None, title=item.destination.name[:55]+"同行",
                    area="群聊协商", capacity=2, listed=False, review=True))
    item.plan, item.state = plan, "accepted"
    item.save()
    member = s.current_participation(plan, user)
    if member:
        require(member.status not in ("accepted", "removed", "reconfirm"))
    else:
        member = Participant(plan=plan, user=user)
    member.application_revision = plan.itinerary_revision
    member.status, member.requested_at = "pending", timezone.now()
    member.save()
    s.decide(plan.uuid, member.uuid, item.sender, dict(revision=plan.revision, decision="approve", reason=""))
    return dict(plan_id=str(plan.uuid))


class Outings(PrivateJSONView):
    def get(self, request, action=None):
        if action == "chat":
            try:
                return success_response(pairs.context(request.user, validated(pairs.Context, request.query_params)))
            except Failure as err:
                raise APIError(err.code, status_code=err.status)
        if action:
            raise MethodNotAllowed("GET")
        user = request.user
        rows = Outing.objects.filter(user=user, day__gte=today(), destination__status="published").select_related(
            "destination", "user", "route_version").order_by("day")
        current = pairs.active().filter(pairs.involved(user), day__gte=today()).select_related(
            "room", "sender", "recipient", "destination")
        paired = {(i.destination_id, i.day) for i in current}
        hidden = excluded(user)
        invitations = OutingInvite.objects.filter(
            Q(sender=user) | Q(recipient=user), day__gte=today(), destination__status="published",
            sender__is_active=True, recipient__is_active=True,
        ).exclude(sender_id__in=hidden).exclude(recipient_id__in=hidden).select_related(
            "sender", "recipient", "destination", "plan", "target__route_version", "room").order_by("-id")
        items = []
        for item in invitations:
            incoming = item.recipient_id == user.pk
            state = item.state
            plan = item.plan
            if item.room_id:
                if state in ("accepted", "pending") and not (state == "pending" and pairs.elapsed(item)):
                    items.append(dict(**pairs.summary(item, user), title="两人小队", pair=True))
                continue
            if state == "pending" and (
                not item.target_id or instant(item.day, item.departure) <= timezone.now() or
                (plan and (plan.hidden_at or plan.itinerary_revision != item.itinerary_revision or
                           effective_join_state(plan, timezone.now()) != "open" or s.occupied(plan, timezone.now()) >= plan.max_people))
            ):
                state = "expired"
            if state == "expired":
                continue
            if state == "accepted" and (not plan or plan.hidden_at or plan.lifecycle not in ACTIVE_TRIPS):
                continue
            items.append(dict(id=str(item.uuid), incoming=incoming, state=state, day=item.day,
                              area=plan.public_meet_area if plan else "群聊协商",
                              pair=not item.itinerary_revision,
                              name=profile(item.sender if incoming else item.recipient)["display_name"],
                              destination=item.destination.name, departure=item.departure,
                              title=plan.title if plan else "两人同行",
                              route=plan.route_title_snapshot if plan else
                              (item.target.route_version.title if item.target and item.target.route_version else None),
                              plan_id=str(plan.uuid) if plan and state == "accepted" else None))
        return success_response(dict(people=[solo_data(r, user, {}) for r in rows if (r.destination_id, r.day) not in paired], invitations=items))

    def post(self, request, action=None):
        user = request.user
        inputs = dict(leave=ObjectInput, solo=SoloInput, team=TeamInput, cancel=CancelInput, invite=InviteInput,
                      accept=ObjectInput, decline=ObjectInput, contact=ObjectInput, revoke=ObjectInput)
        require(action in inputs)
        v = validated(inputs[action], request.data)
        if action == "contact":
            s._require_formal_account(user)
            row = contact(user, v["id"])
            token = str(uuid4())
            caches["map_chat"].set(f"outing-contact:{user.pk}:{token}", str(row.uuid), 300)
            return success_response(dict(token=token))

        def work():
            if action not in ("cancel", "decline"):
                s._require_formal_account(user)
            if action in ("invite", "accept", "decline", "revoke", "leave", "solo", "cancel"):
                s.lock_catalog()
            if action == "invite" and v.get("room_id"):
                return pairs.send(user, v)
            if action in ("accept", "decline", "revoke", "leave") and OutingInvite.objects.filter(
                    uuid=v["id"], room__isnull=False).exists():
                return pairs.respond(user, v["id"], action)
            require(action != "leave")
            if "day" in v:
                require(today() <= v["day"] <= today() + timedelta(days=366), "DATE_RANGE")
                if v.get("departure"):
                    require(instant(v["day"], v["departure"]) > timezone.now(), "DEPARTURE_PASSED")
            if action == "solo":
                return save_solo(user, v)
            if action == "cancel":
                row = get_object_or_404(Outing.objects.select_for_update(), uuid=v["id"], user=user)
                require(row.revision == v["revision"])
                require(not pairs.active().filter(pairs.involved(user), destination=row.destination,
                                                  day=row.day).exists(), "ALREADY_IN_TEAM")
                expire(row)
                row.delete()
                return dict(ok=True)
            if action == "team":
                s.lock_catalog()
                place = get_object_or_404(visible_destinations(), uuid=v["destination_id"])
                require(not joined(place, v["day"], user), "ALREADY_IN_TEAM")
                return dict(plan_id=str(team(user, v).uuid))
            if action == "invite":
                return invite(user, v)
            if action == "revoke":
                item = get_object_or_404(OutingInvite.objects.select_for_update(), uuid=v["id"], sender=user)
                require(item.state == "pending")
                item.state = "expired"
                item.save(update_fields=["state"])
                return dict(ok=True)
            return respond(user, v["id"], action == "accept")

        try:
            return success_response(s.mutate(user, "outing."+action, request_key(request), v, work))
        except Failure as err:
            raise APIError(err.code, status_code=err.status)
