from django.db import migrations


def require_empty_table(apps, schema_editor):
    links = apps.get_model("map_chat", "AreaPlace")
    if links.objects.using(schema_editor.connection.alias).exists():
        raise RuntimeError("map_chat_area_place contains data. Inspect it before removing the table.")


class Migration(migrations.Migration):
    dependencies = [("map_chat", "0014_direct_release")]

    operations = [
        migrations.RunPython(require_empty_table, reverse_code=migrations.RunPython.noop),
        migrations.DeleteModel(name="AreaPlace"),
    ]
