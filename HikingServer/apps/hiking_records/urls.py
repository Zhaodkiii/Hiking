from . import crew
from django.urls import path

from . import activity_views, live, views

urlpatterns = [
    path("activities/<uuid:activity_id>/crew/", crew.CrewView.as_view()),
    path("activities/<uuid:activity_id>/crew/<uuid:peer>/<uuid:photo>/", crew.CrewPhoto.as_view()),
    path("live/<uuid:session_id>/", live.LiveView.as_view()),
    path("live/<uuid:session_id>/photos/<uuid:file_id>/", live.LivePhoto.as_view()),
    path("activities/<uuid:activity_id>/live/", live.LiveWrite.as_view()),
    path(
        "activities/<uuid:activity_id>/snapshots/<uuid:snapshot_id>/",
        activity_views.Snapshots.as_view(), name="hiking-snapshot",
    ),
    path("activities/", activity_views.ActivityList.as_view(), name="hiking-activity-list"),
    path("activities/<uuid:activity_id>/", activity_views.ActivityDetail.as_view(), name="hiking-activity-detail"),
    path(
        "activities/<uuid:activity_id>/destination/",
        activity_views.ActivityDestination.as_view(),
        name="hiking-activity-destination",
    ),
    path(
        "activities/<uuid:activity_id>/revisions/<int:revision>/",
        activity_views.ActivityRevisionDetail.as_view(),
        name="hiking-activity-revision-detail",
    ),
    path("changes/", activity_views.ActivityChanges.as_view(), name="hiking-activity-changes"),
    path("uploads/", views.Uploads.as_view(), name="hiking-upload-create"),
    path("uploads/<uuid:upload_id>/complete/", views.UploadComplete.as_view(), name="hiking-upload-complete"),
    path("file-links/", views.FileLinks.as_view(), name="hiking-file-links"),
]
