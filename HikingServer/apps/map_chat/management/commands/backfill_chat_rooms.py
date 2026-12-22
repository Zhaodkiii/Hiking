from django.core.management.base import BaseCommand, CommandError
from django.db import transaction

from hiking_plans.models import Plan
from hiking_routes.models import Destination
from map_chat.lifecycle import sync_destination, sync_plan
from map_chat.models import Room


class Command(BaseCommand):
    help = "Audit missing IM room bindings. The default is a dry run."

    def add_arguments(self, parser):
        mode = parser.add_mutually_exclusive_group()
        mode.add_argument("--apply", action="store_true")
        mode.add_argument("--dry-run", action="store_true")
        parser.add_argument("--kind", choices=["plan", "destination"], default="destination")
        parser.add_argument("--after", type=int, default=0)
        parser.add_argument("--limit", type=int, default=500)

    def handle(self, *args, **options):
        kind = options["kind"]
        if not 1 <= options["limit"] <= 5000 or options["after"] < 0:
            raise CommandError("Invalid range")
        qs, sync = (
            (Destination.objects.all(), sync_destination)
            if kind == "destination"
            else (Plan.objects.filter(max_people__gt=1, lifecycle__in=["scheduled", "confirmed"]), sync_plan)
        )
        ids = Room.objects.exclude(**{kind: None}).values(kind + "_id")
        keys = list(
            qs.filter(pk__gt=options["after"])
            .exclude(pk__in=ids)
            .order_by("pk")
            .values_list("pk", flat=True)[: options["limit"]]
        )
        self.stdout.write(f"{kind}: missing in batch={len(keys)}, last={keys[-1] if keys else None}")
        if options["apply"]:
            failed = []
            for pk in keys:
                try:
                    with transaction.atomic():
                        item = qs.select_for_update().get(pk=pk)
                        if not Room.objects.filter(**{kind: item}).exists():
                            sync(item)
                except Exception:
                    failed.append(pk)
            if failed:
                raise CommandError(f"Failed {kind} primary keys: {failed}")
