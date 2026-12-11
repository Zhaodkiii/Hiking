from django.urls import path

from . import views as v
from .publication_views import AdminWithdrawRoute

urlpatterns = [
    path("hiking-capabilities/", v.Capabilities.as_view()),
    path("hiking-regions/", v.AdminRegions.as_view()),
    path("destinations/", v.AdminDestinations.as_view()),
    path("destinations/<uuid:destination_id>/", v.AdminDestinationDetail.as_view()),
    path("destinations/<uuid:destination_id>/draft/", v.AdminDraft.as_view()),
    path("destinations/<uuid:destination_id>/boundary-draft/", v.AdminBoundary.as_view()),
    path("destinations/<uuid:destination_id>/preview/", v.AdminPreview.as_view()),
    path("destinations/<uuid:destination_id>/publish/", v.AdminPublish.as_view()),
    path("destinations/<uuid:destination_id>/boundary-history/", v.AdminBoundaryHistory.as_view()),
    path("destinations/<uuid:destination_id>/restore-draft/", v.AdminRestore.as_view()),
    path("destinations/<uuid:destination_id>/routes/", v.AdminDestinationRoutes.as_view()),
    path("destinations/<uuid:destination_id>/hide/", v.AdminDestinationVisibility.as_view()),
    path("destinations/<uuid:destination_id>/merge/", v.AdminDestinationVisibility.as_view(merge=True)),
    path("routes/", v.AdminPublishRoute.as_view()),
    path("routes/<uuid:route_id>/versions/", v.AdminPublishRoute.as_view()),
    path("routes/<uuid:route_id>/reassign/", v.AdminReassign.as_view()),
    path("routes/<uuid:route_id>/withdraw/", AdminWithdrawRoute.as_view()),
]
