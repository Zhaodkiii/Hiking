#!/usr/bin/env bash
# Run on the trusted build Mac, never on the API request path.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
source scripts/release_target_guard.sh
target="${REMOTE_HOST:?set REMOTE_HOST to the approved Beijing SSH target}"
validate_release_target "$root" "$target"
payload="$(.venv/bin/python scripts/sync_google_keys.py --stdout)"
test -n "$payload"
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=10 "$target" '
set -eu
dir=/opt/hiking/shared/credentials/google
mkdir -p "$dir"
tmp=$(mktemp "$dir/.jwks.XXXXXX")
trap '\''rm -f "$tmp"'\'' EXIT
cat >"$tmp"
python3 -c '\''import json,sys,time
data=json.load(open(sys.argv[1]))
if not data["keys"] or not data["fetched_at"] <= time.time() + 60 < data["expires_at"]:
    sys.exit("JWKS clock skew or expiry too near")'\'' "$tmp"
chmod 644 "$tmp"
mv -f "$tmp" "$dir/jwks.json"
' <<<"$payload"
