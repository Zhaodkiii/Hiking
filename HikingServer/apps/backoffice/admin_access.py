from django.contrib.auth import get_user_model
from django.db import transaction
from django.shortcuts import get_object_or_404
from rest_framework import serializers
from rest_framework.views import APIView

from common.exceptions import APIError
from common.permissions import SuperAdminOnlyPermission
from common.response import success_response
from hiking_routes.models import Destination, DestinationRegionGrant
from hiking_routes.services import capabilities
from hiking_routes.views import REGION_NAMES
from .audit import write_audit_log
from .models import AdminRole, AdminUserRole


class AccessInput(serializers.Serializer):
    is_staff = serializers.BooleanField()
    role_codes = serializers.ListField(child=serializers.CharField(max_length=100), max_length=100)
    scope = serializers.ChoiceField(choices=["all", "selected", "none"])
    region_codes = serializers.ListField(child=serializers.CharField(max_length=32), max_length=500)
    previous = serializers.DictField()


def snapshot(user):
    codes = sorted(DestinationRegionGrant.objects.filter(operator=user).values_list("region_code", flat=True))
    roles = sorted(AdminUserRole.objects.filter(user=user).values_list("role__code", flat=True))
    return dict(is_staff=user.is_staff, role_codes=roles, region_codes=codes,
                scope="selected" if codes else ("all" if user.is_staff else "none"))


def regions(current):
    codes = set(Destination.objects.order_by().values_list("region_code", flat=True).distinct())
    return sorted(codes.union(REGION_NAMES, current["region_codes"]) - {""})


class AdminAccessView(APIView):
    permission_classes = [SuperAdminOnlyPermission]

    def target(self, request, user_id, lock=False):
        users = get_user_model().objects
        user = get_object_or_404(users.select_for_update() if lock else users.all(), pk=user_id)
        if user.is_superuser or user.pk == request.user.pk:
            raise APIError("不能在此修改本人或超级管理员", status_code=403)
        return user

    def get(self, request, user_id):
        user = self.target(request, user_id)
        current = snapshot(user)
        roles = AdminRole.objects.filter(is_active=True).exclude(code="super_admin")
        return success_response(dict(
            current=current, actions=capabilities(user),
            roles=list(roles.order_by("name").values("name", "code")),
            regions=[dict(code=c, name=REGION_NAMES.get(c, c)) for c in regions(current)],
        ))

    @transaction.atomic
    def put(self, request, user_id):
        user = self.target(request, user_id, lock=True)
        form = AccessInput(data=request.data)
        form.is_valid(raise_exception=True)
        data = form.validated_data
        before = snapshot(user)
        if before != data["previous"]:
            raise APIError("权限已发生变化，请重新打开设置", status_code=409)
        enabled = data["is_staff"]
        if enabled and not user.is_active:
            raise APIError("请先启用该账号", status_code=400)
        codes, area = set(data["role_codes"]), set(data["region_codes"])
        if enabled:
            if not codes or data["scope"] != ("selected" if area else "all"):
                raise APIError("请明确选择角色和管理地区", status_code=400)
            if not area.issubset(regions(before)):
                raise APIError("包含未知地区", status_code=400)
        elif codes or area or data["scope"] != "none":
            raise APIError("取消管理员时需同时清空角色及地区", status_code=400)
        roles = list(AdminRole.objects.select_for_update().filter(
            code__in=codes, is_active=True).exclude(code="super_admin"))
        if len(roles) != len(codes):
            raise APIError("角色不存在或不可分配", status_code=400)
        user.is_staff = enabled
        user.save(update_fields=["is_staff"])
        AdminUserRole.objects.filter(user=user).delete()
        AdminUserRole.objects.bulk_create([AdminUserRole(user=user, role=r) for r in roles])
        DestinationRegionGrant.objects.filter(operator=user).delete()
        DestinationRegionGrant.objects.bulk_create([
            DestinationRegionGrant(operator=user, region_code=c) for c in area])
        after = snapshot(user)
        write_audit_log(request, action="admin.user.access.update", resource_type="user",
                        resource_id=str(user.pk), response_payload={"before": before, "after": after})
        return success_response(dict(current=after, actions=capabilities(user)))

    def finalize_response(self, *args, **kwargs):
        response = super().finalize_response(*args, **kwargs)
        response["Cache-Control"] = "private, no-store"
        return response
