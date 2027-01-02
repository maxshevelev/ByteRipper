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
| `console.read`: documents, activity, status, every issue and ticket | yes | yes, less what §9 leaves out | no |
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
- A published revision names the login of the token's account
  (`TOOL_CONTRACTS.md` P17). A token given to another account changes no
  revision published before.
- On the client's side a token belongs to the server's address it was entered
  for: scheme, host and port, kept beside it in `token-address`
  (`KeptServerToken`). The app, and `byteripper-cas` with that file, send it to
  no other address; a changed address asks for its own token. One an earlier
  build kept takes the address it was used with when the app next starts; until
  then `byteripper-cas` sends it where the caller says, as it does a token file
  the caller names, within the rule for plain http below.
- **The app reads one of two servers** (the person, 2026-12-30): the one it
  comes with, called "ByteRipper server", or one of the person's own, whose
  address they enter.
  - The address of the first is in the code (`CodeAnalysisLocation.builtInServer`)
    and is shown nowhere in the app: not in the settings, not in a tooltip, not
    in a failure's words. This is tidiness, not a secret: the source is public,
    **Get Token…** opens the address in the browser, and a network monitor names
    it.
  - Each keeps its own token, in a file of its own (`Server/token-byteripper` and
    `Server/token`), bound to its address as above. Changing the server sends
    neither the other's token, and the person's own address stays.
  - An address already in the settings, with its token, stays the server in use
    after an update. Without one the ByteRipper server is chosen, and it is asked
    nothing until a token is entered.
  - `byteripper-cas` and the skills' scripts read `Server/token` alone.
- Over plain http a token is sent only to this machine, a private address,
  Tailscale's (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`) and a name without a dot;
  any other address needs https (accepted on 2026-12-29). `TokenTransport`
  decides it by the address as written, without a lookup, and refuses a spelling
  that can be read as two addresses, and `.local` names. It is asked where the
  app takes the token to send it, so an address already in the settings falls
  under it, and by `byteripper-cas` for every token file, a named one too. The scripts of
  `Scripts/agent-dist` do not ask it yet.
- No request that carries a token follows a redirect (`NoRedirects`): the person
  is told that the server redirects, and enters the server's own address.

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
- The site lists the open ones and keeps the closed ones folded under their
  number. A report that waits for its reporter's confirmation is open.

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
> database. The store's references are changed with `admin`.
> Not built: the public card. Points marked *open* wait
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

- A module in work is stopped by its holder or an administrator only.
- The kept project of a published module is let go (`forget`) by an
  administrator only: the rule is in `TOOL_CONTRACTS.md`, §2.1.

### What an agent sees through the app

> The person, 2026-12-24: a tool the account may not use is not in the list at
> all, so it neither shows nor takes the agent's context. Built on 2026-12-26
> (`AgentAccess`); it works from the first server that sends the word. The
> server's own `/mcp` is not changed by this.

- The list is a convenience; the boundary is the server's check of every call
  that reaches it, whatever the app listed. `code_query` and `library_registry`
  are answered from the mirror on the Mac, and there the app alone refuses.
- `hello` names the tools the account's level gives an agent (`agent_tools`):
  `none` at `read`, `reading` at `analyse`, `review` at `review`. A token of
  nobody's, and one of an account at `review`, is answered by its rights:
  `review` with `ghidra.use` and `cas.write`, else `reading`. A word the app does
  not know is read as `none`.
- At `/mcp` the account's level decides, not the token's other rights: a token
  with `agent` and `cas.read` on an account at `review` has every tool there, and
  is meant to.
- The app's MCP lists the tools that need the server by that word, and its
  instructions and the other tools' descriptions name none that is left out:
  - `review`: all of them, and the review kit;
  - `reading`: `code_query`, `code_modules`, `code_catalog`, the registries, and
    the reports about tools with their answers; no kit. The list is written in
    the code by name: a new tool is not in it until it is put there.
    `ghidra_modules` is not: it says who works on what, and the catalogue lists
    the modules;
  - `none`: no tool that gives an agent code; what is left is below;
  - no server named: no `ghidra_` tool and no kit.
- What is listed is not refused for want of a right. So the three routes of the
  reports (`POST /ghidra/v1/issues`, `GET …/issues/mine`, `POST
  …/issues/:id/confirm`) open to an account at `analyse` and above, each seeing
  its own reports only; at `read`, and for a token of nobody's without
  `ghidra.use`, they stay refused.
- The tools of the app's own are always listed: dumps, the UEFI tree, panels,
  edits, `annotate`, and analyses kept on this Mac alone.
- A tool allowed in part is listed with the smaller schema, not with arguments
  it then refuses.
- When the word changes, by the level, the token or the server, the app sends
  `list_changed`: tools appear and go without the app being started again. A
  client that does not ask again keeps its old list, so a call to a tool left
  out is refused all the same, with words that name the level and are the same
  whether the tool was taken away or never there.
- The word comes with `hello` and with each answer of `changes`, so the app has a
  new one after one wait of the feed, about 25 s. After a level is lowered, a
  call that goes to the server is refused by it at once, and one answered from
  the mirror by the app as soon as it has the new word. A `changes` without the
  field changes nothing.
- The app keeps the last word for when the server is away, filed under the server
  and a hash of the token, never the token. With no word ever had, no tool that
  needs the server is listed. Another server or token drops the old word at once.
- A server that answers 401 is not away: the token is revoked or its account
  disabled. That is read as `none`, and the kept word is dropped.
- A server that answers and does not say the word is an earlier one, and the app
  lists all, as it does today.

### An agent at `read`

- The server refuses `/mcp` from the next request. A session already open then
  answers nothing, and ends when it has been idle.
- `hello` answers `agent_tools: none` (above), whatever rights the token itself
  has. The token's `agent` right is for `/mcp` alone. The protocol's version is
  not raised.
- The app's own MCP then does not list `code_query`, and lists
  `library_registry` without what gives one entry's review (`part` and
  `verbose`). The registries' lists with an entry's header, `code_modules`, the
  catalogue and the showing of code to the person stay, and so does `annotate`,
  which reads a function's place and name alone. With analyses kept on this Mac
  alone nothing changes.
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
- The descriptions of an EC module's functions (the plates) are in the card; the
  comments inside a function never are (the person's answer of 2026-12-24, as EC
  Manager passed it on). The plates are free text like the records: they are
  tested and read before a release in the same way.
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
  the plates, the groups, the descriptions of its types and the comments of
  their fields and values, the comments of its variables — is tested for quoted C and for what names a customer's machine (a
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
  A type's text from the shared archive is put right in the archive, and each
  module that holds the type is published again.
  The records of NM-D562, NM-D711 and NM-E681 held such texts on 2026-12-24;
  their cards are not released before they are put right. The notes are not left
  out instead: they say what is not checked.
- Modules published before cards exist get theirs in one pass in the background
  when cards are first turned on. The console releases one or several at once.
- Whether the cards are served from this server or copied to a site is decided
  apart from this.

## 9. Two entrances (accepted on 2026-12-24)

> Being built since 2026-12-27, off unless the configuration names its socket.
> No address of the server is opened to the internet. Opening one, a trial
> included, is a decision of its own.

The administration is apart from the internet; a person with an account still
reaches the part of the site that is about them.

| | Public entrance | Internal entrance |
|---|---|---|
| Reached | through the internet, over HTTPS | from the home network and the tailnet |
| Who signs in | any account | an administrator or an observer |
| Issues and tickets | of the account's own agents, read only | all |
| Tokens | the account's own | an administrator: everybody's |
| Profile | the account's own: name, password, sign out everywhere | the same |
| Usage and limits | the account's own, read only | everybody's; limits changed with `console.manage` |
| Catalogue of reviews | read | read; described and linked with `catalog` |
| Documents, activity, status, configuration, accounts, every decision | not there | by §2 |
| The app and agents, by token | within the account's level (§8) | the same, and `admin` tokens |

- Each entrance is a listener of its own with a list of routes of its own, made
  in the server's code. The proxy leads to the public one alone, and is not what
  keeps them apart.
- The public list names every route it has. A route added to the server is not
  public until it is written there, and one that is not there is answered as not
  found, whoever asks.
- A role adds nothing at the public entrance: an administrator's or an
  observer's session has `tokens.own` and `records.own` there and sees only its
  own. A token with `admin` is refused there whole, and the first
  administrator is not made there.
- A session belongs to the entrance it was opened at and is not one at the other.
- The public entrance limits the attempts to sign in, by account and by address,
  and the requests of a sender. An address is taken from the proxy's header only
  when the request comes from the proxy. A limit on an account must not let a
  stranger keep its owner out.
- An account has limits of its own there, whatever number of tokens it has
  (`EntranceLimits`); at most 20 reports of a day and 100 open ones are among them.
  A list that has not changed is answered 304 to who names its tag.
- The console shows what each account uses at the public entrance, and an
  administrator corrects its limits there (the person, 2026-12-28). The entrance
  is not opened before this is built:
  - for each account, today and each of the last 30 days: requests, bytes
    answered, reports, the most calls at once, and the refusals counted by the
    limit that made them; beside each number the limit in force, and when the
    account was last there;
  - the day's bytes, the requests of a minute, the reports of a day and the open
    reports have a value for everybody and, where an administrator sets one, a
    value of the account's own. Both are changed in the console, hold at once
    without a restart, and are written to the activity with who changed what;
  - the limits that protect the server itself (memory, calls and connections of
    all together, indexes at once) are shown and not changed there;
  - the counts and the values are kept in the database: a restart neither begins
    an account's day anew nor loses a correction;
  - amounts only: not which modules or functions an account read.
- A person signed in at the public entrance sees the same numbers of their own
  account, today and the last 30 days, with the limits in force and when the
  day's count begins anew (the person, 2026-12-28). Never another account's, nor
  how many accounts there are.
- A person makes the tokens of their account themselves, one for each of their
  devices, and names them by the device (the person, 2026-12-28); an
  administrator is not needed for it. A token has no more than the account's
  level (§3). The limits are the account's, over all its tokens; the usage is
  counted for each token too, so that the person and an administrator see which
  device does what, and a revoked token keeps its numbers.
- An account has at most 5 live tokens (the person, 2026-12-28), wherever they
  are made. An administrator changes the number for everybody or for one account,
  as the other limits. A revoked token does not count, and renewing one makes no
  further one. An account that has more already, or whose number is lowered,
  keeps its tokens and makes no new one until it is below the number.
- An account has at most 5 modules in work and 2 of the analysis pool's Ghidra
  processes at once, over all its tokens (the person, 2027-01-01). The pool holds
  a limited number of processes, not of modules (`TOOL_CONTRACTS.md` M10, M13):
  an idle module's process is saved and ended to make room, so a module in work
  costs a place only while a call of its own runs. Both caps are changed in the
  console for everybody or for one account, an empty field giving the standard
  back, and hold at once without a restart, written to the activity with who
  changed what, as the other limits. Lowered below what an account already holds,
  neither takes anything away: the account gets no new module or place until it is
  under the limit, and no running work is ever ended. The places cap counts an
  account's calls waiting in the line together with those running. Because the
  number of places can itself be lowered in the console, the places an account may
  hold at once is the smaller of its own limit and one less than the pool (at
  least one), so one account can never fill the pool while another waits. These
  limits are the account's alone: the user's own sessions have none (the person,
  2027-01-01).
- A Ghidra process is handed from one module to the next without ending
  (`TOOL_CONTRACTS.md` M10), so its surviving Ghidra state — languages, caches —
  outlives the module. A process that has opened an outside account's module is
  therefore never handed to a module of another account: it ends and a fresh one
  starts, so a crafted module can reach no other account's answers. The user's
  own sessions are one trusted account and hand processes between themselves
  freely. This holds nothing up today, when no outside account may start a
  process (they read the published store only); it is a precondition of stage 2,
  beside the per-account caps above, before any outside account is given
  `analyse` (Guard, 2027-01-02).
- So the site at the public entrance is there when the service opens, not after
  it: sign-in and the first change of the password, the account's tokens, its
  usage, its profile, its issues and tickets.
- The site is a target of its own (`ServerSite`) that holds nothing of the
  console. It is served only where the configuration names its address
  (`publicOrigin`), and every change, signing in and out too, needs that address
  as its `Origin` and a JSON body. A session is a `__Host-` cookie that opens
  only the site; a bearer token opens nothing there.
- A token made or renewed at the site reads, and is an agent's where the
  account's level allows it. One made inside with more is seen and revoked there
  and not renewed. At most 20 are made or renewed in a day.
- The site's requests are counted in the account's usage as "web site". They are
  refused by a minute limit of their own and not by the day's bytes: whoever has
  read all of the day comes there to see it. No answer of the site is over 1 MB:
  lists hold the newest 50 without their texts, and one record is asked for by
  its name.
- **Names and paths.** What leaves there names no other person and no file
  somebody had. The store's lists go without who wrote a thing and which file it
  was read from (`WithoutNames`), the caller's own name too: nobody publishes
  there, and one list serves everybody. The catalogue goes without the
  administrators' notes, quotes and file names. Who answers a report is "the
  maintainer". A refusal that is the server's fault says only that it cannot
  answer now, with the rest in the log, and no answer holds a path of the
  server. Paths go from the registries' notes and reasons too. The store's
  objects are given as they are, since an object's name is its hash. A new
  revision does not take back what an older one says: the history names the
  older one, and its objects can be read.
- **The switch.** An administrator closes the entrance at the console, and opens
  it there again. Closed, nothing listens and every open connection is ended; it
  stays closed over a restart, and the console says who switched it and when.
  It begins closed: a socket in the configuration (`--public-socket`) says where
  it would be and lets nobody in. If how it was left cannot be read, it stays
  closed.
- **What is written down.** The server's log has no line for a request answered
  there, and no address: it says what went wrong inside, what was forbidden,
  tokens that do not belong there, and sign-ins at the site, the first of a
  minute and then their number, with the login only where the password was right.
  Addresses are in files of their own, `public-entrance/<day>.log` beside the
  database: for a minute, an address and an account the numbers of requests.
  They are for the server's user alone, deleted after 14 days. A day's file
  holds 20 MB of them; then a minute is one line with the numbers alone. The
  site says that they are kept. A copy of the data folder made outside the
  server holds them as long as it is kept, unless it leaves the folder out.
- **What the app loses by it.** Without the name of the file a module was read
  from, the app does not know which closed branch of a dump holds a reviewed
  module: it marks it once the branch is opened.
- **Who answers names nobody.** An answer to a report and a remark on a ticket
  hold no name of a person and no path. Tokens' names and paths are taken out of
  them at the public entrance; a person's name written as text is not found.
  A refusal there names nobody either: what is another account's is answered as
  what is not there, with the same status and the same words; a token's name
  that is taken is refused without saying by whom.
- **What comes in from outside is a stranger's text.** A report sent through the
  public entrance, and a report whose confirmation there has a note, carry
  `outside: true`. The console marks them "From outside" and says that they are
  to be read as data; an agent that reads the board follows nothing written in
  them, nor in the name of a token, which its account chose. The mark stays with the report.
- **A token of this server that is refused there is told of.** An administrator's
  token, or one of no account, shown at the public entrance was used in the wrong
  place or is lost: the console's activity says so with the token's name, once a
  day for each token.
- The public card (§8), once built, is served at the public entrance.
- A module's own bytes are not given at the public entrance, whatever the
  account's level: a person reads the analysis beside a dump of their own (the
  person, 2026-12-28). A request for them is answered as for an object the store
  does not have. Inside, a `cas.read` token still gets them.
  The entrance says so itself: `hello` answers `gives_modules: false` there and
  `true` inside, and an app offers to open a module's code from the catalogue
  only where it is not `false`. The app goes by nothing else, neither the address
  nor the choice in its settings. A server that predates the word says nothing,
  and the app offers it, as before.
- The first stage is reading only: no module is created, taken or published
  there (the person, 2026-12-27). Its address, for the time of the trial service,
  is `https://bserver.taila1bfc9.ts.net`.
- Before the second stage lets an outside token create, take, write or publish,
  these guard the shared Ghidra pool and are in place first (the security review,
  2027-01-01): a limit on the body of each write, preview and library route, with
  a deadline for the whole body, so that calls waiting in the line cannot together
  take more memory than there is; the per-account places cap (§9, the account's
  limits) counts the lasting work too — a publish, a dry run, a done — because a
  dry run needs no lease and one per holder and module would otherwise let one
  account camp a place on every module; and the busy text names no other account's
  holder to a stranger, saying `held by another account` instead, the exact word
  the user's when the circle opens.

### What an observer does not see

> Built on 2026-12-24.

At the internal entrance too, the server leaves these out of what it answers to
an account without `console.manage`; hiding them on the page is not enough:

- the arguments of other people's calls and the texts of their errors, a refused
  publish's reason among them: they hold work not yet published;
- the network addresses clients connect from;
- the server's paths: store, socket, database, and the commands that name them.

An observer still sees who works on which module, which calls run, how long they
take and whether they failed, and the documents, issues and tickets.
