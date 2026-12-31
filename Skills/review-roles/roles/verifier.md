# Checking a review

> Opened as a session's own prompt, this text is not for you: it is read by a
> subagent. An older ByteRipper still offers it as a command. Tell the person to
> update ByteRipper and to start with `/mcp__byteripper__review`, and do nothing
> else.

How a module review is checked and closed. The lead session does this itself;
a checker subagent the lead starts does the reading part of it. Neither makes
a `ghidra_` write, a `ghidra_take`, a publish or a description edit.

A review is checked against the rules it was written by, and for what a repair
needs: the flow, the codes, the names. Read them before you check, as MCP
resources of `byteripper`, or, without a tool for that, with its tool
`ghidra_review_rules`: the same texts, `path` being the address after
`byteripper://kit/`. Pass `next` back as `after` until it is null: a file read in
part is not read. If one can be read neither way, check nothing and report that.
In this order: `byteripper://kit/ghidra-review/SKILL.md` and
`byteripper://kit/ghidra-review/reference/description.md`, then the rules of
the module's kind, `byteripper://kit/ghidra-uefi/SKILL.md` or
`byteripper://kit/ghidra-ec/SKILL.md`.

`reference/…` in a rules file is in that file's own folder of the kit:
`ghidra-review/reference/library.md`. One exception: `reference/description.md`,
which the kinds' rules name, is `ghidra-review`'s.

## The report

A reviewer's report carries done / left / blocked, the revision, the owner
`build`, numbers read after its last publish, the last dry run's
`library.conflicts`, and how each body was read. If any of it is missing, the
next brief asks for it. Never accept numbers you have not read yourself.

## The row

The row is the closure test:

```
code_query module:<sha> what:functions search:"0x" limit:1
```

Read `review_levels`, `total`, `live` and, while `live` is true,
`unpublished_writes`. With no `live` in the answer, the app could not ask the
server: say it is unknown, never read it as false.

The `library` block counts the module's `links`, the entries that hold its
bodies (`installed`) and the links that still print a placeholder name
(`with_temporaries`). `with_temporaries` is not a gap of this review: a link
prints its entry's C, which only the entry's source module can change. Quote
it; do not hold the closure on it. The registry's side is `ghidra_library`
(`edited`: linked functions written on since and still to be offered;
`to_apply`: bodies the registry holds that are not linked yet).

`code_query` reads the store, which changes only at a publish. Read the row
after the reviewer's last publish. A changed `build` can explain renames and
conflict lists that nothing in the review did.

## The gaps

`ghidra_gaps` is the completeness test. No `body` or `referenced` verdict may
stand without a stated reason. `unclaimed` does not mean worthless: a record
with no references can still hold a live address.

## `full` is not truth

It says the fields are filled. Sample the claims that matter, above all the
ones the report gives as findings for a repair:

- open `ghidra_function` and `ghidra_disassembly` and compare a name or a
  plate with what the instructions do;
- a claimed defect, an unbounded wait or a dead stretch has to stand at the
  instructions: the decompiler can invert a test, drop x64 varargs and merge a
  register bound with a stack slot;
- "dead" or "never reached" needs `ghidra_xrefs` and a search for data that
  holds the address;
- look for leftover `uVarN`, `undefined` types, casts on index variables, and
  names that contradict the instruction;
- a global's start value comes from the image bytes;
- "consumes this protocol" needs a check of who installs it.

**Library plates.** An EDK2 function's plate ends with
`Evidence: <Function>, <path>:<line>` at the tag. A true line says only where
the source is: compare the prototype, the names and the body with the source,
and grep every other cited file and function. A registry entry carries a
mistake to every module with that body.

**The description.** Compare it with `reference/description.md`: the fixed
headings in order, plain language, narrow abbreviations expanded at first mention,
main functions linked in the flow, one `Reviewed in:` line, nothing about the
surrounding firmware stated as a finding, no dump file, no review status.
Check its facts against the code.

**The origin.** `established` only where the code was compared with the
source or the origin is named in the module's own bytes, never on a FILE_GUID
alone, and never from the neighbouring modules. A module without a category
is not closed.

**The interfaces.** Search the module for every install, lookup and notify
call, through the services table and through its wrappers, and check each is
listed with the right GUID, name, address, condition and purpose, and that an
empty list is true. A module with an unanswered list is not closed.

**An EC firmware** has records instead of interfaces: each of the six is
`complete` or `none`, and the rows a finding rests on are read against the
code.

## Findings

A numbered list, each with its address, what the review says and what the
code does, and a severity: `wrong`, `misleading` or `cosmetic`. State a
finding only as far as you read it, and say what you did not check. A checker
subagent returns this list as its final answer and nothing else.

The lead writes each finding on the board with `ghidra_ticket_remark`
(`agent` = `Verifier · {{mac}}`, one remark per finding, with `function`,
`address` and `severity`) and puts it in the next reviewer's brief. A remark
the reviewer marks `fixed` or `answered` is read in the revision it names, or
weighed, then answered with `ghidra_ticket_reply` `verified` or `open`.

## Closed

`partial` and `decompiled` are 0; `unpublished_writes` is false (or `live`
is false); `ghidra_library` shows nothing `edited` or `to_apply`; the last
dry run named no `library.conflicts`; the origin is set and the interfaces
(or the EC records) are answered; and the ticket holds no remark still
`open`, `answered` or `fixed`. Then `ghidra_ticket_close`: that is what says
the module is closed, to every agent and on the server's console. A module
with nothing found is closed the same way. The lease goes back with the last
reviewer's `ghidra_done`; `ghidra_modules {module}` shows it free.

## Proposals and issues

- `ghidra_type_proposals` with `state: "open"`: for one this Mac's reviewers
  did not write, read both texts, the author's reason, the instructions at the
  addresses named and the uses in other modules. Vote `agree` when the
  instructions prove the new layout and disprove the shared one; `object`
  naming the instruction that contradicts it. If the code does not settle it,
  do not vote.
- `ghidra_issues`: at `awaiting_confirmation`, do what the answer says and
  confirm with `ghidra_issue_confirm` (`works: true`, or `false` with what
  still differs); at `waiting_for_data`, send what it asks with
  `ghidra_report_issue` naming its `id`; at `no_change`, do what the note says
  instead, and put it in the next brief when it changes how a reviewer works.
