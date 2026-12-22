from rest_framework import serializers

from notification_center.models import NotificationMessage


class NotificationMessageSerializer(serializers.ModelSerializer):
    """Provider diagnostics are a whitelist, never expose authentication factors."""
    class Meta:
        model = NotificationMessage
        fields = ("channel", "status", "created_at")
