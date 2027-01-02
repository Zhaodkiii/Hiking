#!/bin/bash
set -eu
cd /opt/hiking
for role in web worker beat; do
case $role in
web) cmd="uvicorn hiking_server.asgi:application --host 127.0.0.1 --port 13026 --lifespan off --no-access-log --ws-max-size 65536 --ws-max-queue 32";;
worker) cmd="celery -A hiking_server worker -P solo -c 1 --loglevel=WARNING --without-gossip --without-mingle --prefetch-multiplier=1 -Q celery,deactivation,cleanup,monitoring,notification.security.high,notification.receipt,notification.transactional,notification.reminder,notification.chat,notification.bulk";;
beat) cmd="celery -A hiking_server beat --loglevel=WARNING --pidfile= --scheduler=django_celery_beat.schedulers:DatabaseScheduler";;
esac
cat >/etc/systemd/system/hiking-$role.service <<EOF
[Unit]
Description=Hiking $role
After=network-online.target mysqld.service valkey.service
Wants=mysqld.service valkey.service
[Service]
User=hiking
Group=hiking
WorkingDirectory=/opt/hiking/current
EnvironmentFile=/opt/hiking/shared/.deploy.env
ExecStart=/opt/hiking/venv/bin/$cmd
Restart=always
RestartSec=8
UMask=0077
PrivateTmp=true
NoNewPrivileges=true
ProtectHome=true
ProtectSystem=strict
ReadWritePaths=/opt/hiking/shared/logs
[Install]
WantedBy=multi-user.target
EOF
done
install -d /etc/systemd/system/hiking-web.service.d
printf '[Service]\nEnvironment=DB_CONN_MAX_AGE=0\n' >/etc/systemd/system/hiking-web.service.d/db.conf
printf '[Service]\nEnvironment=HIKING_CACHE_PROJECTIONS=files,routes,regions,destinations,detail\n' >/etc/systemd/system/hiking-web.service.d/window.conf
systemctl daemon-reload
systemctl enable --now hiking-web hiking-worker hiking-beat
