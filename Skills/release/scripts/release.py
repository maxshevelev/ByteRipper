#!/usr/bin/env python3
"""The mechanical half of a ByteRipper release.

    python3 Skills/release/scripts/release.py bump 0.8.5
    python3 Skills/release/scripts/release.py build [--out DIR]

`bump` writes the version into the three places that carry it — the app's
MARKETING_VERSION, its build number (one more than the last), and the README's
download line — and prints what it changed. Nothing else is touched; the diff
is the review.

`build` makes the `.dmg` a release ships, the same shape every time:
a universal (arm64 + x86_64) Release build, signed with this Mac's
Developer ID Application identity and the hardened runtime whatever its
`Signing.local.xcconfig` says, notarized by Apple and stapled, packed into a
compressed APFS image named `ByteRipper <version>` holding the app and a link
to /Applications; the image is signed, notarized and stapled too. It then
opens the image it made and checks what it holds, so a release is never
published from a build nobody looked at.

The team is read off the certificate in the keychain, never written down
here (`Signing.xcconfig`). Notarization uses the `notarytool` keychain
profile `successor-notary`. `--skip-notarization` signs and checks without
submitting anything — a dry run; its image is not for publishing.

Standard library only, like every script under Skills/.
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
PROJECT_YML = ROOT / "project.yml"
README = ROOT / "README.md"
APP_NAME = "ByteRipper"
ARCHS = {"arm64", "x86_64"}
IDENTITY = "Developer ID Application"
NOTARY_PROFILE = "successor-notary"

VERSION_RE = re.compile(r'^(\s*MARKETING_VERSION:\s*)"([^"]+)"', re.M)
BUILD_RE = re.compile(r'^(\s*CURRENT_PROJECT_VERSION:\s*)"(\d+)"', re.M)
README_RE = re.compile(r"\[\*\*ByteRipper [0-9.]+\*\*\]")


def die(message: str) -> None:
    print(f"release: {message}", file=sys.stderr)
    sys.exit(1)


def run(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, check=True, text=True, **kw)


def current_version() -> tuple[str, int]:
    text = PROJECT_YML.read_text()
    versions = VERSION_RE.findall(text)
    builds = BUILD_RE.findall(text)
    if len(versions) != 1 or len(builds) != 1:
        die("project.yml should carry exactly one MARKETING_VERSION and one "
            f"CURRENT_PROJECT_VERSION; found {len(versions)} and {len(builds)}")
    return versions[0][1], int(builds[0][1])


# MARK: - bump

def bump(version: str) -> None:
    if not re.fullmatch(r"\d+\.\d+(\.\d+)?", version):
        die(f"“{version}” is not a version like 0.8.5")
    old_version, old_build = current_version()
    if old_version == version:
        die(f"project.yml already says {version}")
    build = old_build + 1

    text = PROJECT_YML.read_text()
    text = VERSION_RE.sub(lambda m: f'{m.group(1)}"{version}"', text)
    text = BUILD_RE.sub(lambda m: f'{m.group(1)}"{build}"', text)
    PROJECT_YML.write_text(text)

    readme = README.read_text()
    if len(README_RE.findall(readme)) != 1:
        die("README.md should have exactly one download line "
            "“[**ByteRipper X**](…releases/latest)”")
    README.write_text(README_RE.sub(f"[**ByteRipper {version}**]", readme))

    print(f"version  {old_version} → {version}")
    print(f"build    {old_build} → {build}")
    print(f"README   download line → ByteRipper {version}")


# MARK: - signing

def developer_team() -> str:
    """The team of the one valid Developer ID Application identity here."""
    listing = run(["security", "find-identity", "-v", "-p", "codesigning"],
                  capture_output=True).stdout
    teams = set(re.findall(r'"Developer ID Application: [^"]*\(([A-Z0-9]{10})\)"', listing))
    if len(teams) != 1:
        die(f"expected one Developer ID Application identity in the keychain, found {len(teams)}")
    return teams.pop()


def notarize(path: Path, work: Path) -> None:
    """Submit to Apple's notary service, wait, and stop on anything but Accepted."""
    print(f"notarize {path.name} …")
    result = subprocess.run(
        ["xcrun", "notarytool", "submit", str(path),
         "--keychain-profile", NOTARY_PROFILE, "--wait", "--output-format", "json"],
        capture_output=True, text=True)
    try:
        answer = json.loads(result.stdout)
    except json.JSONDecodeError:
        die(f"notarytool did not answer: {result.stderr.strip() or result.stdout.strip()}")
    status = answer.get("status")
    if status != "Accepted":
        submission = answer.get("id", "")
        log = work / f"notary-{path.name}.json"
        if submission:
            subprocess.run(["xcrun", "notarytool", "log", submission,
                            "--keychain-profile", NOTARY_PROFILE, str(log)],
                           capture_output=True, text=True)
        die(f"notarization of {path.name} came back {status!r}; the log is {log}")
    print(f"notarize {path.name}: Accepted")


def staple(path: Path) -> None:
    run(["xcrun", "stapler", "staple", str(path)], stdout=subprocess.DEVNULL)
    run(["xcrun", "stapler", "validate", str(path)], stdout=subprocess.DEVNULL)


# MARK: - build

def build(out: Path, notarized: bool = True) -> Path:
    version, build_number = current_version()
    team = developer_team()
    out.mkdir(parents=True, exist_ok=True)
    dmg = out / f"{APP_NAME}-{version}.dmg"
    work = Path(tempfile.mkdtemp(prefix="byteripper-release-", dir=out))
    derived = work / "DerivedData"

    run(["xcodegen", "generate"], cwd=ROOT, stdout=subprocess.DEVNULL)
    print(f"building {APP_NAME} {version} ({build_number}), universal, Release …")
    log = work / "xcodebuild.log"
    with log.open("w") as handle:
        result = subprocess.run(
            ["xcodebuild",
             "-project", f"{APP_NAME}.xcodeproj",
             "-scheme", APP_NAME,
             "-configuration", "Release",
             "-destination", "generic/platform=macOS",
             "-derivedDataPath", str(derived),
             f"ARCHS={' '.join(sorted(ARCHS))}",
             "ONLY_ACTIVE_ARCH=NO",
             # A release is signed with the Developer ID, whatever a
             # developer's local xcconfig says, with the hardened runtime and
             # a secure timestamp: what notarization requires.
             "CODE_SIGN_STYLE=Manual",
             f"CODE_SIGN_IDENTITY={IDENTITY}",
             f"DEVELOPMENT_TEAM={team}",
             "ENABLE_HARDENED_RUNTIME=YES",
             "OTHER_CODE_SIGN_FLAGS=--timestamp",
             "CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO",
             "build"],
            cwd=ROOT, stdout=handle, stderr=subprocess.STDOUT, text=True)
    if result.returncode != 0:
        die(f"xcodebuild failed; the log is {log}")
    app = derived / "Build/Products/Release" / f"{APP_NAME}.app"
    if not app.is_dir():
        die(f"no app at {app}; the log is {log}")
    check_app(app, version, build_number, team, notarized=False)
    if notarized:
        # The app is notarized and stapled on its own, so the copy a user
        # installs carries its ticket and opens offline; the image is
        # notarized again below.
        archive = work / f"{APP_NAME}.zip"
        run(["ditto", "-c", "-k", "--keepParent", str(app), str(archive)])
        notarize(archive, work)
        staple(app)
        check_app(app, version, build_number, team, notarized=True)

    stage = work / "stage"
    stage.mkdir()
    run(["ditto", str(app), str(stage / app.name)])
    os.symlink("/Applications", stage / "Applications")
    if dmg.exists():
        dmg.unlink()
    run(["hdiutil", "create",
         "-volname", f"{APP_NAME} {version}",
         "-srcfolder", str(stage),
         "-fs", "APFS",
         "-format", "UDZO",
         str(dmg)], stdout=subprocess.DEVNULL)
    run(["codesign", "--timestamp", "-s", IDENTITY, "--force", str(dmg)])
    if notarized:
        notarize(dmg, work)
        staple(dmg)
    check_dmg(dmg, version, build_number, team, notarized)
    shutil.rmtree(work)
    print(f"dmg      {dmg} ({dmg.stat().st_size / 1_000_000:.1f} MB)")
    return dmg


def check_app(app: Path, version: str, build_number: int, team: str, notarized: bool) -> None:
    """What a release promises about the app, read off the app itself."""
    with (app / "Contents/Info.plist").open("rb") as handle:
        info = plistlib.load(handle)
    if info.get("CFBundleShortVersionString") != version:
        die(f"the app says {info.get('CFBundleShortVersionString')}, not {version}")
    if info.get("CFBundleVersion") != str(build_number):
        die(f"the app's build is {info.get('CFBundleVersion')}, not {build_number}")

    binary = app / "Contents/MacOS" / APP_NAME
    archs = set(run(["lipo", "-archs", str(binary)],
                    capture_output=True).stdout.split())
    if archs != ARCHS:
        die(f"the binary is {sorted(archs)}, not universal {sorted(ARCHS)}")

    signature = run(["codesign", "-dv", "--verbose=4", str(app)], capture_output=True).stderr
    for wanted in (f"Authority={IDENTITY}:", f"TeamIdentifier={team}", "(runtime)", "Timestamp="):
        if wanted not in signature:
            die(f"the app's signature lacks {wanted!r}:\n" + signature)
    run(["codesign", "--verify", "--deep", "--strict", str(app)])
    state = "signed"
    if notarized:
        assessment = subprocess.run(["spctl", "--assess", "--type", "execute", "-vv", str(app)],
                                    capture_output=True, text=True)
        if assessment.returncode != 0 or "Notarized Developer ID" not in assessment.stderr:
            die("Gatekeeper does not accept the app as notarized:\n" + assessment.stderr)
        run(["xcrun", "stapler", "validate", str(app)], stdout=subprocess.DEVNULL)
        state = "notarized, stapled"
    print(f"app      {version} ({build_number}), {' + '.join(sorted(archs))}, Developer ID, {state}, verified")


def check_dmg(dmg: Path, version: str, build_number: int, team: str, notarized: bool) -> None:
    """Open the image that was made and read it the way a user would."""
    run(["codesign", "--verify", "--strict", str(dmg)])
    if notarized:
        assessment = subprocess.run(
            ["spctl", "--assess", "--type", "open", "--context", "context:primary-signature", "-vv", str(dmg)],
            capture_output=True, text=True)
        if assessment.returncode != 0 or "Notarized Developer ID" not in assessment.stderr:
            die("Gatekeeper does not accept the image as notarized:\n" + assessment.stderr)
        run(["xcrun", "stapler", "validate", str(dmg)], stdout=subprocess.DEVNULL)
    mount = Path(tempfile.mkdtemp(prefix="byteripper-dmg-"))
    run(["hdiutil", "attach", "-nobrowse", "-readonly", "-mountpoint", str(mount), str(dmg)],
        stdout=subprocess.DEVNULL)
    try:
        entries = sorted(p.name for p in mount.iterdir() if not p.name.startswith("."))
        if entries != ["Applications", f"{APP_NAME}.app"]:
            die(f"the image holds {entries}")
        if os.readlink(mount / "Applications") != "/Applications":
            die("Applications is not a link to /Applications")
        check_app(mount / f"{APP_NAME}.app", version, build_number, team, notarized)
    finally:
        run(["hdiutil", "detach", str(mount)], stdout=subprocess.DEVNULL)
        mount.rmdir()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    b = sub.add_parser("bump", help="write the version into project.yml and the README")
    b.add_argument("version")
    d = sub.add_parser("build", help="build and check the release .dmg")
    d.add_argument("--out", type=Path, default=ROOT / "build/release",
                   help="where the .dmg goes (default: build/release)")
    d.add_argument("--skip-notarization", action="store_true",
                   help="sign and check only; the image is not for publishing")
    args = parser.parse_args()
    if args.command == "bump":
        bump(args.version)
    else:
        build(args.out.resolve(), notarized=not args.skip_notarization)


if __name__ == "__main__":
    main()
