from django.conf import settings
from django.db import transaction
from django.db.models.signals import post_delete, post_save
from django.dispatch import receiver
from django.utils.timezone import now

from hiking_plans.models import Participant, Plan
from hiking_routes.models import Destination

from .core import author_for, bump_visibility, emit, inbox_for, notify_room, notify_user
from .models import Room, TeamMember
from .journal import collect


@transaction.atomic
def sync_destination(dest):
    state = {"published": "open", "merged": "archived"}.get(dest.status, "closed")
    room, created = Room.objects.select_for_update().get_or_create(
        destination=dest,
        defaults=dict(
            type="destination",
            state=state,
            timezone="Asia/Shanghai",
            avatar_enabled=settings.IM_AVATARS,
            presence_enabled=settings.IM_PRESENCE,
            image_enabled=settings.IM_IMAGES,
        ),
    )
    if created:
        return room
    if state != "open" or not room.operator_disabled and room.state != "read_only":
        room.state = state
    if dest.merged_into_id:
        room.archive_target = Room.objects.filter(destination=dest.merged_into).first()
    room.revision += 1
    room.save()
    emit(room, "room.changed", room.uuid, room.revision)
    if state != "open":
        notify_room(room, "room.closed")
    return room


@transaction.atomic
@collect()
def sync_plan(plan):
    terminal = plan.lifecycle in ("completed", "cancelled", "expired")
    room = Room.objects.select_for_update().filter(plan=plan).first()
    if not room and (terminal or plan.lifecycle == "draft" or plan.max_people < 2):
        return
    if not room:
        room = Room.objects.create(
            type="team", state="open", plan=plan, timezone=plan.timezone, image_enabled=settings.IM_IMAGES
        )
    active = {plan.organizer_id}
    active.update(
        plan.participants.filter(status="accepted", confirmed_revision=plan.itinerary_revision).values_list(
            "user_id", flat=True
        )
    )
    frozen = set(plan.participants.filter(status="reconfirm").values_list("user_id", flat=True))
    current = {m.user_id: m for m in TeamMember.objects.filter(room=room).select_related("user")}
    state = "read_only" if terminal else "open"
    if plan.hidden_at or plan.max_people < 2 or plan.lifecycle == "draft":
        state = "closed"
    changed = room.state != state
    for uid, m in current.items():
        if uid not in active and m.revoked_at is None:
            m.revoked_at = now()
            m.terminal_readable = False
            if uid in frozen:
                m.itinerary_revision = -1
            m.save()
            bump_visibility(m.user)
            notify_user(uid, "access.revoked", room_id=str(room.uuid))
            changed = True
        elif uid not in active and m.itinerary_revision == -1 and uid not in frozen:
            m.itinerary_revision = 0
            m.save()
    for uid in active:
        member = current.get(uid)
        if terminal and (not member or member.revoked_at):
            continue
        if not member:
            member = TeamMember(
                room=room, user_id=uid, membership_epoch=1, visible_from_seq=room.last_seq + 1
            )
        elif member.revoked_at:
            if member.itinerary_revision != -1:
                member.membership_epoch += 1
                member.visible_from_seq = room.last_seq + 1
            member.joined_at = now()
            bump_visibility(member.user)
        elif member.itinerary_revision == plan.itinerary_revision and member.terminal_readable == terminal:
            continue
        member.itinerary_revision = plan.itinerary_revision
        member.revoked_at = None
        member.terminal_readable = terminal
        member.save()
        inbox_for(room, member.user)
        author_for(room, member.user)
        notify_user(uid, "inbox.changed", room_id=str(room.uuid))
        changed = True
    if changed:
        room.member_revision += 1
        notify_room(room, "team.position_changed", member_revision=room.member_revision)
        room.state = state
        room.revision += 1
        room.save()
        emit(room, "room.changed", room.uuid, room.revision)
    return room


@receiver(post_save, sender=Destination)
def destination_changed(sender, instance, raw=False, **kwargs):
    if settings.IM_ENABLED and not raw:
        sync_destination(instance)


@receiver(post_save, sender=Plan)
def plan_changed(sender, instance, raw=False, **kwargs):
    if settings.IM_ENABLED and not raw:
        sync_plan(instance)


@receiver(post_save, sender=Participant)
@receiver(post_delete, sender=Participant)
def participant_changed(sender, instance, raw=False, **kwargs):
    if settings.IM_ENABLED and not raw:
        plan = Plan.objects.filter(pk=instance.plan_id).first()
        if plan:
            sync_plan(plan)


@transaction.atomic
@collect()
def deactivate_account(user):
    """Revoke aliases and content before account anonymization, preserving peer messages."""
    from django.core.cache import caches
    from django.db.models import Q

    from .messages import remove
    from .models import (
        Author,
        DmQuota,
        DmReservation,
        Inbox,
        Media,
        Message,
        Pair,
        Reaction,
        Receipt,
    )

    # Lock pairs before rooms to match message publication and quota settlement.
    pairs = Pair.objects.select_for_update().filter(Q(user_low=user) | Q(user_high=user)).order_by("pk")
    for pair in pairs:
        pair.dialogue_opened_at = None
        pair.revision += 1
        pair.save()
        DmReservation.objects.filter(pair=pair).delete()
        DmQuota.objects.filter(pair=pair).update(used=0, reserved=0, sent_ordinary=False)
        peer = pair.user_high if pair.user_low_id == user.pk else pair.user_low
        notify_user(peer.pk, "relationship.changed")
        bump_visibility(peer)
    from hiking_routes.models import HikingFollow
    HikingFollow.objects.filter(Q(follower=user) | Q(target=user)).delete()
    items = Message.objects.filter(author__user=user, state__in=("pending", "published"))
    total = 0
    for room in Room.objects.select_for_update().filter(pk__in=items.values("room")).order_by("pk"):
        for message in items.select_for_update().filter(room=room):
            remove(message, state="withdrawn")
            total += 1
    Media.objects.filter(owner=user, message=None).update(state="cancelled", phase="purge", expires_at=now())
    Author.objects.filter(user=user).update(user=None, disabled_at=now())
    from .models import MessageFlag, ScheduledMessage, PrivateChange, CardProgress, CardReminder
    for model in (MessageFlag, ScheduledMessage, PrivateChange, CardProgress, CardReminder):
        model.objects.filter(user=user).delete()
    Receipt.objects.filter(user=user).delete()
    Inbox.objects.filter(user=user).delete()
    Reaction.objects.filter(user=user).delete()
    TeamMember.objects.filter(user=user, revoked_at=None).update(revoked_at=now(), terminal_readable=False)
    if not (settings.IM_ENABLED or settings.IM_MAINTAIN):
        return total
    cache = caches["map_chat"]
    for kind in ("anonymous", "avatar", "team"):
        key = f"im:owner:{kind}:{user.pk}"
        sid = cache.get(key)
        if sid:
            cache.delete_many([key, "im:point:" + sid, "im:lease:" + sid])
    return total

@receiver([post_save, post_delete], sender="hiking_plans.OutingInvite")
@collect()
def invite_changed(sender, instance, **kwargs):
    for uid in (instance.sender_id, instance.recipient_id):
        notify_user(uid, "services.changed", kind="outing")


@transaction.atomic
def invalidate_resources(kind, pk):
    """Invalidate shared cards under the room lock, once per published message."""
    from django.db.models import Q
    from hiking_routes.models import RouteVersion
    from .models import ResourceRef
    from .collaboration import resource

    target = Q(kind=kind, entity_id=pk)
    if kind == "destination":
        routes = RouteVersion.objects.filter(primary_destination__uuid=pk).values("route__uuid")
        target |= Q(kind="route", entity_id__in=routes)
    refs = ResourceRef.objects.filter(target, invalidated_at=None, message__state="published")
    for ref in refs.select_related("message").order_by("message__room_id", "pk"):
        fields = (ref.message.extension or {}).get("resource")
        if not fields or resource(fields):
            continue
        room = Room.objects.select_for_update().get(pk=ref.message.room_id)
        ref.message.refresh_from_db()
        if ref.message.state != "published":
            continue
        if not ResourceRef.objects.filter(pk=ref.pk, invalidated_at=None).update(invalidated_at=now()):
            continue
        ref.message.version += 1
        ref.message.save(update_fields=["version"])
        emit(room, "resource.invalidated", ref.message.uuid, ref.message.version)
        emit(room, "message.updated", ref.message.uuid, ref.message.version)


@receiver(post_save, sender="hiking_routes.Route")
@receiver(post_save, sender=Destination)
@receiver(post_save, sender=Plan)
def shared_resource_changed(sender, instance, created=False, raw=False, **kwargs):
    if settings.IM_ENABLED and not raw and not created:
        invalidate_resources(sender._meta.model_name, instance.uuid)
