"""Repack the iOS binary plist into an indexed stream for Android GLES."""
import plistlib
import struct
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = root.parent / "HikingApp/HikingAppClient/Features/Plaza/TrailPlaza.meshdata"
with source.open("rb") as handle:
    parts = plistlib.load(handle)
with (root / "app/src/main/assets/trail.mesh").open("wb") as output:
    output.write(struct.pack(">i", len(parts)))
    for name, part in sorted(parts.items()):
        encoded = name.encode("ascii")
        output.write(struct.pack(">H", len(encoded)) + encoded)
        assert len(part["vertices"]) // 28 == len(part["normals"]) // 12
        for kind in ("vertices", "normals", "triangles"):
            data = part[kind]
            output.write(struct.pack(">i", len(data)))
            output.write(data)
