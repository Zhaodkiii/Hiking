#!/bin/bash
set -euo pipefail
umask 077
cd /opt/hiking/shared/backups
dest="hiking-$(date +%F-%H%M%S).sql.gz"
/usr/local/mysql/bin/mysqldump --single-transaction --set-gtid-purged=OFF --no-tablespaces --quick hiking_prod | gzip > "$dest.tmp"
gzip -t "$dest.tmp"
mv "$dest.tmp" "$dest"
find . -name 'hiking-*.sql.gz' -type f -mtime +7 -delete
