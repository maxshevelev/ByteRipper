# Installing the analysis server

`byteripper-server` is a headless ByteRipper: it holds dumps and reads their
structure, hosts the kept Ghidra projects of the modules reviewed in them,
keeps the analyses in a code store, and speaks MCP to an agent — the same
`uefi_`, `code_` and `ghidra_` tools the app gives one, and the review skill
that knows what to do with them.

It is installed as one folder that carries everything it needs except Ghidra
and a JDK. Nothing in that folder points at this repository or at the app's
own data.

On a hosted Linux machine it runs as a Docker image with Ghidra and the JDK
inside instead: `Scripts/hosting/README.md`.

## What you need

- macOS 14 or later, on the Mac that runs the analyses;
- **Ghidra 12.2 or newer**, unzipped anywhere. 12.2 is the oldest this build
  runs on and is refused by name below it; the version is part of an
  analysis's key, so another version reads the old analyses and writes new
  ones beside them. The server runs on a copy of it with the x86 language
  patched, made once by `scripts/make-patched-ghidra.sh <stock home> <new
  folder>` and named in `ghidraHome`; the stock install stays as it was. Keep
  the copy outside the folder that holds the stock install, since the newest
  `ghidra_*` found there is the default;
- **a JDK 25 or newer** — the one `/usr/libexec/java_home -v 25+` answers, or
  `JAVA_HOME`. Ghidra 12.2 runs on no older one, and it compiles the owner;
- **network access once**: on the first module opened, EDK2's headers (about
  10 MB) and the GUID catalogue are fetched into
  `~/Library/Application Support/ByteRipper/Ghidra`, and the type archives are
  built there in about a minute. A machine that cannot reach GitHub copies that
  folder from one that can;
- to build the folder: Xcode or its command line tools (`swift`).

## Build it

From a checkout of this repository:

```bash
Scripts/make-agent-dist.sh
```

It builds `byteripper-server` and `byteripper-cas` in release, stages the
folder as `dist/byteripper-analysis-<version>/`, and writes a tarball beside
it. Only one build is kept: an earlier folder and tarball in the output folder
are removed once the new one is written — after a successful build, so a
failure leaves the last good copy. `dist/byteripper-analysis.tgz` is a symlink
that always names the newest tarball, whatever its version: that is the file to
hand out. The binaries are built for the architecture of the Mac that builds
them — build on an Apple-silicon Mac for Apple-silicon Macs.

## Install it

```bash
mkdir -p ~/ByteRipperAnalysis
tar -xzf byteripper-analysis-<version>.tar.gz -C ~/ByteRipperAnalysis
cd ~/ByteRipperAnalysis/byteripper-analysis-<version>
./scripts/doctor.sh
```

`doctor.sh` changes nothing: it says whether the folder is complete, whether
Ghidra and a JDK are found, whether the server is up, and where it reads its
Ghidra scripts from. In a folder with `remote.env` it asks the server named
there instead: whether it answers, takes the agent token, and which build it
is. Everything else in the guide assumes you are in this
folder.

```
bin/            byteripper-server, byteripper-cas
ghidra/         the Ghidra scripts the server compiles and runs
skills/         the review skill the agent reads
scripts/        start-server, stop-server, agent, doctor
var/            everything this copy keeps (empty until it runs)
README.md       the short card of this folder
INSTALL.md      this file
VERSION         what was built, from which commit
```

## First start

```bash
./scripts/start-server.sh
```

It makes the install's admin token on the first run, starts the server in the
background and waits for its socket. The first free port from 8765 is taken
(the app's own server usually has 8765) and written to `var/port`; the console
answers at `http://127.0.0.1:<port>/admin`, and its token is in
`var/admin-token.txt`.

Upload a dump in the console: Documents ▸ Add a dump, then choose the file or
drop it there. The agent's tools see what the console has open.

```bash
./scripts/doctor.sh       # now says the server is up and reads var/.../ghidra/scripts
./scripts/restart-server.sh   # stop, then start — after a configuration change
./scripts/stop-server.sh
```

`stop-server.sh` stops the server. The owners it started — one Ghidra process
per module being reviewed — are processes of their own: each saves and exits
after `--idle` seconds without a call (30 minutes by default), and a restarted
server reuses one that is still running. Neither script removes anything from
`var/`.

## An agent session

```bash
./scripts/agent.sh
```

starts the server if it is not up, writes `.mcp.json` with this folder's
absolute paths, and opens a Claude Code session in the folder. With a server
elsewhere — in Docker, on another machine — a `remote.env` in the folder names
it, and the session goes to that server's `/mcp` instead (`README.md`, "With a
server elsewhere"). The session
finds:

- the MCP server `byteripper-server` — the tools listed at the top of the
  session. Claude asks once whether to use a project's MCP server; say yes;
- the skill `skills/ghidra-review/SKILL.md`, which `/ghidra-review` loads: how a
  module is opened and reviewed, whatever its kind; and the rules of one kind,
  `/ghidra-uefi` for a UEFI module and `/ghidra-ec` for an EC firmware;
- `CLAUDE.md`, which tells the agent what this folder is and that `var/` is
  its data.

Any other MCP client is configured the same way, with the same command:

```bash
<span>/bin/byteripper-server relay --mcp-socket <span>/var/support/mcp.sock
```

## Where everything is

Everything the copy keeps is inside `var/`, and backing the copy up means
backing up `var/`:

```
var/store/      the code store: artifacts, analyses, reviews, descriptions
var/projects/   the kept Ghidra project of each module, when `projects` names it
var/support/    server.db, server-backup.db, documents.json, Uploads/, mcp.sock
var/log/        server.log
var/port        the console's port, as last started
```

The folder of the kept projects is what `projects` names (below). Without that key it
is `~/Library/Application Support/ByteRipper/GhidraProjects`, outside `var/`, and it
goes in the backup all the same. A published revision does not refer to its project and
is read without it, but no review can go on without one: a module whose project is lost
stays a product without its source, and a new project starts the review from the
beginning. Keep the projects and the store together.

Three caches live outside it, shared by every copy on the Mac: the EDK2 type
archives (`~/Library/Application Support/ByteRipper/Ghidra`), the compiled
owner (`~/Library/Caches/ByteRipper/ghidra-owner`), and nothing else. They can
be deleted at any time; the next run rebuilds them.

## Configuration

The server reads **`~/.byteripper-server.json`** — a file you make in your home
folder, by hand or with an editor — every time it starts, and reads it before
any flag on the line. A flag still wins, so no file can stand in the way of a
command you type. (`--config <file>` names another file, `--no-config` reads
none.) Each key is a flag without its `--`:

```json
{
  "support": "~/ByteRipperAnalysis/byteripper-analysis-<version>/var/support",
  "store": "~/ByteRipperAnalysis/byteripper-analysis-<version>/var/store",
  "projects": "~/ByteRipperAnalysis/byteripper-analysis-<version>/var/projects",
  "ghidraHome": "~/Projects/ghidra/ghidra_12.2_PUBLIC",
  "listen": ["127.0.0.1:8765"],
  "idle": 1800,
  "maxOpenBytes": "1 GiB"
}
```

| key | what it is |
|---|---|
| `support` | the server's own folder: tokens, sessions, socket, documents, uploads, the client token |
| `store` | the code store's directory |
| `projects` | the kept Ghidra projects' folder |
| `ghidraHome` | the Ghidra install; `GHIDRA_HOME`, else the newest `ghidra_*` in `~/Projects/ghidra`, `~/ghidra`, `/Applications`, `/opt` |
| `ghidraScripts` | the folder of the Ghidra scripts, if not the `ghidra/` beside the binary |
| `tokens`, `mcpSocket` | files, when they are not inside `support` |
| `listen` | `host:port` addresses to serve the console on |
| `serverName` | names the console answers under besides the addresses — a name or a list of names (`serverNames` is accepted too) |
| `idle` | seconds an owner waits before it saves and exits |
| `maxDocuments`, `maxOpenBytes`, `maxUploadBytes` | limits: a count, and byte counts as numbers or `"512 MiB"` |
| `remoteMCP` | `true` serves `/mcp` to other machines too; without it, this machine only |

`byteripper-server --config <file>` reads another file, `--no-config` reads
none. A key the server does not know is refused with its name rather than
dropped, and `--help` lists every flag. `listen` is a list:
what the file names is kept and a flag on the line adds to it, so the
launchers' own `--listen 127.0.0.1:<port>` does not take the tailnet address
away. A `tokens` or `mcpSocket` named in the file survives the launchers'
`--support` — a server that shares the app's tokens names that file here —
and the client-token check follows the tokens file. `--tokens` on the line
wins over all of it.

A path in the file may be written with `~`, and a relative one is read from the
folder the file is in, not from wherever the server was started. `idle` is a
whole number of seconds, 0 or more; `maxDocuments` is a count, 1 or more; a
size is a number of bytes or `"512 MiB"`. A setting of the wrong shape is
refused with its key and the file's line.

A configuration may also put the copy on the app's own folders: `support`,
`store` and `projects` name them, and the launchers pass their own only when
the file names none. A copy set that way serves the store and the kept
projects the app uses, opens the documents its `documents.json` already lists,
and listens on the same `mcp.sock` — so an agent on this Mac reaches it through
the connection it already has. Only one server may run on those folders at a
time: stop the app's before starting the copy's, and the other way round.

## One server, several Macs

The server serves the store and the console on `--listen` addresses, each
behind a token; the app on another Mac reaches it from **Settings ▸ Code
Analysis**. Make a token per Mac:

```bash
bin/byteripper-server token add --name bench-imac --preset app --tokens var/support/tokens.json
```

The secret is shown once; every address needs one, loopback included.

An agent reaches the same tools at `/mcp`, with a token of the `agent` preset.
No other token gets in, an admin token included. `/mcp` answers this machine
only until `"remoteMCP": true` in the configuration (or `--remote-mcp`) opens it
to the network — the console listening on the LAN does not:

```bash
bin/byteripper-server token add --name ec-manager --preset agent --tokens var/support/tokens.json
claude mcp add --transport http byteripper https://<server>/mcp --header "Authorization: Bearer <secret>"
```

A module it takes into work is held by the token's name. A Ghidra call can take
minutes and is answered when it is done: a proxy in front of the server must let
a request run that long.

## Updating

Untar a new copy and keep its `var/`, or replace `bin/`, `ghidra/`, `skills/`
and `scripts/` in place and leave `var/` alone. The store and the projects
carry the reviews; a newer server reads what an older one wrote. The one thing
not to do is run two servers on the same `var/`.

The console alone can be updated without a restart: its files are read on
every request from `bin/ByteRipperServer_ServerConsole.bundle/Console/`.
Replace that folder from the new copy and reload the page; the server and the
reviews in work are not touched. A console that needs a new `/admin/api` call
still comes with a new server.

## When something is wrong

- **`no Ghidra found`** — name it: `--ghidra-home /path/ghidra_12.2_PUBLIC`,
  or set `GHIDRA_HOME`. The folder must hold `support/analyzeHeadless`.
- **`no JDK 25 or newer`** — install one, or set `JAVA_HOME` to it.
- **`the owner's source is missing`** — the copy's `ghidra/owner/` is not
  where the server looked; the line above it in `var/log/server.log` says
  which folder it read. `doctor.sh` compares that with the copy's own.
- **`Address already in use`** — another server has the port. The launchers
  pick a free one from 8765; a hand-started server needs
  `--listen 127.0.0.1:<port>` or `BYTERIPPER_PORT`.
- **The agent's tools connect but see no dump** — a dump is uploaded in the
  console (Documents ▸ Add a dump: choose a file or drop it there);
  `documents` lists what is open.
- **The first module opened stalls** — it is fetching EDK2 and building the
  type archives; `var/log/server.log` and the console's activity say so. On a
  machine with no network, copy
  `~/Library/Application Support/ByteRipper/Ghidra` from one that has it.
- **`Address already in use`** — an address the file lists is taken: remove
  that line from `listen`, or free the port. The launcher's own address is
  picked free from 8765; the file's are bound as written.
- **`Permission denied` on a script or a binary** — the copy came through
  something that does not keep the executable bit (a file taken from a web
  view, a drive formatted without file modes). Put it back once:
  `chmod 755 bin/* scripts/*.sh`.
- **A token is refused** — the secret goes into the client once, and is shown
  once; `token list` says what a file holds, `token rotate` replaces a secret
  without revoking the name.

## Removing it

`scripts/stop-server.sh`, then delete the folder. An owner still running saves
and exits by itself after its idle period. `var/` holds the analyses and the
reviews — remove it only when they are not wanted, or move it into another copy
first.
