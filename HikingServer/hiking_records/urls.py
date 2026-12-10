from django.urls import path

from . import activity_views, views

urlpatterns = [
    path("activities/", activity_views.ActivityList.as_view(), name="hiking-activity-list"),
    path("activities/<uuid:activity_id>/", activity_views.ActivityDetail.as_view(), name="hiking-activity-detail"),
    path(
        "activities/<uuid:activity_id>/destination/",
        activity_views.ActivityDestination.as_view(),
        name="hiking-activity-destination",
    ),
    path(
        "activities/<uuid:activity_id>/revisions/",
        activity_views.ActivityRevisions.as_view(),
        name="hiking-activity-revisions",
    ),
    path(
        "activities/<uuid:activity_id>/revisions/by-snapshot/<uuid:snapshot_id>/",
        activity_views.RevisionBySnapshot.as_view(),
        name="hiking-activity-snapshot-receipt",
    ),
    path(
        "activities/<uuid:activity_id>/revisions/<int:revision>/",
        activity_views.ActivityRevisionDetail.as_view(),
        name="hiking-activity-revision-detail",
    ),
    path(
        "activities/<uuid:activity_id>/waypoints/<uuid:waypoint_id>/",
        activity_views.ActivityWaypoints.as_view(),
        name="hiking-activity-waypoint",
    ),
    path(
        "activities/<uuid:activity_id>/attachments/<uuid:attachment_id>/",
        activity_views.ActivityAttachments.as_view(),
        name="hiking-activity-attachment",
    ),
    path("changes/", activity_views.ActivityChanges.as_view(), name="hiking-activity-changes"),
    path("uploads/", views.Uploads.as_view(), name="hiking-upload-create"),
    path("uploads/<uuid:upload_id>/", views.UploadDetail.as_view(), name="hiking-upload-detail"),
    path("uploads/<uuid:upload_id>/renew/", views.UploadRenew.as_view(), name="hiking-upload-renew"),
    path("uploads/<uuid:upload_id>/complete/", views.UploadComplete.as_view(), name="hiking-upload-complete"),
    path("file-links/", views.FileLinks.as_view(), name="hiking-file-links"),
    path("activities/<uuid:activity_id>/files/", views.ActivityFiles.as_view(), name="hiking-activity-files"),
]
