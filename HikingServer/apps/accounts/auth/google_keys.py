"""Offline verification keys. Only the operator's sync process may write this file."""

import json
import time
from pathlib import Path

import jwt
from django.conf import settings

from common.exceptions import APIError


def parse_keys(document):
    keys = {}
    for entry in document["keys"]:
        kid = entry["kid"]
        if (
            not isinstance(kid, str)
            or not kid
            or kid in keys
            or entry.get("use") != "sig"
            or entry.get("alg") != "RS256"
            or entry.get("kty") != "RSA"
            or "d" in entry
        ):
            raise ValueError("Invalid signing key")
        key = jwt.PyJWK.from_dict(entry).key
        if key.key_size < 2048:
            raise ValueError("Invalid RSA key size")
        keys[kid] = key
    if not keys:
        raise ValueError("No signing keys")
    return keys


def active_keys():
    try:
        document = json.loads(Path(settings.GOOGLE_JWKS_FILE).read_bytes())
        now = time.time()
        if not (
            0
            < document["fetched_at"]
            <= now
            < document["expires_at"]
            <= document["fetched_at"] + 86400
        ):
            raise ValueError("Expired keys")
        return parse_keys(document)
    except (OSError, TypeError, AttributeError, KeyError, ValueError, jwt.PyJWTError):
        raise APIError("google_keys_unavailable", code=50371, status_code=503) from None
