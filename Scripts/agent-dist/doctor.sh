#!/bin/bash
# What this copy has and what it lacks. Changes nothing.
set -uo pipefail

dir="$(cd "$(dirname "$0")/.." && pwd)"
bad=0
ok() { echo "ok    $1"; }
no() { echo "FAIL  $1"; bad=$((bad + 1)); }
note() { echo "note  $1"; }

[ -x "$dir/bin/byteripper-server" ] && ok "server binary" || no "bin/byteripper-server is missing"
[ -x "$dir/bin/byteripper-cas" ] && ok "store tool" || no "bin/byteripper-cas is missing"
# Without its resource bundles the server stops at its start or in the middle of a call.
bundles="$(sed -n 's/^bundles: *//p' "$dir/VERSION" 2>/dev/null)"
if [ -z "$bundles" ]; then
    no "VERSION names no resource bundles: this package was made without them"
else
    for bundle in $bundles; do
        [ -d "$dir/bin/$bundle" ] && ok "resource bundle: $bundle" || no "bin/$bundle is missing"
    done
fi
[ -f "$dir/ghidra/owner/Owner.java" ] && ok "Ghidra scripts: owner/" || no "ghidra/owner/Owner.java is missing"
[ -f "$dir/ghidra/scripts/ApplyUefi.java" ] && ok "Ghidra scripts: scripts/" || no "ghidra/scripts/ApplyUefi.java is missing"
[ -f "$dir/skills/ghidra-review/SKILL.md" ] && ok "common review rules" || no "skills/ghidra-review/SKILL.md is missing"
[ -f "$dir/skills/ghidra-uefi/SKILL.md" ] && ok "skill" || no "skills/ghidra-uefi/SKILL.md is missing"
[ -f "$dir/ghidra/scripts/ApplyItEc.java" ] && ok "Ghidra scripts: EC pass" || no "ghidra/scripts/ApplyItEc.java is missing"
[ -f "$dir/ghidra/scripts/ApplyIte8051.java" ] && ok "Ghidra scripts: 8051 EC pass" || no "ghidra/scripts/ApplyIte8051.java is missing"
[ -f "$dir/skills/ghidra-ec/SKILL.md" ] && ok "EC skill" || no "skills/ghidra-ec/SKILL.md is missing"
[ -f "$dir/skills/ghidra-ec/reference/it83xx-registers.tsv" ] && ok "EC register map" \
    || no "skills/ghidra-ec/reference/it83xx-registers.tsv is missing"
[ -f "$dir/skills/ghidra-ec/reference/it83xx-glossary.tsv" ] && ok "EC glossary" \
    || no "skills/ghidra-ec/reference/it83xx-glossary.tsv is missing"
[ -f "$dir/CLAUDE.md" ] && ok "agent instructions" || note "CLAUDE.md is missing"

source "$dir/scripts/common.sh"

# A copy with remote.env works with the server named there and starts none of
# its own: that server is asked, and this machine's Ghidra, JDK and settings
# are nothing to it.
if [ -f "$dir/remote.env" ]; then
    (remote_server) || { no "remote.env is incomplete"; echo "$bad problem(s)"; exit 1; }
    remote_server
    note "server: $BYTERIPPER_SERVER_URL (remote.env)"
    if [ ! -s "$BYTERIPPER_AGENT_TOKEN_FILE" ]; then
        no "no agent token in $BYTERIPPER_AGENT_TOKEN_FILE"
    else
        # An MCP client's first call: the server is up, takes this token, and
        # says which build it is. The token goes by the environment, not the
        # command line.
        if answer="$(BYTERIPPER_AGENT_TOKEN="$(head -1 "$BYTERIPPER_AGENT_TOKEN_FILE")" python3 -I - <<'PY'
import json, os, sys, urllib.error, urllib.request
body = {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
    "protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "doctor", "version": "1"}}}
request = urllib.request.Request(os.environ["BYTERIPPER_SERVER_URL"] + "/mcp", json.dumps(body).encode(), {
    "Authorization": "Bearer " + os.environ["BYTERIPPER_AGENT_TOKEN"],
    "Content-Type": "application/json", "Accept": "application/json, text/event-stream"})
try:
    text = urllib.request.urlopen(request, timeout=15).read().decode()
    lines = [l[5:] for l in text.splitlines() if l.startswith("data:")] or [text]
    info = json.loads(lines[-1])["result"]["serverInfo"]
    print(info["name"], info["version"])
except urllib.error.HTTPError as error:
    print("it refuses the agent token" if error.code in (401, 403) else f"/mcp answers {error.code}")
    sys.exit(1)
except Exception as error:
    print(f"it does not answer: {error}")
    sys.exit(1)
PY
        )"; then
            ok "the server answers and takes the agent token: $answer"
        else
            no "$BYTERIPPER_SERVER_URL: $answer"
        fi
    fi
    note "console: $BYTERIPPER_SERVER_URL/admin"
    [ "$bad" -eq 0 ] && echo "ready" || echo "$bad problem(s)"
    exit "$([ "$bad" -eq 0 ] && echo 0 || echo 1)"
fi

ghidra="${GHIDRA_HOME:-}"
if [ -z "$ghidra" ]; then
    ghidra="$(ls -d "$HOME"/Projects/ghidra/ghidra_* 2>/dev/null | sort -V | tail -1 || true)"
fi
if [ -n "$ghidra" ] && [ -x "$ghidra/support/analyzeHeadless" ]; then
    ok "Ghidra: $ghidra"
else
    no "no Ghidra install found (set GHIDRA_HOME)"
fi
if jdk="$(/usr/libexec/java_home -v 25+ 2>/dev/null)"; then
    ok "JDK 25 or newer: $jdk"
else
    no "no JDK 25 or newer (Ghidra 12.2 needs it): install one, or set JAVA_HOME"
fi

support="$(support_for "$dir/var/support")"
tokens_file="$(tokens_file_for "$support")"
note "configuration: $(config_file)"
note "support: $support"

if [ -S "$support/mcp.sock" ]; then
    ok "server socket: $support/mcp.sock"
else
    note "the server is not running (scripts/start-server.sh)"
fi
if [ -f "$dir/var/port" ]; then
    note "console: http://127.0.0.1:$(cat "$dir/var/port")/admin"
fi
if [ -f "$dir/var/log/server.log" ]; then
    resolved="$(grep -o 'scripts [^;]*' "$dir/var/log/server.log" | tail -1 | cut -d' ' -f2- || true)"
    # The server resolves the symlink it was started through; compare the
    # folders themselves, not the two spellings of one path.
    physical="$(cd "$dir" && pwd -P)/ghidra/scripts"
    if [ "$resolved" = "$physical" ]; then
        ok "server reads the Ghidra scripts from this copy"
    elif [ -n "$resolved" ]; then
        no "the server reads the Ghidra scripts from $resolved, not $physical"
    fi
    server_ghidra="$(grep -o 'Ghidra [0-9.]* at [^;]*' "$dir/var/log/server.log" | tail -1 || true)"
    if [ -n "$server_ghidra" ]; then
        note "server: $server_ghidra"
        # Neither the folder's name nor the owner's jar tell a patched Ghidra from
        # a stock one, and a stock one prints other C: the compiled files do.
        server_home="${server_ghidra#* at }"
        if [ ! -f "$server_home/byteripper-language-patch" ]; then
            no "the server's Ghidra has no language patch: make a copy with scripts/make-patched-ghidra.sh and name it in ghidraHome"
        elif (cd "$server_home" && sed -n '2,$p' byteripper-language-patch | shasum -a 256 -c --status); then
            ok "language patch: $(head -1 "$server_home/byteripper-language-patch")"
        else
            no "the server's Ghidra was changed after its language patch: its compiled language no longer matches the marker"
        fi
        if [ ! -f "$server_home/byteripper-decompiler-patch" ]; then
            no "the server's Ghidra has no decompiler patch: make a copy with scripts/make-patched-ghidra.sh and name it in ghidraHome"
        elif (cd "$server_home" && sed -n '2,$p' byteripper-decompiler-patch | shasum -a 256 -c --status); then
            ok "decompiler patch: $(head -1 "$server_home/byteripper-decompiler-patch")"
        else
            no "the server's Ghidra was changed after its decompiler patch: its decompiler no longer matches the marker"
        fi
    fi
fi
note "tokens: $tokens_file"
if [ -f "$tokens_file" ] || [ -f "$(dirname "$tokens_file")/server.db" ]; then
    "$dir/bin/byteripper-server" token list --tokens "$tokens_file" 2>&1 | sed 's/^/      /'
else
    note "no tokens yet ($tokens_file); the first start makes one"
fi

[ "$bad" -eq 0 ] && echo "ready" || echo "$bad problem(s)"
exit "$([ "$bad" -eq 0 ] && echo 0 || echo 1)"
