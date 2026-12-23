"""Read-only structural guard before traffic is switched."""

from django.core.management.base import BaseCommand, CommandError

from map_chat.schema_checks import schema_mismatches


class Command(BaseCommand):
    help = "Verify the installed IM tables, columns and pair, media, and collaboration indexes."

    def handle(self, *args, **options):
        problems = schema_mismatches()
        if problems:
            raise CommandError(
                "HK-18L schema mismatch. Run python manage.py migrate and recheck.\n"
                + "\n".join(problems)
            )
        self.stdout.write(self.style.SUCCESS("HK-18L chat schema verified"))
