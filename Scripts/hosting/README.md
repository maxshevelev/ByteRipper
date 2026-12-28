# The analysis server on a hosted machine

One image holds the server, Ghidra 12.2 with the repository's patches, and a
JDK. Everything the server keeps lives in one folder of the host, mounted at
`/data`: the image is replaced whole on every update, the folder stays.

| In `/data` | What it is |
|---|---|
| `store/` | the analysis store: published revisions, reviews, descriptions, the function and GUID registries, the shared types |
| `projects/` | the modules' kept Ghidra projects, with their leases |
| `support/` | `server.db` with the accounts, tokens and console sessions, `documents.json`, `Uploads/` with the uploaded dumps, `Logs/` with the server's log |
| `home/` | the server's cache: EDK2 at the pinned tag, the type archives, the owner's compiled jar. Rebuilt when lost, at the cost of a download and a few minutes |
| `config.json` | optional: the server's settings — `idle`, `maxDocuments`, `maxOpenBytes`, `maxUploadBytes` (`INSTALL.md`). The folders, the address and `/mcp` are the container's |
| `admin-token.txt` | the first admin token, written on the first start |

`store/`, `projects/` and `support/` are the work of every review: back them up
off the host. Of the database in `support/` the copy to restore is
`server-backup.db`, renewed every hour: `server.db` itself, taken from a running
server, may be caught in the middle of a write.

## Requirements

- x86_64 Linux with Docker Engine 28 or later and the compose plugin.
- A domain name pointing at the host; ports 80 and 443 open (Let's Encrypt).
- Memory: about 1 GB for the server and up to 1.5 GB for each module open at
  once (Ghidra's heap is capped at 4 GB). 16 GB serves several reviews at a
  time; 32 GB, ten or more.

## Build and carry

On a machine with the repository and Docker (an Apple-silicon Mac builds for
amd64 under emulation, slowly):

The build keeps what it compiles and downloads in a work folder, which may be on
any disk and takes about 15 GB; the next build compiles only what changed. The
folder holds `toolchain`, a Swift release for Ubuntu 24.04 unpacked from
swift.org. Name it once for the clone, or with `--work` on a call:

```bash
git config byteripper.linuxWork "/path/to/the/work folder"
```

The compiler runs in a container that takes at most 8 GB of memory
(`BUILD_MEMORY`), so a server on the same Docker keeps running. The image is a
base — Ubuntu, a JDK, the patched Ghidra, rebuilt when the patches change — and
the server's files over it.

```bash
Scripts/hosting/build-image.sh --save byteripper-server.tar.gz
scp byteripper-server.tar.gz Scripts/hosting/compose.yaml Scripts/hosting/compose.open.yaml Scripts/hosting/Caddyfile host:/opt/byteripper/
ssh host 'gunzip -c /opt/byteripper/byteripper-server.tar.gz | docker load'
```

## First start

```bash
sudo mkdir -p /srv/byteripper
cd /opt/byteripper
BYTERIPPER_DOMAIN=analysis.example.org BYTERIPPER_DATA=/srv/byteripper \
    docker compose -f compose.yaml -f compose.open.yaml up -d
sudo cat /srv/byteripper/admin-token.txt
```

`compose.open.yaml` lets the server fetch EDK2 and the GUID list for its first
module. Once that is analysed, `docker compose up -d` closes its network (see
"The network").

Open `https://analysis.example.org/admin`, and make the first
administrator's account with the token: the console asks for it once, and from
then on is opened by login and password. Delete `admin-token.txt` once the token
is kept somewhere safe.

Under **Users** an administrator makes the other accounts, each with a temporary
password. Under **My tokens** everybody makes the tokens of their own clients:
`app` for a Mac's ByteRipper, `agent` for an agent's MCP at
`https://analysis.example.org/mcp`. An account that may not review makes tokens
that only read: its agents get the published analyses and no tool that writes.

A lost administrator's password is set again on the host:

```bash
docker compose exec -u byteripper byteripper \
    byteripper-server account password <login> --no-config --support /data/support
```

Keep the two variables in `/opt/byteripper/.env` instead of the command line:

```
BYTERIPPER_DOMAIN=analysis.example.org
BYTERIPPER_DATA=/srv/byteripper
```

## On this machine, without the proxy

`compose.local.yaml` runs the server alone, on `http://localhost:8780`
(`BYTERIPPER_PORT` picks another port), reachable from this machine only:

```bash
BYTERIPPER_DATA=~/ByteRipperDocker docker compose -f compose.local.yaml up -d
```

The console is `http://localhost:8780/admin`, an agent's MCP
`http://localhost:8780/mcp`.

To serve a private network as well — a Tailscale address — keep the settings in
a file beside the data and start with it:

```
BYTERIPPER_DATA=/Users/<you>/ByteRipperDocker
BYTERIPPER_ADDRESS=100.97.247.75
BYTERIPPER_NAMES=admins-imac,admins-imac.example.ts.net
```

```bash
docker compose --env-file ~/ByteRipperDocker/compose.env -f compose.local.yaml up -d
```

The console, the apps and the agents then reach it as `http://admins-imac:8780`.

## The public entrance

People outside the private network can be given a way in of their own: they read
published analyses with a token of their account, sign in at a small site to
make those tokens, and reach neither the console nor `/mcp`. No module's file is
given there. `compose.public.yaml` puts it on a Unix socket in a folder of the
host; its head has the lines for `.env`.

It begins closed. An administrator opens and closes it in the console, **Public entrance**,
and a closing holds over a restart. What faces the internet is a proxy on the
host that ends HTTPS, runs as root and hands each request on with the sender's
one address in `X-Forwarded-For`. With Tailscale:

```bash
sudo tailscale funnel --bg --https=443 unix:/home/<you>/byteripper/public/entrance.sock
sudo tailscale funnel --https=443 off
```

A command that names its files with `-f` leaves this entrance out until the next
plain `docker compose up -d`.

## The network

The server's container has a network with no way out: it reaches neither the
home network, nor the internet, nor the host. Another container passes its port
on, `caddy` with HTTPS or `front` without, and so the console shows that
container's address for every client.

Two things come from the internet, both once: EDK2 at the pinned tag and the
GUID list, for the first module opened in a new data folder and after an update
that names another EDK2. Without them that module's analysis ends with "could not
be downloaded". A server that runs is let out without a restart, and shut in
again afterwards (`docker network ls` and `docker compose ps` give the names):

```bash
docker network connect byteripper-local_outside byteripper-local-byteripper-1
docker network disconnect byteripper-local_outside byteripper-local-byteripper-1
```

For the first start of a new folder there is a file for it. The next `up -d`
without it closes the network; each of the two starts the server anew. On a
hosted machine the first file is `compose.yaml`:

```bash
docker compose -f compose.local.yaml -f compose.open.yaml up -d
```

A server is reached only once `front` runs too, and its health says nothing of
that. After a start by hand ask from the host, on every address it is to answer:

```bash
curl -fsS http://127.0.0.1:8780/admin/login -o /dev/null && echo reached
```

To go back to a version from before this network, stop everything first, with the
present file still in place: a `front` left running would hold the port.

```bash
docker compose down        # keeps the data folder
# then the earlier compose.yaml and BYTERIPPER_VERSION, and:
docker compose up -d
```

## Update

```bash
gunzip -c byteripper-server.tar.gz | docker load
BYTERIPPER_VERSION=<version> docker compose up -d     # or :latest
```

`docker compose` stops the old container with up to two minutes for the
owners to write their programs out. Tell the reviewers before: a module in
work is written out, not lost, but its owner is restarted.

`build-image.sh` installs Ubuntu's packages once and keeps them. Take their
updates with `build-image.sh --fresh-packages` once a month, and at once for a
serious hole in Java, libc or curl; the script says so when they are older than
30 days.

## Moving an existing server here

Stop the server on the old machine, then copy its three folders:

```bash
rsync -a <old store>/    host:/srv/byteripper/store/
rsync -a <old projects>/ host:/srv/byteripper/projects/
rsync -a <old support>/  host:/srv/byteripper/support/
```

The first start gives the folder to the container's user. Uploaded dumps
follow by their hash; the tokens and the console sessions carry over. Leave
`mcp.sock` behind, if one was copied: the container serves MCP over HTTPS
only.

## What is open to the internet

> Do not point a public address at this server yet. The compose file and the
> Caddyfile here publish the whole of it, the administration included; the
> entrance meant for the internet is written down and not built
> (`Design/SERVER_ACCOUNTS.md` §9). Until it is, the names in the Caddyfile
> are for the home network and a tailnet.

Only the proxy: ports 80 and 443. Every path the server answers asks for a
token — the console's sign-in page and its assets alone do not — and `/mcp`
takes only a token with the `agent` right. The console is reachable from
the internet: keep administrators and admin tokens few.
