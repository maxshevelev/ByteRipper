#!/bin/bash
# Builds the analysis distribution: a release server, the Ghidra scripts it
# compiles, the review skill an agent reads, and the launchers that keep all of
# it inside one folder. The result is generated, never committed.
#
#   Scripts/make-agent-dist.sh [<out-dir>]      (dist/ by default)
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$repo/dist}"
version="$(git -C "$repo" describe --tags --always --dirty 2>/dev/null || echo dev)"
name="byteripper-analysis-$version"
stage="$out/$name"

if [ -z "$out" ] || [ "$out" = "/" ] || [ "$out" = "$HOME" ]; then
    echo "refusing to use $out as the output folder" >&2
    exit 1
fi
mkdir -p "$out"

echo "building byteripper-server and byteripper-cas (release)"
swift build -c release --package-path "$repo/Packages/ByteRipperServer" --product byteripper-server
swift build -c release --package-path "$repo/Packages/CodeAnalysis" --product byteripper-cas

rm -rf "$stage"
mkdir -p "$stage"/{bin,ghidra/owner,ghidra/scripts,skills/ghidra-review,skills/ghidra-uefi/scripts,skills/ghidra-ec,scripts,var/store,var/projects,var/support,var/log,.claude/skills}

cp "$repo/Packages/ByteRipperServer/.build/release/byteripper-server" "$stage/bin/"
cp "$repo/Packages/CodeAnalysis/.build/release/byteripper-cas" "$stage/bin/"
# SwiftPM's resource bundles sit beside the binary that reads them: the only
# other place it looks is the build folder it was compiled in.
bundles=""
for bundle in "$repo/Packages/ByteRipperServer/.build/release/"*.bundle; do
    cp -R "$bundle" "$stage/bin/"
    bundles="$bundles $(basename "$bundle")"
done
chmod 755 "$stage"/bin/byteripper-*

# The Ghidra scripts the server compiles and runs — the layout OwnerSources
# reads: owner/ with the owner's sources, scripts/ with the passes.
cp "$repo/Skills/ghidra-uefi/owner/"*.java "$stage/ghidra/owner/"
cp "$repo/Skills/ghidra-uefi/scripts/"*.java "$stage/ghidra/scripts/"
mkdir -p "$stage/ghidra/language-patch"
cp "$repo/Skills/ghidra-uefi/language-patch/"* "$stage/ghidra/language-patch/"

# What the agent reads: the rules every review follows, a UEFI module's, and
# the store's client.
cp "$repo/Skills/ghidra-review/SKILL.md" "$stage/skills/ghidra-review/"
cp -R "$repo/Skills/ghidra-review/reference" "$stage/skills/ghidra-review/"
cp "$repo/Skills/ghidra-uefi/SKILL.md" "$stage/skills/ghidra-uefi/"
cp -R "$repo/Skills/ghidra-uefi/reference" "$stage/skills/ghidra-uefi/"
cp "$repo/Skills/ghidra-uefi/scripts/cas.py" "$repo/Skills/ghidra-uefi/scripts/cas_cli.py" \
    "$stage/skills/ghidra-uefi/scripts/"
cp -R "$repo/Skills/ghidra-uefi/tests" "$stage/skills/ghidra-uefi/"
# The rules of an EC firmware review, and the register maps the server's EC
# pass (ApplyItEc.java) labels the registers from: skills/ghidra-ec/reference.
cp "$repo/Skills/ghidra-ec/SKILL.md" "$stage/skills/ghidra-ec/"
cp -R "$repo/Skills/ghidra-ec/reference" "$stage/skills/ghidra-ec/"
# The review kit the server serves to other Macs' agents (`ReviewKit`): the
# roles beside the rules above.
cp -R "$repo/Skills/review-roles" "$stage/skills/"

cp "$repo/Scripts/agent-dist/"*.sh "$stage/scripts/"
cp "$repo/Scripts/agent-dist/README.md" "$repo/Scripts/agent-dist/CLAUDE.md" "$stage/"
cp "$repo/INSTALL.md" "$stage/"
cp "$repo/Scripts/make-patched-ghidra.sh" "$stage/scripts/"
chmod 755 "$stage"/scripts/{start-server,stop-server,restart-server,agent,doctor,make-patched-ghidra}.sh

ln -s ../../skills/ghidra-review "$stage/.claude/skills/ghidra-review"
ln -s ../../skills/ghidra-uefi "$stage/.claude/skills/ghidra-uefi"
ln -s ../../skills/ghidra-ec "$stage/.claude/skills/ghidra-ec"

cat > "$stage/VERSION" <<EOF
version: $version
commit: $(git -C "$repo" rev-parse --short HEAD)
branch: $(git -C "$repo" rev-parse --abbrev-ref HEAD)
built: $(date -u +%Y-%m-%dT%H:%M:%SZ)
bundles:$bundles
ghidra: 12.2 with language patches x86:descriptor-tables-1+NDS32:nds32-standby-1+NDS32:nds32-bmski33-1+NDS32:nds32-push25-1 — the analyses' recipe; another version or patch is a second recipe
EOF

tar -C "$out" -czf "$out/$name.tar.gz" "$name"

# One build is kept: an earlier folder and tarball in the output folder go
# once this one is written, so a failed build never costs the last good copy.
for path in "$out"/byteripper-analysis-*; do
    [ -e "$path" ] || continue
    base="$(basename "$path")"
    [ "$base" = "$name" ] && continue
    [ "$base" = "$name.tar.gz" ] && continue
    rm -rf "$path"
done

# One name to hand out: it follows the newest tarball, whatever its version.
ln -sfn "$name.tar.gz" "$out/byteripper-analysis.tgz"

echo "made $out/$name.tar.gz (aliased as $out/byteripper-analysis.tgz)"
