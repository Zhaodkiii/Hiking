from backoffice.team_simulation import AdminTeamSimulation
from django.urls import include, path
from backoffice.admin_access import AdminAccessView

from backoffice.blacklist_views import (
    AdminAccessDenyHitListView,
    AdminAccessDenyListCreateView,
    AdminAccessDenyRevokeView,
)
from backoffice.views import (
    AdminAsyncTaskManagerControlView,
    AdminAsyncTaskManagerStatusView,
    AdminAsyncTaskDashboardView,
    AdminAuditLogListView,
    AdminAuthLoginView,
    AdminAuthProfileView,
    AdminDashboardOverviewView,
    AdminDeactivationAuditListView,
    AdminDeactivationCancelView,
    AdminDeactivationListView,
    AdminDeactivationRetryView,
    AdminDeviceListView,
    AdminDeviceRevokeView,
    AdminPermissionListCreateView,
    AdminRoleDetailView,
    AdminRoleListCreateView,
    AdminRolePermissionAssignView,
    AdminUserDetailView,
    AdminUserListView,
    AdminUserRoleAssignView,
    AdminUserStatusView,
)
from backoffice.system_log_views import (
    AdminLoginAuditListView,
    AdminSystemLogDetailView,
    AdminSystemLogListView,
    AdminSystemLogModuleListView,
)

from .hiking_views import (
    HikingDiagnostics,
    HikingOutingCalendar,
    HikingPublicPlans,
    HikingWorkbench,
)

urlpatterns = [
    path("hiking/workbench/", HikingWorkbench.as_view()),
    path("hiking/team-simulations/", AdminTeamSimulation.as_view()),
    path("hiking/team-simulations/<uuid:plan_id>/", AdminTeamSimulation.as_view()),
    path("hiking/outings/calendar/", HikingOutingCalendar.as_view()),
    path("hiking/plans/", HikingPublicPlans.as_view()),
    path("hiking/diagnostics/", HikingDiagnostics.as_view()),
    path("auth/login/", AdminAuthLoginView.as_view(), name="admin-auth-login"),
    path("auth/profile/", AdminAuthProfileView.as_view(), name="admin-auth-profile"),
    path("dashboard/overview/", AdminDashboardOverviewView.as_view(), name="admin-dashboard-overview"),
    path("tasks/dashboard/", AdminAsyncTaskDashboardView.as_view(), name="admin-tasks-dashboard"),
    path("tasks/manager/status/", AdminAsyncTaskManagerStatusView.as_view(), name="admin-tasks-manager-status"),
    path("tasks/manager/<str:action>/", AdminAsyncTaskManagerControlView.as_view(), name="admin-tasks-manager-control"),
    path("users/", AdminUserListView.as_view(), name="admin-user-list"),
    path("users/blacklist/", AdminAccessDenyListCreateView.as_view(), name="admin-user-blacklist"),
    path("users/blacklist/hits/", AdminAccessDenyHitListView.as_view(), name="admin-user-blacklist-hits"),
    path("users/blacklist/<int:entry_id>/revoke/", AdminAccessDenyRevokeView.as_view(), name="admin-user-blacklist-revoke"),
    path("users/<int:user_id>/status/", AdminUserStatusView.as_view(), name="admin-user-status"),
    path("users/<int:user_id>/detail/", AdminUserDetailView.as_view(), name="admin-user-detail"),
    path("users/<int:user_id>/admin-access/", AdminAccessView.as_view()),
    path("users/<int:user_id>/roles/", AdminUserRoleAssignView.as_view(), name="admin-user-role-assign"),
    path("users/devices/", AdminDeviceListView.as_view(), name="admin-user-device-list"),
    path("users/devices/<int:device_id>/revoke/", AdminDeviceRevokeView.as_view(), name="admin-user-device-revoke"),
    path("users/deactivations/", AdminDeactivationListView.as_view(), name="admin-user-deactivation-list"),
    path("users/deactivations/<int:deactivation_id>/audits/", AdminDeactivationAuditListView.as_view(), name="admin-user-deactivation-audits"),
    path("users/deactivations/<int:deactivation_id>/cancel/", AdminDeactivationCancelView.as_view(), name="admin-user-deactivation-cancel"),
    path("users/deactivations/<int:deactivation_id>/retry/", AdminDeactivationRetryView.as_view(), name="admin-user-deactivation-retry"),
    path("notification-center/", include("notification_center.urls")),
    path("rbac/roles/", AdminRoleListCreateView.as_view(), name="admin-rbac-role-list-create"),
    path("rbac/roles/<int:role_id>/", AdminRoleDetailView.as_view(), name="admin-rbac-role-detail"),
    path("rbac/roles/<int:role_id>/permissions/", AdminRolePermissionAssignView.as_view(), name="admin-rbac-role-permission-assign"),
    path("rbac/permissions/", AdminPermissionListCreateView.as_view(), name="admin-rbac-permission-list-create"),
    path("audit/logs/", AdminAuditLogListView.as_view(), name="admin-audit-log-list"),
    path("audit/login-logs/", AdminLoginAuditListView.as_view(), name="admin-login-audit-list"),
    path("audit/system-log-modules/", AdminSystemLogModuleListView.as_view(), name="admin-system-log-module-list"),
    path("audit/system-logs/", AdminSystemLogListView.as_view(), name="admin-system-log-list"),
    path("audit/system-logs/detail/", AdminSystemLogDetailView.as_view(), name="admin-system-log-detail"),
]
