"""HTTP representation validators. Only compare a tag after access control succeeds."""

import hashlib
import json
import re

# entity-tag opaque bytes can include commas. Reject malformed lists as a miss.
_TAG = re.compile(r'(?:W/)?"[\x21\x23-\x7e\x80-\xff]*"')


def normalize_etag(value: str | None) -> str:
    """Weak comparison only. Never use this to authorize a mutation."""
    return (value or "").strip().removeprefix("W/")


def etag_matches(
    if_none_match: str | None, etag: str, *, strong=False, allow_star=True
) -> bool:
    if not if_none_match or not _TAG.fullmatch(etag):
        return False
    header = if_none_match.strip(" \t")
    if header == "*":
        return allow_star
    matched = False
    pos = 0
    while pos < len(header):
        if header[pos] in " \t,":
            pos += 1
            continue
        tag = _TAG.match(header, pos)
        if tag is None:
            return False
        candidate = tag.group()
        if strong:
            matched |= not candidate.startswith("W/") and candidate == etag
        else:
            matched |= normalize_etag(candidate) == normalize_etag(etag)
        pos = tag.end()
        while pos < len(header) and header[pos] in " \t":
            pos += 1
        if pos < len(header) and header[pos] != ",":
            return False
    return matched


def build_etag(payload: dict, content: bytes = b"") -> str:
    # Weak because a downstream gateway may transform the wire encoding.
    digest = hashlib.sha256(json.dumps(payload, separators=(",", ":")).encode())
    digest.update(b"\0")
    digest.update(content)
    return f'W/"{digest.hexdigest()}"'
