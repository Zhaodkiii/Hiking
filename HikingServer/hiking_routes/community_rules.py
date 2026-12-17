from django.utils import timezone

from common.exceptions import APIError

from .models import CommunityAction, HikingMedal


def active():
    return CommunityAction.objects.filter(revoked=None, expires__gt=timezone.now())


def enforce(user, kind):
    if active().filter(subject=user, kind=kind).exists():
        raise APIError("COMMUNITY_RESTRICTED", status_code=403)


def medals():
    rules = {m.slot: m for m in HikingMedal.objects.all()}
    result = []
    for slot, (name, target) in enumerate(
        [("初上山野", 1), ("百里足迹", 100), ("云端行者", 10000)]
    ):
        m = rules.get(slot, HikingMedal(title=name, threshold=target))
        result.append(
            dict(slot=slot, title=m.title, threshold=m.threshold, enabled=m.enabled)
        )
    return result
