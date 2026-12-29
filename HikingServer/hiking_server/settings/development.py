"""Only local commands read the workspace .env file."""
import os

from dotenv import load_dotenv

from .shared import BASE_DIR

load_dotenv(BASE_DIR / ".env")
from .base import *  # noqa: E402,F403

if "HIKING_CACHE_PROJECTIONS" not in os.environ:
    HIKING_CACHE_PROJECTIONS = frozenset({"files", "routes"})

SECURE_SSL_REDIRECT = os.getenv("SECURE_SSL_REDIRECT", "false").lower() in ("1", "true", "yes")
