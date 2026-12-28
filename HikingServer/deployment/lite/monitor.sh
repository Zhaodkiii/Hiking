#!/bin/bash
set -eu
for s in web worker beat; do systemctl is-active --quiet hiking-$s || logger -p daemon.err -t hiking "Inactive service $s"; done
curl --resolve hiking.dreamwhale.top:443:127.0.0.1 -fs --max-time 12 https://hiking.dreamwhale.top/health/ >/dev/null || logger -p daemon.err -t hiking "API health check failed"
find /opt/hiking/shared/backups -name 'hiking-*.sql.gz' -mmin -1560 |grep -q . || logger -p daemon.err -t hiking "No recent backup"
