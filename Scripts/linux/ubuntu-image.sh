#!/bin/bash
# Makes sure Docker has `byteripper-ubuntu:24.04`, what both images start from.
#
#   Scripts/linux/ubuntu-image.sh <work folder>
#
# Ubuntu is taken from Docker Hub by its digest, once, and kept as a file in the
# work folder, `download/ubuntu-24.04-<digest>.tar.gz`: a changed list of
# packages builds the images anew, and that must not ask Docker Hub. The image
# says which digest it is from, and one from another is replaced. For a newer
# Ubuntu, change `digest`; an image built over the earlier one is built again
# only when its own list of packages changes, or when it is deleted.
set -euo pipefail

work="${1:?usage: $0 <work folder>}"
image=byteripper-ubuntu:24.04
# 24.04 as Docker Hub had it on 2026-12-28.
digest=541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09
source="ubuntu@sha256:$digest"
file="$work/download/ubuntu-24.04-${digest:0:12}.tar.gz"

if [ "$(docker image inspect --format '{{index .Config.Labels "byteripper.source"}}' "$image" 2>/dev/null || true)" = "$source" ]; then
    exit 0
fi
if [ ! -f "$file" ]; then
    echo "no $file: taking $source from Docker Hub, once"
    mkdir -p "$work/download"
    docker pull --platform linux/amd64 "$source"
    made="$(docker create --platform linux/amd64 "$source")"
    trap 'docker rm "$made" >/dev/null' EXIT
    docker export "$made" | gzip > "$file.part"
    mv "$file.part" "$file"
fi
docker import --platform linux/amd64 --change 'CMD ["/bin/bash"]' --change "LABEL byteripper.source=$source" "$file" "$image" >/dev/null
echo "loaded $image from $file"
