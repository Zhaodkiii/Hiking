#!/usr/bin/env bash
set -euo pipefail
host="${1:?Pass the public Hiking hostname}"
[[ "$host" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]+$ ]] || exit 2
curl -fsS --max-time 15 "https://$host/health/" | grep -q HikingServer
curl -fsS --max-time 15 "https://$host/" | grep -q 'id="app"'
# Verify a real HTTP 101 WebSocket handshake, then close before authentication.
python3 - "$host" <<'PY'
import base64
import os
import socket
import ssl
import sys

host = sys.argv[1]
key = base64.b64encode(os.urandom(16)).decode()
with socket.create_connection((host, 443), timeout=10) as raw:
    with ssl.create_default_context().wrap_socket(raw, server_hostname=host) as ws:
        ws.sendall((f"GET /ws/v1/hiking/map-chat/ HTTP/1.1\r\nHost: {host}\r\n"
                    "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                    f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        if not ws.makefile("rb").readline(512).startswith(b"HTTP/1.1 101 "):
            raise SystemExit("WebSocket upgrade failed")
print("Hiking API, frontend and WebSocket handshake OK")
PY
