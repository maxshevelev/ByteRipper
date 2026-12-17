#!/bin/bash
# Starts the analysis server in the container. Everything it keeps is in /data:
#
#   /data/store      the analysis store: revisions, reviews, registries, types
#   /data/projects   the modules' kept Ghidra projects
#   /data/support    server.db (accounts, tokens, sessions), documents.json,
#                    Uploads/
#   /data/home       the server's home: the EDK2 and type-archive cache, the
#                    owner's compiled jar, the trash
#   /data/config.json  optional: the server's settings (limits, idle, …); the
#                    folders, the address and /mcp are this script's
#
# The first start makes the admin token and writes it to /data/admin-token.txt,
# readable by the folder's owner only.
#
# BYTERIPPER_DOMAIN: the name, or names separated by commas, browsers reach the
# console under — the HTTPS proxy's domain. Without it the console answers only
# under the container's own addresses.
set -euo pipefail

data=/data
user=byteripper
export HOME="$data/home"

mkdir -p "$data/store" "$data/projects" "$data/support" "$HOME"
if [ "$(id -u)" = 0 ]; then
    # Data copied from another machine arrives owned by someone else.
    if [ "$(stat -c %U "$data/support")" != "$user" ] || [ "$(stat -c %U "$data")" != "$user" ]; then
        chown -R "$user:$user" "$data"
    fi
    run=(setpriv --reuid="$user" --regid="$user" --init-groups --)
else
    run=()
fi

tokens="$data/support/tokens.json"
if [ ! -f "$tokens" ] && [ ! -f "$data/support/server.db" ]; then
    echo "first start: making the admin token in $data/admin-token.txt"
    secret="$("${run[@]}" byteripper-server token add --no-config --name admin --rights admin --tokens "$tokens")"
    ( umask 077; printf '%s\n' "$secret" | head -1 > "$data/admin-token.txt" )
    [ "$(id -u)" != 0 ] || chown "$user:$user" "$data/admin-token.txt"
    unset secret
fi

args=(--listen 0.0.0.0:8765
      --support "$data/support" --store "$data/store" --projects "$data/projects"
      --ghidra-home "${GHIDRA_HOME:-/opt/ghidra}"
      # In the container, not in /data: on a Mac's folder a socket left by a
      # server that died could not be bound again.
      --mcp-socket /tmp/byteripper/mcp.sock
      # Every request comes through the proxy, from another address than this
      # machine's: /mcp still needs an agent token.
      --remote-mcp)
if [ -f "$data/config.json" ]; then args+=(--config "$data/config.json"); else args+=(--no-config); fi
IFS=',' read -r -a names <<< "${BYTERIPPER_DOMAIN:-}"
for name in "${names[@]}"; do
    name="${name// /}"
    [ -z "$name" ] || args+=(--server-name "$name")
done

cat /opt/byteripper/VERSION
# Not exec'd: a stop signal goes to the server alone, and the Ghidra owners it
# started would be killed with the container before writing their programs
# out. Each process of the server's user is told to stop, and waited for.
"${run[@]}" byteripper-server "${args[@]}" &
server=$!
# The server's user's processes but this script, which runs as that user when
# the container is not started as root.
theirs() { pgrep -u "$user" | grep -vx "$$" || true; }
stop() {
    echo "stopping: the server and its Ghidra owners write their work out"
    theirs | xargs -r kill -TERM 2>/dev/null || true
    while [ -n "$(theirs)" ]; do sleep 1; done
    echo "stopped"
    exit 0
}
trap stop TERM INT
wait "$server"
status=$?
# The server ended by itself: its owners are not left running without it.
theirs | xargs -r kill -TERM 2>/dev/null || true
exit "$status"
