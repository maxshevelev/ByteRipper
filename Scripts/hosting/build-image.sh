#!/bin/bash
# Builds the hosting image, byteripper-server:<version> and :latest, for
# linux/amd64, from the repository's root.
#
#   Scripts/hosting/build-image.sh [--save <file.tar.gz>]
#
# It builds in a builder of its own, `byteripper-build`, which takes at most 8 GB
# of memory; BUILD_MEMORY=<size> sets another ceiling when it is made.
#
# --save writes the image to a file, to carry to the host without a registry:
#   ssh host 'docker load' < file.tar.gz
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
save=""
while [ $# -gt 0 ]; do
    case "$1" in
        --save) save="${2:?--save takes a file}"; shift 2 ;;
        *) echo "usage: $0 [--save <file.tar.gz>]" >&2; exit 2 ;;
    esac
done
version="$(git -C "$repo" describe --tags --always --dirty 2>/dev/null || echo dev)"

# A builder of its own, with a ceiling on its memory: Docker's built-in one
# takes what the machine has, and the compiler then starves the containers
# beside it — a running server was killed so once.
builder=byteripper-build
docker buildx inspect "$builder" >/dev/null 2>&1 || docker buildx create --name "$builder" \
    --driver docker-container --driver-opt "memory=${BUILD_MEMORY:-8g}" \
    --driver-opt "memory-swap=${BUILD_MEMORY:-8g}" >/dev/null

docker buildx build --builder "$builder" --load --platform linux/amd64 \
    -f "$repo/Scripts/hosting/Dockerfile" \
    --build-arg VERSION="$version" \
    -t "byteripper-server:$version" -t byteripper-server:latest \
    "$repo"
echo "built byteripper-server:$version"

if [ -n "$save" ]; then
    docker save "byteripper-server:$version" | gzip > "$save"
    echo "saved to $save"
fi
