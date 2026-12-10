from uuid import UUID

import oss2
from django.core.management.base import BaseCommand, CommandError

from common.exceptions import APIError
from hiking_records.models import HikingUploadSession
from hiking_records.storage import read_ready_metadata


class Command(BaseCommand):
    help = "Verify existing private OSS originals and populate missing Hiking processing metadata."

    def add_arguments(self, parser):
        parser.add_argument("--activity", type=UUID, help="Limit processing to one activity UUID.")
        parser.add_argument("--limit", type=int, default=100)
        parser.add_argument("--after-id", type=int, default=0)
        parser.add_argument("--check", action="store_true", help="Report the number of eligible files without reading OSS.")

    def handle(self, **options):
        if not 1 <= options["limit"] <= 1000 or options["after_id"] < 0:
            raise CommandError("Use a batch size of 1–1000 and a nonnegative after-id.")
        uploads = HikingUploadSession.objects.filter(
            pk__gt=options["after_id"], ready_at__isnull=False, file__is_deleted=False,
            processed_metadata={},
        ).select_related("activity").order_by("pk")
        if options["activity"]:
            uploads = uploads.filter(activity__uuid=options["activity"])
        if options["check"]:
            self.stdout.write(str(uploads.count()))
            return

        updated = failed = 0
        last_id = options["after_id"]
        for upload in uploads[:options["limit"]]:
            last_id = upload.pk
            try:
                metadata = read_ready_metadata(upload)
            except (APIError, oss2.exceptions.OssError):
                failed += 1
                self.stderr.write(f"Could not verify upload session {upload.uuid}.")
                continue
            updated += HikingUploadSession.objects.filter(
                pk=upload.pk, processed_metadata={},
            ).update(processed_metadata=metadata)
        self.stdout.write(f"updated={updated} failed={failed} last_id={last_id}")
        if failed:
            raise CommandError("One or more originals failed verification.")
