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

    @patch("hiking_routes.weather.httpx.get")
    def test_hourly_is_opt_in_scoped_to_destination_and_backwards_compatible(self, get):
        get.return_value.json.return_value = {
            "daily": {
                "time": [f"2026-02-0{i}" for i in range(1, 8)],
                "temperature_2m_max": [12] * 7, "temperature_2m_min": [4] * 7,
                "weather_code": [2] * 7, "sunrise": [None] * 7, "sunset": [None] * 7,
            },
            "current": {"time": "2026-02-01T08:15", "temperature_2m": 7.8,
                        "wind_speed_10m": 2.3, "weather_code": 1},
            "hourly": {
                "time": ["2026-01-31T23:00", "2026-02-01T00:00", "2026-02-01T01:00",
                         "2026-02-02T02:00", "2026-02-02T02:00", "2026-02-02T03:00"],
                "temperature_2m": [0, 4, None, 7, 8, 11], "weather_code": [0, 1, 2, 3, 3, 1],
                "wind_speed_10m": [1.1, 1.3, 0.4, 1.8, 2.2], "precipitation_probability": [10, 22, 0, None, 110],
            },
        }
        original = self.client.get(self.url).json()["data"]
        self.assertNotIn("hourly", get.call_args.kwargs["params"])
        args = {"hourly": "1", "latitude": "0", "longitude": "0"}
        result = self.client.get(self.url, args).json()["data"]
        self.assertEqual(get.call_args.kwargs["params"]["latitude"], self.place.center_lat)
        self.assertEqual(get.call_args.kwargs["params"]["wind_speed_unit"], "ms")
        self.assertEqual(result[0]["current"], dict(time="08:15", temperature=8, wind_ms=2.3, code=1))
        self.assertEqual(result[0]["hours"], [dict(time="00:00", temperature=4, code=1, wind_ms=1.3, rain_percent=22)])
        self.assertEqual([hour["temperature"] for hour in result[1]["hours"]], [7, 8, 11])
        self.assertNotIn("wind_ms", result[1]["hours"][-1])
        self.assertNotIn("rain_percent", result[1]["hours"][1])
        self.assertNotIn("current", original[0])
        self.assertNotIn("hours", original[0])
        self.assertEqual(self.client.get(self.url).json()["data"], original)
        self.assertEqual(self.client.get(self.url, args).json()["data"], result)
        self.assertEqual(get.call_count, 2)

    @patch("hiking_routes.weather.httpx.get")
    def test_missing_hourly_preserves_daily(self, get):
        get.return_value.json.return_value = {"daily": {
            "time": [f"2026-02-0{i}" for i in range(1, 8)],
            "temperature_2m_max": [5] * 7, "temperature_2m_min": [0] * 7,
            "weather_code": [3] * 7, "sunrise": [None] * 7, "sunset": [None] * 7,
        }}
        self.assertEqual(self.client.get(self.url, {"hourly": "1"}).json()["data"],
                         self.client.get(self.url).json()["data"])
