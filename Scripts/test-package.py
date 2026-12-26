#!/usr/bin/env python3
"""Runs one package's tests, several classes at a time.

    python3 Scripts/test-package.py Packages/GhidraHost [-j 4] [-o REGEX | --filter REGEX]
    python3 Scripts/test-package.py --linux <work folder> Packages/GhidraHost …

For a package whose tests spend their time waiting on processes of their own:
GhidraHost's each start a Ghidra. `swift test --parallel` gives every test a
process, which ends before its owner is stopped, and then waits five minutes for
that owner. Here a class is a process, or a dozen tests of a long one, and what
it leaves running is stopped when it ends. The longest of the last run go first.
Logs: <package>/.build/test-classes/. Exit 1 when one failed.

With `--linux` the classes run in Docker, on the sources `Scripts/linux/build.sh`
put in its work folder; it calls this script. All in one container: a file lock
does not hold between two, and the classes share the projects Ghidra analysed.
Logs: <work folder>/build/<package>/test-classes/.
"""
import argparse
import atexit
import collections
import concurrent.futures
import functools
import hashlib
import itertools
import json
import os
import pathlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid

NUMBERS = itertools.count(1)
MARK = "BYTERIPPER_TEST_RUN"
DONE = re.compile(r"Test Case '(?:-\[)?([\w.]+)[ .](\w+)\]?' (passed|failed|skipped) \(([\d.]+) seconds\)")
SKIPPED = re.compile(r"Test skipped[ :-]+(.+)")
# The most tests of one class that one process runs, and the seconds of the
# last run from which a class is cut further: its parts then run side by side.
PIECE = 12
LONG = 90
# One class in the container: a temporary folder of its own, and what it leaves
# running stopped by its mark, as `run` does on the Mac.
IN_CONTAINER = """
export TMPDIR=/tmp/brt-$1; mkdir -m 700 "$TMPDIR"
# A crash is told whole: every thread, no frame left out.
export SWIFT_BACKTRACE=enable=yes,color=no,threads=all,limit=none,images=all
# The mark is the test's alone: with it, what looks for the marked finds itself.
BYTERIPPER_TEST_RUN=$1 "$2" "$3"; code=$?
left() { grep -lzx "BYTERIPPER_TEST_RUN=$1" /proc/[0-9]*/environ 2>/dev/null | cut -d/ -f3 | grep -vx "$$"; }
for signal in TERM KILL; do
    left "$1" | xargs -r kill -"$signal" 2>/dev/null
    for _ in $(seq 50); do [ -n "$(left "$1")" ] || break; sleep 0.2; done
done
rm -rf "$TMPDIR"; exit $code
"""
GHIDRA_SETTINGS = """
of="${GHIDRA_HOME:-/none}/Ghidra/application.properties"; [ -f "$of" ] || exit 0
is() { sed -n "s/^application\\.$1=//p" "$of"; }
mkdir -p "$HOME/.config/ghidra/ghidra_$(is version)_$(is 'release\\.name')" "/var/tmp/$(id -un)-ghidra" "/tmp/$(id -un)-ghidra"
"""
# EDK2's headers and the type archives made of them (`UEFITypes`), kept between
# runs: a container starts without them, and each class that ran first then
# downloaded and built its own, minutes apiece. $1 names what they are made by.
# Unpacked beside the folder and moved in whole: half an archive in its place
# would be taken for a good one. One that does not unpack is not kept.
TYPES = "$HOME/.local/share/ByteRipper/Ghidra"
TAKE_TYPES = f"""
kept=/work/uefi-types/$1.tar; [ -f "$kept" ] || exit 0
rm -rf "{TYPES}.taken"; mkdir -p "{TYPES}.taken"
if tar -xf "$kept" -C "{TYPES}.taken" && mv "{TYPES}.taken" "{TYPES}"; then exit 0; fi
rm -rf "{TYPES}.taken" "$kept"; exit 1
"""
# By name: the same whichever classes ran, and nothing a test left beside them.
KEEP_TYPES = f"""
kept=/work/uefi-types; [ ! -f "$kept/$1.tar" ] || exit 0
cd "{TYPES}" 2>/dev/null || exit 0
shopt -s nullglob; parts=(edk2-stable?????? uefi_X64-*.gdt uefi_Ia32-*.gdt guids.csv guids-*.tsv)
[ "${{#parts[@]}}" = 5 ] && [ -f guids.csv ] || exit 0
half="$kept/$1.$HOSTNAME.part"; mkdir -p "$kept"
if tar -cf "$half" "${{parts[@]}}"; then rm -f "$kept"/*.tar; mv "$half" "$kept/$1.tar"; else rm -f "$half"; exit 1; fi
"""


def left_running(mark):
    """The processes the class started: they carry its mark in their environment.

    An owner has a session of its own and outlives its parent, so neither names it.
    """
    rows = subprocess.run(["ps", "-Ewwxo", "pid=,command="], capture_output=True, text=True, errors="replace").stdout
    return [int(row.split(None, 1)[0]) for row in rows.splitlines() if f"{MARK}={mark}" in row.split()]


def run(name, asked, bundle, logs, cache):
    mark = uuid.uuid4().hex
    log = logs / f"{name}.log"
    started = time.time()
    # A temporary folder of the class's own, gone with it: a test that crashes,
    # or whose owner writes on after the test removed its folder, leaves nothing.
    # `Scripts/own-temp.sh` says why the folder is named in two ways.
    own = f"brt-{os.getpid()}-{next(NUMBERS)}"
    scratch, caches = (root / own for root in roots())
    scratch.mkdir(mode=0o700)
    caches.mkdir(mode=0o700)
    owner_logs = logs / f"{name}.owners"
    shutil.rmtree(owner_logs, ignore_errors=True)
    environment = {**os.environ, MARK: mark, "BYTERIPPER_TEST_PROJECTS": str(cache), "TMPDIR": f"{scratch}/",
                   "DIRHELPER_USER_DIR_SUFFIX": own}
    # A test's Ghidra lives for seconds: the second compiler costs more than it
    # gives back (166 s of processor against 61 for the same ten tests).
    environment.setdefault("JAVA_TOOL_OPTIONS", "-XX:TieredStopAtLevel=1")
    with open(log, "wb") as out:
        child = subprocess.Popen(["xcrun", "xctest", "-XCTest", asked, str(bundle)], stdin=subprocess.DEVNULL,
                                 stdout=out, stderr=subprocess.STDOUT, env=environment)
        while True:
            keep_owner_logs(scratch, owner_logs)
            try:
                code = child.wait(1)
                break
            except subprocess.TimeoutExpired:
                pass
    for wanted in (signal.SIGTERM, signal.SIGKILL):
        for pid in left_running(mark):
            try:
                os.kill(pid, wanted)
            except ProcessLookupError:
                pass
        for _ in range(50):
            if not left_running(mark):
                break
            time.sleep(0.2)
    shutil.rmtree(scratch, ignore_errors=True)
    shutil.rmtree(caches, ignore_errors=True)
    if not code:
        shutil.rmtree(owner_logs, ignore_errors=True)
    return name, code, time.time() - started, log.read_text(errors="replace")


@functools.cache
def roots():
    """The person's own temporary and cache folders, not those a script above gave this run."""
    plain = {name: value for name, value in os.environ.items() if name != "DIRHELPER_USER_DIR_SUFFIX"}
    return [pathlib.Path(subprocess.run(["getconf", f"DARWIN_USER_{kind}_DIR"], env=plain, capture_output=True,
                                        text=True, check=True).stdout.strip()) for kind in ("TEMP", "CACHE")]


def sweep_leftovers():
    """The folders of runs that were killed."""
    for left in [left for root in roots() for left in root.glob("brt-*")]:
        pid = left.name.split("-")[1]
        if not pid.isdigit() or left.is_symlink() or not left.is_dir() or left.stat().st_uid != os.getuid():
            continue
        try:
            os.kill(int(pid), 0)
        except ProcessLookupError:
            shutil.rmtree(left, ignore_errors=True)
        except PermissionError:
            pass


def sweep_projects(cache, before):
    """The kept projects no test asked for since `before`: any change of a Ghidra script makes new ones."""
    if not cache.is_dir():
        return
    for lock in cache.glob("*.lock"):
        if lock.stat().st_mtime < before:
            shutil.rmtree(lock.with_suffix(""), ignore_errors=True)
            lock.unlink(missing_ok=True)
    for half in cache.glob("staging-*"):
        if half.stat().st_mtime < before:
            shutil.rmtree(half, ignore_errors=True)


def keep_owner_logs(scratch, kept):
    """A second name for each owner's log: a test removes its folder, and why an owner ended with it."""
    for log in scratch.glob("*/projects/*/owner.log"):
        try:
            own = kept / f"{log.parents[2].name}-{log.parent.name[:8]}-{log.stat().st_ino}.log"
            if not own.exists():
                kept.mkdir(parents=True, exist_ok=True)
                os.link(log, own)
        except OSError:
            pass


class Mac:
    def __init__(self, package):
        self.package = package
        self.cache = pathlib.Path(os.environ.get("BYTERIPPER_TEST_PROJECTS")
                                  or pathlib.Path(tempfile.gettempdir()) / "ByteRipperGhidraTestProjects")
        self.logs = package / ".build/test-classes"
        sweep_leftovers()
        # SwiftPM leaves a folder or more at every call.
        building = roots()[0] / f"brt-{os.getpid()}"
        building.mkdir(mode=0o700)
        atexit.register(shutil.rmtree, building, ignore_errors=True)
        os.environ["TMPDIR"] = f"{building}/"

    def swift(self, *words, **options):
        return subprocess.run(["swift", *words], cwd=self.package, **options)

    def bundle(self, products):
        return next(pathlib.Path(products).glob("*.xctest"))

    def run(self, name, asked, bundle):
        return run(name, asked, bundle, self.logs, self.cache)

    def sweep(self, whole, began):
        # After a whole run what it did not use is of no use; after a part of one, what two days did not.
        sweep_projects(self.cache, began - 60 if whole else began - 2 * 86400)


class Linux:
    """`build.sh` keeps the image, the sources and the analysed projects in order."""

    def __init__(self, package, work, image):
        self.package, self.work = package, work
        self.scratch = f"/work/build/{package.name}"
        self.logs = work / "build" / package.name / "test-classes"
        self.container = f"byteripper-tests-{os.getpid()}"
        told = ["--env-file", str(work / "ghidra.env")] if (work / "ghidra.env").exists() else []
        subprocess.run(["docker", "run", "-d", "--rm", "--init",
                        # In memory: each test's store flushes every file, and Docker's
                        # disk may be a hard disk, where six at once only wait for it.
                        "--tmpfs", "/tmp:exec,mode=1777,size=6g", "--name", self.container, *told,
                        "--env", "BYTERIPPER_TEST_PROJECTS=/work/test-projects",
                        "--env", "JAVA_TOOL_OPTIONS=-XX:TieredStopAtLevel=1",
                        "--mount", f"type=bind,source={work},target=/work", image, "sleep", "infinity"],
                       check=True, stdout=subprocess.DEVNULL)
        atexit.register(self.end)
        for each in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
            signal.signal(each, self.stopped)
        # Made before the first Ghidra. Seen once, at b67d5e25: of several started
        # at once in a new container one ended with "Failed to create directory"
        # for its settings. The cause is not found; should it come back, `df`,
        # `df -i` and `ls -ld` of that path in the container would tell.
        subprocess.run(["docker", "exec", self.container, "bash", "-c", GHIDRA_SETTINGS], check=True)
        self.types = self.types_key()
        self.shell(TAKE_TYPES)

    def types_key(self):
        """What the type archives are made by: the recipe, its script and the Ghidra that runs it."""
        root, made_by = pathlib.Path(__file__).resolve().parents[1], hashlib.sha256()
        for each in ("Packages/GhidraHost/Sources/GhidraHost/UEFITypes.swift", "Skills/ghidra-uefi/scripts/BuildUefiTypes.java"):
            made_by.update((root / each).read_bytes())
        settings = self.work / "ghidra.env"
        for line in settings.read_text().splitlines() if settings.exists() else []:
            if line.startswith("GHIDRA_HOME=/work/"):
                made_by.update(line.encode())
                # What `make-patched-ghidra.sh` built into it, by its own word.
                home = self.work / line.removeprefix("GHIDRA_HOME=/work/")
                for each in ("Ghidra/application.properties", "byteripper-language-patch", "byteripper-decompiler-patch"):
                    made_by.update((home / each).read_bytes() if (home / each).is_file() else b"-")
        return made_by.hexdigest()[:16]

    def shell(self, script):
        # Not kept, or not taken, costs time and no result: said, and gone on.
        if subprocess.run(["docker", "exec", self.container, "bash", "-c", script, "bash", self.types]).returncode:
            print("the kept type archives could not be read or written", flush=True)

    def end(self):
        subprocess.run(["docker", "kill", self.container], capture_output=True)

    def stopped(self, *_):
        """At once: an ordinary exit waits for every class still in the line."""
        self.end()
        os._exit(1)

    def swift(self, *words, **options):
        at = 2 if words[:2] == ("test", "list") else 1
        place = ["--package-path", f"Packages/{self.package.name}", "--scratch-path", self.scratch]
        return subprocess.run(["docker", "exec", self.container, "swift", *words[:at], *place, *words[at:]], **options)

    def bundle(self, products):
        return f"{products}/{self.package.name}PackageTests.xctest"

    def run(self, name, asked, bundle):
        began, log = time.time(), self.logs / f"{name}.log"
        with open(log, "wb") as out:
            code = subprocess.run(["docker", "exec", self.container, "bash", "-c", IN_CONTAINER, "bash",
                                   uuid.uuid4().hex, bundle, asked], stdin=subprocess.DEVNULL,
                                  stdout=out, stderr=subprocess.STDOUT).returncode
        return name, code, time.time() - began, log.read_text(errors="replace")

    def sweep(self, whole, began):
        self.shell(KEEP_TYPES)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("package", type=pathlib.Path)
    parser.add_argument("-j", type=int, help="processes at once: 4, and 6 with --linux")
    parser.add_argument("-o", default="", help="only the classes whose names match")
    parser.add_argument("--filter", default="", help="only the tests whose `Module.Class/test` names match")
    parser.add_argument("--linux", type=pathlib.Path, metavar="WORK", help="in Docker; called by Scripts/linux/build.sh")
    parser.add_argument("--image", help="with --linux: the image")
    asked = parser.parse_args()
    package = asked.package.resolve()
    place = Linux(package, asked.linux.resolve(), asked.image) if asked.linux else Mac(package)
    if place.swift("build", "--build-tests").returncode:
        return 1
    tests = [test for test in place.swift("test", "list", "--skip-build", capture_output=True, text=True,
                                          check=True).stdout.split() if "/" in test]
    every = collections.Counter(test.split("/")[0] for test in tests)
    chosen = [test for test in tests if re.search(asked.o, test.split("/")[0]) and re.search(asked.filter, test)]
    if not chosen:
        sys.exit("no test matches")
    # The run's pieces, each a process: a class, or a part of one that is long.
    logs = place.logs
    logs.mkdir(parents=True, exist_ok=True)
    times_file = logs / "times.json"
    times = json.loads(times_file.read_text()) if times_file.exists() else {}
    arguments, wanted, expected = {}, {}, {}
    for name in dict.fromkeys(test.split("/")[0] for test in chosen):
        mine = [test for test in chosen if test.startswith(f"{name}/")]
        # Each test of a class counted at the class's mean: `per` seconds.
        last = [each for each in times if re.fullmatch(re.escape(name) + r"(-\d+)?", each)]
        per = sum(times[each] for each in last) / max(times.get("tests of " + name, every[name]), 1)
        parts = min(len(mine), max(-(-len(mine) // PIECE), int(per * len(mine) // LONG)))
        for each in last:
            del times[each]
        times["tests of " + name] = len(mine)
        for part in range(parts):
            piece = f"{name}-{part + 1}" if parts > 1 else name
            tests_of = mine[part::parts]
            arguments[piece] = name if len(tests_of) == every[name] else ",".join(tests_of)
            wanted[piece] = len(tests_of)
            expected[piece] = per * len(tests_of) if last else 1e9
    names = list(arguments)
    products = place.swift("build", "--show-bin-path", capture_output=True, text=True, check=True).stdout.strip()
    bundle = place.bundle(products)
    names.sort(key=lambda name: -expected[name])
    began, counts, bad, reasons = time.time(), collections.Counter(), [], collections.Counter()
    with concurrent.futures.ThreadPoolExecutor(asked.j or (6 if asked.linux else 4)) as pool:
        waiting = [pool.submit(place.run, name, arguments[name], bundle) for name in names]
        for number, future in enumerate(concurrent.futures.as_completed(waiting), 1):
            name, code, seconds, text = future.result()
            times[name] = seconds
            found = DONE.findall(text)
            mine = collections.Counter(result for _, _, result, _ in found)
            counts.update(mine)
            reasons.update(reason.strip() for reason in SKIPPED.findall(text))
            # A class that crashed has said nothing of the tests it never reached.
            if code or mine["failed"] or len(found) != wanted[name]:
                bad.append(name)
                print(f"❌ {name}: {mine['failed']} failed, {wanted[name] - len(found)} not run; exit {code}", flush=True)
                for line in text.splitlines():
                    if ": error:" in line:
                        print("   " + line[:400], flush=True)
            print(f"[{number}/{len(names)}] {name}: {len(found)} tests, {seconds:.0f} s", flush=True)
    place.sweep(len(chosen) == len(tests), began)
    times_file.write_text(json.dumps(times, indent=1, sort_keys=True))
    for reason, times_said in reasons.most_common():
        print(f"skipped {times_said}: {reason[:200]}")
    print(f"{counts['passed']} passed, {counts['skipped']} skipped, {counts['failed']} failed "
          f"in {(time.time() - began) / 60:.1f} min" + (f"; failed: {', '.join(sorted(bad))}" if bad else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
