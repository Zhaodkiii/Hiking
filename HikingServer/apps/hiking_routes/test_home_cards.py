from datetime import timedelta
from io import StringIO
from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.core.management import call_command
from django.test import TestCase, override_settings
from django.utils.timezone import now
from rest_framework.test import APIClient

from hiking_plans.models import Plan
from map_chat import sharing
from map_chat.models import Author, Room

from .models import DestinationBoundary, HomeRating, Route

CARDS = "/api/v1/hiking/home-cards/"
VOTE = "/api/v1/hiking/me/home-rating/"


@override_settings(IM_ENABLED=True, IM_AVATARS=True)
class HomeCardsTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        call_command("seed_hiking_routes", "--demo", stdout=StringIO())
        cls.route = Route.objects.get(seed_key="demo-loop")
        cls.place = cls.route.destination
        cls.reader = get_user_model().objects.create_user("card-reader")
        cls.place_card = dict(kind="destination", id=str(cls.place.uuid))
        cls.route_card = dict(kind="route", id=str(cls.route.uuid))

    def setUp(self):
        cache.clear()
        sharing.CACHE.clear()
        self.api = APIClient()

    def read(self, *cards):
        response = self.api.post(CARDS, {"cards": list(cards)}, format="json")
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response["Cache-Control"], "private, no-store")
        return response.json()["data"]["items"]

    def test_limit_dedup_cache_and_visibility(self):
        for cards in [[], [self.route_card] * 21]:
            self.assertEqual(self.api.post(CARDS, {"cards": cards}, format="json").status_code, 400)
        rows = self.read(self.place_card, self.route_card, self.route_card)
        self.assertEqual(len(rows), 2)
        self.assertLess(rows[0]["min_distance_m"], rows[0]["max_distance_m"])
        self.assertIn(self.route.published_version.difficulty, rows[0]["difficulties"])
        with patch("hiking_routes.home_cards.summaries", side_effect=AssertionError("warm hit")):
            self.assertEqual(self.read(self.place_card, self.route_card), rows)
            Route.objects.filter(pk=self.route.pk).update(status="draft")
            self.assertEqual(self.read(self.route_card), [])

    def test_rating_update_not_counted_twice(self):
        self.assertEqual(self.read(self.route_card)[0]["rating_count"], 0)
        self.assertIn(self.api.put(VOTE, dict(self.route_card, stars=4), format="json").status_code, [401, 403])
        self.api.force_authenticate(self.reader)
        self.assertEqual(self.api.put(VOTE, dict(self.route_card, stars=6), format="json").status_code, 400)
        for stars in [2, 5]:
            result = self.api.put(VOTE, dict(self.route_card, stars=stars), format="json")
            self.assertEqual(result.status_code, 200, result.content)
            self.assertEqual(result.json()["data"], dict(rating=stars, rating_count=1, new_activity=stars == 2))
            row = self.read(self.route_card)[0]
            self.assertEqual((row["rating"], row["rating_count"], row["activity_count"]), (stars, 1, 1))
        self.assertEqual(HomeRating.objects.count(), 1)

    def test_new_activity_includes_only_recent_public_plans_and_new_ratings(self):
        version = self.route.published_version
        version.demo = False
        version.save(update_fields=["demo"])
        later = now() + timedelta(days=2)
        for visibility, age in [("public", 1), ("public", 2), ("public", 9), ("private", 0)]:
            Plan.objects.create(client_uuid=uuid4(), organizer=self.reader, destination=self.place,
                                route_version=version, lifecycle="scheduled", starts_at=later, meet_at=later,
                                visibility=visibility, published_at=now() - timedelta(days=age))
        HomeRating.objects.create(user=self.reader, route=self.route, stars=5)
        HomeRating.objects.update(created_at=now() - timedelta(days=8))
        row = self.read(self.route_card)[0]
        self.assertEqual((row["activity_count"], row["rating_count"]), (2, 1))

    def test_live_is_viewer_scoped_and_only_returns_count(self):
        room, _ = Room.objects.update_or_create(
            destination=self.place, defaults=dict(type="destination", state="open", timezone="Asia/Shanghai")
        )
        DestinationBoundary.objects.filter(pk=self.place.active_boundary_id).update(quality="verified")
        other = get_user_model().objects.create_user("card-sharer")
        for user in [self.reader, other]:
            Author.objects.create(room=room, user=user)
        with patch.object(sharing, "_live", return_value=[{"uid": u.pk} for u in [self.reader, other, other]]):
            sharing.CACHE.set(sharing._index(room, "avatar"), ["session"])
            self.assertEqual(self.read(self.place_card)[0]["live_count"], 0)
            self.api.force_authenticate(self.reader)
            row = self.read(self.place_card)[0]
            self.assertEqual(row["live_count"], 1)
            self.assertNotIn("uid", str(row))
            Author.objects.filter(user=other).update(disabled_at=now())
            self.assertEqual(self.read(self.place_card)[0]["live_count"], 0)
