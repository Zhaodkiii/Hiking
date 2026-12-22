"""Single authorization, idempotency and audit boundary for M01–M38."""

import json
import uuid
from django.core.exceptions import ValidationError
from django.core.serializers.json import DjangoJSONEncoder
from django.db import connection, transaction
from django.utils import timezone
from rest_framework.response import Response
from rest_framework.views import APIView

from backoffice.rbac import has_permission_code
from common.permissions import AdminOnlyPermission
from .catalog import OPERATIONS
from .models import WriteReceipt, Audit
from .common import Invalid, alias, digest, environment, ensure, uid


class Context:
    def __init__(self, request, op, path):
        self.op = op
        self.path = path
        self.id = path.get("id")
        self.request = request
        self.user = request.user
        self.actor = alias(self.user.pk)
        self.env = environment()
        self.d = (
            request.query_params.dict() if request.method == "GET" else request.data
        )
        self.before = ""
        self.after = ""
        self.match = request.headers.get("If-Match")
        try:
            self.ref = uuid.UUID(request.headers.get("X-Request-ID", ""))
        except ValueError:
            self.ref = uuid.uuid4()

    def check(self, action):
        ensure(
            self.user.is_superuser
            or has_permission_code(self.user.id, "notification." + action),
            "没有该操作权限",
            403,
        )

    def audit(self, status, rejected_reason=""):
        d = self.d if isinstance(self.d, dict) else {}
        ok = status < 400
        Audit.objects.create(
            environment=self.env,
            actor=self.actor,
            request_id=self.ref,
            action=OPERATIONS[self.op][2],
            target=(
                str(
                    self.id
                    or self.path.get("key")
                    or self.path.get("scope")
                    or d.get("target_id", "")
                )[:150]
                if ok
                else ""
            ),
            reason=(
                str(d.get("reason") or d.get("comment") or "")[:300]
                if ok
                else rejected_reason[:300]
            ),
            ticket=str(d.get("ticket", ""))[:60] if ok else "",
            before=self.before,
            after=self.after,
            result=status,
        )

    def run(self):
        from .operations import operate
        from .workflows import workflow
        from .campaigns import campaign

        n = int(self.op[1:])
        if n <= 11 or n in (33, 34, 37):
            fn = operate
        elif n in (27, 28, 29, 30, 31, 32, 38):
            fn = campaign
        else:
            fn = workflow
        self.check(OPERATIONS[self.op][2])
        self.check(self.env)
        ensure(isinstance(self.d, dict), "需要 JSON 对象", 400)
        ensure(
            self.d.get("env", self.env) == self.env
            and self.d.get("environment", self.env) == self.env,
            "部署环境不符",
            403,
        )
        if self.request.method == "GET":
            return fn(self)
        ensure(
            self.d.get("env") == self.env or self.d.get("environment") == self.env,
            "必须明确环境",
        )
        if self.env == "production":
            now = timezone.now().timestamp()
            auth = self.request.auth
            ensure(
                auth and 0 <= now - int(auth.get("admin_auth_time", 0)) <= 600,
                "生产操作前请重新登录",
                403,
            )
        key = uid(self.request.headers.get("Idempotency-Key"))
        fingerprint = digest([self.op, self.path, self.match, self.d])
        receipt, new = WriteReceipt.objects.select_for_update().get_or_create(
            environment=self.env,
            creator=self.user,
            key=key,
            defaults={"digest": fingerprint},
        )
        ensure(receipt.digest == fingerprint, "同一幂等键不能用于不同操作", 409)
        if not new:
            return receipt.result
        output = fn(self)
        receipt.result = json.loads(json.dumps(output, cls=DjangoJSONEncoder))
        receipt.save(update_fields=["result"])
        return output


class ManagementView(APIView):
    permission_classes = [AdminOnlyPermission]
    operations = {}

    def call(self, request, **kwargs):
        op = self.operations.get(request.method)
        if not op:
            return self.http_method_not_allowed(request)
        c = Context(request, op, kwargs)
        try:
            # A report runs several aggregations. Bind them to the same InnoDB
            # snapshot while workers keep committing receipts and observations.
            # SET TRANSACTION applies to the next transaction, never the session.
            if (
                op in {"M11", "M33", "M36"}
                and connection.vendor == "mysql"
                and connection.get_autocommit()
            ):
                with connection.cursor() as cursor:
                    cursor.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
            with transaction.atomic():
                result = c.run()
                c.audit(200)
            body = dict(code=0, msg="成功", data=result)
            status = 200
        except (
            Invalid,
            ValueError,
            TypeError,
            KeyError,
            OverflowError,
            ValidationError,
        ) as e:
            status = e.status if isinstance(e, Invalid) else 400
            message = e.message if isinstance(e, Invalid) else "字段格式不正确"
            c.audit(status, message)
            body = dict(
                code=status,
                msg=f"{message} · {c.ref}",
                error=dict(
                    code=status, message=message, retryable=status in (429, 503)
                ),
            )
        return Response(
            dict(body, request_id=str(c.ref), server_time=timezone.now()),
            status=status,
            headers={"Cache-Control": "no-store"},
        )

    get = post = patch = call
