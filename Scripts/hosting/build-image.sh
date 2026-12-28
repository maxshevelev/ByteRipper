#!/bin/bash
# Builds the hosting image, byteripper-server:<version> and :latest, for
# linux/amd64.
#
#   Scripts/hosting/build-image.sh [--work <folder>] [--save <file.tar.gz>] [--fresh-packages]
#
# The work folder may be on any disk and is the one `Scripts/linux/build.sh`
# uses: it holds `toolchain`, a Swift release for Ubuntu 24.04, and gets what is
# compiled and downloaded. Kept, the next build compiles only what changed. Name
# it once for this clone instead of on every call:
#   git config byteripper.linuxWork "/Volumes/Some Disk/ByteRipper Linux Build"
#
# The toolchain is unpacked there by hand, from swift.org's archive, once its
# signature is checked with the keys of https://www.swift.org/keys/all-keys.asc.
# In use: swift-6.2.4-RELEASE-ubuntu24.04.tar.gz, SHA-256
# 15608c4fa0364ef906014343d81639cf58169e8a40de2b2d3503c3f35a8bb66d, signed by
# 52BB 7E3D E28A 71BE 22EC 05FF EF80 A866 B47A 981F (Swift 6.x Release Signing Key);
# on 2026-12-28 the unpacked folder was that archive's, file by file.
#
# The server and Ghidra's patches are compiled in a container of its own that
# takes at most 8 GB of memory (BUILD_MEMORY=<size> for another ceiling), never
# in `docker build`: that one takes what the machine has, and starves a server
# running beside it. The images over the packages only copy files:
# `byteripper-system:<key>` — Ubuntu, a JDK and what else is installed — once for
# each list of packages; `byteripper-base:<key>` — the patched Ghidra over it —
# once for each set of patches; and the server over that.
#
# --fresh-packages installs the packages again, with the distribution's updates
# of the day: nothing else does while their list stays the same.
#
# --save writes the image to a file, to carry to the host without a registry:
#   ssh host 'docker load' < file.tar.gz
set -euo pipefail

ghidra_url=https://github.com/NationalSecurityAgency/ghidra/releases/download/Ghidra_12.2_build/ghidra_12.2_PUBLIC_20261016.zip
ghidra_sha=2c2cd776db3c1f6a097ba418922378ac3649cadd5e844a6f5f088ae628a7be67
ghidra_folder=ghidra_12.2_PUBLIC

repo="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(git -C "$repo" config byteripper.linuxWork || true)"
save=""
fresh=""
while [ $# -gt 0 ]; do
    case "$1" in
        --work) work="${2:?--work takes a folder}"; shift 2 ;;
        --save) save="${2:?--save takes a file}"; shift 2 ;;
        --fresh-packages) fresh=yes; shift ;;
        *) echo "usage: $0 [--work <folder>] [--save <file.tar.gz>] [--fresh-packages]" >&2; exit 2 ;;
    esac
done
if [ ! -x "$work/toolchain/usr/bin/swift" ]; then
    echo "${work:-no work folder named}: no toolchain with Swift there; see the head of this script" >&2
    exit 1
fi
version="$(git -C "$repo" describe --tags --always --dirty 2>/dev/null || echo dev)"
memory="${BUILD_MEMORY:-8g}"

contained() { # a command in the build container, with the work folder as /work
    docker run --rm --init --platform linux/amd64 --memory "$memory" --memory-swap "$memory" \
        --mount "type=bind,source=$work,target=/work" "$compiler" "$@"
}

mkdir -p "$work/src/Scripts" "$work/build" "$work/download" "$work/ghidra"
for folder in Packages Modules Skills; do
    rsync -a --delete --exclude .build --exclude Package.resolved "$repo/$folder" "$work/src/"
done
cp -p "$repo/project.yml" "$work/src/"
# What is taken from GitHub, by the commit and not by the name of a version,
# which can be moved: `resolved/` holds the commits, the build refuses others.
# After a changed version in a manifest: `swift package resolve` on Linux, and
# its Package.resolved read and copied there.
for package in ByteRipperServer CodeAnalysis; do
    cp "$repo/Scripts/hosting/resolved/$package.json" "$work/src/Packages/$package/Package.resolved"
done
cp -p "$repo/Scripts/make-patched-ghidra.sh" "$work/src/Scripts/"
# Once for each Dockerfile, from the Ubuntu kept in the work folder.
"$repo/Scripts/linux/ubuntu-image.sh" "$work"
compiler="byteripper-linux-build:$(shasum -a 256 < "$repo/Scripts/linux/Dockerfile" | cut -c1-12)"
docker image inspect "$compiler" >/dev/null 2>&1 \
    || docker build --platform linux/amd64 -t "$compiler" "$repo/Scripts/linux"

# ---------- The packages, once for each list of them ----------
system="byteripper-system:$(shasum -a 256 < "$repo/Scripts/hosting/Dockerfile.system" | cut -c1-12)"
replaced="$(docker image inspect --format '{{.Id}}' "$system" 2>/dev/null || true)"
if [ -n "$fresh" ] || [ -z "$replaced" ]; then
    docker build --platform linux/amd64 --no-cache -f "$repo/Scripts/hosting/Dockerfile.system" \
        -t "$system" "$repo/Scripts/hosting"
fi
installed="$(docker image inspect --format '{{.Id}}' "$system")"
age="$(docker image inspect --format '{{.Created}}' "$system" | python3 -I -c 'import datetime, sys
made = datetime.datetime.strptime(sys.stdin.read()[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=datetime.timezone.utc)
print((datetime.datetime.now(datetime.timezone.utc) - made).days)')"
if [ "$age" -gt 30 ]; then
    echo "WARNING: the packages were installed $age days ago; --fresh-packages takes the updates since" >&2
fi

# ---------- The base, once for each set of patches ----------
key="$( { cat "$repo/Scripts/make-patched-ghidra.sh" "$repo"/Skills/ghidra-uefi/language-patch/*.patch; echo "$ghidra_sha"; } \
    | shasum -a 256 | cut -c1-12)"
ghidra="$work/ghidra/hosting-$key"
base="byteripper-base:$( { echo "$key $installed"; cat "$repo/Scripts/hosting/Dockerfile.base"; } | shasum -a 256 | cut -c1-12)"
if ! docker image inspect "$base" >/dev/null 2>&1; then
    if [ ! -d "$ghidra" ]; then
        zip="$work/download/$(basename "$ghidra_url")"
        [ -f "$zip" ] || { curl -fL --retry 3 -o "$zip.part" "$ghidra_url" && mv "$zip.part" "$zip"; }
        echo "$ghidra_sha  $zip" | shasum -a 256 -c -
        # Made under another name, so a build cut off leaves no half install.
        half="making-$key-$$"
        contained bash -c "set -e; mkdir /tmp/stock; unzip -q '/work/download/$(basename "$zip")' -d /tmp/stock
            /work/src/Scripts/make-patched-ghidra.sh /tmp/stock/$ghidra_folder /tmp/patched
            rm -rf /tmp/patched/docs; cp -a /tmp/patched '/work/ghidra/$half'"
        mv "$work/ghidra/$half" "$ghidra"
    fi
    docker build --platform linux/amd64 -f "$repo/Scripts/hosting/Dockerfile.base" \
        --build-arg SYSTEM_IMAGE="$system" --build-context ghidra="$ghidra" -t "$base" "$repo/Scripts/hosting"
fi

# ---------- The server ----------
# The Swift runtime and Foundation linked in, so the image needs no toolchain.
contained swift build -c release --static-swift-stdlib --only-use-versions-from-resolved-file --package-path Packages/ByteRipperServer \
    --scratch-path /work/build/hosting --product byteripper-server
# The store's own command line beside it, for what is done to the store with
# the server's data in place: a count filled into old manifests
# (`recount-stats`), a check (`verify`). Run it as the server's user,
# `docker exec -u byteripper` or `docker run --user 10001:10001`: a file root
# writes is 0600 root's, which the server cannot read. On 2026-12-22 a recount
# run as root left every manifest unreadable, and the server served no analyses
# for eight minutes.
contained swift build -c release --static-swift-stdlib --only-use-versions-from-resolved-file --package-path Packages/CodeAnalysis \
    --scratch-path /work/build/hosting-cas --product byteripper-cas
out="$work/build/hosting-out"
mkdir -p "$out"
rsync -aL --delete --include '/byteripper-server' --include '/*.resources' --include '/*.resources/**' --exclude '*' \
    "$work/build/hosting/release/" "$out/"
cp "$work/build/hosting-cas/release/byteripper-cas" "$out/byteripper-cas"
chmod 755 "$out/byteripper-server" "$out/byteripper-cas"
docker build --platform linux/amd64 -f "$repo/Scripts/hosting/Dockerfile" \
    --build-arg BASE_IMAGE="$base" --build-arg VERSION="$version" --build-context server="$out" \
    -t "byteripper-server:$version" -t byteripper-server:latest "$repo"
echo "built byteripper-server:$version on $base"

# ---------- What the earlier builds left ----------
# An image is 2 GB of the person's disk. Kept: this one, whatever a container
# runs or ran on, and the newest one beside them, to go back to.
used="$(docker ps -a --format '{{.Image}}')"
spare=1
for tag in $(docker image ls byteripper-server --format '{{.Tag}}'); do
    [ "$tag" = "$version" ] || [ "$tag" = latest ] || [ "$tag" = "<none>" ] && continue
    echo "$used" | grep -qxF "byteripper-server:$tag" && continue
    if [ "$spare" -gt 0 ]; then spare=$((spare - 1)); continue; fi
    docker image rm "byteripper-server:$tag" >/dev/null && echo "deleted the old byteripper-server:$tag"
done
for old in $(docker image ls --format '{{.Repository}}:{{.Tag}}' | grep -E '^byteripper-(system|base|linux-build):'); do
    case "$old" in "$system"|"$base"|"$compiler"|byteripper-linux-build:latest) continue ;; esac
    docker image rm "$old" >/dev/null 2>&1 && echo "deleted the old $old" || true
done
# The packages --fresh-packages replaced: they have no name any more.
if [ -n "$replaced" ] && [ "$replaced" != "$installed" ]; then
    docker image rm "$replaced" >/dev/null 2>&1 && echo "deleted the packages replaced" || true
fi
# Docker's build cache: a copy of the server for every version built, 17 GB
# after a month. What a next build needs is kept as images above — the packages,
# the base, the compiler, this server — so the cache goes whole.
docker builder prune --all --force >/dev/null && echo "deleted the build cache"
# A base cut off half way.
for half in "$work/ghidra"/making-*; do
    if [ -d "$half" ]; then rm -rf "$half"; fi
done

if [ -n "$save" ]; then
    docker save "byteripper-server:$version" | gzip > "$save"
    echo "saved to $save"
fi
