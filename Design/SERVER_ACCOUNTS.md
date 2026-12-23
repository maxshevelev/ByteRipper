# Accounts of the analysis server

> Status: accepted on 2026-12-17. Both stages (§7) are built.

People sign in to the console with a login and a password, and make the tokens
of their own clients there. This replaces the sign-in by admin token
(`SERVER_HEADLESS_PLAN.md` §5). Up to 50 accounts are expected.

HTTPS is not part of this: it is a Tailscale funnel or a reverse proxy in front
of the server.

## 1. What is kept where

One SQLite database, `server.db`, in the server's support folder, 0600. The
system's library, on macOS and in the image; no server process of its own.

| Data | Where |
|---|---|
| Accounts, tokens, console sessions | the database |
| Tickets, issues, type proposals, the event log | the database, a row per record, its body JSON: a few hundred records, read whole at the start |
| GUID registry, library index | files: the change feed tells a change by the file |
| Objects, revisions, code indexes | files: they never change and are named by their hash |

The database is never copied as a file under a running server: it may be caught
in the middle of a write. The server keeps a whole copy beside it,
`server-backup.db`, made anew at each start and every hour; a backup of the
folder takes that one.

## 2. Permissions and roles

A route and a page ask for a permission, never for a role. A role is a set of
permissions, and a user has those of the access level given to them (§8).

| Permission | admin | observer | user |
|---|---|---|---|
| `console.read`: documents, activity, status, every issue and ticket | yes | yes | no |
| `console.manage`: every change the console makes | yes | no | no |
| `accounts.manage`: accounts, and everybody's tokens | yes | no | no |
| `tokens.own`: the account's own tokens | yes | yes | yes |
| `records.own`: the issues and tickets of the account's agents, read only | yes | yes | yes |
| `analyse`: agents that read the published analyses | yes | yes | at the levels `analyse` and `review` |
| `review`: create modules, take them into work and publish reviews | yes | no | at the level `review` |
| `catalog`: describe dumps and link modules in the catalogue (`Design/CATALOG.md`); reading it needs none | yes | no | no |

## 3. Tokens

- A token belongs to one account. Its rights at a request are the rights it was
  made with, cut to what the account may have at that moment.
- Every account may have `cas.read`; `analyse` adds `agent`, and `review` adds
  `cas.write` and `ghidra.use`.
- `/mcp` serves an agent whose account has `review` every tool. One at `analyse`
  reads: `code_query` by a module's SHA-256, the registries and the list of
  modules with a published analysis, without who works on what, and it may report
  a problem with a tool and follow the answer, which are its account's issues.
  Dumps and Ghidra's programs, with their unpublished work, are a review's. The
  list is named in code (`ServerTools.readingNames`). A change
  between `analyse` and `review` ends the agent's session; its next one has the
  other tools. For `read` see §8.
- An account lowered to `analyse` or `read` keeps its tokens, cut to that level;
  raised again, they do what they were made for. Disabling the account refuses
  them.
- The `admin` right is for an administrator's token only.
- A new token is named `login/name`, because a lease, a ticket and an issue name
  their holder by the token. The names already given stay.

## 4. Sign-in

- An administrator makes the account with a temporary password; the person
  changes it at the first sign-in, before anything else. There is no
  self-registration.
- The database holds a salted slow hash with its parameters, never the password.
- A session ends at sign-out, after 30 days without a request, when the password
  changes, and when the account is disabled. A change of role or permission
  takes effect at the next request.
- The last enabled administrator cannot be disabled or lose the role.
- A lost administrator's password is set again by a command on the server.

## 5. The issues and tickets of an account

The server filters; a record that is not the account's is answered as not found.

- An issue is the account's when one of its tokens reported it.
- A ticket is the account's when one of its tokens wrote a remark or a reply in
  it, or took the module into work. It is shown whole, with the remarks of
  others: they are about the account's work.
- A ticket keeps its reviewer's holder beside the agent's name from now on. In
  older tickets the part an account had is known by remarks and replies only.
- The tie is to the account: a revoked token's records stay visible.
- Records of the server's local MCP belong to no account.

## 6. Moving over

- At the first start the tokens of `tokens.json` go into the database with their
  secrets' hashes, names and rights unchanged, so no client is set up again.
  The file is then deleted, with the sessions and the lock beside it.
- While there is no administrator's account, the console accepts an admin token
  and asks for nothing but the first administrator's login and password. After
  that it accepts accounts only. An admin token still opens `/admin/api` as a
  bearer, for scripts.
- The old tokens have no owner and keep their rights until an administrator
  gives each to an account; its older issues and tickets go with it.

- The tickets, issues, type proposals and events go into the database at the
  first start from the files in the store's `private/`, once, and the
  files are deleted. One that does not read stops the start with its name and
  stays.
- An earlier build cannot go on with the folder: the way back is the copy of
  the data made before the installation.

## 7. Order

1. The database, accounts, permissions, tokens moved over, sign-in, the pages
   "My tokens" and "Users", the issues and tickets of an account.
2. Tickets, issues, type proposals and the event log into the database. What the
   tools answer does not change.

## 8. Access levels (accepted on 2026-12-24)

> Built: the levels on the server and in the console, with the move of the
> database. Not built: the store's references changed with `admin`,
> `agent_reads` and the app's part, the public card. Points marked *open* wait
> for the person's word.

Module descriptions and facts are for everybody; decompiled code, and agents'
work on it, is for accounts the administrator knows. An account has one level,
which replaces the `review` permission given by itself. Each level holds the
one before it.

| Level | What it gives | Rights its tokens may have |
|---|---|---|
| none, no token | the public card of a module | none |
| `read` | every published analysis in the app: C, disassembly, types, history | `cas.read` |
| `analyse` | the person's agent reads the same through the service, changes no analysis, and may report a problem with a tool | and `agent` |
| `review` | modules created, taken into work and published, those already reviewed too | and `cas.write`, `ghidra.use` |

- A level says which service an account is given. It is not a protection of the
  code: a `cas.read` token also opens `/cas/v1/objects` and `byteripper-cas
  --server`, the mirror is a folder on the Mac, and who reads code can copy it.
- An administrator has `review` and an observer `analyse`, by the role. An
  account that leaves either role gets `read` until it is given more.
- A new account is made with `read`. At the move an account with `review` gets
  `review` and one without it `analyse`, which is what each may do today. The
  database takes this as a new step of its schema.
- A token of nobody's keeps its rights. One with `agent` has every tool, which
  is more than `analyse`. Given to an account it is cut to the account's level;
  the console says what it will lose before it is given.
- The store's references are changed with `admin`, no longer with `cas.write`.
  They have no owner to check, and the current app writes none. The released
  ones up to 0.12.3 do at a project's save, and will be refused in silence: the
  project is saved, and a collection that deletes unreferenced analyses no
  longer spares what only they named. `byteripper-cas --server` and the skill's
  script need an admin token for it.

### An agent at `read`

- The server refuses `/mcp` from the next request. A session already open then
  answers nothing, and ends when it has been idle.
- `hello` answers whether the person's agent may read code (`agent_reads`): by
  the account's level, no at `read` and yes above it, whatever rights the token
  itself has; yes for a token of nobody's, which is from before the levels. The
  token's `agent` right is for `/mcp` alone. A server that does not say so is an
  earlier one, and the app does as it does today. The protocol's version is not
  raised.
- Where it is no, the app's own MCP refuses, at the tool's entry and with words
  that name the level: `code_query` whole, its lists too, by a module, a node or
  an open Code panel; and one entry's review from `library_registry` (`part`
  with any value, and `verbose`). The registries' lists with an entry's header,
  `code_modules`, the catalogue and the showing of code to the person stay, and
  so does `annotate`, which reads a function's place and name alone. With
  analyses kept on this Mac alone nothing changes.
- The app keeps the last answer beside the mirror for when the server is away,
  and asks again at each connection.
- An app released before this knows no such rule and serves the code.

### The public card

- Served under `/public/v1`, read only, with a limit on requests, and off unless
  the configuration turns it on. It is the second exception, after the console's
  sign-in, to "every address needs a token" (`SERVER_HEADLESS_PLAN.md`
  decision 3). A module unknown, with no card, or with one not released is the
  same 404.
- It holds: the module's name and SHA-256; its board, model and firmware; its
  description; its POST codes; whose code it is (`origin`), its revision and how
  far its review has got. For an EC module also the records `irq_map`,
  `host_commands`, `ec_ram`, `smbus_peers`, `gpio` and `eflash_area`, its enums
  and structures (event codes, flag bits), its named variables and its groups.
  Functions are named, with their addresses.
- A chip's registers are the chip's, not a module's: they are served beside the
  cards, without who wrote them and without their evidence.
- A record not complete is in the card, marked partial, with what is not
  checked. A module nobody has reviewed has no card.
- *Open:* whether the descriptions of an EC module's functions (the plates) are
  in the card. The comments inside a function never are.
- It never holds C, disassembly, a module's bytes, a Ghidra project, the
  catalogue's notes, or the names of accounts, agents and uploaded files.
- The nets of a board in `gpio` are in the card: a repair needs them, and the
  schematics they were read from are openly available (the person, 2026-12-24).
- The fields are listed one by one in code: a new field is public only when it
  is put there.
- *Open:* whether what a review found of a firmware's security (a check that can
  be passed, where a BIOS password lies) is in the card.

### Making and releasing a card

- Every free text of the card — the description, the records' rows and notes,
  the groups — is tested for quoted C and for what names a customer's machine (a
  serial number, a Windows key). One that fails makes no card. The publish
  succeeds all the same, and its answer names the passage.
- The card is made after the publish's commit, so its failure undoes nothing.
  It names the revision it was made from. One that is missing, or whose names
  have changed since in the registry or the catalogue, is made again by the
  server in the background, never by a public request.
- A test does not find every such value, so a card is public only once an
  administrator (`console.manage`) has released it. The release is of that
  card's content, kept in the database. A card with other content waits for its
  own release, and the released one stays up meanwhile: two are kept. The
  revision's number and the review's progress are not part of what is compared,
  and follow by themselves.
- A released card is taken down when an administrator withdraws it, and by
  itself when the module's newer card is refused.
- Whoever releases a card reads it for what a test does not find: values read
  from one machine's dump, names of files and people, and the review's working
  notes. These are put right in the review, by a new revision, not in the card.
  The records of NM-D562, NM-D711 and NM-E681 held such texts on 2026-12-24;
  their cards are not released before they are put right. The notes are not left
  out instead: they say what is not checked.
- Modules published before cards exist get theirs in one pass in the background
  when cards are first turned on. The console releases one or several at once.
- Whether the cards are served from this server or copied to a site is decided
  apart from this.
