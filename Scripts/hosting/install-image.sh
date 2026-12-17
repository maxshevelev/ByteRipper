#!/bin/bash
# Puts an image built here by `build-image.sh` on the host that runs the
# server, and starts it there in place of the one running.
#
#   Scripts/hosting/install-image.sh [--host <user@host>] [--folder <folder>]
#                                    [--check] <version>
#
# The host has Docker and, in <folder> of the user's home (`byteripper`),
# `compose.yaml`, `.env` with BYTERIPPER_VERSION, and the data folder `.env`
# names. Name the host once for this clone:
#   git config byteripper.host user@host
#
# In this order, and it ends at the first thing that is not right:
#   1. the image is carried over, unless it is there already;
#   2. two minutes without a call are waited for, at most half an hour;
#   3. the server is stopped, with its Ghidra owners, and every owner that ran
#      must say in its log that its work is saved;
#   4. the data is copied to `data-before-<version>`, and the copy an earlier
#      install left is deleted once this one is whole;
#   5. the new version starts, and must answer.
# A failure before 5 starts the old version again. After 5 it says how to go
# back: never by itself, for what was written since would be lost.
#
# --check does 1 and then only looks: what runs, whether it is in use, which
# projects are open. Nothing is stopped.
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
host="$(git -C "$repo" config byteripper.host || true)"
folder=byteripper
check=no
version=""
while [ $# -gt 0 ]; do
    case "$1" in
        --host) host="${2:?--host takes user@host}"; shift 2 ;;
        --folder) folder="${2:?--folder takes a folder}"; shift 2 ;;
        --check) check=yes; shift ;;
        -*) echo "usage: $0 [--host <user@host>] [--folder <folder>] [--check] <version>" >&2; exit 2 ;;
        *) version="$1"; shift ;;
    esac
done
[ -n "$host" ] && [ -n "$version" ] || { echo "name the host and the version; see the head of this script" >&2; exit 2; }
for word in "$folder" "$version"; do
    case "$word" in *[!A-Za-z0-9._-]*) echo "$word: letters, digits, dots and dashes only" >&2; exit 2 ;; esac
done
image="byteripper-server:$version"
docker image inspect "$image" >/dev/null 2>&1 || { echo "no $image here: build it with build-image.sh" >&2; exit 1; }

# ---------- The image ----------
if ssh -o BatchMode=yes "$host" "docker image inspect $image" >/dev/null 2>&1; then
    echo "$image is on $host"
else
    echo "carrying $image to $host"
    docker save "$image" | gzip -1 | ssh -o BatchMode=yes "$host" 'gunzip | docker load'
fi

# ---------- The rest is done there ----------
ssh -o BatchMode=yes "$host" bash -s -- "$folder" "$version" "$check" <<'THERE'
set -euo pipefail
folder="$1"; version="$2"; check="$3"; image="byteripper-server:$version"
cd "$HOME/$folder"
say() { echo "$(date +%T) $*"; }
data="$(sed -n 's/^BYTERIPPER_DATA=//p' .env)"
old="$(sed -n 's/^BYTERIPPER_VERSION=//p' .env)"
[ -n "$data" ] && [ -n "$old" ] || { echo ".env names no BYTERIPPER_DATA or no BYTERIPPER_VERSION" >&2; exit 1; }
data="$(cd "$data" && pwd)"
container="$(docker compose ps -a -q byteripper)"
[ -n "$container" ] || { echo "no server here" >&2; exit 1; }

# The data is the container's user's: read and copied by a container.
in_data() { docker run --rm -v "$(dirname "$data"):/there" --entrypoint bash "$image" -c "$@"; }
# The projects whose Ghidra owner runs now.
owners() { docker top "$container" -eo pid,args 2>/dev/null | grep -oE '/data/projects/[0-9a-f]{64}' | sort -u | sed 's|.*/||' || true; }
# Those of them whose log does not end with the work saved, or none to save.
unsaved() {
    in_data 'cd "/there/$0/projects" && for p in "$@"; do
        tail -n 3 "$p/owner.log" | grep -qE "OWNER SAVED|OWNER CLOSES with nothing left to save" || { echo "$p:"; tail -n 3 "$p/owner.log" | cut -c1-200; }
    done' "$(basename "$data")" "$@"
}
quiet() { ! docker logs --since 2m "$container" 2>&1 | grep -E '^(POST|PUT|DELETE) ' | grep -qv ' /admin/'; }
answers() {
    for _ in $(seq 1 150); do
        [ "$(docker inspect "$(docker compose ps -a -q byteripper)" --format '{{.State.Health.Status}}')" = healthy ] && return 0
        sleep 2
    done
    return 1
}

if [ "$check" = yes ]; then
    say "running: $(docker inspect "$container" --format '{{.Config.Image}} {{.State.Health.Status}}')"
    if quiet; then say "no call in the last two minutes"; else say "in use in the last two minutes"; fi
    say "projects open now:"; owners
    df -h "$data" | tail -1
    exit 0
fi

for _ in $(seq 1 180); do quiet && break; sleep 10; done
quiet || { say "no quiet moment in half an hour: nothing was stopped"; exit 3; }
mapfile -t open < <(owners)
say "projects open: ${#open[@]}"
say "stopping $old"
docker compose stop -t 300 byteripper
back() { say "$1: $old starts again"; docker compose up -d; exit 4; }
trap 'back "the install was cut off"' ERR
[ "$(docker inspect "$container" --format '{{.State.Running}}')" = false ] || back "it did not stop"
if [ "${#open[@]}" -gt 0 ]; then
    left="$(unsaved "${open[@]}")"
    [ -z "$left" ] || { echo "$left"; back "a project's work is not saved"; }
fi

name="data-before-$version"
say "copying the data to $name"
in_data 'set -e; cd /there; [ ! -e "$1" ] || { echo "$1 is there already" >&2; exit 1; }
    cp -a --reflink=auto "$0" "$1.part"
    [ "$(find "$0" | wc -l)" = "$(find "$1.part" | wc -l)" ]; mv "$1.part" "$1"
    for copy in data-before-*; do [ "$copy" = "$1" ] || { rm -rf "/there/$copy"; echo "deleted the earlier $copy"; }; done' \
    "$(basename "$data")" "$name" || back "no copy of the data"

trap - ERR
sed -i "s/^BYTERIPPER_VERSION=.*/BYTERIPPER_VERSION=$version/" .env
say "starting $version"
docker compose up -d
wayback() {
    say "$1"
    echo "to go back, losing what was written since: stop it, put $(dirname "$data")/$name in the place of $data, set BYTERIPPER_VERSION=$old in .env, docker compose up -d"
    exit 5
}
answers || { docker logs --tail 30 "$(docker compose ps -a -q byteripper)" 2>&1 | cut -c1-200; wayback "it does not answer"; }
say "installed: $(docker inspect "$(docker compose ps -a -q byteripper)" --format '{{.Config.Image}} {{.State.Health.Status}}')"
# The images before the last two are 2 GB each.
for tag in $(docker image ls byteripper-server --format '{{.Tag}}'); do
    case "$tag" in "$version"|"$old"|"<none>") ;; *) docker image rm "byteripper-server:$tag" >/dev/null && echo "deleted the old $tag" ;; esac
done
THERE
