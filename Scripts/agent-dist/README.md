# ByteRipper analysis

A firmware analysis server and the Ghidra review skill, in one folder. It is
independent of the ByteRipper app and of any source checkout: install it
anywhere and start an agent session in it.

## What you need

- macOS 14 or later;
- Ghidra 12.2 and JDK 25 (12.2 runs on no older JDK) — `GHIDRA_HOME` or
  `ghidraHome` names the install, or the newest `~/Projects/ghidra/ghidra_*` is
  used; the Ghidra version is part of every analysis's recipe, so a new one
  makes new analyses beside the old;
- a copy of that Ghidra with the x86 language patched, made once by
  `scripts/make-patched-ghidra.sh <stock home> <new folder>` and named in
  `ghidraHome`; the doctor checks it;
- network access on the first module opened: EDK2's headers are fetched once
  into `~/Library/Application Support/ByteRipper/Ghidra`.

## Start

```bash
./scripts/agent.sh          # the server, then a Claude Code session here
```

If that answers `Permission denied`, the copy lost its executable bit on the
way here (a file taken from a web view, a drive without file modes):
`chmod 755 bin/* scripts/*.sh` once.

Or, by hand:

```bash
./scripts/start-server.sh   # idempotent; makes the console token on first start
./scripts/stop-server.sh
./scripts/restart-server.sh # stop, then start — after a configuration change
./scripts/doctor.sh         # what is there, what is missing
```

On the first start the server's admin token is made and its secret written to
`var/admin-token.txt`.

The console is at `http://127.0.0.1:<port>/admin` — the first free port from
8765, written to `var/port`, or `BYTERIPPER_PORT`. The
first time it asks for the token in `var/admin-token.txt` and makes your account
with it; from then on you sign in with your login and password. Upload a dump there — choose the file or drop it on
Documents ▸ Add a dump — and the agent's tools see it.

## With a server elsewhere

When the server runs somewhere else — in Docker (`Scripts/hosting` in the
repository), on another machine — this folder needs only its skills and a
session. Write `remote.env` beside `scripts/`:

```
BYTERIPPER_SERVER_URL=http://analysis-host:8780
BYTERIPPER_AGENT_TOKEN_FILE=~/ByteRipperDocker/agent-token.txt
```

The token is one with the `agent` right, made in that server's console by a
user at the level Review.
`scripts/agent.sh` then checks the server answers and opens the session on its
`/mcp`; the token goes into the session's environment, never into
`.mcp.json`. `start-server.sh` refuses to start this copy's own server while
`remote.env` is there, and `var/` is not used.

## Configuration

The server reads **`~/.byteripper-server.json`** — a file you make in your home
folder — every time it starts. A flag on the command line still wins over it,
so nothing in the file stands in the way of what you type.

```json
{
  "ghidraHome": "~/Projects/ghidra-patched/ghidra_12.2_PUBLIC",
  "listen": ["127.0.0.1:8765"],
  "idle": 1800
}
```

Every flag of `byteripper-server --help` is a key without its `--`: `support`,
`store`, `projects`, `ghidraHome`, `ghidraScripts`, `tokens`,
`mcpSocket`, `listen`, `serverName`, `idle`, `maxDocuments`, `maxOpenBytes`,
`maxUploadBytes`. Paths are strings (`~` is expanded, and a relative one is
read from the file's folder), lists are arrays, sizes
are numbers or `"512 MiB"`, and `serverName` is a name or a list of names;
`idle` is whole seconds, 0 or more, and `maxDocuments` a count, 1 or more.
`listen` is a list a flag adds to:
the launchers' `--listen 127.0.0.1:<port>` does not drop the tailnet address
the file names. A `tokens` (or `mcpSocket`) in the file outlives the
launchers' `--support`: it keeps the store's credentials where the app keeps
them, and `--tokens` on the line still wins. `support`, `store` and `projects`
in the file put this copy on another set of folders — the app's, say — and the
launchers then leave those flags out; only one server may run on them at a
time. `--config <file>` names another
file and `--no-config` reads none; a key the server does not know is refused
with its name — and a close one is suggested — never ignored. `INSTALL.md` has
the table and an example that keeps a copy self-contained.

## What is where

```
bin/            byteripper-server, byteripper-cas
ghidra/         the Ghidra scripts the server compiles and runs
skills/         the review skill the agent reads (SKILL.md, reference/)
scripts/        start-server, stop-server, restart-server, agent, doctor
var/            everything this install keeps: store, projects, support, log
remote.env      a server elsewhere, when there is one (you write it)
CLAUDE.md       what the agent is told about this folder
VERSION         what was built, from which commit
```

## Upgrading

Untar a new copy beside this one and keep its `var/` — or replace `bin/`,
`ghidra/`, `skills/` and `scripts/` in place and leave `var/` alone. The store
and the kept projects carry the reviews; a newer server reads them as they are.

The full guide — requirements, building from the repository, configuration,
troubleshooting — is `INSTALL.md` beside this file.
