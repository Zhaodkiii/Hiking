"""Optional forecasts by published destination center, independent of user location."""
from datetime import date, datetime
from math import isfinite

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


def _sample(values, index):
    raw = {key: values.get(key, []) for key in (
        "time", "temperature_2m", "weather_code", "wind_speed_10m", "precipitation_probability"
    )}
    try:
        fields = {key: arr[index] if isinstance(arr, list) and len(arr) > index else None for key, arr in raw.items()}
        stamp = datetime.fromisoformat(fields["time"])
        temperature = round(fields["temperature_2m"])
        code = int(fields["weather_code"])
    except (IndexError, KeyError, TypeError, ValueError, OverflowError):
        return None
    item = {"time": stamp.strftime("%H:%M"), "temperature": temperature, "code": code}
    for field, key, maximum in (("wind_speed_10m", "wind_ms", 200), ("precipitation_probability", "rain_percent", 100)):
        value = fields[field]
        if isinstance(value, (float, int)) and isfinite(value) and 0 <= value <= maximum:
            item[key] = round(value, 1)
    return stamp.date().isoformat(), item


def _attach_hours(days, data):
    # Times are in the destination's local timezone. Group by the provider's date,
    # never by a fixed number of entries per day (DST transitions).
    index = {day["date"]: day for day in days}
    hours = data.get("hourly")
    if isinstance(hours, dict) and isinstance(hours.get("time"), list):
        for pos in range(min(176, len(hours["time"]))):
            sample = _sample(hours, pos)
            if sample and sample[0] in index:
                index[sample[0]].setdefault("hours", []).append(sample[1])
    current = data.get("current")
    if isinstance(current, dict):
        sample = _sample({k: [v] for k, v in current.items()}, 0)
        if sample and sample[0] in index:
            index[sample[0]]["current"] = sample[1]


def forecast_days(row, *, hourly=False):
    params = {
        "latitude": row.center_lat, "longitude": row.center_lon, "timezone": "auto",
        "forecast_days": 7, "daily": "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset",
    }
    if hourly:
        fields = "temperature_2m,weather_code,wind_speed_10m"
        params.update(current=fields, hourly=fields + ",precipitation_probability", wind_speed_unit="ms")
    host = "api.open-meteo.com"
    if settings.HIKING_OPEN_METEO != "free":
        host = "customer-api.open-meteo.com"
        params["apikey"] = settings.HIKING_OPEN_METEO
    response = httpx.get(f"https://{host}/v1/forecast", params=params, timeout=4)
    response.raise_for_status()
    data = response.json()
    daily = data["daily"]

    def daylight(field, index):
        stamp = daily[field][index]
        return datetime.fromisoformat(stamp).strftime("%H:%M") if stamp else None

    days = [{
        "date": date.fromisoformat(daily["time"][i]).isoformat(),
        "high": round(daily["temperature_2m_max"][i]),
        "low": round(daily["temperature_2m_min"][i]),
        "code": int(daily["weather_code"][i]),
        "sunrise": daylight("sunrise", i), "sunset": daylight("sunset", i),
    } for i in range(7)]
    if hourly:
        _attach_hours(days, data)
    return days


class DestinationForecast(PublicJSONView):
    def get(self, request, destination_id):
        row = get_object_or_404(Destination, uuid=destination_id, status=Destination.Status.PUBLISHED)
        if not forecast_enabled(row):
            raise APIError("FORECAST_DISABLED", status_code=404)
        key = f"hiking:forecast:{row.uuid}:{row.center_lat}:{row.center_lon}"
        hourly = request.query_params.get("hourly") == "1"
        if hourly:
            key += ":hours-v1"
        days = cache.get(key)
        if days is None:
            try:
                days = forecast_days(row, hourly=True) if hourly else forecast_days(row)
            except (httpx.HTTPError, LookupError, ValueError, TypeError, OverflowError):
                days = []
            cache.set(key, days, timeout=(900 if hourly else 1800) if days else 60)
        if not days:
            raise APIError("FORECAST_UNAVAILABLE", status_code=503)
        return success_response(days)
