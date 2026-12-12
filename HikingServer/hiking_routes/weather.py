"""Optional forecasts by published destination center, independent of user location."""
from datetime import date, datetime

import httpx
from django.conf import settings
from django.core.cache import cache
from django.shortcuts import get_object_or_404

from common.exceptions import APIError
from common.response import success_response
from .models import Destination
from .views import PublicJSONView


def forecast_enabled(row):
    return bool(settings.HIKING_OPEN_METEO and row.center_lat is not None and row.center_lon is not None)


def forecast_days(row):
    params = {
        "latitude": row.center_lat, "longitude": row.center_lon, "timezone": "auto",
        "forecast_days": 7, "daily": "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset",
    }
    host = "api.open-meteo.com"
    if settings.HIKING_OPEN_METEO != "free":
        host = "customer-api.open-meteo.com"
        params["apikey"] = settings.HIKING_OPEN_METEO
    response = httpx.get(f"https://{host}/v1/forecast", params=params, timeout=4)
    response.raise_for_status()
    daily = response.json()["daily"]

    def daylight(field, index):
        stamp = daily[field][index]
        return datetime.fromisoformat(stamp).strftime("%H:%M") if stamp else None

    return [{
        "date": date.fromisoformat(daily["time"][i]).isoformat(),
        "high": round(daily["temperature_2m_max"][i]),
        "low": round(daily["temperature_2m_min"][i]),
        "code": int(daily["weather_code"][i]),
        "sunrise": daylight("sunrise", i), "sunset": daylight("sunset", i),
    } for i in range(7)]


class DestinationForecast(PublicJSONView):
    def get(self, request, destination_id):
        row = get_object_or_404(Destination, uuid=destination_id, status=Destination.Status.PUBLISHED)
        if not forecast_enabled(row):
            raise APIError("FORECAST_DISABLED", status_code=404)
        key = f"hiking:forecast:{row.uuid}:{row.center_lat}:{row.center_lon}"
        days = cache.get(key)
        if days is None:
            try:
                days = forecast_days(row)
            except (httpx.HTTPError, LookupError, ValueError, TypeError, OverflowError):
                days = []
            cache.set(key, days, timeout=1800 if days else 60)
        if not days:
            raise APIError("FORECAST_UNAVAILABLE", status_code=503)
        return success_response(days)
