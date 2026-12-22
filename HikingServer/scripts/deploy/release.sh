#!/usr/bin/env bash
set -euo pipefail
umask 077
scripts="$(cd "$(dirname "$0")/.." && pwd)"
root="$(cd "$scripts/.." && pwd)"
source "$scripts/release_target_guard.sh"
target="${REMOTE_HOST:?请显式设置 REMOTE_HOST，禁止使用旧项目默认目标}"
validate_release_target "${SRC_DIR:-$root}" "$target"
case "${1:-}" in
  --check-target) exit 0 ;;
  "") ;;
  *) echo "Usage: $0 [--check-target]" >&2; exit 2 ;;
esac
[[ -z "${RESET_DATABASE_NAME:-}" && "${SYNC_DEPLOY_ENV:-0}" == 0 && -z "${REMOTE_BASE:-}" ]] ||
  { echo "禁止发布时清库、同步本地环境或覆盖部署路径" >&2; exit 2; }
if [[ "$target" != root@* ]]; then
  target="root@$target"
  validate_release_target "$root" "$target"
fi
base=/opt/hiking
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
id="$(date -u +%Y%m%d_%H%M%S)_$(git -C "$root" rev-parse --short HEAD)_$$"
(cd "$root/backoffice-web" && pnpm install --frozen-lockfile &&
  VITE_API_BASE_URL='' pnpm build --outDir "$tmp/frontend")
python3 "$scripts/deploy/package.py" "$tmp/$id.tgz" "$tmp/frontend"
digest="$(shasum -a 256 "$tmp/$id.tgz" | awk '{print $1}')"
ssh "$target" "test -s $base/shared/.deploy.env && mkdir -p $base/uploads $base/releases"
scp "$tmp/$id.tgz" "$target:$base/uploads/$id.tgz"
ssh "$target" "bash -se -- '$id' '$digest'" <<'REMOTE'
set -euo pipefail
cd /opt/hiking
echo "$2  uploads/$1.tgz" | sha256sum -c -
mkdir "releases/$1"
tar -xzf "uploads/$1.tgz" -C "releases/$1"
RELEASE_TARGET_IP=39.106.39.110 bash "releases/$1/deployment/server/bin/deploy_remote.sh"
REMOTE
