#!/bin/bash
#
# Runs every Swift package's tests, then the app suite in groups, one at a time.
#
# One `xcodebuild test` over 95 test classes is a single process holding a real
# window server session for twenty minutes, and the tests that wait on a window,
# an animation or a panel are the ones that give up when the Mac is busy. Groups
# keep each run short and tear the test host down in between, so a slow machine
# stays a slow machine rather than a failing one.
#
# Nothing here runs in parallel, deliberately — two `xcodebuild test`
# invocations at once fight over the same UI session, and the failures that
# produces ("expected non-nil value of type NSOpenPanel") look like real bugs.
#
#     Scripts/run-tests.sh                 # every package, then every group
#     Scripts/run-tests.sh -g 20           # bigger groups, fewer launches
#     Scripts/run-tests.sh -o Library      # only the classes whose name matches
#     Scripts/run-tests.sh --group 6       # only group 6, as a full run cuts it
#     Scripts/run-tests.sh --no-packages   # skip the packages, run the app only
#
# The packages are found by looking for a `Package.swift` beside this project or
# one level under it — `Packages/<name>` and `Modules/<name>`, which is where
# every one of them lives — so a new package is picked up without an edit here.
#
# Groups are cut from the class names as they are found, so a new test file
# needs no edit here. `--group` counts them the same way, so the number a run
# prints is the one to pass back — with the same `-g`, and without `-o`, which
# would cut different groups. It skips the packages, as `-o` does.
set -u

cd "$(dirname "$0")/.." || exit 1

size=12
only=""
only_group=""
packages=yes

while [ $# -gt 0 ]; do
    case "$1" in
        -g) size="$2"; shift 2 ;;
        -o) only="$2"; shift 2 ;;
        --group) only_group="$2"; shift 2 ;;
        --no-packages|--no-core) packages=no; shift ;;
        -h|--help) sed -n '3,28p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

# $DUMPCOMPARE_DD is the name this variable had before the rename; a shell
# that still exports it keeps working.
derived="${BYTERIPPER_DD:-${DUMPCOMPARE_DD:-$PWD/.build/xcode}}"
failed=0

# `ByteRipper.xcodeproj` is generated and gitignored, so a branch switch leaves
# behind the one the other branch made. A project that names a package this
# branch has not got stops every `xcodebuild` at "Could not resolve package
# dependencies", before a test runs, and a group then prints nothing at all.
# Generating takes a fraction of a second, so it is done on every run rather
# than guessed to be stale.
if ! command -v xcodegen >/dev/null; then
    echo "xcodegen is not installed: the project cannot be generated (brew install xcodegen)" >&2
    exit 1
fi
if ! xcodegen generate --quiet; then
    echo "xcodegen could not generate ByteRipper.xcodeproj from project.yml" >&2
    exit 1
fi

# The binary maps, their JSON manifests and the code's version marks must
# agree (`Design/MAP_DATA.md`). `--check` reads and rebuilds in memory; it
# never writes. A stale pair fails the run before a test starts, because every
# descriptor and configuration test would otherwise be testing the wrong
# tables.
if ! python3 -I Skills/me-eom-structures/scripts/map_bin.py build --check \
    --out Packages/UEFIImage/Sources/UEFIImage/Resources/StrapMaps/StrapMaps.bin \
    --manifest Packages/UEFIImage/MapSources/manifest.json \
    --swift-version-file Packages/UEFIImage/Sources/UEFIImage/StrapMapDataVersion.swift \
    Packages/UEFIImage/MapSources/strap/pch.json \
    Packages/UEFIImage/MapSources/strap/pch18.json \
    Packages/UEFIImage/MapSources/strap/spt.json \
    Packages/UEFIImage/MapSources/strap/cpu.json \
    Packages/UEFIImage/MapSources/strap/sptcpu.json \
    Packages/UEFIImage/MapSources/strap/pmc.json \
    Packages/UEFIImage/MapSources/strap/mip.json \
    Packages/UEFIImage/MapSources/strap/legacy-ibx.json \
    Packages/UEFIImage/MapSources/strap/legacy-cpt.json \
    Packages/UEFIImage/MapSources/strap/legacy-lpt.json; then
    echo "the strap map binary is stale: rebuild it (Skills/me-eom-structures/SKILL.md)" >&2
    exit 1
fi
if ! python3 -I Skills/me-eom-structures/scripts/map_bin.py build --check \
    --out Packages/UEFIImage/Sources/UEFIImage/Resources/RegisterMaps/RegisterMaps.bin \
    --manifest Packages/UEFIImage/MapSources/register/manifest.json \
    --swift-version-file Packages/UEFIImage/Sources/UEFIImage/DescriptorRegisterMapDataVersion.swift \
    --swift-enum-name DescriptorRegisterMapDataVersion \
    Packages/UEFIImage/MapSources/register/sunrisePoint.json \
    Packages/UEFIImage/MapSources/register/cannonPoint.json \
    Packages/UEFIImage/MapSources/register/tigerPoint.json \
    Packages/UEFIImage/MapSources/register/elkhartLake.json \
    Packages/UEFIImage/MapSources/register/jasperLake.json \
    Packages/UEFIImage/MapSources/register/csme18.json; then
    echo "the register map binary is stale: rebuild it (Skills/me-eom-structures/SKILL.md)" >&2
    exit 1
fi
if ! python3 -I Skills/me-eom-structures/scripts/map_bin.py build --check \
    --out Packages/MEFirmware/Sources/MEFirmware/Resources/LayoutMaps/LayoutMaps.bin \
    --manifest Packages/MEFirmware/MapSources/layout/manifest.json \
    --swift-version-file Packages/MEFirmware/Sources/MEFirmware/Configuration/LayoutMapDataVersion.swift \
    --swift-enum-name LayoutMapDataVersion \
    Packages/MEFirmware/MapSources/layout/mip.json \
    Packages/MEFirmware/MapSources/layout/cpu.json \
    Packages/MEFirmware/MapSources/layout/sphy.json; then
    echo "the CSME 18 layout binary is stale: rebuild it (Skills/me-eom-structures/SKILL.md)" >&2
    exit 1
fi
if ! python3 -I Skills/me-eom-structures/scripts/map_bin.py build --check \
    --out Packages/MEFirmware/Sources/MEFirmware/Resources/ConfigMaps/ConfigMaps.bin \
    --manifest Packages/MEFirmware/MapSources/manifest.json \
    --swift-version-file Packages/MEFirmware/Sources/MEFirmware/Configuration/MEConfigurationDataVersion.swift \
    --swift-enum-name MEConfigurationDataVersion \
    Packages/MEFirmware/MapSources/configuration/csme11.json \
    Packages/MEFirmware/MapSources/configuration/csme12.json \
    Packages/MEFirmware/MapSources/configuration/csme12Desktop.json \
    Packages/MEFirmware/MapSources/configuration/csme13.json \
    Packages/MEFirmware/MapSources/configuration/csme13Desktop.json \
    Packages/MEFirmware/MapSources/configuration/csme14.json \
    Packages/MEFirmware/MapSources/configuration/csme14Desktop.json \
    Packages/MEFirmware/MapSources/configuration/csme15.json \
    Packages/MEFirmware/MapSources/configuration/csme15Desktop.json \
    Packages/MEFirmware/MapSources/configuration/csme16.json \
    Packages/MEFirmware/MapSources/configuration/csme18.json \
    Packages/MEFirmware/MapSources/configuration/csme19.json \
    Packages/MEFirmware/MapSources/configuration/csme20.json \
    Packages/MEFirmware/MapSources/configuration/csme21.json; then
    echo "the configuration map binary is stale: rebuild it (Skills/me-eom-structures/SKILL.md)" >&2
    exit 1
fi
if ! python3 -I Skills/me-eom-structures/scripts/map_bin.py build --check \
    --out Packages/MEFirmware/Sources/MEFirmware/Resources/UEPMaps/UEPMaps.bin \
    --manifest Packages/MEFirmware/MapSources/uep/manifest.json \
    --swift-version-file Packages/MEFirmware/Sources/MEFirmware/Configuration/UEPMapDataVersion.swift \
    --swift-enum-name UEPMapDataVersion \
    Packages/MEFirmware/MapSources/uep/csme12.json \
    Packages/MEFirmware/MapSources/uep/csme13.json \
    Packages/MEFirmware/MapSources/uep/csme14.json \
    Packages/MEFirmware/MapSources/uep/csme15.json \
    Packages/MEFirmware/MapSources/uep/csme16.json \
    Packages/MEFirmware/MapSources/uep/csme18.json; then
    echo "the UEP map binary is stale: rebuild it (Skills/me-eom-structures/SKILL.md)" >&2
    exit 1
fi
if ! python3 -I Skills/me-eom-structures/scripts/map_bin.py build --check \
    --out Packages/MEFirmware/Sources/MEFirmware/Resources/GPIOMaps/GPIOMaps.bin \
    --manifest Packages/MEFirmware/MapSources/gpio/manifest.json \
    --swift-version-file Packages/MEFirmware/Sources/MEFirmware/Configuration/GPIOPinMapDataVersion.swift \
    --swift-enum-name GPIOPinMapDataVersion \
    Packages/MEFirmware/MapSources/gpio/csme11.json \
    Packages/MEFirmware/MapSources/gpio/csme12.json \
    Packages/MEFirmware/MapSources/gpio/csme13.json \
    Packages/MEFirmware/MapSources/gpio/csme14.json \
    Packages/MEFirmware/MapSources/gpio/csme15.json; then
    echo "the GPIO map binary is stale: rebuild it (Skills/me-eom-structures/SKILL.md)" >&2
    exit 1
fi
if ! python3 -I Skills/me-eom-structures/scripts/map_bin.py build --check \
    --out Packages/MEFirmware/Sources/MEFirmware/Resources/FileTables/FileTables.bin \
    --manifest Packages/MEFirmware/MapSources/filetable/manifest.json \
    --swift-version-file Packages/MEFirmware/Sources/MEFirmware/Data/MFITFileTableDataVersion.swift \
    --swift-enum-name MFITFileTableDataVersion \
    Packages/MEFirmware/MapSources/filetable/mfit-18.0.10.2285.json \
    Packages/MEFirmware/MapSources/filetable/mfit-18.1.18.2749.json \
    Packages/MEFirmware/MapSources/filetable/mfit-19.0.0.1854.json \
    Packages/MEFirmware/MapSources/filetable/mfit-20.0.0.1482.json \
    Packages/MEFirmware/MapSources/filetable/mfit-21.0.2.1482.json; then
    echo "the EFS file table binary is stale: rebuild it (Skills/me-eom-structures/SKILL.md)" >&2
    exit 1
fi

# Every package's and every group's whole output is kept here, one file each,
# and replaced on the next run. A failure names its file.
logs="$PWD/.build/test-logs"

# What the tests write to the temporary folder goes with the run. The projects
# Ghidra analysed for the tests are kept for the next one, so they stay outside;
# `test-package.py` deletes those no test asks for any more.
export BYTERIPPER_TEST_PROJECTS="${BYTERIPPER_TEST_PROJECTS:-${TMPDIR:-/tmp/}ByteRipperGhidraTestProjects}"
. Scripts/own-temp.sh && own_temp
# xcodebuild hands the test host only what carries this prefix.
export TEST_RUNNER_TMPDIR="$TMPDIR" TEST_RUNNER_DIRHELPER_USER_DIR_SUFFIX="$DIRHELPER_USER_DIR_SUFFIX"
rm -rf "$logs" && mkdir -p "$logs" || exit 1

# What a failure looks like in the output. `error:` must open the line or
# follow a blank: that takes the compiler's `file:12:5: error:`, xcodebuild's
# `xcodebuild: error:`, SwiftPM's `error:`, XCTest's `file:42: error: -[…]` and
# Swift's `Fatal error:`, and leaves the `…ofType:error:]` frames Xcode prints
# when it trips over a leftover `.swiftpm`, which are noise.
error_pattern='(^|[[:space:]])error:([[:space:]]|$)|Restarting after unexpected exit|Program crashed|[*][*] [A-Z ]*FAILED [*][*]'

report() {   # $1: the file the whole output goes to; $2: "summary" keeps one count line
    # Every error line is shown, never cut to a tail: a failure that cannot be
    # read off the run is a failure nobody can act on. An error line ending in
    # a colon is followed by its indented reasons ("Could not resolve package
    # dependencies:" names the manifest on the next line), and those are shown
    # too. xcodebuild prints each error twice; a repeated line is shown once.
    #
    # A test host that dies mid-run is not a line in this output: XCTest prints
    # "Restarting after unexpected exit", launches a second host, and reports
    # totals that add the two together — so a class whose host crashed can
    # still print "Executed 15 tests, with 0 failures". That is worth a line of
    # its own, at the end, next to the counts it silently qualified.
    #
    # SwiftPM colours its diagnostics even into a pipe, which puts an escape
    # sequence rather than a blank before `error:`; the colours go first. The
    # source excerpt under a diagnostic (`   |   `- error: …`) repeats the line
    # above it and is left out.
    tee "$1" | awk -v mode="${2:-all}" -v pattern="$error_pattern" '
        function show(line) { if (!(line in seen)) { seen[line] = 1; print line } }
        { gsub(/\033\[[0-9;]*m/, "") }
        /^[[:space:]]*[0-9]*[[:space:]]*\|/ { next }
        reasons && /^[[:space:]]+[^[:space:]]/ { show($0); next }
        { reasons = 0 }
        $0 ~ pattern {
            show($0)
            if ($0 ~ /Restarting after unexpected exit|Program crashed/) died = 1
            if ($0 ~ /:[[:space:]]*$/) reasons = 1
            next
        }
        /Executed [0-9]+ tests/ { if (mode == "summary") last = $0; else show($0); next }
        /TEST SUCCEEDED/ { show($0) }
        END {
            if (last != "") print last
            if (died) print "  ⚠️  the test host died and XCTest restarted it — these counts span more than one launch"
        }
    '
}

explain() {   # $1: the failed run's log
    # A failure the pattern does not know — a tool that stops with a message
    # of its own words, a group stopped mid-build — would otherwise print
    # nothing at all. Then the end of the output is the best account there is.
    if ! sed $'s/\033\\[[0-9;]*m//g' "$1" | grep -qE "$error_pattern"; then
        echo "  ✗ no error line in the output; it ended with:"
        sed $'s/\033\\[[0-9;]*m//g' "$1" \
            | grep -vE 'IDEFileReferenceDebug|IDEContainer|^Method:|^[[:space:]]+[0-9]+[[:space:]]+[-+_]' \
            | grep -v '^[[:space:]]*$' | tail -15 | sed 's/^/    /'
    fi
    echo "  ✗ full output: ${1#"$PWD"/}"
}

# Neither the app suite nor the package tests are sandboxed, so `cfprefsd`
# persists every `UserDefaults` suite they open into the developer's own
# `~/Library/Preferences/` (the app suite's host runs under its own bundle id,
# which keeps the *app's* domain apart, not the suites a test names). No environment
# override steers that (measured: `NSHomeDirectory()` and `cfprefsd` both ignore
# `$HOME`), and a cleanup inside the test is undone the moment the test process
# exits — `cfprefsd` re-flushes a domain on client death, after every `tearDown`
# has run (measured with the full `CFPreferences` removal API: the file is gone
# in-process and back by the time the process dies). The only deletion that
# sticks is this one, from here, once the process is gone. Only the exact suites
# the package tests are known to create are removed — never a broad glob.
sweep_package_test_prefs() {
    local dir="$HOME/Library/Preferences"
    [ -d "$dir" ] || return 0
    # `TextDecodingTests-<uuid>.plist`: one per `TextDecoderTests` case, a fresh
    # UUID suite each. `ToolRowMarksTests.plist`: its fixed suite. Nothing else a
    # package test writes lands here.
    rm -f "$dir"/TextDecodingTests-*.plist "$dir"/ToolRowMarksTests.plist 2>/dev/null
    return 0
}

# The same sweep for the app suite, after each group. Until the app left the
# sandbox (issue #30) these suites landed in the test host's container, out of
# the developer's sight; now they land beside the developer's own preferences.
# Named exactly: `<Class>.isolated` per class (`isolatedDefaults(for:)` in
# `ByteRipperTests/TestSupport.swift`), the run's own `AppDefaults` suite, and
# the three fixed suites a test opens by hand. The host's own domain
# (`dev.maxik.ByteRipper.TestsHost`) is left: it is one file, holding AppKit's
# autosaves for a host nobody else wears, as it did inside the container.
sweep_app_test_prefs() {
    local dir="$HOME/Library/Preferences"
    [ -d "$dir" ] || return 0
    local class
    for class in $1; do
        rm -f "$dir/$class.isolated.plist" 2>/dev/null
    done
    rm -f "$dir/dev.maxik.DumpCompare.tests.plist" \
          "$dir/FileTypesSettingsTests.plist" \
          "$dir/DefaultHandlerSettingsTests.plist" \
          "$dir/FindFlowTests.caseToggle.plist" 2>/dev/null
    return 0
}

case "$only_group" in
    ''|*[!0-9]*) [ -n "$only_group" ] && { echo "--group takes a number: $only_group" >&2; exit 2; } ;;
esac

if [ "$packages" = yes ] && [ -z "$only" ] && [ -z "$only_group" ]; then
    for package in $(ls -d ./*/Package.swift ./*/*/Package.swift 2>/dev/null \
                     | sed 's|/Package.swift$||' | sort); do
        echo "── ${package#./}"
        log="$logs/package-${package##*/}.log"
        if [ "${package##*/}" = GhidraHost ]; then
            # Its tests each wait on a Ghidra of their own: several at a time.
            python3 -I Scripts/test-package.py "$package" 2>&1 | tee "$log"
            [ "${PIPESTATUS[0]:-0}" -ne 0 ] && failed=1
            sweep_package_test_prefs
            continue
        fi
        # One with no tests is built: `swift test` fails where it finds none.
        verb=test; [ -d "$package/Tests" ] || verb=build
        ( cd "$package" && swift "$verb" 2>&1 ) | report "$log" summary
        if [ "${PIPESTATUS[0]:-0}" -ne 0 ]; then
            failed=1
            explain "$log"
        fi
        sweep_package_test_prefs
    done
fi

classes=$(grep -h "^final class .*: XCTestCase" ByteRipperTests/*.swift \
    | sed 's/final class \([A-Za-z0-9_]*\).*/\1/' | sort)
if [ -n "$only" ]; then
    classes=$(echo "$classes" | grep -E -- "$only")
fi
[ -z "$classes" ] && { echo "no test classes matched"; exit 1; }

total=$(echo "$classes" | wc -l | tr -d ' ')
group=1
ran=0
index=0
args=""
group_classes=""
first=""
last=""

# On macOS 15 a test host can hang in the kernel's exit instead of dying: `ps`
# shows it as `(ByteRipper)` in state `?E` under launchd, `kill -9` does not
# reach it, and only a reboot clears it. xcodebuild waits for it forever, so a
# run that meets one never ends. This lists the hosts in that state, so a group
# can tell a new one from those left by earlier runs.
wedged_hosts() {
    ps -Ao pid=,ppid=,stat=,command= \
        | awk '$2 == 1 && $3 ~ /E/ && $4 == "(ByteRipper)" { print $1 }' | sort
}

# How long a host may sit in its exit before the group is given up on. A host
# that is dying passes through that state in well under a second.
wedge_grace=30

run_group() {
    [ -z "$args" ] && return
    if [ -n "$only_group" ] && [ "$group" -ne "$only_group" ]; then
        group=$((group + 1)) args="" first="" group_classes=""
        return
    fi
    ran=$((ran + 1))
    echo "── group $group: $first … $last"
    local before pidfile statusfile runner xcpid wedged since=0 log="$logs/group-$group.log"
    before=$(wedged_hosts)
    pidfile=$(mktemp) statusfile=$(mktemp)
    # The test host under its own bundle identifier: its preferences domain is
    # its own, so a run leaves nothing in the user's real settings — including
    # the autosaves AppKit writes on the host's behalf (a window frame, a
    # panel's size), which take no app-level seam.
    # The scheme cannot carry this (XcodeGen drops test-action build settings),
    # so the runner is the one place that must say it; a hand-run xcodebuild
    # that forgets is refused by the AppDefaults guard rather than left to
    # write the user's settings.
    # xcodebuild runs in the background so the group can be watched: a host
    # that hangs in its exit is not waited on, the group is stopped and said
    # to have failed, and the run goes on to the next one.
    (
        # shellcheck disable=SC2086
        xcodebuild -project ByteRipper.xcodeproj -scheme ByteRipper \
            -derivedDataPath "$derived" -parallel-testing-enabled NO \
            BYTERIPPER_APP_BUNDLE_ID=dev.maxik.ByteRipper.TestsHost \
            $args test 2>&1 &
        echo $! > "$pidfile"
        wait $!
        echo $? > "$statusfile"
    ) 2>/dev/null | report "$log" &   # 2>: the shell's own "Terminated" when a group is stopped
    runner=$!
    while kill -0 "$runner" 2>/dev/null; do
        sleep 2
        wedged=$(comm -13 <(echo "$before") <(wedged_hosts) | tr '\n' ' ')
        if [ -z "${wedged// /}" ]; then since=0; continue; fi
        since=$((since + 2))
        [ "$since" -lt "$wedge_grace" ] && continue
        xcpid=$(cat "$pidfile" 2>/dev/null)
        [ -n "$xcpid" ] && kill "$xcpid" 2>/dev/null
        wait "$runner" 2>/dev/null
        echo "  ⚠️  the test host hung in its exit (pid ${wedged% }) — group stopped; only a reboot clears it"
        echo 1 > "$statusfile"
        break
    done
    wait "$runner" 2>/dev/null
    status=$(cat "$statusfile" 2>/dev/null)
    rm -f "$pidfile" "$statusfile"
    sweep_app_test_prefs "$group_classes"
    if [ "${status:-1}" -ne 0 ]; then
        failed=1
        explain "$log"
    fi
    group=$((group + 1))
    args=""
    first=""
    group_classes=""
}

for class in $classes; do
    args="$args -only-testing:ByteRipperTests/$class"
    group_classes="$group_classes $class"
    [ -z "$first" ] && first="$class"
    last="$class"
    index=$((index + 1))
    if [ $((index % size)) -eq 0 ]; then
        run_group
    fi
done
run_group

if [ -n "$only_group" ]; then
    [ "$ran" -eq 0 ] && { echo "no group $only_group: $total classes make $((group - 1)) group(s) of $size"; exit 1; }
    echo "── group $only_group of $((group - 1))"
else
    echo "── $total classes in $((group - 1)) group(s)"
fi
[ "$failed" -ne 0 ] && { echo "── something failed"; exit 1; }
echo "── all green"
