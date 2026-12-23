"""Read-only preflight. Django's migration ledger alone cannot detect edited migrations."""

from django.apps import apps
from django.conf import settings
from django.core.checks import Error
from django.db import connection

from hiking_routes.models import HikingFollow

from .models import Pair, Media, TeamCard, MessageFlag, CardProgress, ScheduledMessage, PrivateChange


def schema_mismatches():
    problems = []
    with connection.cursor() as cursor:
        inspector = connection.introspection
        tables = set(inspector.table_names(cursor))
        for model in (*apps.get_app_config("map_chat").get_models(), HikingFollow):
            name = model._meta.db_table
            if name not in tables:
                problems.append(f"{name} missing table")
                continue
            expected = {field.column for field in model._meta.local_concrete_fields}
            actual = {field.name for field in inspector.get_table_description(cursor, name)}
            if expected - actual:
                problems.append(f"{name} missing columns {sorted(expected - actual)}")
            if actual - expected:
                problems.append(f"{name} unexpected columns {sorted(actual - expected)}")
            if model in (Media, TeamCard, MessageFlag, CardProgress, ScheduledMessage, PrivateChange):
                indexes = inspector.get_constraints(cursor, name)
                for idx in model._meta.indexes:
                    columns = [model._meta.get_field(key).column for key in idx.fields]
                    if indexes.get(idx.name, {}).get("columns") != columns:
                        problems.append(f"{name} missing index {idx.name}")
                for fields in model._meta.unique_together:
                    columns = [model._meta.get_field(key).column for key in fields]
                    if not any(i.get("unique") and i.get("columns") == columns for i in indexes.values()):
                        problems.append(f"{name} missing unique constraint {columns}")
                if model is Media and any(
                    i.get("unique") and i.get("columns") == ["message_id"] for i in indexes.values()
                ):
                    problems.append("map_chat_media.message_id is still one-to-one")
        if "map_chat_friend_request" in tables:
            problems.append("map_chat_friend_request obsolete table")
        if Pair._meta.db_table in tables:
            constraints = inspector.get_constraints(cursor, Pair._meta.db_table)
            for index in Pair._meta.indexes:
                columns = [Pair._meta.get_field(field).column for field in index.fields]
                if constraints.get(index.name, {}).get("columns") != columns:
                    problems.append(f"{Pair._meta.db_table} missing or incorrect index {index.name}")
    return problems


def check_dev_server(**kwargs):
    if not settings.IM_ENABLED:
        return []
    problems = schema_mismatches()
    if not problems:
        return []
    return [
        Error(
            "IM database schema mismatch. " + " / ".join(problems),
            hint="Run python manage.py migrate, then python manage.py check_im_schema.",
            id="map_chat.E001",
        )
    ]
