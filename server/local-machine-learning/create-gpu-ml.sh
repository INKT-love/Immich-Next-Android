#!/bin/sh
set -eu

IMAGE=ghcr.io/immich-app/immich-machine-learning:v3.4.2-cuda
CACHE=${IMMICH_ML_CACHE:-/var/lib/immich-ml/cache}
NAME=immich_ml_local

if docker inspect "$NAME" >/dev/null 2>&1; then
    device=$(docker inspect "$NAME" --format '{{range .Config.Env}}{{println .}}{{end}}' | sed -n 's/^DEVICE=//p')
    if [ "$device" != cuda ]; then
        docker update --restart=no "$NAME" >/dev/null
        docker stop "$NAME" >/dev/null
        docker rename "$NAME" immich_ml_local_cpu_backup
    else
        docker start "$NAME" >/dev/null
        exit 0
    fi
fi

docker run -d --name "$NAME" --restart=no \
    --device=/dev/dxg \
    --mount type=bind,source=/usr/lib/wsl,target=/usr/lib/wsl,readonly \
    -e LD_LIBRARY_PATH=/usr/lib/wsl/lib:/usr/local/cuda/lib64:/usr/local/nvidia/lib:/usr/local/nvidia/lib64 \
    -e MACHINE_LEARNING_REQUEST_THREADS=4 \
    -e MACHINE_LEARNING_MODEL_INTRA_OP_THREADS=4 \
    -e MACHINE_LEARNING_MODEL_INTER_OP_THREADS=1 \
    --shm-size=256m \
    -p 3003:3003 -v "$CACHE:/cache" "$IMAGE"
