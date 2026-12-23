from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("accounts", "0020_alter_accountdevicesession_table_comment_and_more")]
    operations = [
        migrations.AddField(
            model_name="avatarasset",
            name="object_version",
            field=models.CharField(blank=True, default="", max_length=1024),
        )
    ]
