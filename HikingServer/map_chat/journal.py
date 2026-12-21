"""Transactional account changes. Shared destination events use the room vector instead."""

from collections import defaultdict
from contextlib import contextmanager
from contextvars import ContextVar
from datetime import timedelta

from django.db import transaction
from django.db.models import F
from django.utils.timezone import now

from .models import AccountInboxClock, InboxChange

_pending = ContextVar("map_chat_journal", default=None)
# Only semantic changes are journalled. No message text, previews or signed credentials.
_SCOPES = {
    "inbox.changed": ("room", "revalidate"),
    "relationship.changed": ("relationship", "revalidate"),
    "permission.changed": ("all", "drop"),
    "services.changed": ("service", "revalidate"),
    "access.revoked": ("room", "drop"),
    "quota.changed": ("relationship", "revalidate"),
}


@contextmanager
def collect():
    """Flush in sorted lock order at the end of the owning business transaction."""
    parent = _pending.get()
    changes = defaultdict(dict)
    token = _pending.set(changes)
    try:
        yield
        if parent is None:
            if changes:
                append(changes)
        else:
            for uid, events in changes.items():
                for key, op in events.items():
                    if parent[uid].get(key) != "drop":
                        parent[uid][key] = op
    finally:
        _pending.reset(token)


def record(user_id, event, room_id=None):
    if event not in _SCOPES:
        return
    kind, op = _SCOPES[event]
    if kind == "room" and not room_id:
        return
    changes = _pending.get()
    if changes is None:
        append({user_id: {(kind, room_id): op}})
    elif changes[user_id].get((kind, room_id)) != "drop":
        changes[user_id][kind, room_id] = op


@transaction.atomic
def append(changes):
    ids = sorted(changes)
    clocks = AccountInboxClock.objects
    # Skip writes on the common path of existing accounts.
    present = set(clocks.filter(user_id__in=ids).values_list("user_id", flat=True))
    missing = [AccountInboxClock(user_id=uid) for uid in ids if uid not in present]
    if missing:
        clocks.bulk_create(missing, ignore_conflicts=True)
    locks = list(clocks.select_for_update().filter(user_id__in=ids).order_by("user_id"))
    if len(locks) != len(ids):
        raise RuntimeError("Inbox change clock unavailable")
    clocks.filter(user_id__in=ids).update(revision=F("revision") + 1)
    stamp = now()
    InboxChange.objects.bulk_create(
        [
            InboxChange(
                user_id=clock.user_id,
                revision=clock.revision + 1,
                ordinal=i,
                kind=kind,
                object_id=key,
                op=op,
                created_at=stamp,
            )
            for clock in locks
            for i, ((kind, key), op) in enumerate(changes[clock.user_id].items())
        ],
        batch_size=500,
    )


@transaction.atomic
def snapshot(user, after=None):
    """Acquire a committed account boundary and an independent projection revision."""
    from .core import fail

    clock, _ = AccountInboxClock.objects.select_for_update().get_or_create(user=user)
    if after is not None and not clock.min_retained <= after <= clock.revision:
        fail("CURSOR_EXPIRED", 410)
    clock.counter_rev += 1
    clock.save(update_fields=["counter_rev"])
    dirty = set()
    invalidations = {}
    if after is not None and after < clock.revision:
        changes = InboxChange.objects.filter(
            user=user, revision__gt=after, revision__lte=clock.revision
        )
        window = list(
            changes.order_by("revision", "ordinal").values_list(
                "kind", "object_id", "op"
            )[:5001]
        )
        if len(window) > 5000:
            fail("CURSOR_EXPIRED", 410)
        for kind, target, op in window:
            key = str(target) if target else None
            if kind in ("relationship", "room") and key:
                dirty.add(key)
            if kind == "room" and op == "revalidate":
                continue
            if kind == "all":
                # The sync endpoint compares visibility_revision and sends a single reset.
                continue
            if invalidations.get((kind, key), {}).get("action") != "drop":
                invalidations[kind, key] = {
                    "scope": kind,
                    "target_id": key,
                    "action": op,
                    "revision": clock.counter_rev,
                }
    return clock.counter_rev, clock.revision, dirty, list(invalidations.values())


def prune(stamp, limit=2000):
    """Advance the floor only for removed revisions. Never cut a batch in half."""
    cutoff = stamp - timedelta(days=8)
    pages = InboxChange.objects.filter(created_at__lt=cutoff).order_by(
        "created_at", "id"
    )
    through = {}
    for uid, revision in pages.values_list("user_id", "revision")[:limit]:
        through[uid] = max(through.get(uid, 0), revision)
    total = 0
    for uid in sorted(through):
        with transaction.atomic():
            clock = (
                AccountInboxClock.objects.select_for_update()
                .filter(user_id=uid)
                .first()
            )
            if not clock or clock.min_retained >= through[uid]:
                continue
            rows = InboxChange.objects.filter(user_id=uid, revision__lte=through[uid])
            if rows.filter(created_at__gte=cutoff).exists():
                continue
            total += rows.delete()[0]
            clock.min_retained = through[uid]
            clock.save(update_fields=["min_retained"])
    return total
