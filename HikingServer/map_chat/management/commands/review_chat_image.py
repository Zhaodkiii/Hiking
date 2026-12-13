"""Inspect one sanitized image and caption locally. Never print OSS credentials."""
import logging
from pathlib import Path
from tempfile import TemporaryDirectory
from uuid import UUID

from django.conf import settings
from django.core.management.base import BaseCommand, CommandError
from django.utils.timezone import now

from map_chat.media import process, verify, bucket
from map_chat.models import Media


class Command(BaseCommand):
    help = "List pending manual reviews, or inspect one media UUID in an operator terminal."

    def add_arguments(self, parser):
        parser.add_argument("media_id", type=UUID, nargs="?")

    def handle(self, *args, **options):
        if not settings.IM_ENABLED or not settings.IM_IMAGES or settings.IM_REVIEWER != "manual":
            raise CommandError("Manual IM image review is disabled")
        rows = Media.objects.filter(state="uploaded", message__state="pending", expires_at__gt=now())
        if not options["media_id"]:
            for item in rows.order_by("expires_at")[:100]:
                self.stdout.write(f"{item.uuid}  expires {item.expires_at.isoformat()}")
            return
        item = rows.select_related("message").filter(uuid=options["media_id"]).first()
        if not item:
            raise CommandError("No pending image with this ID")
        try:
            preview = verify(item, bucket())[0][0]
        except Exception:
            raise CommandError("Image verification failed") from None
        caption = item.message.body or ""
        with TemporaryDirectory(prefix="hiking-review-") as directory:
            path = Path(directory) / "preview.jpg"
            path.write_bytes(preview)
            self.stdout.write(f"查看临时预览 {path}\n配文 {caption!r}")
            decision = input("确认图片和配文后输入 approve 或 reject，其他输入退出：").strip()
        if decision not in ("approve", "reject"):
            return

        def review(*, image, text):
            return decision == "approve" and image == preview and text == caption

        process(item.pk, item.generation, manual_review=review)
        item.refresh_from_db()
        logging.getLogger(__name__).info("Manual IM review media=%s state=%s", item.uuid, item.state)
        self.stdout.write(item.state)
