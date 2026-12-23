"""Generate one synthetic, authenticated Django upload receipt with in-memory object storage."""
import base64
import json
import os
import sys
from pathlib import Path


def main():
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"
    import django
    from django.conf import settings
    from django.core.management import call_command
    from django.test import override_settings

    db = settings.DATABASES["default"]
    if db["NAME"] != ":memory:" or db["ENGINE"] != "django.db.backends.sqlite3" or settings.CELERY_BROKER_URL != "memory://":
        raise RuntimeError("Only isolated test settings are supported")
    settings.ALIYUN_ACCESS_KEY_ID = settings.ALIYUN_ACCESS_KEY_SECRET = ""
    django.setup()
    from map_chat.test_media_draft import MediaDraftTests

    call_command("migrate", run_syncdb=True, verbosity=0, interactive=False, stdout=sys.stderr)
    with override_settings(ALLOWED_HOSTS=["testserver"], IM_REQUIRE_MEDIA_V2=False, IM_SENDER_PREVIEW=True):
        case = MediaDraftTests()
        try:
            case.setUp()
            case.render(case.mid)
            ack = case.call(case.msg, case.packet, status=201)
            print(json.dumps({"receipt": ack, "jpeg": base64.b64encode(case.data).decode("ascii")}))
        finally:
            case.doCleanups()


if __name__ == "__main__":
    main()
