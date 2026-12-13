from django.urls import path

from . import extra_urls, outings
from . import views as v

urlpatterns = [
    path("outings/calendar/", outings.Calendar.as_view()),
    path("outings/", outings.Outings.as_view()),
    path("outings/<str:action>/", outings.Outings.as_view()),
    path("plans/", v.PlanList.as_view()),
    path("plans/<uuid:plan_id>/", v.PlanDetail.as_view()),
    path("plans/<uuid:plan_id>/publish/", v.Publish.as_view()),
    path("plans/<uuid:plan_id>/confirm/", v.Confirm.as_view()),
    path("plans/<uuid:plan_id>/cancel/", v.Cancel.as_view()),
    path("plans/<uuid:plan_id>/close-signup/", v.CloseSignup.as_view()),
    path("plans/<uuid:plan_id>/applications/", v.Applications.as_view()),
    path("plans/<uuid:plan_id>/applications/<uuid:application_id>/decision/", v.Decide.as_view()),
    path("plans/<uuid:plan_id>/my-application/", v.MyApplication.as_view()),
    path("plans/<uuid:plan_id>/my-application/withdraw/", v.Withdraw.as_view()),
    path("plans/<uuid:plan_id>/my-application/reconfirm/", v.Reconfirm.as_view()),
    path("plans/<uuid:plan_id>/my-application/refresh/", v.Refresh.as_view()),
    path("plans/<uuid:plan_id>/participants/<uuid:participant_id>/remove/", v.Remove.as_view()),
    path("plans/<uuid:plan_id>/briefing/", v.Briefing.as_view()),
    path("me/plans/", v.MyPlans.as_view()),
] + extra_urls.urlpatterns
