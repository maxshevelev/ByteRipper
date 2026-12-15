# ByteRipper analysis install

This folder is a self-contained ByteRipper analysis server and the skill that
reviews firmware modules with it. Everything it keeps — the code store, the
modules' kept Ghidra projects, the documents and their uploads, the tokens, the
MCP socket — is under `var/` here, unless `~/.byteripper-server.json` names
another place: the config file wins, and a server pointed at the app's folders
keeps its projects and store there, not in `var/`. No path points at another
install or at a repository.

When `remote.env` is here, the server runs elsewhere — in a container or on
another machine, at the `BYTERIPPER_SERVER_URL` it names — and keeps
everything there. This folder then holds the skills and the session only, and
starts no server of its own.

## The tools

The session's MCP server `byteripper-server` is `bin/byteripper-server relay`,
which speaks to the running server over `var/support/mcp.sock` — or, with
`remote.env`, that server's `/mcp` over HTTP with the agent token. It carries:

- `documents`, `read`, `find_bytes` — the dumps this server holds;
- `uefi_tree`, `uefi_find`, `uefi_node`, `uefi_node_data` — a firmware image's
  structure, down to the PE32 and TE images inside compressed sections;
- `ghidra_create` and the `ghidra_` review tools — the decompiled C, names,
  signatures, types, comments, the module description, `ghidra_publish`;
- `code_modules`, `code_query` — the stored analyses, readable without Ghidra.

A module is named by the SHA-256 of its bytes; `ghidra_create` takes its image
`node` and `document`, and the server sends the bytes.

## The skills

`skills/ghidra-review/SKILL.md` is the review discipline, whatever the module:
opening it, what a review makes of the code, with `reference/` for the tools,
the description, the registry and the store. Read it before the first review;
`/ghidra-review` loads it. Then read the rules of the module's kind:
`skills/ghidra-uefi/SKILL.md` (`/ghidra-uefi`) for a PE32 or TE image,
`skills/ghidra-ec/SKILL.md` (`/ghidra-ec`) for an EC firmware.

## The server

- `scripts/start-server.sh` brings it up, `scripts/stop-server.sh` takes it
  down, `scripts/restart-server.sh` does both, `scripts/doctor.sh` says what is
  missing. `scripts/agent.sh` does the first, writes `.mcp.json` with this
  folder's absolute paths and starts a Claude Code session here.
- The console is `http://127.0.0.1:<port>/admin` (the port is in `var/port`);
  its token is `var/admin-token.txt`. With `remote.env` it is
  `<BYTERIPPER_SERVER_URL>/admin`, and of the scripts only `doctor.sh` and `agent.sh`
  apply.
- Ghidra is not shipped. `GHIDRA_HOME` names an install; otherwise the newest
  `~/Projects/ghidra/ghidra_*` is used. A JDK is needed for the owner.
- A dump is uploaded in the console (Documents ▸ Add a dump); the server opens
  no folder of dumps.

## Rules

- Never point this server at another install's folders, and never run two
  servers on the same `var/`. With `remote.env`, never start one here at all:
  it would keep a second, diverging store.
- `var/` is the analyses themselves: do not delete it, and do not edit files
  in it by hand — a review's changes arrive through `ghidra_publish`.
- What the person asks about a module is answered from the tools, not from
  memory of another dump.
