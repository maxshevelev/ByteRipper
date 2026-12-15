#!/bin/bash
# Points an agent's client at the analysis server and opens a Claude Code
# session here. Everything else the session sees — the skills — is this
# folder's, not a repository's.
#
# Two roads:
#   - this copy's own server (the default): started if it is not up, and
#     reached over its MCP socket through `bin/byteripper-server relay`;
#   - a server elsewhere — a container, another machine — when `remote.env`
#     here names it (see README.md): reached over its /mcp with an agent
#     token, and no server of this copy's is started.
set -euo pipefail

dir="$(cd "$(dirname "$0")/.." && pwd)"
source "$dir/scripts/common.sh"

# The store's command line and the Ghidra scripts, wherever the skill's Python
# and the server look for them.
export BYTERIPPER_CAS="$dir/bin/byteripper-cas"
export BYTERIPPER_GHIDRA_SCRIPTS="$dir/ghidra"

if remote_server; then
    if [ ! -r "$BYTERIPPER_AGENT_TOKEN_FILE" ]; then
        echo "agent.sh: no agent token at $BYTERIPPER_AGENT_TOKEN_FILE (remote.env names it)" >&2
        exit 1
    fi
    if ! curl -s -o /dev/null -m 5 "$BYTERIPPER_SERVER_URL/admin/login"; then
        echo "agent.sh: the server does not answer at $BYTERIPPER_SERVER_URL" >&2
        exit 1
    fi
    # The token stays out of .mcp.json: the file names the variable, and the
    # session gets the value from this script's environment.
    BYTERIPPER_AGENT_TOKEN="$(tr -d '\n' < "$BYTERIPPER_AGENT_TOKEN_FILE")"
    export BYTERIPPER_AGENT_TOKEN
    cat > "$dir/.mcp.json" <<JSON
{
  "mcpServers": {
    "byteripper-server": {
      "type": "http",
      "url": "$BYTERIPPER_SERVER_URL/mcp",
      "headers": { "Authorization": "Bearer \${BYTERIPPER_AGENT_TOKEN}" }
    }
  }
}
JSON
else
    "$dir/scripts/start-server.sh"
    support="$(support_for "$dir/var/support")"
    socket="$support/mcp.sock"
    export BYTERIPPER_SERVER_SOCKET="$socket"
    cat > "$dir/.mcp.json" <<JSON
{
  "mcpServers": {
    "byteripper-server": {
      "command": "$dir/bin/byteripper-server",
      "args": ["relay", "--mcp-socket", "$socket"]
    }
  }
}
JSON
fi

cd "$dir"
exec claude "$@"
