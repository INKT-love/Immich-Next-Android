#!/bin/sh
set -eu

case "${1:-status}" in
    start)
        /usr/local/sbin/immich-ml-bootstrap
        touch /run/immich-ml-manual-enabled
        if ! /usr/local/sbin/immich-ml-bootstrap; then
            rm -f /run/immich-ml-manual-enabled
            docker stop immich_ml_local >/dev/null 2>&1 || true
            exit 1
        fi
        echo 'Local CUDA service is ready'
        ;;
    stop)
        rm -f /run/immich-ml-manual-enabled
        /usr/local/sbin/immich-ml-bootstrap
        docker stop --timeout 15 immich_ml_local
        ;;
    status)
        /usr/local/sbin/immich-ml-bootstrap
        docker inspect immich_ml_local --format '{{.State.Status}} | {{.Config.Image}} | restart={{.HostConfig.RestartPolicy.Name}}'
        ;;
    *)
        echo 'Usage: immich-ml-control start|stop|status' >&2
        exit 2
        ;;
esac
