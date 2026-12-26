from datetime import timedelta

from django.db.models import Case, Exists, F, OuterRef, Q, Subquery, Value, When
from django.db.models.functions import Coalesce

from .extras_models import InviteRedemption, PlanNotification
from .models import Participant, Plan
from .presentation import ACTIVE_TRIPS, available_route_filter, occupied_filter, plan_data


MEETING_REMINDER_WINDOW = timedelta(hours=24)


def home_plans(query, user, now):
    participation = Participant.objects.filter(user=user, plan_id=OuterRef("pk"))
    cancelling_notice = PlanNotification.objects.filter(
        plan_id=OuterRef("pk"), recipient=user, kind="cancelled", read_at__isnull=True,
    ).order_by("-id")
    valid_invite = InviteRedemption.objects.filter(
        user=user, invite__plan_id=OuterRef("pk"), invite__revoked_at__isnull=True, invite__expires_at__gt=now,
    )
    query = query.filter(hidden_at__isnull=True).annotate(
        home_notice=Subquery(cancelling_notice.values("uuid")[:1]),
        home_member=Exists(participation.filter(occupied_filter(now))),
        home_pending=Exists(participation.filter(status=Participant.Status.PENDING).exclude(application_expires_at__lte=now)),
        home_reconfirm_due=Subquery(participation.filter(
            status=Participant.Status.RECONFIRM, reconfirm_due_at__gt=now,
        ).values("reconfirm_due_at")[:1]),
        home_invited=Exists(valid_invite),
    )
    owned = Q(organizer=user)
    member = Q(home_member=True)
    pending = Q(home_pending=True) & (Q(visibility=Plan.Visibility.PUBLIC) | Q(home_invited=True))
    cancellation = Q(lifecycle=Plan.Lifecycle.CANCELLED, home_notice__isnull=False)
    active = Q(lifecycle__in=ACTIVE_TRIPS) & (
        Q(lifecycle=Plan.Lifecycle.SCHEDULED, meet_at__gt=now)
        | Q(lifecycle=Plan.Lifecycle.CONFIRMED) & (Q(ends_eta__isnull=True) | Q(ends_eta__gt=now))
    )
    active_roles = owned | (~Q(visibility=Plan.Visibility.PRIVATE) & (member | pending))
    query = query.filter(cancellation | (owned & Q(lifecycle=Plan.Lifecycle.DRAFT)) | (active & active_roles))

    route_unavailable = active & (owned | member) & ~available_route_filter() & (
        Q(route_version__isnull=False) | ~Q(visibility=Plan.Visibility.PRIVATE)
    )
    needs_reconfirmation = Q(home_reconfirm_due__isnull=False)
    imminent = (owned | member) & Q(meet_at__gt=now, meet_at__lte=now + MEETING_REMINDER_WINDOW)
    return query.annotate(
        home_attention=Case(
            When(cancellation, then=Value("plan_cancelled")),
            When(route_unavailable, then=Value("route_unavailable")),
            When(needs_reconfirmation, then=Value("itinerary_changed")),
            When(imminent & Q(lifecycle=Plan.Lifecycle.SCHEDULED), then=Value("waiting_confirmation")),
            When(imminent & Q(lifecycle=Plan.Lifecycle.CONFIRMED), then=Value("upcoming_meeting")),
        ),
        home_rank=Case(
            When(cancellation | route_unavailable | needs_reconfirmation, then=Value(0)),
            When(imminent, then=Value(1)),
            When(active, then=Value(2)),
            default=Value(3),
        ),
        home_due=Case(When(active | cancellation, then=Coalesce("home_reconfirm_due", "meet_at"))),
    ).order_by("home_rank", F("home_due").asc(nulls_last=True),
               F("meet_at").asc(nulls_last=True), "-updated_at", "pk")


def home_plan_data(plan, user, now):
    data = plan_data(plan, user, now=now, route_preview=False)
    fields = (
        "id", "client_uuid", "title", "destination_id", "destination_name", "route_id", "route_version_id",
        "route_title", "difficulty", "visibility", "lifecycle", "join_state", "revision", "itinerary_revision",
        "starts_at", "meet_at", "ends_eta", "signup_ends_at", "timezone", "public_meet_area", "min_people",
        "max_people", "seats_remaining", "role", "application_status", "needs_attention", "action_due_at",
        "allowed_actions", "has_route", "route_available", "created_at", "updated_at", "server_time", "cancel_reason",
    )
    return {
        **{field: data[field] for field in fields if field in data},
        "home_attention": plan.home_attention,
        "home_notice_id": str(plan.home_notice) if plan.home_notice else None,
    }
