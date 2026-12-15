#!/bin/bash
# Builds the hosting image, byteripper-server:<version> and :latest, for
# linux/amd64, from the repository's root.
#
#   Scripts/hosting/build-image.sh [--save <file.tar.gz>]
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

docker build --platform linux/amd64 \
    -f "$repo/Scripts/hosting/Dockerfile" \
    --build-arg VERSION="$version" \
    -t "byteripper-server:$version" -t byteripper-server:latest \
    "$repo"
echo "built byteripper-server:$version"

if [ -n "$save" ]; then
    docker save "byteripper-server:$version" | gzip > "$save"
    echo "saved to $save"
fi
