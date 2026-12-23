"""
WSGI config for hiking_server project.

It exposes the WSGI callable as a module-level variable named ``application``.

For more information on this file, see
https://docs.djangoproject.com/en/6.0/howto/deployment/wsgi/
"""

import os

from django.core.wsgi import get_wsgi_application
from django.urls import get_resolver

os.environ.setdefault('DJANGO_SETTINGS_MODULE', 'hiking_server.settings')

application = get_wsgi_application()
# Import the API modules during process startup, before the first client request.
_ = get_resolver().url_patterns
