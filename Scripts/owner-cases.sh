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
. Scripts/own-temp.sh && own_temp
out="$own_temp_folder/classes"
mkdir "$out"
scripts=Skills/ghidra-uefi/scripts
"$java/javac" -proc:none -nowarn -encoding UTF-8 -d "$out" -cp "$jars" Skills/ghidra-uefi/owner/*.java \
    Skills/ghidra-uefi/tests/owner/*.java "$scripts"/{ExportCode,ApplyUefi,ApplyItEc,ApplyIte8051}.java 2>&1 | grep -E 'error' && exit 1
# In parts of every nth case, each a process of its own: a case leaves nothing
# for the next. Each part says how many cases it met, so none is lost.
parts="${GHIDRA_CASE_PARTS:-4}"
began=$SECONDS
for part in $(seq 0 $((parts - 1))); do
    # A Ghidra cache of its own: the processes would wait for one lock and one
    # of them give up ("Packed database cache timeout").
    mkdir "$own_temp_folder/cache-$part"
    "$java/java" -Xmx2G -XX:TieredStopAtLevel=1 -Djava.awt.headless=true \
        -Dapplication.cachedir="$own_temp_folder/cache-$part" -cp "$out:$jars" \
        Bench "$types" "${1:-}" "$part" "$parts" > "$own_temp_folder/part-$part" 2>&1 &
done
wait
cat "$own_temp_folder"/part-* | grep -v '^\(INFO\|WARN\|CASES\)' | grep -vE '^[0-9]+ passed, [0-9]+ failed' || true
cat "$own_temp_folder"/part-* | awk -v parts="$parts" -v took=$((SECONDS - began)) '
    /^CASES / { ended++; met = $3; passed += $4; failed += $5 }
    END {
        printf "%d passed, %d failed of %d in %d s\n", passed, failed, met, took
        if (ended != parts) print "FAILED: " parts - ended " part(s) ended early"
        exit !(ended == parts && failed == 0 && passed == met && met > 0)
    }'
