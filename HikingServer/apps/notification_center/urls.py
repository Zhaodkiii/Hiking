from django.urls import path

from push_admin.api import ManagementView
from push_admin.catalog import OPERATIONS

routes = {}
for code, (method, route, _) in OPERATIONS.items():
    routes.setdefault(route, {})[method] = code

urlpatterns = [
    path(route, ManagementView.as_view(operations=actions), name="hk30_" + next(iter(actions)))
    for route, actions in routes.items()
]
