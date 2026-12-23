from django.db import migrations, models
from django.db.models.functions import Length


def ensure_key_lengths(apps, schema_editor):
    # Keep existing identities intact, even on non-strict MySQL installations.
    uploads = apps.get_model("hiking_records", "HikingUploadSession").objects.using(schema_editor.connection.alias)
    if uploads.annotate(key_length=Length("final_key")).filter(key_length__gt=255).exists():
        raise RuntimeError("An existing HikingUploadSession.final_key exceeds 255 characters")


class Migration(migrations.Migration):
    dependencies = [("hiking_records", "0009_immutable_private_upload")]

    operations = [
        migrations.RunPython(ensure_key_lengths, migrations.RunPython.noop),
        migrations.AlterField(
            model_name="hikinguploadsession",
            name="final_key",
            field=models.CharField(max_length=255, unique=True),
        ),
    ]
