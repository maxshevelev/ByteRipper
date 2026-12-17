#!/bin/bash
# Makes sure Docker has `byteripper-ubuntu:24.04`, what both images start from.
#
#   Scripts/linux/ubuntu-image.sh <work folder>
#
# Ubuntu is kept as a file, `download/ubuntu-24.04-amd64.tar.gz` in the work
# folder, and loaded from there: a changed list of packages builds the images
# anew, and that must not ask Docker Hub. It is asked once, when there is no
# file. For a newer Ubuntu, delete the file and the image.
set -euo pipefail

work="${1:?usage: $0 <work folder>}"
image=byteripper-ubuntu:24.04
file="$work/download/ubuntu-24.04-amd64.tar.gz"

if docker image inspect "$image" >/dev/null 2>&1; then exit 0; fi
if [ ! -f "$file" ]; then
    echo "no $file: taking ubuntu:24.04 from Docker Hub, once"
    mkdir -p "$work/download"
    docker pull --platform linux/amd64 ubuntu:24.04
    made="$(docker create --platform linux/amd64 ubuntu:24.04)"
    trap 'docker rm "$made" >/dev/null' EXIT
    docker export "$made" | gzip > "$file.part"
    mv "$file.part" "$file"
fi
docker import --platform linux/amd64 --change 'CMD ["/bin/bash"]' "$file" "$image" >/dev/null
echo "loaded $image from $file"
