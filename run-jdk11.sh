#!/usr/bin/env bash
set -euo pipefail

base=$(cd -- "$(dirname -- "$0")" && pwd -P)
work=${BUILD_WORK:-"$base/work"}
jobs=${JOBS:-4}
stop=${STOP_AFTER:-11}
image=jdk11-source-bootstrap:alpine3.23

if [[ ! "$jobs" =~ ^[1-9][0-9]*$ ]]; then
    printf '%s\n' 'JOBS must be a positive integer.' >&2
    exit 2
fi
case "$stop" in
    11|12|13|14|15|16|17|18|19|20|21) ;;
    *) printf '%s\n' 'STOP_AFTER must be a JDK version from 11 to 21.' >&2; exit 2 ;;
esac
mkdir -p -- "$work"
work=$(cd -- "$work" && pwd -P)
mount="type=bind,source=$work,target=/work"

docker build --platform linux/amd64 --tag "$image" "$base/docker"
docker run --rm --platform linux/amd64 --mount "$mount" --env "STOP_AFTER=$stop" "$image" \
    sh /opt/jdk-bootstrap/download-jdk21-sources.sh /work/sources

docker run --rm --platform linux/amd64 --network=none --mount "$mount" \
    --env "JOBS=$jobs" --env "STOP_AFTER=$stop" --env TAR_OPTIONS=--no-same-owner "$image" \
    sh /opt/jdk-bootstrap/build-jdk21.sh /work/sources /work/build

printf 'OpenJDK %s: %s\n' "$stop" "$work/build/stage/jdk-$stop"
