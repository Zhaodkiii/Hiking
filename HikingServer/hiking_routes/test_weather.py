from unittest.mock import patch

import httpx
from django.core.cache import cache
from django.core.management import call_command
from django.test import TestCase, override_settings

from .models import Destination


@override_settings(HIKING_OPEN_METEO="free", CACHES={
    "default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache", "LOCATION": "weather-tests"}
})
class ForecastTests(TestCase):
    def setUp(self):
        cache.clear()
        call_command("seed_hiking_routes", "--demo")
        self.place = Destination.objects.get(seed_key="demo-wugongshan")
        self.detail = f"/api/v1/hiking/destinations/{self.place.uuid}/"
        self.url = self.detail + "forecast/"

    @patch("hiking_routes.weather.httpx.get")
    def test_forecast_by_public_center_and_cached(self, get):
        get.return_value.json.return_value = {"daily": {
            "time": [f"2026-02-0{i}" for i in range(1, 8)],
            "temperature_2m_max": [5.7] * 7, "temperature_2m_min": [-1.6] * 7,
            "weather_code": [3] * 7, "sunrise": [None] * 7, "sunset": ["2026-02-01T18:12"] * 7,
        }}
        self.assertTrue(self.client.get(self.detail).json()["data"]["forecast_available"])
        days = self.client.get(self.url).json()["data"]
        self.assertEqual(len(days), 7)
        self.assertEqual(days[0], dict(date="2026-02-01", high=6, low=-2, code=3, sunrise=None, sunset="18:12"))
        self.assertEqual(self.client.get(self.url).json()["data"], days)
        get.assert_called_once()
        self.assertEqual(get.call_args.kwargs["params"]["latitude"], self.place.center_lat)
        self.place.status = Destination.Status.HIDDEN
        self.place.save()
        self.assertEqual(self.client.get(self.url).status_code, 404)

    @override_settings(HIKING_OPEN_METEO="")
    @patch("hiking_routes.weather.httpx.get")
    def test_opt_out(self, get):
        self.assertFalse(self.client.get(self.detail).json()["data"]["forecast_available"])
        self.assertEqual(self.client.get(self.url).status_code, 404)
        get.assert_not_called()

    @patch("hiking_routes.weather.httpx.get", side_effect=httpx.TimeoutException("timeout"))
    def test_provider_timeout_is_independent(self, get):
        self.assertEqual(self.client.get(self.url).status_code, 503)
        self.assertEqual(self.client.get(self.detail).status_code, 200)
