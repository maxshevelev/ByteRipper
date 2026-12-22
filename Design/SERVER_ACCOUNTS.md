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
permissions; `review` is given to an account by itself.

| Permission | admin | observer | user |
|---|---|---|---|
| `console.read`: documents, activity, status, every issue and ticket | yes | yes | no |
| `console.manage`: every change the console makes | yes | no | no |
| `accounts.manage`: accounts, and everybody's tokens | yes | no | no |
| `tokens.own`: the account's own tokens | yes | yes | yes |
| `records.own`: the issues and tickets of the account's agents, read only | yes | yes | yes |
| `review`: take modules into work and publish reviews | yes | no | when an administrator gives it; off at first |
| `catalog`: describe dumps and link modules in the catalogue (`Design/CATALOG.md`); reading it needs none | yes | no | no |

## 3. Tokens

- A token belongs to one account. Its rights at a request are the rights it was
  made with, cut to what the account may have at that moment.
- Every account may have `cas.read` and `agent`; `review` adds `cas.write` and
  `ghidra.use`.
- `/mcp` serves an agent whose account has `review` every tool. One without it
  reads: `code_query` by a module's SHA-256, the registries and the list of
  modules with a published analysis, without who works on what, and it may report
  a problem with a tool and follow the answer, which are its account's issues.
  Dumps and Ghidra's programs, with their unpublished work, are a review's. The
  list is named in code (`ServerTools.readingNames`). A change of the permission
  ends the agent's session; its next one has the other tools.
- Taking `review` away leaves the account's tokens reading. Disabling the
  account refuses them.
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
