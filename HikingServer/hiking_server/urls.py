"""
URL configuration for hiking_server project.

The `urlpatterns` list routes URLs to views. For more information please see:
    https://docs.djangoproject.com/en/6.0/topics/http/urls/
Examples:
Function views
    1. Add an import:  from my_app import views
    2. Add a URL to urlpatterns:  path('', views.home, name='home')
Class-based views
    1. Add an import:  from other_app.views import Home
    2. Add a URL to urlpatterns:  path('', Home.as_view(), name='home')
Including another URLconf
    1. Import the include() function: from django.urls import include, path
    2. Add a URL to urlpatterns:  path('blog/', include('blog.urls'))
"""
from django.contrib import admin
from django.conf import settings
from django.http import JsonResponse
from django.urls import include, path
from django.conf.urls.static import static
from accounts.auth.views import TokenObtainUnifiedView, TokenRefreshView


def health_check(_request):
    return JsonResponse({"status": "ok", "service": "HikingServer"})


urlpatterns = [
    path("", include("map_chat.urls")),
    path('health/', health_check, name='health_check'),
    path('admin/', admin.site.urls),
    path('api/v1/auth/token/', TokenObtainUnifiedView.as_view(), name='token_obtain_pair'),
    path('api/v1/auth/token/refresh/', TokenRefreshView.as_view(), name='token_refresh'),
    path('api/v1/notifications/', include('push_mobile.urls')),
    path('api/v1/', include('accounts.urls')),
    path('api/v1/files/', include('file_manager.urls')),
    path('api/v1/oss/', include('file_manager.oss_urls')),
    path('api/v1/hiking/', include('hiking_records.urls')),
    path('api/v1/hiking/', include('hiking_routes.urls')),
    path('api/v1/hiking/', include('hiking_plans.urls')),
    path('api/admin/v1/', include('hiking_routes.admin_urls')),
    path('api/admin/v1/', include('hiking_plans.extra_admin_urls')),
    path('api/admin/v1/', include('backoffice.urls')),
]

if settings.DEBUG:
    urlpatterns += static(settings.MEDIA_URL, document_root=settings.MEDIA_ROOT)
