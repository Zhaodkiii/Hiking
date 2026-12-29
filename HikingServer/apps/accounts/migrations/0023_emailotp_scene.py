from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("accounts", "0022_remove_avatarasset_source_deleted")]
    operations = [
        migrations.AddField(model_name="emailotp", name="scene",
                            field=models.CharField(max_length=32, default="")),
        migrations.AlterField(model_name="emailotp", name="scene",
                              field=models.CharField(max_length=32, default="login")),
    ]
