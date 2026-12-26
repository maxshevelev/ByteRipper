#!/bin/bash
# Builds the analysis server's packages for Linux, in Docker, and tests them.
#
#   Scripts/linux/build.sh <work folder> [--filter <regex>] [<package> …]
#
# `--filter` runs only the tests whose `Class.test` names match, in each package
# named: what a change reaches, without the whole suite.
#
# The work folder may be on any disk. It holds `toolchain` — a Swift release
# for Ubuntu 24.04 from swift.org, unpacked — and gets `src`, a copy of the
# packages, and `build`. Nothing is written to the repository.
#
# The tests that need Ghidra are skipped unless the work folder holds
# `ghidra.env`, what they are told of as `NAME=value` lines, with the work folder
# as `/work`: `GHIDRA_HOME=/work/ghidra/<folder>`, made there by
# `make-patched-ghidra.sh`, and the modules they read (`GHIDRA_TYPE_MODULE`, …).
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
work="${1:?usage: $0 <work folder> [<package> …]}"
shift
filter=()
if [ "${1:-}" = "--filter" ]; then
    filter=(--filter "${2:?--filter needs a regex}")
    shift 2
fi
if [ ! -x "$work/toolchain/usr/bin/swift" ]; then
    echo "$work/toolchain holds no Swift: unpack swift-<version>-RELEASE-ubuntu24.04.tar.gz there," >&2
    echo "with its signature checked (https://www.swift.org/install/linux/tarball/)" >&2
    exit 1
fi
if [ $# -eq 0 ]; then
    # Leaves first, so that an error is met where it is.
    set -- Packages/PlatformKit Packages/LocalizedText Packages/HexText Packages/PartCodec Packages/BytePattern \
        Packages/FirmwareCompression Packages/HTTPService Packages/ServerDatabase Packages/AgentKit Packages/ECImage \
        Packages/AnalysisProfiles Packages/CodeAnalysis Packages/LenovoDMI Packages/ECRuntimeData \
        Packages/UEFIImage Packages/ToolModuleCore Packages/DescriptorTables Packages/ECRuntimeTables \
        Packages/UEFIContentSource Modules/UEFITool Packages/CASService Packages/GhidraHost \
        Packages/AgentDocuments Packages/ByteRipperServer
fi

# What is written by a script from its schema, asked here: the container has the
# packages alone, and no Python.
python3 -I "$repo/Scripts/owner-calls.py" --check

mkdir -p "$work/src" "$work/build"
for folder in Packages Modules Skills; do
    rsync -a --delete --exclude .build --exclude Package.resolved "$repo/$folder" "$work/src/"
done
# How a test knows the repository's root.
cp "$repo/project.yml" "$work/src/"
# Once for each Dockerfile, from the Ubuntu kept in the work folder.
"$repo/Scripts/linux/ubuntu-image.sh" "$work"
compiler="byteripper-linux-build:$(shasum -a 256 < "$repo/Scripts/linux/Dockerfile" | cut -c1-12)"
docker image inspect "$compiler" >/dev/null 2>&1 \
    || docker build --platform linux/amd64 -t "$compiler" "$repo/Scripts/linux"

told=()
[ ! -f "$work/ghidra.env" ] || told=(--env-file "$work/ghidra.env")
# The modules Ghidra analysed for a test, kept for the next run
# (`TestProjectCache`): in the container they would go with it. One no test has
# asked for in two weeks goes.
mkdir -p "$work/test-projects"
find "$work/test-projects" -maxdepth 1 -name '*.lock' -mtime +14 | while read -r lock; do
    rm -rf "${lock%.lock}" "$lock"
done
told+=(--env BYTERIPPER_TEST_PROJECTS=/work/test-projects)
failed=0
for package in "$@"; do
    echo "##### $package"
    # Nearly each of its tests waits for a Ghidra of its own: several classes at a time.
    if [ "$package" = Packages/GhidraHost ]; then
        python3 -I "$repo/Scripts/test-package.py" --linux "$work" --image "$compiler" ${filter[@]+"${filter[@]}"} "$package" || failed=1
        continue
    fi
    # `--init`: a test that looks for a process that has gone needs its parent
    # to reap it, as a system's first process does.
    docker run --rm --init ${told[@]+"${told[@]}"} --mount "type=bind,source=$work,target=/work" "$compiler" \
        stdbuf -oL swift test --package-path "$package" --scratch-path "/work/build/$(basename "$package")" \
        ${filter[@]+"${filter[@]}"} || failed=1
done

# The translations and the help's pages are the app's. Asked of the packages the
# server is built from, not of what an earlier build left.
if docker run --rm --mount "type=bind,source=$work,target=/work" "$compiler" \
    swift package --package-path Packages/ByteRipperServer --scratch-path /work/build/ByteRipperServer \
    show-dependencies --format flatlist | grep -ixE 'localization|helpbook'; then
    echo "the server links what is the app's alone" >&2
    failed=1
fi
exit $failed
