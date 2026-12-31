---
name: release
description: Cut a ByteRipper release — set the version and build number, keep the README true, build the universal signed and notarized .dmg and check it, write the release notes, commit, tag, push and publish the GitHub release. Use when asked to make, cut or publish a release or a new version ("сделай релиз 0.8.5"). Invoke as /release <version>.
---

# Releasing ByteRipper

A release is one commit on `main` that sets the version (README included),
an annotated tag on it, and a GitHub release carrying one `.dmg`. The app's own
update check reads `/releases/latest` and compares its `tag_name` with the
running version (`ByteRipperApp/Updates/GitHubReleases.swift`), so the tag is
always `v<version>` and a release is never marked as a prerelease. The app's
updater is Sparkle (`UpdateController`): it reads the newest release's
`appcast.xml` and installs `ByteRipper-<version>.dmg` from it, so both assets
and their names are fixed.

The mechanical parts are a script; the words — the notes and the README — are
the work.

```bash
python3 Skills/release/scripts/release.py bump <version>   # project.yml + README download line
python3 Skills/release/scripts/release.py build            # build/release/ByteRipper-<version>.dmg, checked
python3 Skills/release/scripts/release.py appcast --notes <notes.md>   # build/release/appcast.xml, signed
```

## Steps

### 1. Before anything

- On `main`, clean tree, up to date with `origin/main`. Releases are cut from
  `main`; nothing is branched.
- **Tests.** The full suite is the user's to run, not this skill's
  (`Scripts/run-tests.sh`, ~an hour, and it must not run beside another
  `xcodebuild test`). Ask whether the sweep is green on the commit being
  released; do not start it unasked.
- **Help.** Both checks clean:
  `python3 Skills/help-coverage/scripts/help_coverage.py` and
  `python3 Skills/help-names/scripts/help_names.py`. A release does not ship a
  stale translation.

### 2. Read what changed

```bash
git describe --tags --abbrev=0          # the last release, e.g. v0.8.4
git log --oneline <last-tag>..HEAD
```

Read the commits, not only their subjects, for anything user-visible: a new
command, a new panel or reading, a changed behaviour, a fix a user would have
met. Help-book and translation commits count as one line together unless they
add something a reader would notice (a new language, a new book).

### 3. Bump

```bash
python3 Skills/release/scripts/release.py bump <version>
```

Writes `MARKETING_VERSION`, increments `CURRENT_PROJECT_VERSION` by one, and
changes the README's download line. It refuses a version that is already set.

### 4. The README

The README is the page in front of the download: short, the main things the
app is worth having for, and four screenshots. It is not a list of features and
not a changelog, so most releases change only its download line, which `bump`
has already done. Edit the text when a change makes a sentence there untrue, or
when the release brings something that belongs among the main reasons to
download the app; then rewrite or replace a sentence rather than add one. The
details of a change go in the release notes and the help book. The screenshots
are in `Design/readme/`, of dumps with the board's data replaced by samples;
retake one when the interface it shows has changed.

### 5. Build and check the image

```bash
python3 Skills/release/scripts/release.py build
```

A universal (arm64 + x86_64) Release build, signed with the keychain's
**Developer ID Application** identity, the hardened runtime and a secure
timestamp, regardless of the machine's `Signing.local.xcconfig`. The team is
read off the certificate and never written into the repository. The app is
notarized (`notarytool`, with the keychain profile named in
`Skills/release/notary-profile.local`, which git ignores) and stapled,
then packed as a compressed APFS image, volume `ByteRipper <version>`, holding
`ByteRipper.app`, a link to `/Applications`, and the texts of `LICENSE` and
`THIRD_PARTY_NOTICES.md`, which are in the app too; the image is signed, notarized
and stapled as well. Each submission takes a few minutes. The script then
mounts the image and checks the version, the build number, both
architectures, the signature, the team and that Gatekeeper accepts the app
and the image as notarized; it stops on anything wrong, and a rejected
submission leaves Apple's log beside the image. The `.dmg` lands in
`build/release/` (git-ignored).

The build names the update feed in the app (`SUFeedURL`) and signs
Sparkle's helpers with the same Developer ID. Never publish an image from
`--skip-notarization`, which only signs and checks.

### 6. The release notes

Written to a file in the scratchpad, never committed. The notes are for the
end user: what this release lets them do that it could not before, and what it
fixed — of this release only. A commit that did not make it into this release
is not in these notes, however interesting its subject. The shape the releases
have kept since 0.8:

- **Title:** `ByteRipper <version> — <what the release is about>`, a phrase,
  lower case after the dash (*a part of a dump, opened over it*).
- **Opening paragraph:** what the release is about, in two or three sentences.
  The landing screen shows this paragraph in its "What's new" section
  (`EmptyStateView.showReleaseNotes`), and the update offer shows it to every
  older build once (`UpdateChecker`) — the reader gets it alone, with nothing
  below it to read — so it is the overview of the whole release: short and
  dense, in plain prose, no markdown.
- **`###` sections**, the larger themes first, each a short paragraph and then
  bullets with the feature in **bold** where it starts. Then `### Smaller
  things` and `### Fixes` — a fix says what the user saw go wrong, not the
  code that was wrong.
- **The footer**, verbatim: `reference/notes-footer.md`.

Menu paths and names as the English app says them (`**Edit ▸ Copy to Other
Pane**`, ⌥⌘C).

### 7. Commit, tag, push, publish

```bash
git add project.yml README.md
git commit      # "Set <version>"; if the README text changed, a body saying what
git tag -a v<version> -m "ByteRipper <version>"
git push origin main v<version>
python3 Skills/release/scripts/release.py appcast --notes <notes.md>
gh release create v<version> build/release/ByteRipper-<version>.dmg \
    --title "ByteRipper <version> — …" --notes-file <notes.md> --latest
gh release upload v<version> build/release/appcast.xml
```

`appcast` signs the image with the EdDSA key in this Mac's keychain
(account `byteripper`; its public half is `BYTERIPPER_UPDATE_KEY` in
`project.yml`) and writes the feed with the notes in it. The feed is uploaded
after the image, so it never names an image that is not there. Without that
key no installed copy accepts an update: keep the exported key
(`generate_keys --account byteripper -x <file>`) somewhere safe.

Publishing is outward-facing: confirm with the user before `git push` and
`gh release create` unless they asked for the release outright.

### 8. Verify

```bash
gh release view v<version> --json name,tagName,isDraft,isPrerelease,assets
gh api repos/maxshevelev/ByteRipper/releases/latest --jq .tag_name
```

The latest release is the new tag and carries exactly two assets,
`ByteRipper-<version>.dmg` and `appcast.xml`, and
`curl -sL https://github.com/maxshevelev/ByteRipper/releases/latest/download/appcast.xml`
names the new version. Report the release URL.
