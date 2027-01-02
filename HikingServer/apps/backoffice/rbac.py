from collections import defaultdict
from django.db.models import Q

from backoffice.models import AdminPermission, AdminRole, AdminUserRole, AdminRolePermission


def get_user_role_codes(user_id: int) -> list[str]:
    return list(
        AdminUserRole.objects.filter(user_id=user_id, role__is_active=True)
        .select_related("role")
        .values_list("role__code", flat=True)
        .distinct()
    )


def get_user_permission_codes(user_id: int) -> list[str]:
    return list(
        AdminPermission.objects.filter(
            permission_roles__role__role_users__user_id=user_id,
            permission_roles__role__is_active=True,
            is_active=True,
        )
        .values_list("code", flat=True)
        .distinct()
    )


def has_permission_code(user_id: int, code: str) -> bool:
    if not code:
        return True
    return AdminPermission.objects.filter(
        code=code,
        is_active=True,
        permission_roles__role__role_users__user_id=user_id,
        permission_roles__role__is_active=True,
    ).exists()


def get_user_menu_tree(user_id: int) -> list[dict]:
    menu_rows = list(
        AdminPermission.objects.filter(
            permission_type=AdminPermission.PermissionType.MENU,
            is_active=True,
            permission_roles__role__role_users__user_id=user_id,
            permission_roles__role__is_active=True,
        )
        .values("code", "name", "path", "parent_code")
        .distinct()
    )

    grouped = defaultdict(list)
    index = {}
    for row in menu_rows:
        node = {
            "code": row["code"],
            "name": row["name"],
            "path": row["path"],
            "children": [],
        }
        index[row["code"]] = node
        grouped[row["parent_code"]].append(node)

    for code, node in index.items():
        node["children"] = grouped.get(code, [])

    return grouped.get("", [])


def bootstrap_admin_permissions() -> None:
    AdminPermission.objects.filter(
        Q(code__startswith="menu:ai") | Q(code__startswith="button:ai:") | Q(code__startswith="button:user:pro:") | Q(code__contains="medical_data") | Q(code__contains="quick_questions") | Q(code__startswith="content.") | Q(code__startswith="menu:articles") | Q(code__startswith="menu:conversations") | Q(code__startswith="menu:version") | Q(code__startswith="menu:subscriptions") | Q(code__startswith="button:subscription:") | Q(code__startswith="button:version:")
    ).update(is_active=False)
    role, _ = AdminRole.objects.get_or_create(
        code="super_admin",
        defaults={"name": "Super Admin", "description": "Full access"},
    )

    defaults = [
        ("menu:map-chat", "即时通讯", "menu", "/map-chat", ""),
        ("map_chat.manage", "管理地点聊天室", "button", "", "menu:map-chat"),
        ("map_chat.moderate", "处理聊天举报", "button", "", "menu:map-chat"),
        ("map_chat.audit", "查看聊天审计", "button", "", "menu:map-chat"),
        ("menu:dashboard", "仪表盘", "menu", "/dashboard", ""),
        ("menu:tasks", "异步任务", "menu", "/tasks", ""),
        ("menu:tasks:dashboard", "异步任务看板", "menu", "/tasks", "menu:tasks"),
        ("menu:tasks:manager", "异步任务管理", "menu", "/tasks/manager", "menu:tasks"),
        ("menu:users", "用户管理", "menu", "/users", ""),
        ("community:view", "查看用户运营", "api", "", ""),
        ("community:moderate", "用户限制与举报处理", "api", "", ""),
        ("community:operate", "认证推荐与勋章管理", "api", "", ""),
        ("community:relations", "查看关注关系", "api", "", ""),
        ("community:analytics", "查看增长留存", "api", "", ""),
        ("menu:users:list", "用户管理", "menu", "/users", "menu:users"),
        ("menu:users:devices", "设备管理", "menu", "/users/devices", "menu:users"),
        ("menu:users:deactivations", "注销管理", "menu", "/users/deactivations", "menu:users"),
        ("menu:users:blacklist", "黑名单管理", "menu", "/users/blacklist", "menu:users"),
        ("menu:notifications", "通知中心", "menu", "/notifications", ""),
        ("menu:notifications:overview", "总览", "menu", "/notifications/overview", "menu:notifications"),
        ("menu:notifications:users", "通知用户列表", "menu", "/notifications/users", "menu:notifications"),
        ("menu:notifications:templates", "通知模板", "menu", "/notifications/templates", "menu:notifications"),
        ("menu:notifications:campaigns", "发送活动", "menu", "/notifications/campaigns", "menu:notifications"),
        ("menu:notifications:records", "发送记录", "menu", "/notifications/records", "menu:notifications"),
        ("menu:notifications:records:all", "全渠道记录", "menu", "/notifications/records/all", "menu:notifications:records"),
        ("menu:notifications:records:apns", "APNs发送记录", "menu", "/notifications/apns", "menu:notifications:records"),
        ("menu:notifications:records:sms", "短信发送记录", "menu", "/notifications/sms", "menu:notifications:records"),
        ("menu:notifications:records:email", "邮箱发送记录", "menu", "/notifications/email", "menu:notifications:records"),
        ("menu:notifications:suppressions", "异常与抑制", "menu", "/notifications/suppressions", "menu:notifications"),
        ("menu:notifications:analytics", "统计分析", "menu", "/notifications/analytics", "menu:notifications"),
        ("menu:notifications:channel_settings", "渠道设置", "menu", "/notifications/channel-settings", "menu:notifications"),
        ("menu:rbac", "权限管理", "menu", "/rbac", ""),
        ("hiking:destinations:view", "查看徒步目的地", "api", "", ""),
        ("hiking:destinations:edit", "编辑徒步目的地", "api", "", ""),
        ("hiking:destinations:publish", "发布与恢复徒步目的地", "api", "", ""),
        ("hiking:routes:reassign", "重设徒步线路归属", "api", "", ""),
        ("hiking:routes:publish", "发布运营徒步线路", "api", "", ""),
        ("hiking:outings:view", "查看同行日历和公开计划", "api", "/api/admin/v1/hiking/outings/calendar/", ""),
        ("hiking:activities:view", "查看私人徒步活动、照片与轨迹", "api", "/api/admin/v1/hiking/activities/", ""),
        ("hiking:sync:diagnose", "排查徒步同步与发布", "api", "/api/admin/v1/hiking/diagnostics/", ""),
        ("hiking:plans:moderate", "处理同行计划举报", "api", "/api/admin/v1/hiking-plan-reports/", ""),
        ("menu:audit", "审计日志", "menu", "/audit", ""),
        ("menu:audit:operator", "操作员日志", "menu", "/audit/admin", "menu:audit"),
        ("menu:audit:system", "系统日志", "menu", "/audit/system", "menu:audit"),
        ("audit:operator:list", "查看操作员日志", "api", "/api/admin/v1/audit/logs/", ""),
        ("audit:system:list", "查看系统日志", "api", "/api/admin/v1/audit/system-logs/", ""),
        ("audit:system:detail", "查看系统日志详情", "api", "/api/admin/v1/audit/system-logs/detail/", ""),
        ("audit:system:raw", "查看系统日志原文", "api", "/api/admin/v1/audit/system-logs/detail/", ""),
        ("audit:system:login", "查看登录日志", "api", "/api/admin/v1/audit/login-logs/", ""),
        ("button:user:status:update", "用户状态更新", "button", "", "menu:users"),
        ("button:user:device:revoke", "设备吊销更新", "button", "", "menu:users:devices"),
        ("button:user:deactivation:cancel", "注销单取消", "button", "", "menu:users:deactivations"),
        ("button:user:deactivation:retry", "注销单重试", "button", "", "menu:users:deactivations"),
        ("button:user:blacklist:manage", "黑名单管理", "button", "", "menu:users:blacklist"),
        ("button:tasks:manager:control", "异步任务启停", "button", "", "menu:tasks:manager"),
        ("button:rbac:role:assign", "角色分配", "button", "", "menu:rbac"),
    ]


    from push_admin.catalog import OPERATIONS
    AdminPermission.objects.filter(code__startswith="button:notification:").update(is_active=False)
    defaults.extend([
        ("menu:notifications:" + key, name, "menu", "/notifications/" + key, "menu:notifications")
        for key, name in [("probes", "沙盒探测"), ("trace", "投递链路"), ("gates", "渠道开关"),
                          ("scenes", "场景目录"), ("reviews", "审批与发布"), ("audit", "审计与导出")]
    ])
    defaults.extend([
        ("notification." + action, "通知 · " + action, "button", "", "menu:notifications")
        for action in sorted({op[2] for op in OPERATIONS.values()} | {"sandbox", "production", "system.publish"})
    ])
    for code, name, ptype, path, parent_code in defaults:
        permission, _ = AdminPermission.objects.get_or_create(
            code=code,
            defaults={
                "name": name,
                "permission_type": ptype,
                "path": path,
                "parent_code": parent_code,
                "is_active": True,
            },
        )
        AdminRolePermission.objects.get_or_create(role=role, permission=permission)
