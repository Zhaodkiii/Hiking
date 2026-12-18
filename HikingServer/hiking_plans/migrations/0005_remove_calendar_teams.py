from django.db import migrations


class Migration(migrations.Migration):
    dependencies = [("hiking_plans", "0004_direct_pairs")]
    operations = [
        migrations.RemoveField("plan", "calendar_team"),
        migrations.RemoveField("plan", "auto_accept"),
        migrations.RemoveField("outinginvite", "plan"),
        migrations.RemoveField("outinginvite", "itinerary_revision"),
    ]
