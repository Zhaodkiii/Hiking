"""Default to development for legacy local commands. Explicit profiles load separately."""
import os

if os.environ.get("DJANGO_SETTINGS_MODULE", __name__) == __name__:
    from .development import *  # noqa: F403
