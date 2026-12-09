#!/bin/sh

DOCKER=/usr/bin/docker
DOCKERD=/usr/bin/dockerd
LOG=/var/log/immich-ml-dockerd.log
exec 9>/var/run/immich-ml-bootstrap.lock
flock -x 9

if [ "${1:-}" = --boot ]; then
    rm -f /run/immich-ml-manual-enabled
fi

if ! "$DOCKER" info >/dev/null 2>&1; then
    if ! /usr/bin/pgrep -x dockerd >/dev/null 2>&1; then
        nohup "$DOCKERD" --host=unix:///var/run/docker.sock --data-root=/var/lib/docker \
            >>"$LOG" 2>&1 </dev/null 9>&- &
    fi
    attempt=0
    while ! "$DOCKER" info >/dev/null 2>&1; do
        attempt=$((attempt + 1))
        if [ "$attempt" -ge 60 ]; then
            echo "Docker daemon did not become ready" >&2
            exit 1
        fi
        sleep 1
    done
fi

if ! /usr/bin/pgrep -f 'python3.*immich-ml-control-api.py' >/dev/null 2>&1; then
    nohup /usr/bin/python3 /usr/local/sbin/immich-ml-control-api.py \
        >>/var/log/immich-ml-control-api.log 2>&1 </dev/null 9>&- &
fi

"$DOCKER" update --restart=no immich_ml_local >/dev/null 2>&1 || true

if [ ! -f /run/immich-ml-manual-enabled ]; then
    exit 0
fi

"$DOCKER" start immich_ml_local >/dev/null

attempt=0
while ! wget -q -O /dev/null http://127.0.0.1:3003/ping 2>/dev/null; do
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 60 ]; then
        echo "Immich ML service did not become ready" >&2
        exit 1
    fi
    sleep 1
done
