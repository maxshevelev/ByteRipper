# What start-server.sh, stop-server.sh and doctor.sh share. Sourced, not run.

# The configuration file the server reads unless told otherwise.
config_file() {
    printf '%s\n' "${BYTERIPPER_CONFIG:-$HOME/.byteripper-server.json}"
}

# A string setting of the configuration file, or nothing: `config_value store`.
# Keys are tried in order, so `config_value serverName serverNames` answers
# with whichever the file uses.
config_value() {
    local config
    config="$(config_file)"
    [ -f "$config" ] || return 0
    python3 -c 'import json, sys
try:
    settings = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
for key in sys.argv[2:]:
    value = settings.get(key)
    if isinstance(value, str) and value:
        print(value)
        break' "$config" "$@" 2>/dev/null || true
}

# The tokens file the server will use: the `tokens` the configuration names —
# a flag on the line wins over the file, but the launchers pass none — else
# tokens.json in the support folder they pass with --support.
tokens_file_for() {
    local support="$1" named
    named="$(config_value tokens)"
    case "$named" in
        "~/"*) named="$HOME/${named#\~/}" ;;
    esac
    if [ -n "$named" ]; then printf '%s\n' "$named"; else printf '%s\n' "$support/tokens.json"; fi
}

# The support folder the server will use: the `support` the configuration
# names — resolved the way the server resolves it, `~` expanded and a relative
# one from the file's folder — else the copy's own var/support.
support_for() {
    local fallback="$1" named
    named="$(config_value support)"
    if [ -z "$named" ]; then
        printf '%s\n' "$fallback"
        return
    fi
    case "$named" in
        "~/"*) named="$HOME/${named#\~/}" ;;
        /*) ;;
        *) named="$(cd "$(dirname "$(config_file)")" && pwd)/$named" ;;
    esac
    printf '%s\n' "$named"
}

# Whether this copy works with a server elsewhere: `remote.env` beside
# scripts/ names it with BYTERIPPER_SERVER_URL and the agent token's file with
# BYTERIPPER_AGENT_TOKEN_FILE (`~` allowed). Sets both when it does; a copy
# with such a file starts no server of its own.
remote_server() {
    local file line key value
    file="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/remote.env"
    [ -f "$file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue ;; esac
        key="${line%%=*}"; value="${line#*=}"
        case "$value" in "~/"*) value="$HOME/${value#\~/}" ;; esac
        case "$key" in
            BYTERIPPER_SERVER_URL) BYTERIPPER_SERVER_URL="${value%/}" ;;
            BYTERIPPER_AGENT_TOKEN_FILE) BYTERIPPER_AGENT_TOKEN_FILE="$value" ;;
        esac
    done < "$file"
    if [ -z "${BYTERIPPER_SERVER_URL:-}" ] || [ -z "${BYTERIPPER_AGENT_TOKEN_FILE:-}" ]; then
        echo "remote.env needs BYTERIPPER_SERVER_URL and BYTERIPPER_AGENT_TOKEN_FILE" >&2
        exit 1
    fi
    export BYTERIPPER_SERVER_URL BYTERIPPER_AGENT_TOKEN_FILE
}
