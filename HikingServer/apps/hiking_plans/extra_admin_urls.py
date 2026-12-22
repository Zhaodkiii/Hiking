from django.urls import path

from .extra_views import AdminPlanReports

urlpatterns = [
    path("hiking-plan-reports/", AdminPlanReports.as_view()),
    path("hiking-plan-reports/<uuid:report_id>/", AdminPlanReports.as_view()),
]
