"""HK-30 local administrative fixture. Only touches a new, invitation-only two-person plan.

Run in HikingServer:
  .venv/bin/python scripts/hk30_local_team.py --leader 38 --member 39 --run <UUID> --delay-seconds 180
Repeat with --apply to commit after preflight. A repeated UUID only reports the original plan.
No login, impersonation, synthetic message, APNs call, task pump or public route creation.
The usual worker will handle the two real T-24h jobs. Reopen the inbox on both devices
after commit (this script does not use the running websocket service).
"""

import argparse
import json
import os
import sys
from datetime import UTC, timedelta
from pathlib import Path
from uuid import UUID, uuid4, uuid5, NAMESPACE_URL
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parents[1]
PAIR = {38, 39}
ZONE = ZoneInfo("Asia/Shanghai")
LABEL = "HK30 验收 · 仅限两人联调"
LOCAL = ("django.db.backends.mysql", "127.0.0.1", "3306", "hiking_local")


class Refused(Exception):
    pass


def require(ok, reason):
    if not ok:
        raise Refused(reason)


def local_connection_only(event, args):
    if event == "socket.connect":
        require(args[1] == ("127.0.0.1", 3306), "仅允许访问指定的本机 MySQL")


def check_database(config):
    actual = tuple(str(config.get(k)) for k in ("ENGINE", "HOST", "PORT", "NAME"))
    require(
        actual == LOCAL
        and not set(config.get("OPTIONS", {})) - {"charset", "isolation_level"},
        "仅限 127.0.0.1:3306/hiking_local，拒绝其他数据库与额外连接参数",
    )


def configure():
    sys.addaudithook(local_connection_only)
    sys.path.insert(0, str(ROOT))
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.settings"
    import django
    from django.conf import settings

    check_database(settings.DATABASES["default"])
    # InnoDB next-key locks keep retire_solo() from racing an existing solo outing.
    settings.DATABASES["default"]["OPTIONS"]["isolation_level"] = "serializable"
    settings.PUSH_EXTERNAL_ENABLED = False
    settings.CHANNEL_LAYERS = {
        "default": {"BACKEND": "channels.layers.InMemoryChannelLayer"}
    }
    settings.LOGGING_CONFIG = None
    django.setup()
    from django.db import connection

    check_database(connection.settings_dict)
    with connection.cursor() as c:
        c.execute("SELECT DATABASE(), @@port, @@transaction_isolation")
        name, port, isolation = c.fetchone()
    require(
        (name, port, isolation) == ("hiking_local", 3306, "SERIALIZABLE"),
        "实际数据库或事务隔离级别不匹配",
    )


def route_for(day, requested):
    from django.db.models import F, Q
    from hiking_plans.models import Outing, OutingInvite
    from hiking_routes.models import RouteVersion

    occupied = Outing.objects.filter(day=day, user_id__in=PAIR).values("destination_id")
    related = OutingInvite.objects.filter(
        Q(sender_id__in=PAIR) | Q(recipient_id__in=PAIR), day=day
    ).values("destination_id")
    q = (
        RouteVersion.objects.filter(
            route__status="published",
            route__published_version_id=F("pk"),
            primary_destination__status="published",
            route__destination_id=F("primary_destination_id"),
            coverage="complete",
            demo=False,
        )
        .exclude(primary_destination_id__in=occupied)
        .exclude(primary_destination_id__in=related)
    )
    if requested:
        q = q.filter(uuid=requested)
    version = q.select_related("primary_destination").order_by("pk").first()
    require(
        version is not None,
        "没有符合条件的已发布完整路线，或该地点同日已有相关出行、邀请",
    )
    return version


def inspect_plan(plan, leader, member):
    from django.contrib.auth.models import AnonymousUser
    from hiking_plans.models import PlanInvite
    from hiking_plans.presentation import can_read
    from map_chat.core import get_room
    from map_chat.models import Room, Inbox, TeamMember
    from map_chat.rooms import thread
    from push_core.models import ReminderJob

    require(
        plan.visibility == "invite"
        and plan.lifecycle == "confirmed"
        and plan.join_state == "closed"
        and plan.max_people == 2
        and plan.title.startswith(LABEL)
        and plan.organizer_id == leader.pk
        and not plan.hidden_at
        and not can_read(plan, AnonymousUser()),
        "非预期行程，不作更改",
    )
    require(
        not PlanInvite.objects.filter(plan=plan, revoked_at=None).exists(), "邀请未撤销"
    )
    require(
        list(plan.participants.values_list("user_id", "status"))
        == [(member.pk, "accepted")],
        "行程成员不符",
    )
    room = Room.objects.get(plan=plan, type="team")
    for q in (
        Inbox.objects.filter(room=room),
        TeamMember.objects.filter(room=room, revoked_at=None),
    ):
        require(set(q.values_list("user_id", flat=True)) == PAIR, "会话用户不符")
    for who in (leader, member):
        require(can_read(plan, who), "无权查看行程")
        visible = get_room(who, room.uuid, write=True)
        item = thread(
            visible,
            who,
            Inbox.objects.get(room=room, user=who),
            skip=True,
            visibility=1,
        )
        require(
            item and item["folder"] == "main" and item["title"] == plan.title,
            "消息页不可见",
        )
    jobs = list(
        ReminderJob.objects.filter(
            plan=plan, time_rev=plan.itinerary_revision, slot="server_24h"
        )
    )
    trigger = plan.meet_at - timedelta(hours=24)
    require(
        len(jobs) == 2
        and {j.user_id for j in jobs} == PAIR
        and all(j.trigger_utc == trigger for j in jobs),
        "提醒任务不匹配",
    )
    return dict(
        plan_id=str(plan.uuid),
        room_id=str(room.uuid),
        title=plan.title,
        trigger=trigger.astimezone(ZONE).isoformat(),
        meet=plan.meet_at.astimezone(ZONE).isoformat(),
        reminders=[j.state for j in jobs],
    )


def create(args):
    from django.conf import settings
    from django.contrib.auth import get_user_model
    from django.db import connection, transaction
    from django.utils.timezone import now
    from hiking_plans import services as plans, serializers as inputs
    from hiking_plans.extras import (
        blocked_between,
        digest,
        invite_token,
        revoke_plan_invites,
    )
    from hiking_plans.extra_views import owner_plan, require_current_invite
    from hiking_plans.models import Plan, PlanInvite, InviteRedemption
    from map_chat.core import blocked_ids
    from map_chat.journal import collect
    from push_core.models import Delivery, Notice

    require(
        {args.leader, args.member} == PAIR and 30 <= args.delay_seconds <= 3600,
        "仅支持 38/39 和 30–3600 秒延时",
    )
    if os.environ.get("DJANGO_SETTINGS_MODULE") == "hiking_server.test_settings":
        require(
            connection.vendor == "sqlite"
            and (
                connection.settings_dict["NAME"] == ":memory:"
                or str(connection.settings_dict["NAME"]).startswith(
                    "file:memorydb_default?mode=memory"
                )
            ),
            "仅允许隔离内存测试库",
        )
    else:
        check_database(connection.settings_dict)
        require(
            connection.settings_dict["OPTIONS"].get("isolation_level")
            == "serializable",
            "仅限本地专用进程",
        )
    require(
        settings.PUSH_ENVIRONMENT == "sandbox" and not settings.PUSH_EXTERNAL_ENABLED,
        "仅限沙盒，脚本必须关闭外发",
    )
    require(
        settings.IM_ENABLED and settings.IM_TEXT_ENABLED,
        "请检查本机项目 IM 和文字消息开关",
    )
    identifier = uuid5(NAMESPACE_URL, "hiking-local/hk30/" + str(args.run))
    with transaction.atomic(), collect():
        accounts = get_user_model().objects.filter(pk__in=PAIR, is_active=True)
        if args.apply:
            accounts = accounts.select_for_update()
        people = {u.pk: u for u in accounts.order_by("pk")}
        require(set(people) == PAIR, "指定的两名用户必须存在且有效")
        leader, member = people[args.leader], people[args.member]
        plans._require_formal_account(leader)
        plans._require_formal_account(member)
        require(
            not blocked_between(leader, member)
            and leader.pk not in blocked_ids(member)
            and member.pk not in blocked_ids(leader),
            "两人存在屏蔽关系",
        )
        old = Plan.objects.filter(client_uuid=identifier).first()
        if old:
            return dict(status="unchanged", **inspect_plan(old, leader, member))
        stamp = now().replace(microsecond=0)
        meet = stamp + timedelta(hours=24, seconds=args.delay_seconds)
        start = meet + timedelta(minutes=15)
        version = route_for(start.astimezone(ZONE).date(), args.route_version)
        if not args.apply:
            return dict(
                status="preflight_only",
                route_version=str(version.uuid),
                delay_seconds=args.delay_seconds,
                run=str(args.run),
            )
        body = dict(
            client_uuid=str(identifier),
            title=LABEL + " " + args.run.hex[:6],
            visibility="invite",
            timezone="Asia/Shanghai",
            min_people=2,
            max_people=2,
            intro="仅用于通知和队伍消息验收，不组织线下活动。",
            destination_id=str(version.primary_destination.uuid),
            route_version_id=str(version.uuid),
            meet_at=meet.isoformat(),
            starts_at=start.isoformat(),
            ends_eta=(start + timedelta(hours=2)).isoformat(),
            signup_ends_at=(meet - timedelta(hours=1)).isoformat(),
            public_meet_area="HK30 验收，无实际集合",
            meeting=dict(address="HK30 仅联调，请勿前往"),
        )
        draft = inputs.DraftInput(data=body)
        draft.is_valid(raise_exception=True)
        info = plans.create_draft(leader, draft.validated_data)
        pid = info["id"]
        info = plans.publish(
            pid, leader, {"revision": info["revision"], "visibility": "invite"}
        )
        plan = owner_plan(pid, leader)
        # No request or API identity is synthesized. Provision only the one temporary
        # access grant needed for the normal application and approval domain checks.
        expiry = stamp + timedelta(minutes=5)
        require(
            plan.visibility == "invite"
            and plan.join_state == "open"
            and expiry < plan.signup_ends_at,
            "不能邀请",
        )
        uid = uuid4()
        invitation = PlanInvite.objects.create(
            uuid=uid,
            plan=plan,
            issued_by=leader,
            expires_at=expiry,
            token_hash=digest(invite_token(uid)),
            key_digest=digest(str(args.run)),
            request_hash=digest(f"{pid}:{expiry.astimezone(UTC).isoformat()}"),
        )
        require_current_invite(invitation, plan)
        InviteRedemption.objects.create(invite=invitation, user=member)
        join = inputs.ApplyInput(
            data={
                "itinerary_revision": info["itinerary_revision"],
                "rules_accepted": True,
                "note": "HK30 验收",
            }
        )
        join.is_valid(raise_exception=True)
        app = plans.submit_application(pid, member, join.validated_data)
        plan.refresh_from_db()
        plans.decide(
            pid,
            app["application_id"],
            leader,
            dict(revision=plan.revision, decision="approve", reason="HK30 验收"),
        )
        revoke_plan_invites(plan)
        plan.refresh_from_db()
        closed = plans.close_signup(pid, leader, dict(revision=plan.revision))
        plans.confirm(pid, leader, dict(revision=closed["revision"]))
        plan.refresh_from_db()
        notices = Notice.objects.filter(
            intent__source_id=pid, intent__source_type__in=("plan", "approval")
        )
        require(
            notices.count() == 3 and not notices.exclude(user_id__in=PAIR).exists(),
            "站内投影与预期不符",
        )
        # Before commit no dispatcher can claim a setup notification.
        setup = Delivery.objects.filter(notice__in=notices)
        require(
            not setup.exclude(
                status__in=("waiting", "cancelled", "suppressed")
            ).exists(),
            "创建阶段投递状态异常",
        )
        setup.filter(status="waiting").update(
            status="suppressed", reason="fixture_setup", updated_at=now()
        )
        result = inspect_plan(plan, leader, member)
        require(
            result["reminders"] == ["pending", "pending"]
            and meet - timedelta(hours=24) > now(),
            "任务过期，请换用更长延时",
        )
        return dict(status="created", **result)


def main():
    p = argparse.ArgumentParser(
        description="HK30 本地双账号邀请制联调，只在传 --apply 时保存"
    )
    p.add_argument("--leader", type=int, required=True)
    p.add_argument("--member", type=int, required=True)
    p.add_argument("--run", type=UUID, required=True)
    p.add_argument("--delay-seconds", type=int, default=180)
    p.add_argument("--route-version", type=UUID)
    p.add_argument("--apply", action="store_true")
    args = p.parse_args()
    try:
        require({args.leader, args.member} == PAIR, "仅限 38/39")
        configure()
        # The create/publish responses normally resolve full geometry via OSS.
        # Only the IDs/revisions are consumed here. Use the DB preview for these
        # transient responses and keep the local-only network guard in place.
        from functools import partial
        from unittest.mock import patch
        from hiking_plans import presentation

        preview = partial(presentation.route_data, compact=True)
        with patch.object(presentation, "route_data", preview):
            print(json.dumps(create(args), ensure_ascii=False))
    except Refused as exc:
        raise SystemExit(str(exc)) from None
    except Exception as exc:
        raise SystemExit(
            f"未完成，请核对配置、业务条件及权限 ({type(exc).__name__})"
        ) from None


if __name__ == "__main__":
    main()
