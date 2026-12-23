from django.urls import path

from . import views as v
from . import profiles
from . import publication_views as s4
from .catalog_changes import PublicChanges
from .weather import DestinationForecast

from .community import Report, Recommendations

urlpatterns = [
    path("resource-changes/", PublicChanges.as_view()),
    path("reports/", Report.as_view()),
    path("creators/recommended/", Recommendations.as_view()),
    path("me/profile/", profiles.MyProfile.as_view()),
    path("profiles/demo/", profiles.PublicProfile.as_view()),
    path("profiles/<uuid:public_id>/", profiles.PublicProfile.as_view()),
    path("profiles/<uuid:public_id>/follow/", profiles.Follow.as_view()),
    path("route-versions/<uuid:version_id>/publisher/", profiles.Publisher.as_view()),
    path("me/place-activities/", v.MyPlaceActivities.as_view()),
    path("regions/", v.Regions.as_view()),
    path("destinations/", v.DestinationList.as_view()),
    path("destinations/<uuid:destination_id>/", v.DestinationDetail.as_view()),
    path("destinations/<uuid:destination_id>/forecast/", DestinationForecast.as_view()),
    path("destinations/<uuid:destination_id>/routes/", v.RouteList.as_view()),
    path("routes/", v.RouteList.as_view()),
    path("routes/nearby/", v.NearbyRoutes.as_view()),
    path("routes/<uuid:route_id>/", v.RouteDetail.as_view()),
    path("route-previews/operations/by-key/", s4.FileOperationDetail.as_view(), {"kind": "preview"}),
    path("route-previews/operations/<uuid:operation_id>/", s4.FileOperationDetail.as_view(), {"kind": "preview"}),
    path("route-publications/operations/by-key/", s4.FileOperationDetail.as_view(), {"kind": "publish"}),
    path("route-publications/operations/<uuid:operation_id>/", s4.FileOperationDetail.as_view(), {"kind": "publish"}),
    path("route-gpx-uploads/", s4.GPXUploads.as_view()),
    path("route-previews/", s4.RoutePreviews.as_view()),
    path("route-previews/<uuid:preview_id>/", s4.RoutePreviews.as_view()),
    path("route-publications/", s4.RoutePublications.as_view()),
    path("route-publications/by-key/", s4.PublicationDetail.as_view()),
    path("route-publications/cancel-by-key/", s4.PublicationCancel.as_view()),
    path("route-publications/<uuid:job_id>/", s4.PublicationDetail.as_view()),
    path("route-publications/<uuid:job_id>/cancel/", s4.PublicationCancel.as_view()),
    path("me/routes/", s4.OwnedRoutes.as_view()),
    path("me/favorites/", s4.Favorites.as_view()),
    path("me/favorites/<uuid:route_id>/", s4.Favorites.as_view()),
    path("routes/<uuid:route_id>/withdraw/", s4.RouteWithdraw.as_view()),
    path("routes/<uuid:route_id>/versions/<int:version_no>/offline-manifest/", s4.OfflineManifest.as_view()),
    path("routes/<uuid:route_id>/versions/<int:version_no>/", v.RouteDetail.as_view()),
    path("route-versions/<uuid:version_id>/", v.RouteDetail.as_view()),
    path("route-versions/<uuid:version_id>/file-links/", s4.VersionFileLinks.as_view()),
    path("destination-candidates/", v.CandidateList.as_view()),
]
