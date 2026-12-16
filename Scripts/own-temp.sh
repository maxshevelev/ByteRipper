# Sourced: gives a script one temporary folder for everything it and what it
# starts write, emptied when the script ends, however it ends. One that was
# killed outright cannot; the next script to start here does it.
#
#   . Scripts/own-temp.sh && own_temp
#
# The folder is `brt-s<n>` in the person's temporary folder, the first one no
# running script holds. $TMPDIR names it, which is what shells, Python and
# SwiftPM read; Foundation and Java on macOS do not, and ask the system, which
# puts $DIRHELPER_USER_DIR_SUFFIX behind its own answer, and the same behind that
# for the caches. The names are used again rather than new for each run: macOS
# lets nobody delete a `TemporaryItems` Foundation asked it for, so an empty
# folder may stay. They are short: a Unix socket's path ends at 104 characters.

own_temp_root() { # TEMP or CACHE
    env -u DIRHELPER_USER_DIR_SUFFIX getconf "DARWIN_USER_$1_DIR" 2>/dev/null || echo "${TMPDIR:-/tmp}/"
}

own_temp_drop() { rm -rf "$own_temp_folder" "$own_temp_caches" 2>/dev/null || true; }

own_temp() {
    local root caches slot holder mine=""
    root="$(own_temp_root TEMP)"; caches="$(own_temp_root CACHE)"
    for slot in 1 2 3 4 5 6 7 8; do
        own_temp_folder="${root}brt-s$slot"; own_temp_caches="${caches}brt-s$slot"
        holder="$(cat "$own_temp_folder/held-by" 2>/dev/null || true)"
        if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then continue; fi
        own_temp_drop
        [ -z "$mine" ] || continue
        mkdir -p -m 700 "$own_temp_folder" "$own_temp_caches" && echo $$ > "$own_temp_folder/held-by" || exit 1
        mine=$slot
    done
    [ -n "$mine" ] || { echo "own-temp.sh: eight scripts are running already" >&2; exit 1; }
    own_temp_folder="${root}brt-s$mine"; own_temp_caches="${caches}brt-s$mine"
    trap own_temp_drop EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    export TMPDIR="$own_temp_folder/" DIRHELPER_USER_DIR_SUFFIX="brt-s$mine"
}
