#!/usr/bin/env python3
"""Runs one package's tests, several classes at a time.

    python3 Scripts/test-package.py Packages/GhidraHost [-j 4] [-o REGEX]

For a package whose tests spend their time waiting on processes of their own:
GhidraHost's each start a Ghidra. `swift test --parallel` gives every test a
process, which ends before its owner is stopped, and then waits five minutes for
that owner. Here a class is a process, and what it leaves running is stopped when
it ends. The longest classes of the
last run go first. Logs: <package>/.build/test-classes/. Exit 1 when one failed.
"""
import argparse
import atexit
import collections
import concurrent.futures
import functools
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
DONE = re.compile(r"Test Case '-\[(\S+) (\w+)\]' (passed|failed|skipped) \(([\d.]+) seconds\)")


def left_running(mark):
    """The processes the class started: they carry its mark in their environment.

    An owner has a session of its own and outlives its parent, so neither names it.
    """
    rows = subprocess.run(["ps", "-Ewwxo", "pid=,command="], capture_output=True, text=True, errors="replace").stdout
    return [int(row.split(None, 1)[0]) for row in rows.splitlines() if f"{MARK}={mark}" in row.split()]


def run(name, bundle, logs, cache):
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
        child = subprocess.Popen(["xcrun", "xctest", "-XCTest", name, str(bundle)], stdin=subprocess.DEVNULL,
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


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("package", type=pathlib.Path)
    parser.add_argument("-j", type=int, default=4)
    parser.add_argument("-o", default="", help="only the classes whose names match")
    asked = parser.parse_args()
    package = asked.package.resolve()
    cache = pathlib.Path(os.environ.get("BYTERIPPER_TEST_PROJECTS")
                         or pathlib.Path(tempfile.gettempdir()) / "ByteRipperGhidraTestProjects")
    sweep_leftovers()
    # SwiftPM leaves a folder or more at every call.
    building = roots()[0] / f"brt-{os.getpid()}"
    building.mkdir(mode=0o700)
    atexit.register(shutil.rmtree, building, ignore_errors=True)
    os.environ["TMPDIR"] = f"{building}/"
    if subprocess.run(["swift", "build", "--build-tests"], cwd=package).returncode:
        return 1
    tests = subprocess.run(["swift", "test", "list", "--skip-build"], cwd=package, capture_output=True, text=True,
                           check=True).stdout.split()
    wanted = collections.Counter(test.split("/")[0] for test in tests if "/" in test)
    names = [name for name in wanted if re.search(asked.o, name)]
    if not names:
        sys.exit("no class matches")
    products = subprocess.run(["swift", "build", "--show-bin-path"], cwd=package, capture_output=True, text=True,
                              check=True).stdout.strip()
    bundle = next(pathlib.Path(products).glob("*.xctest"))
    logs = package / ".build/test-classes"
    logs.mkdir(parents=True, exist_ok=True)
    times_file = logs / "times.json"
    times = json.loads(times_file.read_text()) if times_file.exists() else {}
    names.sort(key=lambda name: -times.get(name, 1e9))
    began, counts, bad = time.time(), collections.Counter(), []
    with concurrent.futures.ThreadPoolExecutor(asked.j) as pool:
        waiting = [pool.submit(run, name, bundle, logs, cache) for name in names]
        for number, future in enumerate(concurrent.futures.as_completed(waiting), 1):
            name, code, seconds, text = future.result()
            times[name] = seconds
            found = DONE.findall(text)
            mine = collections.Counter(result for _, _, result, _ in found)
            counts.update(mine)
            # A class that crashed has said nothing of the tests it never reached.
            if code or mine["failed"] or len(found) != wanted[name]:
                bad.append(name)
                print(f"❌ {name}: {mine['failed']} failed, {wanted[name] - len(found)} not run; exit {code}", flush=True)
                for line in text.splitlines():
                    if ": error:" in line:
                        print("   " + line[:400], flush=True)
            print(f"[{number}/{len(names)}] {name}: {len(found)} tests, {seconds:.0f} s", flush=True)
    # After a whole run what it did not use is of no use; after a part of one, what two days did not.
    sweep_projects(cache, began - 60 if not asked.o else began - 2 * 86400)
    times_file.write_text(json.dumps(times, indent=1, sort_keys=True))
    print(f"{counts['passed']} passed, {counts['skipped']} skipped, {counts['failed']} failed "
          f"in {(time.time() - began) / 60:.1f} min" + (f"; failed: {', '.join(sorted(bad))}" if bad else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
