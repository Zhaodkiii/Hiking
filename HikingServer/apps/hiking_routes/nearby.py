"""Public route starts in WGS84. Filter, rank and paginate in the database."""
from django.db.models import F, FloatField, Q, Value
from django.db.models.fields.json import KeyTextTransform, KeyTransform
from django.db.models.functions import ASin, Cast, Coalesce, Cos, Least, Power, Radians, Sin, Sqrt

from .geometry import EARTH_RADIUS_M


def nearby_routes(query, *, lat, lon, radius_m):
    # The spatial worker is asynchronous. A newly published version can be
    # visible before its TrackIndex exists. Read only its stored JSON then.
    def json_number(*path):
        # Bind the related JSON column first so Django doesn't treat the FK as JSON.
        field = F("published_version__geometry")
        for part in path[:-1]:
            field = KeyTransform(part, field)
        return Cast(KeyTextTransform(str(path[-1]), field), FloatField())

    def coordinate(axis, index):
        return Coalesce(
            F(f"published_version__trackindex__start_{axis}"),
            json_number("profile", "start", index),
            json_number("coordinates", "0", "0", index),
        )

    # Conservative latitude band. Longitude stays periodic at the dateline.
    band = radius_m / 111000
    query = query.filter(
        Q(published_version__trackindex__start_lat__range=(lat - band, lat + band))
        | Q(published_version__trackindex__start_lat__isnull=True)
    ).alias(start_y=coordinate("lat", 1), start_x=coordinate("lon", 0))
    a = (Power(Sin(Radians(F("start_y") - lat) / 2.0), 2)
         + Cos(Radians(Value(float(lat)))) * Cos(Radians(F("start_y")))
         * Power(Sin(Radians(F("start_x") - lon) / 2.0), 2))
    return (query.annotate(start_distance_m=2 * EARTH_RADIUS_M * ASin(Sqrt(Least(a, 1.0))))
            .filter(start_distance_m__lte=radius_m)
            .order_by("start_distance_m", "pk"))
