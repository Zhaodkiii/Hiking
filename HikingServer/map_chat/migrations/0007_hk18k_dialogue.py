"""Install the dialogue schema after the original pair and inbox tables."""

from django.db import migrations, models


def initialize_dialogues(apps, schema_editor):
    """Use published interactions only. A retired friendship is not a reply."""
    db = schema_editor.connection.alias
    inbox = apps.get_model("map_chat", "Inbox").objects.using(db)
    inbox.filter(muted=True).exclude(folder="requests").update(mute_preference="mute")
    inbox.filter(muted=False, folder="requests").update(mute_preference="notify")
    pairs = apps.get_model("map_chat", "Pair").objects.using(db)
    quotas = apps.get_model("map_chat", "DmQuota").objects.using(db)
    messages = apps.get_model("map_chat", "Message").objects.using(db)
    rows = (
        messages.filter(
            room__type="direct",
            state="published",
            published_at__isnull=False,
            author__user_id__isnull=False,
        )
        .order_by("room_id", "publish_seq")
        .values_list(
            "room__pair_id", "author__user_id", "kind", "extension", "published_at"
        )
    )
    previous = None
    for pair_id, sender, kind, extension, published in rows.iterator(chunk_size=500):
        if pair_id != previous:
            previous, opened, senders, ordinary = pair_id, False, set(), set()
        if kind in ("text", "image", "image_text") and not (extension or {}).get(
            "outing"
        ):
            if sender not in ordinary:
                quotas.filter(pair_id=pair_id, sender_id=sender).update(
                    sent_ordinary=True
                )
                ordinary.add(sender)
            if not opened and senders - {sender}:
                pairs.filter(pk=pair_id).update(dialogue_opened_at=published)
                opened = True
        senders.add(sender)


class Migration(migrations.Migration):
    dependencies = [
        ("map_chat", "0006_account_inbox_journal"),
        ("hiking_routes", "0017_hk18k_dialogue"),
    ]
    operations = [
        migrations.AddField(
            "dmquota", "sent_ordinary", models.BooleanField(default=False)
        ),
        migrations.AddField(
            "inbox",
            "mute_preference",
            models.CharField(default="default", max_length=8),
        ),
        migrations.AddField(
            "pair", "dialogue_opened_at", models.DateTimeField(null=True)
        ),
        # MySQL must keep a usable index on each FK throughout the change.
        migrations.AddIndex(
            "pair", models.Index(fields=["user_high", "id"], name="im_pair_high_id")
        ),
        migrations.AddIndex(
            "pair", models.Index(fields=["user_low", "id"], name="im_pair_low_id")
        ),
        migrations.RunPython(initialize_dialogues, migrations.RunPython.noop),
        migrations.RemoveIndex("pair", "map_chat_pa_user_hi_06fe3b_idx"),
        migrations.RemoveIndex("pair", "map_chat_pa_user_lo_477274_idx"),
        migrations.RemoveField("preferences", "allow_requests"),
        migrations.RemoveField("pair", "friend_since"),
        migrations.RemoveField("pair", "friend_state"),
        migrations.DeleteModel("FriendRequest"),
    ]
