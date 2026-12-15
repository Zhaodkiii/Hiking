from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("hiking_plans", "0003_outing_calendar"), ("map_chat", "0001_initial")]
    operations = [
        migrations.AddIndex("outinginvite", models.Index(
            fields=["destination", "state", "day"], name="outing_dest_state_day")),
        migrations.AddIndex("outinginvite", models.Index(
            fields=["sender", "state", "day"], name="outing_sender_state_day")),
        migrations.AlterField("outinginvite", "departure", models.TimeField(null=True)),
        migrations.AddField("outinginvite", "room", models.ForeignKey(
            "map_chat.Room", null=True, on_delete=models.CASCADE)),
    ]
