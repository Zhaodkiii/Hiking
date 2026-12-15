"""Bind shared tasks to the configured broker in web processes as well as workers."""

from .celery import app as celery_app

__all__ = ("celery_app",)
