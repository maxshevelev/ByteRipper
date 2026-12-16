#!/bin/bash
# The contracts of the Ghidra owner's writers, case by case, in one Java process:
# no project, no server, no publish (Skills/ghidra-uefi/tests/owner).
#
#   GHIDRA_HOME=<patched Ghidra> Scripts/owner-cases.sh [REGEX of case names]
#
# GHIDRA_CASE_TYPES names an EDK2 archive (uefi_X64-….gdt); by default the newest
# of the app's cache. JAVA_HOME picks the JDK.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${GHIDRA_HOME:?set GHIDRA_HOME to the patched Ghidra}"
java="${JAVA_HOME:-$(/usr/libexec/java_home -v 21+)}/bin"
types="${GHIDRA_CASE_TYPES-$(ls -t "$HOME/Library/Application Support/ByteRipper/Ghidra/"uefi_X64*.gdt 2>/dev/null | head -1)}"
[ -n "$types" ] || echo "no EDK2 archive: the cases that take its types are left out"
jars="$(find "$GHIDRA_HOME/Ghidra" -path '*/lib/*.jar' -print | tr '\n' ':')"
out="$(mktemp -d "${TMPDIR:-/tmp}/owner-cases.XXXXXX")"
trap 'rm -rf "$out"' EXIT
scripts=Skills/ghidra-uefi/scripts
"$java/javac" -proc:none -nowarn -encoding UTF-8 -d "$out" -cp "$jars" Skills/ghidra-uefi/owner/*.java \
    Skills/ghidra-uefi/tests/owner/*.java "$scripts"/{ExportCode,ApplyUefi,ApplyItEc,ApplyIte8051}.java 2>&1 | grep -E 'error' && exit 1
"$java/java" -Xmx2G -XX:TieredStopAtLevel=1 -Djava.awt.headless=true -cp "$out:$jars" Bench "$types" "${1:-}" \
    | grep -v '^\(INFO\|WARN\)'
exit "${PIPESTATUS[0]}"
