from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from django.utils.dateparse import parse_datetime
from rest_framework import serializers

from hiking_records.activity_serializers import FiniteFloatField, revision_field

from .models import Participant, Plan


class PlanDateTimeField(serializers.DateTimeField):
    def to_internal_value(self, value):
        # These are instants. The named IANA zone is stored separately for display.
        try:
            parsed = parse_datetime(value) if isinstance(value, str) else value
        except ValueError:
            parsed = None
        if parsed is None or not hasattr(parsed, "utcoffset") or parsed.utcoffset() is None:
            raise serializers.ValidationError("TIME_OFFSET_REQUIRED")
        return super().to_internal_value(value)


class MeetingInput(serializers.Serializer):
    lon = FiniteFloatField(min_value=-180, max_value=180, required=False, allow_null=True)
    lat = FiniteFloatField(min_value=-90, max_value=90, required=False, allow_null=True)
    address = serializers.CharField(max_length=200, allow_blank=True, required=False)
    instructions = serializers.CharField(max_length=1000, allow_blank=True, required=False)
    emergency_guidance = serializers.CharField(max_length=1000, allow_blank=True, required=False)


class PlanFields(serializers.Serializer):
    destination_id = serializers.UUIDField(required=False, allow_null=True)
    route_version_id = serializers.UUIDField(required=False, allow_null=True)
    title = serializers.CharField(max_length=60, allow_blank=True, required=False)
    intro = serializers.CharField(max_length=1000, allow_blank=True, required=False)
    visibility = serializers.ChoiceField(choices=Plan.Visibility.choices, required=False)
    starts_at = PlanDateTimeField(required=False, allow_null=True)
    meet_at = PlanDateTimeField(required=False, allow_null=True)
    ends_eta = PlanDateTimeField(required=False, allow_null=True)
    signup_ends_at = PlanDateTimeField(required=False, allow_null=True)
    timezone = serializers.CharField(max_length=64, required=False)
    min_people = serializers.IntegerField(min_value=1, max_value=1000, required=False)
    max_people = serializers.IntegerField(min_value=1, max_value=1000, required=False)
    public_meet_area = serializers.CharField(max_length=160, allow_blank=True, required=False)
    requirements = serializers.CharField(max_length=1000, allow_blank=True, required=False)
    equipment = serializers.CharField(max_length=1000, allow_blank=True, required=False)
    transport_note = serializers.CharField(max_length=1000, allow_blank=True, required=False)
    cancellation_note = serializers.CharField(max_length=1000, allow_blank=True, required=False)
    cost_low_minor = serializers.IntegerField(min_value=0, max_value=1_000_000_000, required=False, allow_null=True)
    cost_high_minor = serializers.IntegerField(min_value=0, max_value=1_000_000_000, required=False, allow_null=True)
    currency = serializers.RegexField(r"\A[A-Z]{3}\Z", max_length=3, allow_blank=True, required=False)
    meeting = MeetingInput(required=False, allow_null=True)

    def validate_timezone(self, value):
        try:
            ZoneInfo(value)
        except (ValueError, ZoneInfoNotFoundError) as exc:
            raise serializers.ValidationError("INVALID_TIMEZONE") from exc
        return value


class DraftInput(PlanFields):
    client_uuid = serializers.UUIDField()


class EditInput(PlanFields):
    revision = revision_field()
    change_reason = serializers.CharField(max_length=300, allow_blank=True, default="")


class OwnerActionInput(serializers.Serializer):
    revision = revision_field()


class PublishInput(OwnerActionInput):
    visibility = serializers.ChoiceField(choices=Plan.Visibility.choices, required=False)


class ReasonInput(OwnerActionInput):
    reason = serializers.CharField(max_length=300)


class DecisionInput(OwnerActionInput):
    decision = serializers.ChoiceField(choices=("approve", "reject"))
    reason = serializers.CharField(max_length=300, default="", allow_blank=True)


class ItineraryInput(serializers.Serializer):
    itinerary_revision = revision_field()


class ApplyInput(ItineraryInput):
    rules_accepted = serializers.BooleanField()
    note = serializers.CharField(max_length=300, allow_blank=True, default="")

    def validate_rules_accepted(self, value):
        if not value:
            raise serializers.ValidationError("CONFIRM_RULES_REQUIRED")
        return value


class RefreshInput(ApplyInput):
    note = None


class ReconfirmInput(ItineraryInput):
    decision = serializers.ChoiceField(choices=("accept", "decline"))


class PagingInput(serializers.Serializer):
    limit = serializers.IntegerField(default=20, min_value=1, max_value=100)
    cursor = serializers.CharField(max_length=1024, required=False)


class DiscoveryInput(PagingInput):
    destination_id = serializers.UUIDField(required=False)
    route_id = serializers.UUIDField(required=False)
    region = serializers.CharField(max_length=32, allow_blank=True, required=False)
    difficulty = serializers.ChoiceField(choices=("easy", "moderate", "hard", "expert"), required=False)
    seats_available = serializers.BooleanField(required=False, allow_null=True, default=None)

    def get_fields(self):
        fields = super().get_fields()
        fields["from"] = PlanDateTimeField(required=False)
        fields["to"] = PlanDateTimeField(required=False)
        return fields

    def validate(self, attrs):
        if "from" in attrs and "to" in attrs and attrs["from"] >= attrs["to"]:
            raise serializers.ValidationError("INVALID_TIME_RANGE")
        return attrs


class MineInput(PagingInput):
    scope = serializers.ChoiceField(choices=("organized", "created_teams", "joined", "applications", "drafts", "all"), default="all")
    view = serializers.ChoiceField(choices=("home",), required=False)


class ApplicationsInput(PagingInput):
    status = serializers.ChoiceField(choices=Participant.Status.choices, required=False)


class WithdrawInput(serializers.Serializer):
    keep_solo = serializers.BooleanField(default=False)
