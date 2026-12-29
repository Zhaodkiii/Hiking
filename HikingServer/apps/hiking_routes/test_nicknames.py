from django.contrib.auth import get_user_model
from django.test import TestCase

from accounts.services.login_service import LoginService
from hiking_plans.presentation import profile
from map_chat.core import name

from .models import HikingProfile
from .nicknames import NICKNAMES, login_nickname


class NicknameTests(TestCase):
    def setUp(self):
        self.user = get_user_model().objects.create_user(username="hiker", first_name="账号姓名")

    def test_pool_and_initial_profile(self):
        self.assertEqual(len(NICKNAMES), 1000)
        self.assertEqual(len(set(NICKNAMES)), 1000)
        self.assertTrue(all(0 < len(n) <= 24 for n in NICKNAMES))
        nickname = self.user.hikingprofile.nickname
        self.assertIn(nickname, NICKNAMES)
        self.assertEqual(login_nickname(self.user), nickname)
        self.assertEqual(name(self.user), nickname)
        self.assertEqual(profile(self.user)["display_name"], nickname)

    def test_old_default_is_replaced_once_on_session_restore(self):
        HikingProfile.objects.filter(user=self.user).update(nickname="徒步用户")
        nickname = LoginService.build_current_session(user=self.user)["display_name"]
        self.assertIn(nickname, NICKNAMES)
        self.assertEqual(login_nickname(self.user), nickname)
        self.user.refresh_from_db()
        self.assertEqual(self.user.hikingprofile.nickname, nickname)

    def test_saved_names_survive_login(self):
        for nickname in ("我自己起的名字", "徒步用户"):
            HikingProfile.objects.filter(user=self.user).update(nickname=nickname, revision=2)
            self.assertEqual(login_nickname(self.user), nickname)
