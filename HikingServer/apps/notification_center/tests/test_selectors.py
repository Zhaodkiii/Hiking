from django.contrib.auth import get_user_model
from django.test import TestCase

from notification_center.services import NotificationCenterService


class RecipientQueryTests(TestCase):
    def test_pagination_counts_users_even_if_they_have_no_devices(self):
        for number in range(3):
            get_user_model().objects.create_user(username=f"recipient{number}")
        result = NotificationCenterService.list_notification_users(only_enabled=False, page_size=2)
        self.assertEqual(result["pagination"]["total"], 3)
        self.assertEqual(result["pagination"]["total_pages"], 2)
        self.assertEqual([row["total_devices"] for row in result["items"]], [0, 0])
