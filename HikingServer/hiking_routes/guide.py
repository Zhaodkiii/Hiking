"""Validation for the editorial portion of a destination's published profile."""
import math
from urllib.parse import urlsplit

from django.conf import settings
from rest_framework import serializers


class GuideImage(serializers.URLField):
    def __init__(self, **kwargs):
        super().__init__(max_length=1024, **kwargs)

    def to_internal_value(self, data):
        url = super().to_internal_value(data)
        try:
            parts = urlsplit(url)
        except ValueError:
            self.fail("invalid")
        # Only durable public images. Never publish signed storage URLs or credentials.
        if (parts.scheme != "https" or parts.netloc.lower() not in settings.HIKING_GUIDE_IMAGE_HOSTS
                or parts.query or parts.fragment or "\\" in url or any(c.isspace() for c in url)
                or not parts.path.lower().endswith((".jpg", ".jpeg", ".png", ".webp", ".heic"))):
            raise serializers.ValidationError("请使用允许的公开图片域名和无签名参数的 HTTPS 图片地址")
        return url


class GuideFields(serializers.Serializer):
    def to_internal_value(self, data):
        # A misspelled key must not silently clear part of a replacement guide.
        if isinstance(data, dict) and data.keys() - self.fields.keys():
            raise serializers.ValidationError({"non_field_errors": ["存在未知的导览字段"]})
        return super().to_internal_value(data)


class GuidePoint(GuideFields):
    name = serializers.CharField(max_length=120)
    description = serializers.CharField(max_length=1000, required=False)
    lon = serializers.FloatField(min_value=-180, max_value=180, required=False)
    lat = serializers.FloatField(min_value=-90, max_value=90, required=False)

    def validate(self, attrs):
        if ("lon" in attrs) != ("lat" in attrs) or any(
            key in attrs and not math.isfinite(attrs[key]) for key in ("lon", "lat")
        ):
            raise serializers.ValidationError("经纬度需要同时填写有效值")
        return attrs


class GuideSight(GuidePoint):
    photo_url = GuideImage(required=False)
    route_ids = serializers.ListField(child=serializers.UUIDField(), max_length=30, required=False)

    def validate_route_ids(self, values):
        return list(dict.fromkeys(str(value) for value in values))


class GuideUpdate(GuideFields):
    date = serializers.DateField()
    title = serializers.CharField(max_length=120)
    body = serializers.CharField(max_length=2000, required=False)

    def validate_date(self, value):
        return value.isoformat()


class GuideInput(GuideFields):
    highest_elevation_m = serializers.IntegerField(min_value=-500, max_value=9000, required=False)
    photos = serializers.ListField(child=GuideImage(), max_length=30, required=False)
    sights = GuideSight(many=True, max_length=50, required=False)
    services = GuidePoint(many=True, max_length=50, required=False)
    transport = serializers.CharField(max_length=4000, required=False)
    season = serializers.CharField(max_length=2000, required=False)
    best_months = serializers.ListField(
        child=serializers.IntegerField(min_value=1, max_value=12), max_length=12, required=False,
    )
    updates = GuideUpdate(many=True, max_length=20, required=False)

    def validate_best_months(self, values):
        return sorted(set(values))

    def validate(self, attrs):
        for key in ("sights", "services"):
            points = attrs.get(key, [])
            if len({(p["name"], p.get("lon"), p.get("lat")) for p in points}) != len(points):
                raise serializers.ValidationError({key: "同名点位不能重复"})
        return attrs
