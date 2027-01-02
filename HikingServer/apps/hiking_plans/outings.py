"""Destination-local calendar. Plan/Participant remain authoritative for teams."""
from collections import defaultdict
from datetime import datetime, time, timedelta
from uuid import uuid4
from zoneinfo import ZoneInfo

from django.core.cache import caches
from django.db.models import Prefetch, Q, F, Exists, OuterRef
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
from .models import Outing, OutingInvite, Participant, PlanBlock
from .presentation import profile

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
    outgoing = Q(sender_id=row.user_id, destination_id=row.destination_id, day=row.day)
    pairs.expire_pending(OutingInvite.objects.filter(Q(target=row) | outgoing))


def retire_solo(plan, user):
    if not plan.starts_at or not plan.destination_id:
        return
    day = plan.starts_at.astimezone(ZONE).date()
    require(not pairs.active().filter(pairs.involved(user), destination_id=plan.destination_id,
                                      day=day).exists(), "ALREADY_IN_TEAM")
    pairs.expire_pending(OutingInvite.objects.filter(sender=user, destination_id=plan.destination_id,
                                                     day=day))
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
    plaza = fields.BooleanField(default=False)
    destination_id = fields.UUIDField()
    day = fields.DateField()
    days = fields.IntegerField(min_value=1, max_value=42, default=1)


def active_teams(place, start, end, *, owner_id=None):
    from .presentation import recruitment_plans
    now = timezone.now()
    return recruitment_plans(now, include_invites_for=owner_id).filter(
        destination=place, join_state="open", organizer__is_active=True,
        starts_at__gte=instant(max(today(), start)), starts_at__lt=instant(end),
    ).filter(Q(signup_ends_at=None) | Q(signup_ends_at__gt=now))


def joined(place, day, user):
    if pairs.active().filter(pairs.involved(user), destination=place, day=day).exists():
        return True
    return active_teams(place, day, day + timedelta(days=1), owner_id=user.pk).filter(
        Q(organizer=user) | Q(participants__user=user, participants__status="accepted")
    ).exists()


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
    plaza = not admin and v.get("plaza", False)
    if plaza:
        require(v["days"] <= 30, "DATE_RANGE")
    detail = v["days"] == 1 or plaza
    hidden = excluded(user)
    counts = defaultdict(set)
    totals = defaultdict(int)
    singles = defaultdict(int)
    teams, people = [], []
    casts = []
    my_teams = defaultdict(list)
    faces = defaultdict(list)
    accepted = Participant.objects.filter(status="accepted", user__is_active=True,
                                          confirmed_revision=F("plan__itinerary_revision"))
    owner_id = user.pk if user.is_authenticated and not admin else None
    plans = active_teams(place, start, end, owner_id=owner_id).exclude(organizer_id__in=hidden).prefetch_related(
        Prefetch("participants", queryset=accepted, to_attr="enrolled"))
    if detail:
        from map_chat.team_routes import available_routes
        plans = plans.annotate(route_visible=Exists(available_routes().filter(pk=OuterRef("route_version_id"))))
        plans = plans.annotate(requested=Exists(Participant.objects.filter(
            Q(application_expires_at=None) | Q(application_expires_at__gt=now),
            plan_id=OuterRef("pk"), user_id=user.pk, status="pending")))
    for plan in plans:
        departure = plan.starts_at.astimezone(ZONE)
        day = departure.date()
        ids = {plan.organizer_id, *(m.user_id for m in plan.enrolled)}
        counts[day].update(ids - hidden)
        member = user.pk in ids
        if member:
            my_teams[day].append(dict(id=str(plan.uuid), title=plan.title, size=len(ids),
                                      organizer=plan.organizer_id == user.pk))
        totals[day] += 1
        if user.is_authenticated and len(faces[day]) < 4:
            faces[day].append(plan.organizer)
        if detail:
            if admin:
                teams.append(dict(id=str(plan.uuid), title=plan.title, starts_at=plan.starts_at,
                                  lifecycle=plan.lifecycle, size=len(ids), capacity=plan.max_people))
            else:
                # Discovery never exposes the roster, room, invitation code or exact meeting point.
                teams.append(dict(id=str(plan.uuid), title=plan.title, size=len(ids), capacity=plan.max_people,
                                  visibility=plan.visibility,
                                  departure=departure.strftime("%H:%M"),
                                  route_title=plan.route_version.title if plan.route_visible else None,
                                  member=member, pending=not member and plan.requested))
                if plaza:
                    # Keep the viewer first for local wardrobe edits. Never serialize IDs.
                    ordered = sorted(ids, key=lambda uid: (uid != owner_id, uid != plan.organizer_id, uid))
                    casts.append([uid if uid not in hidden else None for uid in ordered])
                    teams[-1].update(day=day, area=plan.public_meet_area,
                                     route_id=str(plan.route_version.uuid) if plan.route_visible else None)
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
        rows = rows.select_related("user__hikingprofile", "destination", "route_version").order_by("departure", "pk")
    else:
        rows = rows.select_related("user__hikingprofile") if user.is_authenticated else rows.only("user_id", "day", "visible")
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
    singles_data = [solo_data(row, user, portraits) for row in people]
    if plaza and (people or casts):
        from hiking_routes.profiles import visible_profiles
        needed = {p.user_id for p in people}
        needed.update(uid for cast in casts for uid in cast if uid is not None)
        looks = dict(visible_profiles(user).filter(user_id__in=needed)
                     .values_list("user_id", "plaza_look"))
        if owner_id in needed and owner_id not in looks:
            from hiking_routes.models import HikingProfile
            looks[owner_id] = HikingProfile.objects.filter(user_id=owner_id).values_list("plaza_look", flat=True).first()
        for team, cast in zip(teams, casts):
            team["member_looks"] = [looks.get(uid) or None for uid in cast]
        for person, record in zip(people, singles_data):
            record["look"] = looks.get(person.user_id) or None
    teams.sort(key=lambda p: (not p["member"], not p["pending"], p["size"] >= p["capacity"], p["departure"] or "99"))
    return dict(
        days=[dict(day=d, count=len(ids), teams=totals[d], singles=singles[d], mine=user.pk in ids, my_teams=my_teams[d], my_pair=my_pairs.get(d),
                   faces=[dict(initial=profile(u)["display_name"][:1], avatar_url=portraits.get(u.pk, {}).get("avatar_url"))
                          for u in dict.fromkeys(faces[d])])
              for d, ids in sorted(counts.items())],
        teams=teams, people=singles_data,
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


class ObjectInput(fields.Serializer):
    id = fields.UUIDField()


class CancelInput(ObjectInput):
    revision = fields.IntegerField()


class InviteInput(ObjectInput):
    room_id = fields.UUIDField()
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


def contact(user, uid, lock=False):
    query = Outing.objects.filter(visible=True, user__is_active=True, destination__status="published",
                                  day__gte=today()).exclude(user=user).exclude(user_id__in=excluded(user))
    if lock:
        query = query.select_for_update()
    return get_object_or_404(query, uuid=uid)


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
            "sender", "recipient", "destination", "target__route_version", "room").order_by("-id")
        items = []
        for item in invitations:
            if item.room_id and item.state in ("accepted", "pending") and not (item.state == "pending" and pairs.elapsed(item)):
                items.append(dict(**pairs.summary(item, user), title="两人同行", pair=True))
        return success_response(dict(people=[solo_data(r, user, {}) for r in rows if (r.destination_id, r.day) not in paired], invitations=items))

    def post(self, request, action=None):
        user = request.user
        inputs = dict(leave=ObjectInput, solo=SoloInput, cancel=CancelInput, invite=InviteInput,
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
            if action == "invite":
                return pairs.send(user, v)
            if action in ("accept", "decline", "revoke", "leave"):
                return pairs.respond(user, v["id"], action)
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

        try:
            return success_response(s.mutate(user, "outing."+action, request_key(request), v, work))
        except Failure as err:
            raise APIError(err.code, status_code=err.status)
