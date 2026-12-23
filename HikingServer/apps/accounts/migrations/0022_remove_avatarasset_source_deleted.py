from django.db import migrations


class Migration(migrations.Migration):
    dependencies = [("accounts", "0021_avatarasset_object_version")]
    operations = [
        migrations.RemoveField(model_name="avatarasset", name="source_deleted"),
    ]
