from django.core.management.base import BaseCommand, CommandError

from common.exceptions import APIError
from hiking_routes.geo_store import repair_route_validity
from hiking_routes.models import RouteVersion


class Command(BaseCommand):
    help = "Verify historical route tracks and fill only missing valid_route flags."

    def handle(self, **options):
        valid = invalid = failed = 0
        rows = RouteVersion.objects.filter(geometry__valid_route__isnull=True).order_by("pk")
        for row in rows.iterator(chunk_size=50):
            try:
                if repair_route_validity(row):
                    valid += 1
                else:
                    invalid += 1
            except (APIError, KeyError, ValueError, TypeError) as error:
                self.stderr.write(f"{row.uuid}: {type(error).__name__}")
                failed += 1
        self.stdout.write(f"valid={valid} invalid={invalid} failed={failed}")
        if failed:
            raise CommandError("Some tracks could not be verified. Retry when storage is available.")
