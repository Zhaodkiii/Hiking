import hashlib
import json
import uuid
from django.conf import settings
from django.core import signing
from django.core.serializers.json import DjangoJSONEncoder
from django.utils import timezone
from django.utils.dateparse import parse_datetime
from django.utils.crypto import salted_hmac


class Invalid(Exception):
    def __init__(self, message, status=422):
        self.message = message
        self.status = status


def ensure(ok, message="字段缺失或格式错误", status=422):
    if not ok:
        raise Invalid(message, status)


def environment():
    return settings.PUSH_ENVIRONMENT


def alias(user_id):
    return salted_hmac("push.support", str(user_id), algorithm="sha256").hexdigest()[
        :14
    ]


def digest(data):
    return hashlib.sha256(
        json.dumps(
            data, cls=DjangoJSONEncoder, sort_keys=True, separators=(",", ":")
        ).encode()
    ).hexdigest()


def cutoff(value):
    dt = parse_datetime(str(value))
    ensure(dt is not None and timezone.is_aware(dt), "请填写带时区的日期")
    return dt


def uid(value):
    try:
        return uuid.UUID(str(value))
    except (TypeError, ValueError):
        raise Invalid("需要有效的对象编号")


def string(d, key, size=100, minimum=1):
    x = d.get(key)
    ensure(
        isinstance(x, str) and minimum <= len(x.strip()) <= size,
        f"{key} 需 {minimum}–{size} 字",
    )
    return x.strip()


def get(query, **kwargs):
    row = query.filter(**kwargs).first()
    ensure(row is not None, "对象不可用", 404)
    return row


def version(row, expected):
    ensure(expected is not None, "需要资源版本", 428)
    ensure(
        str(row.revision) == str(expected).strip('"'), "版本已改变，请刷新后再试", 412
    )


def items(query, ctx, encode):
    d = ctx.d
    size = int(d.get("page_size", 50))
    page = int(d.get("page", 1))
    ensure(1 <= size <= 100 and 1 <= page <= 10000, "分页参数无效", 400)
    scope = digest(
        [
            ctx.actor,
            ctx.env,
            ctx.op,
            ctx.path,
            {k: v for k, v in d.items() if k not in ("cursor", "page")},
        ]
    )
    if d.get("cursor"):
        try:
            key, page = signing.loads(d["cursor"], salt="hk30.admin", max_age=1800)
            ensure(key == scope, "筛选已变更，请重新查询", 410)
        except signing.BadSignature:
            raise Invalid("分页已过期", 410)
    count = len(query) if isinstance(query, list) else query.count()
    start = (page - 1) * size
    result = [encode(row) for row in query[start : start + size]]
    return dict(
        items=result,
        pagination=dict(
            page=page,
            page_size=size,
            total=count,
            total_pages=(count + size - 1) // size,
        ),
        next_cursor=(
            signing.dumps([scope, page + 1], salt="hk30.admin")
            if count > start + size
            else None
        ),
    )
