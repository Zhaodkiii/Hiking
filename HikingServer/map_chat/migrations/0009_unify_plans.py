from django.db import migrations, transaction


def merge(apps, schema_editor):
    db = schema_editor.connection.alias
    teams = apps.get_model("map_chat", "TrailTeam").objects.using(db)
    requests = apps.get_model("map_chat", "TrailRequest").objects.using(db)
    members = apps.get_model("hiking_plans", "Participant").objects.using(db)
    meetings = apps.get_model("hiking_plans", "PlanMeeting").objects.using(db)
    fields = ("code", "code_expires_at", "transfer_to_id", "route_revision", "adopted", "attendance", "map_consent")
    with transaction.atomic(using=db):
        for team in teams.select_related("plan__route_version").iterator():
            plan = team.plan
            for field in fields:
                setattr(plan, field, getattr(team, field))
            plan.ends_eta = team.expires_at
            plan.meet_at = plan.meet_at or plan.starts_at
            plan.signup_ends_at = plan.meet_at
            plan.published_at = plan.published_at or plan.created_at
            if plan.visibility == "private":
                plan.visibility = "invite"
            if plan.route_version_id:
                plan.route_title_snapshot = plan.route_version.title
            if plan.public_meet_area:
                meetings.get_or_create(plan_id=plan.pk, defaults={"address": plan.public_meet_area})
                plan.public_meet_area = ""
            plan.save(using=db)
            for request in requests.filter(team_id=team.pk):
                if request.user_id == plan.organizer_id:
                    continue
                # Participant already records accepted, removed and departed members.
                existing = members.filter(plan_id=plan.pk, user_id=request.user_id).first()
                if existing and (existing.status in ("accepted", "reconfirm") or request.state != "pending"):
                    continue
                if request.state == "accepted":
                    continue
                members.update_or_create(
                    plan_id=plan.pk, user_id=request.user_id,
                    defaults=dict(
                        uuid=request.uuid, status=request.state,
                        application_revision=plan.itinerary_revision,
                        application_source="map" if request.via_map else "plan" if request.public else "code",
                        application_expires_at=request.expires_at, requested_at=plan.updated_at,
                        joined_at=None, confirmed_revision=None, departed_at=None,
                    ),
                )


class Migration(migrations.Migration):
    dependencies = [
        ("map_chat", "0008_hk30_place_subscriptions"),
        ("hiking_plans", "0006_participant_application_expires_at_and_more"),
    ]
    operations = [
        migrations.RunPython(merge),
        migrations.DeleteModel(name="TrailRequest"),
        migrations.DeleteModel(name="TrailTeam"),
        migrations.RemoveField(model_name="receipt", name="resource_uuid"),
    ]
