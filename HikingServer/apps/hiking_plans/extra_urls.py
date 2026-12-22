from django.urls import path

from . import extra_views as v

urlpatterns = [
    path("plans/<uuid:plan_id>/announcements/", v.Announcements.as_view()),
    path("plans/<uuid:plan_id>/invites/", v.Invites.as_view()),
    path("plans/<uuid:plan_id>/invites/<uuid:invite_id>/", v.Invites.as_view()),
    path("invites/redeem/", v.RedeemInvite.as_view()),
    path("invites/preview/", v.PreviewInvite.as_view()),
    path("plans/<uuid:plan_id>/reports/", v.Reports.as_view()),
    path("me/blocks/", v.Blocks.as_view()),
    path("me/blocks/<int:user_id>/", v.Blocks.as_view()),
    path("me/plan-notifications/", v.Notices.as_view()),
    path("me/plan-notifications/<uuid:notice_id>/read/", v.ReadNotice.as_view()),
]
