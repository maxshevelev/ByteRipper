# Contracts of the review tools

Status: **settled on 2026-12-15 after a second session's review; the writers' code was brought
in line with it by 2026-12-16.** §0.1 says how a tool is changed from here on.
The person left the decisions to the maintainers; they are in §13.

Part 1 is the model every `ghidra_` tool shares. Part 2 is the full contract of
the publish and the library registry. The other tools get their contracts in the
same form, in the order of §12.

Where this document and `LIBRARY_REGISTRY_PLAN.md` or `GHIDRA_SHARED_PLAN.md` §5.4
disagree, this one wins; the older text is corrected in the step that changes the
code, not kept beside it. The person's earlier decisions about the registry
are kept as they are and cited where they apply.

## 0. Why

164 issues were reported between 2026-11-06 and 2026-12-15. 43 of them are about
the publish and the registry tools. Each was repaired where it showed. Read
together, most of them have a few causes in common:

| Cause in today's code | Issues of the 43 |
|---|---|
| "Which registry entry is this function?" is answered in five places, by five pieces of code | 10 |
| Declining an entry and linking to it can both be recorded for one function | 3 |
| The dry run and the publish are two implementations of one decision | 4 |
| Facts about a body (what it calls, what it reads) are wrong or differ between readings | 5 |
| The rest: shared types, proposals, leases, texts, single defects | 21 |

§11 lists all 43 with the rule that answers each.

## 0.1 How a tool is changed

This holds for every `ghidra_` tool and for the code behind it: owner, host, store.

**R1. The contract comes first.** A problem, reported or found, is sorted before any code
changes, and it has one of three outcomes:

| The contract | What is done |
|---|---|
| says what should happen, and the code does otherwise | a case that fails is written, then the code is corrected |
| does not say | the rule is written here first, then a case, then the code |
| says what the tool did | the code stays; the issue is closed with the rule that answers it |

An issue is not closed by code that only makes its one example pass. The cause is named in the
commit: which rule was broken, and where the decision was made wrongly. A check added behind a
wrong decision does not replace correcting that decision.

**R2. The second time is not a point fix.** When one rule turns out broken a second time, in any
tool, every tool the rule applies to is checked before either is repaired, and the decision
moves to one place if it is made in several.

**R3. A new tool has its contract before its code**: what it takes, what it answers, when it is
`unchanged`, each refusal by name, what it leaves alone. Its cases cover each of these.

**R4. A test runs in memory unless it cannot.** The cases of a tool run in one Java process,
without a project, a server or a publish (`Scripts/owner-cases.sh`,
`Skills/ghidra-uefi/tests/owner`); all of them together take seconds. A test that opens a Ghidra
project, starts an owner or publishes is for what exists only there: the publish, the journal,
leases, a restart, the passage between host and owner. It says in its header why memory is not
enough, and it shares a prepared project (`TestProjectCache`) instead of making its own.

A script that tests or builds deletes what it and what it started wrote, when it passed, failed or was
stopped (`Scripts/own-temp.sh`); what it keeps on purpose — the analysed projects, the image to go back
to — it counts and replaces, so nothing grows from run to run.

**R5. One pass to a release**: the cases and the filtered tests of what changed, a review by a
second session, its findings corrected together, one full run, one image, one trial on a copy of
the server's data, the install. The review compares the change with this document as well as
looking for defects. After the review only wrong data written, lost work or a crash reopens
the build; anything else waits for the next one.

**R6. An issue is closed by whoever maintains the tools**, once the answer was checked on the
installed build, with what was seen. A closing without full proof says so.

R1 to R6 are kept by people so far. Still to be added to the test run: that every tool has its
section here and its cases, a time limit for each case, and a list of the tests that may be slow.

# Part 1. The common model

## 1. Who decides what

| Part | Holds | Decides |
|---|---|---|
| **Owner** (Java, one process per module) | the Ghidra program | nothing about the registry, the store or a lease between people. It reports facts and carries out changes |
| **Host** (Swift) | leases, the plan of a publish, the journal | everything that needs the program *and* the store |
| **Store** (Swift, `CodeAnalysis`) | revisions, the registry, the shared types | whether a write is valid against what it holds now |

**M1. One question has one answer.** A rule is one function, in one place, and
every part that needs the answer calls it or is given its result. A second
implementation "for speed" or "for the preview" is a defect, even while it agrees.

**M2. The owner reports, the host decides.** The owner never compares a function
with the registry. It answers with the facts of §7.1.

## 2. States

### 2.1 Module

| State | Meaning |
|---|---|
| `absent` | no project here and none in the store; published revisions may exist |
| `kept` | a project exists, nobody holds it |
| `in_work(holder)` | one holder writes and publishes |
| `closed(holder)` | an administrator closed the lease, the holder has not taken the module again |

```
absent  --create-->            kept
kept    --take(h)-->           in_work(h)
in_work(h) --take(h)-->        in_work(h)      the same lease; names writes that were lost (§2.2, W3), nothing else changes
in_work(h) --take(other)-->    refused, names h and since when
in_work(h) --done-->           kept            publishes first; a refusal, and writes made after its snapshot (§8.6), keep in_work(h)
in_work(h) --administrator closes--> closed(h) the unpublished changes go to the Trash
closed(h)  --take(any)-->      in_work(any)    from the last published revision
kept    --forget-->            absent          the project and the store's copy of it go to the Trash
in_work(h) --forget(h)-->      absent          for a module never published, or when h is an administrator
closed(h) --forget-->          absent
```

**Letting a kept project go (`forget`)** takes more than the unpublished changes. With a published
revision the next open makes a new analysis, and nothing of the published review is written into it
but the links to library functions: its names, types and comments stay readable in the revisions, and
would have to be written again. To drop unpublished changes only, `ghidra_done` with `discard` or a
close of the lease goes back to the last published revision.

- *A module with a published revision* is let go by an administrator only (the person, 2026-12-24).
  Anyone else is refused with `administrator_only`, the module's holder too.
- *A module with none* is let go by its holder, or by anyone with the right to write while nobody
  holds it.
- An administrator is a caller whose own right is the administration: over HTTP and MCP a token with
  `admin`, in the console a session with `console.manage`. The role of the account a token belongs to
  gives no such right. On the analysis server a caller through the local socket is nobody's
  administrator and is refused: the console is the way. The app's own host on a Mac has one user, who
  may.
- The console offers it beside the close of a lease; the server's own check is the boundary.
- While somebody else holds the module, whoever else may is refused with `held_by_another`; for an
  administrator its `next` is to close the lease in the console, which tells the holder (the person,
  2026-12-26).
- A module kept in the store alone, as after a close, is let go the same way. "Nothing to forget" is
  only for `absent`: so for a module never published, of which a close leaves nothing. A holder whose
  lease was closed is still told `lease_closed` at the next call.
- A stored publish counts as a published revision, though a step of it is still to follow (§8.2).
- The right is asked first, before `held_by_another` and `publish_running`; all of it before anything
  is stopped, and again in the module's turn, just before the move, once what a stored publish has
  still to write into the store is written; its steps on the project fall away with the project.
- A refusal changes nothing of the program, the lease or the store. One at the first question has not
  stopped the owner either. One in the turn, because a revision was stored or a lease taken meanwhile,
  finds the owner stopped and its program saved, and the next call starts it again. Where the owner
  did not end by itself its last writes may be gone: then §2.2, W3 holds, and the refusal names
  `writes_lost`.
- Where the store cannot be read, the answer is `store_unreadable` and nothing is let go.
- §8.6 holds for an administrator's forget as well.
- The server's log says who let which module go — the login and the token's name, or the console's
  login —, how many unpublished changes went with it, or that the number is not known, and where in
  the Trash the project and the store's copy are. The server's answer names no path.

A lease does not end by time: `done` or an administrator ends it. A module with an
unfinished publish (§8.2) keeps its state; what it allows meanwhile is said there.

Whether the owner process runs is not a state of the module. Every call starts it
when needed, and no answer depends on whether it was running.

There is **one lease**, the host's. The owner's own token is a detail between the
two processes: the host renews it, and no agent ever hears of it.

### 2.2 Writes

The program has one number, `writes`. It grows by one with every change an agent's call
made in the program — a call with several items counts each — and never otherwise. A refused
change, a read, a dry run, a save and a comment or description set to the text it has do not
move it. Nor does anything the host does by itself: the automatic links of a
create, the same links made by `ghidra_library_apply` with no address, the marks and links of a publish's last phase, the preparation of an older
project. Such changes are stored, but a review has not written them.

The number is kept **in the program, in the same transaction as the change**. A rollback
takes it back, and a program that lost its last minutes has lost the count with them: the
two can never disagree. What a program lost is known from the *write record* beside it (W2 below),
which decides that and nothing else. Beside the number each function keeps the number of the last write that
touched it: its body, name, signature, variables or comments. A change of a type or a
global moves only the module's number, though the C of many functions follows from it, and
so makes no linked function `edited`. **Text of a review** means: the function's own number
is above 0. What Ghidra named by itself never counts.

The store's record of the module says `published_through = N`: every write up to N
is in the last revision. **Unpublished** means `writes > N`; a function is unpublished when
its own number is above N. Nothing else is consulted: no modification number, no flag, no
comparison of two exports. A publish saves the program before it reads it, with the writes
held, so N is never above what the disk holds.

**W1. A write is saved within ten seconds, as a rule.** (The person's decision of 2026-12-24, issue
1e108785.) The owner saves the program 10 s after the first change it has not saved, or 10 T after a
save that took T, whichever is later, and not before a call that is running ends. A stop, a restart
of the server, an idle end, a place given up (M10) and a replacement by another build (M19) save first
and are waited for. **An owner whose save fails does not end**: it goes on running, tries again, and says so at every write
(W2). Two ends are not held up by it: a discard, a forget and an administrator's close, which give
the work up, and the stop of the server itself, which cannot wait for ever; what that one loses is W2's. An owner that ends without warning
loses at most what came within that bound. On 2026-12-24 a save took 0.07 to 0.2 s, on the largest
project too; at five minutes a killed server had lost 115 writes.

**W2. What was lost is known.** The write record is one file, replaced as a whole: the program's
number and, for every write since the last save, its own number, place, kind and holder. It is ahead
of the program on the disk on purpose; that difference is what an owner that ended without a save
has lost.

- It is written after the change's transaction and before the answer, and flushed to the disk, as a
  save is; a refused call leaves nothing in it. A save that succeeded empties its places. When it
  cannot be written the answer to the write says so (`record_failed`), and so does a save that failed
  (`not_saved_since`), at every write until one succeeds.
- An owner that starts and finds places numbered above its program's number has a loss; those at or
  below it were saved and are dropped. It does this in order. The loss is put down for good: when,
  how many, whose, each place with its kinds, and a number alone for what has no place. Then the lost
  writes leave `ghidra_unpublished`'s list and the list of types the review defined (§16.1 L5). Then
  the record's number goes back to the program's. An owner cut off between these steps finds them at
  the next start and puts the same loss down once. If the first cannot be written nothing else is
  done, and the module's writes are answered `failed`, naming the file, until it can. All this is
  before the host goes on with an unfinished publish. A second loss before the first was told is kept
  beside it.
- A write whose effect also lies outside the program (a type withdrawn, a library named, a GUID's
  name, a proposal) is marked so: that effect is not lost.
- The states a publish's project phase sets (§8.1) are saved before the step is noted as done.
- A project of an earlier build has a count and no record: a count ahead of the program is a loss
  without places, and its list of unpublished writes stays as it is until the next publish.

**W3. Nothing is built on a loss unseen.** From then on the holder's writes, `ghidra_publish`, its dry
run and `ghidra_done` are refused (`writes_lost`) with the number, the time and the places: what the
agent has read is newer than the program. Not refused are reads, which carry the number and the
time; `ghidra_done` with `discard`, `ghidra_forget` where §2.1 allows it, and an administrator's close, which give the work
up knowingly and take the loss with the project; and the open steps of a publish, which are the
host's and stand on saved writes. A take of the module, by its holder too, answers every loss not yet
told and marks it told: that ends the refusal, for all who share the holder's name. Each take repeats
it until the first write that is done, or publish or done that ends without a refusal, one with
nothing to publish among them. `ghidra_unpublished` shows it until the module's next revision. The
lease stays the holder's throughout.

### 2.3 Function

| State | What the project holds | What a reader is shown | What a publish does with it |
|---|---|---|---|
| `own` | the review's text | that text | stores it with the module |
| `candidate` | the review's text and a kind (`edk2`, …) | that text | offers it as a new entry |
| `linked(entry)` | the entry's number | the entry | stores the link |
| `edited(entry)` | the number and the review's changed text | the changed text | offers it as the entry's next version |

A function has exactly one of these states. Beside it stands the set of entries the
review **declined** for this function. `linked` follows the entry's current version.
`edited` remembers the version it started from: that is how a publish sees that the entry
changed since (§7.5).

Three things of a linked function are the module's own and writing them is no edit: its
group, the name of a further copy (§7.4), and an offer to decline. Every other write —
name, signature, variables, comments, the constants in its body — is an edit.

**M3. Declined and linked exclude each other.** For one function and one entry
only one of the two can be recorded. Linking lifts the decline; declining unlinks.

| # | From | Event | To |
|---|---|---|---|
| F1 | `own` | `library_candidate` | `candidate` |
| F2 | `candidate` | `library_candidate` with `remove` | `own` |
| F3 | `own`, `candidate` | `library_apply`, or the automatic link (§7.4) | `linked` |
| F4 | `linked` | a write on it | `edited`; the entry's text is put in the project first, in the same transaction, then the write |
| F5 | `edited` | `library_apply` with `take_text` | `linked`; the review's text is replaced by the entry's |
| F6 | any | `library_apply` with `decline` | `linked` and `edited` to that entry: `own`; otherwise the state stays. The entry is declined |
| F7 | `candidate`, `edited` | a publish that took it | `linked` |
| F8 | `linked` | the entry was taken out of the registry | `own` |
| F9 | `linked`, `edited` | the facts no longer agree with the entry (§7.2) | `own`, reported |
| F10 | `linked`, `edited` | the body changed: merged, extended, decoded again, another code mode, a switch's cases joined (W8) | the entry's text is put in the project first. Then `edited`, if this module wrote the entry's current version and alone holds it (verdict `recut`); otherwise `own`, reported |
| F11 | any | the function was deleted | no state; its declined entries go with it |
| F12 | `linked`, `edited` | the entry was split | the same state, to the entry that now holds its body |
| F13 | `edited` | the entry was taken out | `own`; the review's text stays |
| F14 | `own` or `linked`, identified as an entry, the project holding text of a review that is not offered | `library_candidate` | `edited`: the text is offered as the entry's next version |

`LibraryStates` (`owner/LibraryStates.java`) is the only code that writes a state. `edited`
is recorded when the write is made, not found later by comparing texts; each function also
keeps the module's number of writes (§2.2) at its last write, so a function written on while
a publish runs is `edited` again after it, on the version the publish made. For F10 the owner
compares the bodies of all linked functions before and after a call that can change one,
because such a call need not name every function it changes. The owner records `edited`; the
facts (§7.2) then say whether that body is still the entry's, and a publish offers the entry
nothing from a body that is not. A type defined anew or a pass that types other functions can
change how a linked function nobody wrote on is printed: that is no edit, it reads as its entry.

A publish settles these transitions before it reads the program: F8, F9, F10 to `own`, F12, F13
and the automatic link (§7.4), in writes of the host. They stand if the publish is refused, as the
automatic link does: the same facts give them at any other call. A caller of a function whose other
body this module gives its entry (`recut`) is left for the next publish, since the entry's body is
not decided yet. A dry run works out the same settlement, lists it and changes nothing. A project of an older build is brought to these states once, when it is opened.

A `candidate` whose body changed stays a candidate. An entry that was taken out and is
restored links nothing in a project by itself: it is listed in `to_link`. The stored analyses
link at once (§7.7, S2).

**M4. `linked` → `own` never leaves a function without text.** In F6, F8 and F9, if
the project holds no text of its own for the function, it takes the entry's, as a
starting text of the module. All transitions to `own` go through the same code.
A publish that makes one names it in `library_unlinked` with the text it has now: `text: "project"`,
the review's from before the link, or `text: "entry"`.

**Tools that write many functions** — `ghidra_sibling_transfer` and
`ghidra_similar_match` — use these transitions and no others. A function linked in the
source module is linked here only if §7.2 gives that entry *here*; otherwise its text
comes over as `own`.

### 2.4 Registry entry

`held(version)` or `taken_out`. Two entries never have one name. What is recorded
of an entry is a new version in its history; nothing is overwritten without one,
except the two silent completions listed in §7.5.

## 3. One order of work for every call

1. **Shape.** The arguments against the tool's schema. An unknown argument is
   refused, never dropped.
2. **Object.** The module, the function, the entry, the type named exist.
3. **Right.** The caller holds the module, if the call writes. Two exceptions: work
   this call joins, or an answer kept for it (§8.6); and the translations of a description, which
   are no part of the review (§21). For every write the right is asked
   again as step 5 begins, with nothing let in between: a call that worked out its write
   for a while goes in under the lease it was allowed by, or not at all. The refusal is the
   one of step 3 (§2.1). A call that writes several times is asked each time, and what it
   wrote before stays (M7).
4. **State.** The object is in a state this call is for (§2).
5. **Change**, in one transaction.
6. **Check.** The result is read back from the program and compared with what was
   asked. If it is not that, the transaction is rolled back and the call refused.
7. **Record.** The write number, the state of the function, the activity log.
8. **Answer**: what was read back in 6, never what was asked in 1.

**M5. A refusal changes nothing**: not the program, not a state, not the store, not
`writes`, not who holds the module. No step before 5 may write.

**M6. A dry run is steps 1–4 and the plan, or 1–6 and a rollback.** It is the same
code as the call, answers the same fields plus `dry_run: true`, and a dry run
followed by the call with nothing changed in between gives the same decision. One exception, which the
answer names: the C and what follows from it where a publish first changes types (§16.1 L5).

**M7. A call with several items** names each item's outcome. Items are separate
transactions, in the order given, and the answer's head says how many were refused.

## 4. Refusals and failures

| Class | HTTP | Meaning | What the agent does |
|---|---|---|---|
| `invalid` | 400 | step 1 | corrects the call |
| `not_found` | 404 | step 2 | corrects the name or address |
| `refused` | 409 | steps 3, 4, 6, or a decision | what the refusal says |
| `busy` | 503 | the owner or the store cannot answer now, or the work still runs (§8.6) | repeats the same call |
| `failed` | 500 | a defect of ours | reports it |

A refusal carries: `code` (from the tool's list), `at` (address or name), `text`
(one sentence for the agent), `next` (the calls that resolve it). **M8. Code reads
`code`, never `text`.** Today the host finds out that a link's text is missing by
searching the owner's message for the words "untaken entry text at".

**M9. An unexpected error is `failed`**, with the exception's name in the log and
not presented as a refusal. An agent can then tell "you may not" from "we broke". One failure
has a code of its own, `store_unreadable` (§7.7, S3), because it names the file to repair.

**M10. A loop of reads cannot exhaust the server.** Any read or write of a module
runs its owner, a Ghidra process, until it has been idle for the idle time, half an hour
unless set otherwise. The server runs at most `maxOwners` owners at once: on 2026-12-20 a loop
over 246 modules' type lists started one owner each until the server was killed for memory.
When a module needs an owner and that many run, an idle one gives up its place: it saves
its program, and only then ends.

An owner is **at work**, and keeps its place, while
- it starts or ends, or does not answer;
- it serves a request, also one whose client gave it up (M15);
- a publish, its dry run, a transfer or work nobody waits for (§8.6, rule 10) runs on its module,
  from the first step to the last; of a transfer that holds for the source's owner too, while its
  program is read. An unfinished publish (§8.2) is at work only while one of its steps runs;
- its last save failed (below).

Nothing else holds a place: not a lease, not unpublished writes, which are in the saved program
(§2.2, W1), and not how lately it was used. The person's decision of 2027-01-01: the number of
processes at work is limited, never the number of modules in review. That evening four idle owners
of one session had kept every other module waiting for eight minutes.

**Which idle owner goes first.** One whose module nobody has in work; then one whose module is in
work (§2.1, a lease) and was not used for five minutes; last one whose module is in work and was
used since, and one started less than five minutes ago that has served no call yet: the call it was
started for may have given up waiting, and its repeat finds the owner. A use is any call the owner
served, the holder's or a reader's, and the time counts from its end; the server's own look at an
owner is none. Within each of the three the one idle longest goes first. It is an order only: no
place is kept, and where all the idle owners are of the last kind, one of them goes. The owner
above `maxOwners` is not in this order: idle, it ends at once (below). The person's
decision of 2027-01-02: a walk over some 200 modules by a reader had put out the owner of a module
in review again and again, between two calls of its reviewer.

**The line.** A call for a module whose owner runs needs no place. Any other waits for one when
every owner is at work. The places are given in the order the calls came; the calls of one module
have one place in the line, which goes when the last of them has left. A call waits at most 40 s
in all, for its place, for the other owner's save and end, and for its own owner's start, the waits
of M13 and M14 among them. Then it is `busy` with nothing written: its text names the modules at
work and says to repeat the call, not to report it. A start already begun is finished, and the
repeat finds the owner running; a repeat that finds none stands at the end of the line. Work that
outlives its call (§8.6) and work nobody waits for keep their place in the line with no limit of
time, and no refusal comes of the wait. At most 64 calls stand in the line; one more is `busy` at
once. The work of the sentence before is not counted among them and is never refused. The 40 s count the waiting alone, added up over the call, and not the work between.

**A call that needs a second program**, as a transfer does its source's, does not wait in the line for
it, since it holds a place itself and two such calls would wait for each other. When no idle owner can give up its place, it gets one above
`maxOwners`, one such owner at a time in the whole server; others that need one wait for that, each
within its own 40 s. As soon as an ordinary place is free the owner above `maxOwners` takes it, before
the line is served, and the extra one is free again; idle, it gives up its place at once. The reserve of memory holds for it as for any other. A transfer has its
source's owner before its first write: when that does not come in time it is `busy`, nothing written.
The naming of a library's types reads another module's program and holds no place of its own: it
waits in the line, for all the readers it tries within one 40 s, and without one the naming stands
and its answer has a warning.

**Saved, or not ended.** An owner that gives up its place ends only when its program is on the disk
(§2.2, W1). One that does not answer within a few seconds counts as at work and the next one is
asked; it ends when it has saved. One whose save failed goes on running and keeps its place, is
asked again no sooner than after a minute, and is named in the log and in a `busy`.

`maxOwners`, the memory of an owner and of an analysis, the idle time and a reserve of
memory are set by an administrator while the server runs (`Design/SERVER_PLAN.md`,
"Resources from the console"). The number of owners holds from the next decision on: raised,
an analysis and a call that wait start within seconds; lowered, no owner is stopped at once, and the next one asked for finds
room only under the new number. The memory and the idle time are an owner's from its start:
one that runs keeps what it was started with.

**The reserve.** While at least one owner runs, another starts only if the memory the server
may still take is more than the reserve and 1 GiB for each owner being started, this one
included (an analysis counts the same; were the two ever counted differently, one that waits for memory
must not stop a smaller one behind it): a Ghidra process takes its memory in the minute after its start, and counts as
one being started until that minute is over. An analysis
is started under the same rule, waits for memory as it waits for an owner's place, and
counts as one being started for as long as it runs. Short of memory, the server does as when
`maxOwners` run: an idle owner gives up its place, in the same order, and the server looks again; when
there is none the call waits as above, and a `busy` then names the memory and not the number. With no owner running one is started
whatever the memory: a server that starts none serves nobody. Where the system does not tell
its memory, there is no reserve.

**A module in work** needs no owner while nothing is asked of it. Its owner gives up its place as any other
does, and ends by itself after the idle time. The module's next call, `ghidra_publish` and
`ghidra_done` too, starts it again, which takes some seconds, and waits for a place as any call
does. Nothing is lost by it: the lease stays, the saved writes stay, no answer depends on
whether the owner ran (§2.1), and a repeated call goes on from there.

**M13. Making a module holds up that module alone.** Ghidra's analysis of a new module
takes from seconds to minutes. While it runs, every call for another module, the
catalogue and the lists are answered as at any time; so it is with any long call of
one module's owner. The analyses run one at a time, in the order they came, and each
counts as an owner under M10: none is started past `maxOwners`. An
analysis that finds every owner at work, or too little memory free, waits in its turn, with no limit of time, and
starts when there is room. It enters the line of M10 when its turn among the analyses comes, at the
place of the call that began it, so that no call waits behind an analysis that could not start. A
call for the module being made waits for it up to 40 s, less than a client gives a
call, and is then answered as if it had come after. Past that it is `busy`, nothing
written; its text says for how long the module has been in the making, how many are
before it, whether it waits for an owner or for memory, and to repeat the call. The analysis goes
on, and a repeated create joins it. A second create shares the analysis; its own
source and `catalog` are recorded and answered as §20.2 says. A finished analysis is
kept when no owner can start for it: the create is `busy`, and the repeat opens the
module without analysing it again. When the analysis fails, every create waiting for
it gets that failure and any other call is told there is no such module. A failure no
create was waiting for is kept and given to the next create of that module. The create
after a failure was given starts anew. On 2026-12-23 an analysis of 141 s held every
`ghidra_` call and the catalogue for as long.

**M14. A question about every module does not open every module.** Some calls ask something
of all the modules' last published analyses and reviews: which hold a type, which link an
entry of the registry, which name a type in their code. To open each one for that takes
half a minute and gigabytes, and several at once ended the server on 2026-12-24 (issue
1e108785).

1. **The extract.** For each stored analysis and review the server keeps on disk an extract
   of what such calls ask, each kept apart: the review's own types with a digest of their
   text, the types it lists as held, the analysis's types with their `shared` flag, the
   entries its functions link, and every identifier in its code, comments, data and types.
   It is found by the digest of its object, never by the module. An object never changes,
   the program that reads it does: an extract carries the version of what made it and a
   sum, and one of another version or with a wrong sum is made again, never read. It is
   written whole or not at all and goes with its object. It is decompiled material: the
   server's user alone can read it, no route, page or error text gives its content or
   place, and no backup, mirror or bundle carries it.
2. **Who uses it.** A publish, its dry run, the type and library writes,
   `ghidra_type_definition` with `holders` and the remarks after a publish learn the other
   holders from the extracts alone. A plan takes the list of analyses through its draft, as
   it takes every file it reads (§8.1), so a module published meanwhile is never missed. One
   reading in a plan still opens others' analyses: the relink of a changed entry opens those
   that hold one of its bodies.
3. **Making them.** One extract is made at a time in the whole server; those a call waits
   for come before the rest, which are made in the background after a start. One that was
   begun is finished though its caller has gone. After the first start with a new version
   many are missing: a publish and its dry run wait under P16; a type write, a library write
   and a take wait up to 40 s, M13's wait among them, and are then `busy` (503) with nothing
   written, to be repeated; what was made stays. One that cannot be written to disk is
   answered from all the same, and logged.
4. **No answer is not "nobody".** Where the holders decide something, an analysis or review
   that cannot be read ends the call with `store_unreadable` as in §7.7 S3, with its
   exception, and nothing is decided. Where they decide nothing the call goes on:
   `ghidra_type_definition` says that the holders are not known, and why; `ghidra_type_uses`
   names each module that could not be read, its uses not known; the remarks after
   a publish tell the others and the log names the module; the move of foreign types passes
   over a module that cannot be read, as before.
5. **`ghidra_type_uses`** quotes lines of code. It opens the analyses whose extract names the
   type, one after another, until `limit` functions are quoted or 30 s have passed, and
   names the modules it did not open from their extracts, without lines and marked so; the
   count of functions is of the opened ones, and the answer says that. One such question
   runs at a time. Another waits for its turn up to 10 s and is then `busy` (503): the text
   says since when a question has been answered and to repeat the call, not to report it.
   It stops at the next module when its client has hung up. The turn is free when the
   reading has stopped, not before.
6. **What does read every object** — the check of the store, a bundle's export — is an
   administrator's, one at a time.
7. The memory taken goes back to the system after each of 3, 5 and 6, after each long step of a
   publish, a `ghidra_done` that publishes and a dry run, and at their end — after a failure and
   after work ended by a close (P16) too.
8. **A published description is read from the store.** `code_query` with `what: "description"`
   answers it and runs no owner: on 2027-01-02 a walk over the descriptions through
   `ghidra_description` started some 200 Ghidra processes in 14 minutes and kept taking the place
   of a module in review. It answers the English of the analysis the call names, by default the
   newest, in `parts`: put together in order, their `text` is the published text to the byte. Each
   part names its `section`, the `## ` heading it stands under, `summary` before the first, null
   after a later `# ` line, which ends a section. A text
   longer than one answer comes in pages; `section` gives one section, `outline` the sections and
   sizes alone. A module with no published description is an answer with none, not a refusal, also when a
   section is asked; a description that lacks the section is refused with the names it has; a
   text that cannot be read is a refusal, never "none". While an owner runs, it says by `live` and
   `unpublished_writes`, as every `code_query` of the analysis does, whether the project is ahead of it;
   with none running it does not say. `ghidra_description` stays as it is: it reads the project,
   unpublished writes among them, and is what shows what a publish is about to carry. Who may use `code_query`
   may read it; no other route, level or page gives it by this.

**M15. A call its client gave up runs to its end at the owner.** When a client cancels a call
or hangs up, each request already sent to the module's owner is still waited for: a write is
done or refused as if nobody had cancelled, and is recorded and saved (§2.2, W1). What the call
held is let go when that ends, the owner's lease included. The client gets no answer; for a
publish and a done, P16 rule 4 says what becomes of theirs.

1. **Whole.** A write the server has begun is finished with all its steps, also one that sends
   several requests: the writes of `ghidra_sibling_transfer`, a write that first takes an
   entry's text, a library call with what it gives back. So a cancel leaves no part of a call
   done and the rest not. A publish, a done and the holder's dry run take such a call as one
   write: they read the program before its first or after its last. A `ghidra_create` records
   the module's source with the making; past its 40 s M13 holds. A write that waits for the
   module to be made or for a place (M10), and what a transfer reads before it writes, end at a cancel, with
   nothing written.
2. **Putting a project away.** A discard, a forget and an administrator's close, once the owner
   is being stopped, are finished. A cancel does not shorten a wait for an owner's end: what
   stops an owner gives it the same time as without one, since it saves first. A save that fails
   does not keep a project from being put away (§2.2, W1).
3. **Afterwards.** A holder whose write was cancelled reads every place the call named before
   it writes there again. A transfer may still be writing then: its places are final once a
   publish or a dry run by the holder has answered. A publish or a done it repeats, as P16 says.

## 5. One schema between the parts

Today the host reads the owner's answers with 363 unchecked casts, and the owner
writes them with 590 single statements. A field one side forgets is silently absent.
Issue f2573d29 took two repairs because the host dropped one field, `entry`, and
nothing said so.

- **M17.** The calls between owner and host are described in one file, and the Swift
  and Java types of both sides are generated from it. A test generates them again and
  compares.
- **M18.** A missing required field, an unknown field or a value of another type is an
  error at once, class `failed`, naming the call and the field.
- **M19.** Owner and host always come from one build: the owner says its schema number
  at start, and the host replaces an owner with another number before the first call. The
  old owner saves first, the lease stays with its holder, and a module being published is
  not touched until the publish is finished. One that cannot save stays (§2.2, W1), and the
  module's calls are `busy` and name the failed save until it can.
- **M16.** The id of a remark, a proposal or a report never reads as a number, because some clients
  send such a word as one: a new id begins with a letter. An older one (`775940e3`) is also taken
  as `id-775940e3`, and a call that brings a number in its place is told so.
- What is *stored* — marks in a project, journals, revisions — outlives a build. It
  carries a version, and an older version is read by a migration step, as
  `WORKSPACE_PLAN.md` does it. Strictness applies to each version.

## 6. What a contract can promise

The contracts cover what our tools do. They do not cover how Ghidra decompiles: which
variables it merges, which locals it invents. Such a complaint is answered with what
the tool guarantees instead: that a write Ghidra did not keep is refused (step 6)
rather than answered as done. Changing the decompiler stays a patch, confirmed by the
person one at a time.

# Part 2. The publish and the registry

## 7. Which entry is this function?

### 7.1 Facts

For each function the owner reports, from one reading of the program:

`address`, `name`, whether it is a thunk or external, `body` (size, full, specific,
short or not), the digest of the bytes its data references point at, the globals it
reads (name, type, GUID or text), what it calls (the address of each callee and the
place of the call; a jump to another function's entry is a call, and so is an instruction
that takes a function's address, as for a callback), the mark, the declined entries. An address
is taken by a memory operand that is that address alone, and in an image based at 0x10000 or
above by any operand equal to it. In an image based at zero a plain number is a number, though a function
starts there, so an address built from numbers (`PUSH imm32`, `sethi` and `ori`, `MOV DPTR`) is
not seen there. **A gap, known and open:** two functions of such an image with the same bytes
that hand over different callbacks by number are taken for one, so a wrong link is possible.
The image's relocation table tells an address from a number, and neither side reads it yet.
Such a reference is a call only, never referenced bytes; a function's address in
a data table is data. A thunk stands for its last target; one that leads back to itself, or has no single direct
target, stands for itself, and a call of it is a call of the thunk. An external function is named by its library
and its name or ordinal.

### 7.2 The rule

`identify(facts of all functions, registry) → for each function: one entry, several, or none, with the reason`

It is one pure function in `CodeAnalysis`. `ghidra_library`, the automatic link,
`library_apply`, the publish's plan, the stored form and the registry's own write all
use its result. Given the functions and the registry, the answer is the same wherever
it is asked.

Each function starts with a set of *possible* entries, and facts only take entries out:

1. A thunk or an external function has no entry.
2. The set is the entries holding the body key or having the body as a variant that links by
   itself (§7.3), without those taken out, those of another
   language (processor and size, as Ghidra names it: x86 32, x86 64, NDS32, 8051) and
   those the review declined.
3. An entry goes out if its referenced bytes differ, or its global there has another
   type, GUID or text. An entry that does not know its own decides nothing. An entry that
   names a global goes out where the reading says nothing of the function's globals (the
   export of an older build): doubt stays the module's.
4. An entry goes out if it calls something else: a call agrees when the entry's callee is
   in the callee's possible set, a call to itself when it calls itself, a call to an
   external function when library and name are the same. This is repeated over the whole
   module until no entry goes out any more. So functions that call each other keep their
   entries as long as nothing refutes one of them.
5. All marks are applied at once, to the sets steps 2–4 left: where a mark names an entry
   still in the set, the set becomes that entry. Then step 4 once more, over the module. A
   mark whose entry is gone, before or after, is refuted (R2).

The answer for a function:

- one entry is left, and so it is for every registry callee reachable through its calls →
  **that entry**;
- one is left, but a function reachable through its calls still has several, or one that
  only a mark binds (6, 7 below) → `waits_for`,
  naming the nearest such callee. Only the direct callees are not enough: a choice further
  down would refute a link already made;
- several are left → **several**, listed for the review. No consistent choice is searched
  for and none is made silently;
- none is left → **none**, with the step and the fact that took the last one out.

Two cases are not decided by the facts alone, and neither links by itself:

6. **A short body** (under four instructions) is identified only with a mark. Without one
   it refutes no caller — the bytes agree, only the name is not proven — and the caller
   waits for it: a link leads to functions that are links themselves.
7. **An entry recorded without its calls** stays possible but is only offered, as
   `calls_unknown`. Other callees are another function (the person, 2026-11), so what is
   not known cannot be taken as agreement. The calls are read from the entry's code, so a
   store of form 2 (§7.7, S4) holds none such.

Two facts of the entry itself decide last: its code gives the function's bytes at this module's
addresses, and its library may call the library of every entry it calls (§7.6). Where one does
not hold, the entry goes out and step 4 is done again, until no entry goes out. Whether Ghidra
calls a reference that takes an address, a datum's or a function's, `DATA` or `PARAM` is no
difference: it says only whether the analysis saw the address handed to a call.

**R1. A mark chooses among entries the facts allow. It never overrules the facts.**

A function that waits is the module's own in the store, with a mark or without one:
`ghidra_library` says the same, and never calls it linked. What the review declined is
part of the artifact (`library_declined`), so the store applies the same rule with the
same facts. An entry's code that cannot be read is a failure, never a fact about the function.

**R2. A mark the facts refute is said, not hidden.** It is F9: `ghidra_library` lists it
with the reason, and the publish unlinks it and names it in `library_unlinked`. Today
such a function becomes the module's in the store while the project goes on saying it
is linked (dda320fc, 85d04590, dc635a83).

### 7.3 Candidates

Entries of the same shape with other constants are not identified; they are offered
to the review with each difference. If every difference is an assert routine's code,
the body is a variant and links by itself. If a difference lies in a call, it is
another function and no reason changes that.

### 7.4 Automatic link

`ghidra_create`, `library_apply` without `address`, and a publish link every function
for which §7.2 gives one entry and whose state is `own`. A library function lives in the
registry alone (the person, 2026-11), and a new entry turns the same body into a link in every
stored module at once, so text a review wrote on it does not hold the link up. It is not
dropped silently either: it stays in the project, the row says `own_text`, and the next write on
the function is refused until the review takes the entry's text (`take_text`) or offers its own
(F14). Text is known where the write was counted on the function (§2.3); in a project of an
older build earlier text stays in the project and is not announced. A further copy of a routine
keeps its own name and is stored as a link. A `candidate` is not linked
automatically: the publish answers that the entry exists.
An entry of kind `ite` is never linked, offered or taken as a candidate in an EC module of another
maker's chip: the address in its body is another register there (§18 W13).

### 7.5 What an offer is

The offers of a publish are its candidates and its edited functions. Each is exactly
one of:

| Verdict | When | Result |
|---|---|---|
| `new` | no entry is identified and the body may enter (§7.6) | a new entry, version 1 |
| `same` | the review says what the entry says, or only gives another reason for its name or signature | nothing written, the function becomes `linked` |
| `addition` | it only fills what the entry left empty, more than a reason | next version |
| `replacement` | it changes something the entry says | refused, unless decided (below) |
| `variant` | §7.3, assert codes only, and the review is the same | a further body of the entry |
| `recut` | the entry's only module gives the function another body | as `replacement` |
| `not_admitted` | §7.6 | refused |
| `name_taken` | another entry has the name | refused |
| `short_of_bar` | the review is not finished | refused, with the gaps |

A `replacement` is **decided** when an agreed proposal holds the same fields the voters
read, or when this module wrote the entry's current version and no other module of its
width holds it. (The person, 2026-11-05 and 2026-11-13.) A name on a decompiler
temporary in an entry others hold stays in the module and refuses nothing (the person,
2026-11-16).

Two completions write to an entry with no new version, because they say nothing new of
the function: the constants, equates and referenced bytes an older entry lacks,
given by a module for which the entry is identified; and the same C printed anew by the
module it came from. Both are part of the plan and listed in the answer.

**The reasons of an entry's name and signature are the entry's.** They stay through every
version that keeps the name, or the signature (one that only names a placeholder parameter does), unless the module gives a new reason of its own.
The words a link writes in their place ("library registry entry …") are no reason and enter no
entry. A reason that changes, or that goes because the name or the signature it was given for
changed and no new one came, is a field of the change like any other (`name_reason`,
`signature_reason`): the dry run, the proposal its voters read and the publish's answer name it.
A new reason alone, also where the entry has none, is `same`: it makes no version and is not
stored, and the answer names it in the entry's row (`dropped`). So is one that comes with an
`addition` while the entry has a reason for the same name or signature: the entry's stays, since an
addition replaces nothing. A `replacement` takes it, as its voters read it.

### 7.6 What may enter

Unchanged (`LIBRARY_REGISTRY_PLAN.md`, the person 2026-11-03 to 2026-11-26): a declared
library; calls only functions the registry holds or takes in the same publish, of
libraries its own may depend on; reads no module data, except a global of a shared type,
a GUID under its registry name, a string of a library without public source, a cited
constant; names no type of a board's library (§16.1 L7); was not taken out.

Candidates that call each other are judged together: the largest set that can enter
enters in the plan, and the others are refused with the callee that stopped them.

A new entry names each callee by the entry that callee is after the write. For a body of the
same publish that is what §7.2 leaves of it: the entry that calls what it calls, or the new one
it becomes; never an entry that only has the same bytes. Where §7.2 leaves several, or none for a
callee that has an entry's bytes, the caller does not enter, and that callee is named. A new entry never takes the id of an entry, a record or
a history, except of a history a stopped write left without its entry. So a new entry is always the entry of the function it was made from.

### 7.7 A function of a stored analysis is a link or the module's own

(The person, 2026-12-23: "it is impossible, the store's structure does not allow it".)

A function of a stored analysis is a **link** when §7.2 gives it one entry; the module then holds
no text of it. Every other function is **the module's own**, and is not a library function,
whatever its bytes. There is no third form: no library function with text of the module, and no
link that leads nowhere. A link once made stays one until the module's own publish decides about
it again (F8, F9): a registry that learns more meanwhile never puts text into a module.

- **S1. One door.** A stored analysis and the registry's index are written through one function
  of the store. It decides link or own for every function that comes with its text by §7.2, from the
  registry as it will stand after the write. A link that stands is left, or moved by a split,
  except in its module's own publish. A link that comes from outside, in a bundle, is taken only
  where this registry has that entry or record for that body, with its code; otherwise that
  analysis is skipped, with the reason. Every writer passes it, whatever it writes there: no other code has the
  way to these files. A mirror is no such store: it copies what the served store decided, and
  has no form (S6). A reading an import keeps aside is no stored analysis; it passes the door
  when it is chosen.
- **S2. One commit.** A write of the registry after which §7.2 gives an entry to a function
  stored as a module's own makes that function a link in the same commit (P9), in every stored
  analysis: the index and all of them, or nothing. So does a split, which moves links to the
  entry that now holds their body. It is told by the effect, not by the kind of the write: an
  entry added, restored or taken out, a body, code or referenced bytes learned. What §7.2 reads
  is therefore in the index itself, the language of each entry and the table of libraries
  included; a build that declares another table writes it as a change of the registry, before it
  opens any route. The revision's number does not move, and `relinked_from` names what the
  analysis was.
- **S3. What cannot be read stops the write.** The index, a stored analysis that holds the
  body or cannot say whether it does, an entry's code: the write is not made and answers
  `store_unreadable`, which names the file and the module, and nothing is written. The analysis
  the write itself replaces or removes does not stop it: that write is the repair. An index
  that cannot be read is never an empty one. A store that has no index holds no entries.
- **S4. An entry has its code.** The registry takes and restores no body without its code, so
  whether a function is the entry can always be answered. What else an older entry lacks (its
  referenced bytes, equates) may stay unknown, and §7.2 says what that decides.
- **S5. What was taken out stays readable.** A body taken out leaves its entry, its text and its
  code in the registry as a record nothing new links to. A link made before leads to the record
  and is read with its text and code, so it is still a link and the module still holds no copy.
  Every link is read as the entry or record it names, whatever the registry has learned since;
  only the module's publish judges it again.
  The module makes the function its own at its next publish (F8, M4), and so its callers where
  the facts then refute them (F9). A restore makes the record an entry again: the links left are
  links to it as they stand, and a function given back meanwhile is linked if §7.2 gives it the
  entry (S2).
- **S6. The store's form.** `store.json` says form 2, and a build writes only into the form it
  knows. A store with neither an analysis nor a registry is new and starts in form 2; one that
  has them and no `store.json`, or one that names no form 2, is of form 1; a `store.json` that cannot be read is an error, never
  a new store. A build from before the form was checked finds a directory where its lock was, so
  it reads such a store and cannot write it. A store of form 1 gets there once, with the server
  stopped: the walk refuses to begin while a publish's journal is open, or when an
  entry has no code that a stored analysis could give it, or a link leads to no entry and no
  record, and names each: the body is taken out, or a module that has it published, with the
  build before; it takes the old lock away
  first and writes the form last, so that no build writes between, and it may be repeated. The way back is the backup from before it.
  The command is deleted when the live store is through; the commit that still has it is named
  here, for a backup of form 1.

Nothing counts copies or repairs them afterwards: there is no such state to count.

## 8. `ghidra_publish`

**Takes** `module`, `dry_run`, `entry_reasons` (entry → why), `full`.
**Needs** the module in work by the caller. A dry run needs no lease.

**Guarantees**

- **P1. Refused whole or finished whole.** A refusal stores nothing. From the journal on
  the publish is always finished, forwards. A reader of the module sees the old revision
  until the analysis names the new one. New entries of the registry can be seen a moment
  earlier; they are complete and valid by then.
- **P2.** It stores the program of one moment. A write made while the publish runs is
  allowed, is not in it, and stays unpublished.
- **P3.** The dry run and the publish make the same plan with the same code.
- **P4.** The stored revision holds the links the plan named, no more and no fewer. So do
  the revisions of other modules that a new entry links.
- **P5.** With no write since the last publish, the same exporter and the same registry, the revision is the same.
- **P6.** Once stored, it is finished even if the server or the owner stops.
- **P7.** What a publish took is `linked` and published; what it did not take is as before.

### 8.1 Four phases

**Snapshot.** One call to the owner returns everything the publish needs from one
moment: the artifact, the review document, the description, the facts (§7.1), the
offers with their gaps, the shared types' comparison, and the write number N. It writes
nothing. What the export needs settled — names of function-pointer members, calling
conventions — is settled by the write that brings the type in, and once when a project of
an older build is opened; a transaction held open over a publish would take other calls'
writes into it. A write that arrives during the snapshot is answered `busy`
(503) with nothing written: within seconds while the owner is exporting and hears no call, and
after waiting up to 30 seconds for the rest of the snapshot. A function with no
write since its C was last made is not decompiled again.

The functions an entry of the registry identifies already are linked before the snapshot, as
a write of the host: their callers' C is then in the same revision. These links stay if the
publish is refused, since the same rule makes them at any other call. A dry run does not
make them, so its C can still name such a function as the module did.

The export changes nothing in the program, in a publish as in a dry run. What it settles in
order to print — names of members, conventions, the registry's states — is written in the
project phase. A dry run of the module's holder keeps the writes out like a publish; anyone
else's does not, and says `snapshot_held: false`.

**Plan.** `plan(snapshot, registry, shared types, proposals, last revision) → plan or
refusals`. It runs on a *draft* of the store: reads see the draft's own writes first and the
folder under them, writes stay in memory. The registry's decision, the revision's number and
the links in other modules are therefore the store's own code, run once, and nothing is
written. It holds:

- the identity of every function and the automatic links;
- the verdict of every offer, every completion of an entry, every unlink;
- the other modules a new entry or body links, each with its new stored artifact;
- the next version of the shared types;
- the revision number, the exact artifact and document to be stored, and their digests;
- the state each function will have in the project afterwards.

All refusals are collected, not only the first. A dry run answers here.

**Commit.** The draft remembers the digest of every file it read, the names in every folder
it listed, every file it looked for and did not find, and
every file it replaces. The commit takes the store's
lock, compares them, and the publish is planned again if one has moved. Then the plan goes into the journal. *From here the publish cannot be refused any
more.* It names each file with its digest before and after, and the contents
lie beside it. Setting them in **decides nothing**: registry, types version, revision,
sources, the linked modules, and last the analysis. A file that holds neither digest was
written since by a program that takes no lock: the publish is put aside and named, and the
module is still due. No other writer meets a commit half done: whoever takes the store's
lock next sets in what is left of it first. The commit is done when the analysis names the new revision.

- **P9. One commit for every writer.** Whatever writes several files of the store — a
  publish, a citation, an administrator's take-out, restore and split, an offer to the
  registry — is worked out on a draft without a lock and put down in one hold of the
  store's lock, with a journal. If what it read has moved, it is worked out again. Whoever
  writes one file takes the same lock for it and reads that file again inside. So there is
  no second lock, and none that is held while something is decided. Only the publishes of
  one module wait for each other, from the snapshot to the end of the project phase. Its
  project is open in one process only, so this order is kept in that process.
- **P10. Every step may be repeated.** A step done twice gives the same store as done
  once. This has its own tests.
- **P11. A publish runs where the store is.** The host opens the store's folder. No host
  publishes over HTTP into another server's store, and the registry has no route that
  writes it. The app and the mirrors read. `byteripper-cas --server` still stores an
  analysis made by a script, each call one write on the server's side.

**Project.** The module's writes wait from the first step until `published_through` is
written down, as they do during the snapshot. The owner gets the states from the plan (marks, links, unlinks), and the
host records `published_through = N`. A function whose own number is above N was written
after the snapshot: it becomes `edited` with the new base. None of this moves `writes`.
Last, the project is saved and copied with the writes held, and the copy is packed into the store
without them held: the packed files are of one moment. Packed with it are the number of writes,
which after the save is the program's own, and the list of unpublished writes, each with its number;
the places since the last save and a loss are not, they are of this project's folder.

### 8.2 Stops and failures

| What stops | What holds afterwards | Who goes on |
|---|---|---|
| before the journal is written | the previous revision, everything unpublished as before | the agent publishes again |
| in the commit | the previous or the new revision, never a mix named by the analysis | the server, at its start, before it opens any route |
| in the project phase | the new revision | the host, at the module's next call |
| one project step fails (disk full, no `zip`, the owner gone) | the new revision, and the journal stays with the step open | the host, at the module's next call; the answer says `unfinished` with the step and the reason |
| the owner answers a step with a refusal (4xx) | the new revision; the answer names the refusal | nobody: the same question gets the same answer. The next publish asks for it again |
| the owner fails at a step (5xx) | the new revision, and the step stays open | the host, three times in all; then the failure is named and the publish goes on without the step, so that a lasting fault does not close the module |

While a publish is unfinished:

- *in the commit*: nobody meets it. The next writer of the store sets its files in first,
  before its own;
- *in the project phase, `state` not written*: the host goes on with it before it passes on
  the module's next call. If it cannot, the module's writes, publishes and dry runs are
  `busy`; reading goes on. A step that failed is left alone for a few seconds, so that
  reads do not each wait for it to fail again;
- *only the packing left*: nothing is held up but what would throw the project away
  (§8.6, rule 8), and a later publish of the module, which
  packs the project as it then is, takes its place.

The connection to the agent is not part of the publish: if it breaks, the publish goes
on. `ghidra_unpublished` says `publish: running` with its phase, or the revision that
was stored.

### 8.3 Refusals

| Code | When | `next` |
|---|---|---|
| `not_in_work`, `held_by_another`, `lease_closed` | §2.1 | `ghidra_take` |
| `administrator_only` | `ghidra_forget` of a module with a published revision (§2.1) | ask an administrator; to drop unpublished changes only, `ghidra_done` with `discard` |
| `publish_running` | this module is being published (§8.6) | repeat the same call |
| `older_tools` | the project was made with a patch this build lacks | report |
| `short_of_bar` | an offer is not finished; the gaps are named | finish it, or remove the candidate |
| `no_body`, `undecoded` | nothing to hold, or a jump into undecoded bytes | remove; `ghidra_redecode` |
| `reads_module_data` | each datum with address, name, type | name and type it, cite it, or remove |
| `calls_outside`, `calls_wrong_library` | each callee | propose the callee first, or remove |
| `taken_out` | with the reason and whose addresses it uses | remove |
| `board_type` | an entry's text names a type of a board's library (§16.1 L7); each type and board. An entry the registry holds whose text names that type already stays and is listed only (§8.4); a change that brings one in is refused as a new entry is | name a type of the chip or a number; or correct the type's library |
| `writes_lost` | writes made before were lost with their owner (§2.2, W3) | `ghidra_take` |
| `name_taken` | another entry has the name; which one, and how it differs | another name, or link |
| `replaces_entry` | the fields, the version, the module that wrote it, the holders | `take_text` and add; or propose |
| `replaces_type` | each type and who wrote it | align; or propose |
| `entry_exists` | a candidate is identified as an entry | `library_apply` |
| `reason_unused` | `entry_reasons` names an entry this publish does not move | drop it |
| `store_unreadable` | a file the decision needs cannot be read (§7.7, S3); the file and the module. Of the class `failed`, before anything is written; every other writer of the registry or of an analysis answers it too | report |

**P8.** `name_taken` can never name the entry the function is identified as: that case is
`same`, `addition` or `replacement`. Six reports were exactly this contradiction.

### 8.4 Answer

`revision` and `changed`; `library` with `added`, `updated`, `variants`, `unchanged` (a
count unless `full`), `linked`, `unlinked`, `kept_in_module`, `completed`,
`taken_as_origin`, `agreed`; `types` with the version and what was taken; `links`;
`evidence` (citations that do not hold), `stale_links`, `gates` (unanswered records), each
with rows of its own; `warnings`; `unfinished`. A dry run has the same fields and `refusals`.

`warnings` is every part of the publish that could not be done, as `code` and `text`; the
revision is stored. All of them are kept, none takes another's place.

| Code | What was not done |
|---|---|
| `library_settle` | the module's links were not settled with the registry: before the export of a publish, or as `ghidra_create` opened the module |
| `library_facts` | an entry did not learn its equates |
| `library_marks` | the project was not told which entries its functions are |
| `types_merge` | the review's types were not merged into the shared archive |
| `project_kept` | the project was not packed into the store |
| `other_board` | a held type stays at its version, since the newer one would bring another board's type (§16.1 L7) |
| `board_member` | a type this publish shares is made of a board's (§16.1 L7) |
| `board_type` | the text the registry holds of an offered entry names a board's type already: it stays (§7.6, §8.3) |

**P12.** Which entry an offered function became is said by the registry's write, with the
version, and by nothing else: the links of the stored revision and the project's marks are
made from that answer. The write finds the entry by the body and by what the body calls.

### 8.5 A republish by the server

An administrator can have the server publish any set of modules again, so that their C is
what this server's Ghidra and its patches print (`POST /ghidra/v1/republish`, by `modules`
or by the `document` they were made from; the person's decision of 2026-12-19). No agent
takes part. One module at a time, in the order given, under the holder `Republish job`.

**P13.** Each module is published exactly as an agent's `ghidra_publish` would publish it
(the person's decision of 2026-12-19: the job is the agent's republish, done without an
agent): the settlement with the registry, the registry entries and shared types it offers,
and the new C, in one revision. What would refuse an agent's publish — a type conflict, a
registry refusal — lists the module with the refusal, and nothing of it is stored. An
export the store already has makes no revision.

**P14.** A module is skipped, with the reason, when another holder has it in work, when its
project holds writes not yet published or a loss not yet told (§2.2, W3), when a publish of it is unfinished, and when it was
never published. The job takes no module it skipped.

**P15.** The module is given back without a further publish: a listed module stays at its
last revision. The job stops after the first failure that is not a refusal —
an owner that does not answer, a store error — and after a stop asked for; the rows so far say which modules were done. A module the job held when the server
stopped is free again when it starts.

### 8.6 A publish longer than a client waits

**P16.** `ghidra_publish`, its dry run and `ghidra_done` without `discard` answer within
40 s, less than a client gives a call (the person's decision of 2026-12-24).

1. **The wait.** The 40 s hold everything the call waits for: the module being made (M13),
   the owner's start, the turn, the store's lock. Past them the answer is
   `publish_running`, of the class `busy`: for how long the work has run, in which phase,
   that a revision may be stored already, and to repeat the same call at once, since the
   repeat does the waiting. It refuses nothing: the work goes on, and M5 does not speak of
   it. The work waits for its owner's place (M10) with no limit of its own: past the 40 s the
   answer is `publish_running`, its phase says that it waits for a place, and the repeat joins it. An owner answers
   one call at a time: the work waits for one that is busy with another's dry run, and is
   not refused for it; the call itself answers `publish_running` at 40 s as for any long
   work. A `ghidra_done` with `discard` publishes nothing and is not bounded by the 40 s: it
   answers when the project is put away, or `busy` when it cannot be (rule 8). Its answer is
   kept as rule 4 says when the client had hung up, or the repeat would hear only that the
   module is not in work.
2. **The same call** is the same tool with the same arguments by the same holder; `full`
   chooses only what is printed and does not count. It joins the work that runs, starts no
   second one, and waits at most 40 s itself.
3. **Other calls meanwhile.** While a publish or a done of the module runs, any other
   publish, done or dry run of it, `discard` and `ghidra_forget` are answered
   `publish_running` and change nothing. A dry run is no reason to
   refuse a publish, done or dry run of another; they wait for the owner's turn (rule 1). For
   writes §8.1 holds; a read or a write that finds the owner busy with an export is answered
   `busy` within seconds, and nothing is written. A holder has one dry run of a module at a time; its next with other
   arguments is answered `publish_running`.
4. **A kept answer.** An answer, a refusal or a failure that no call was there to receive,
   also because the client had hung up, is kept for its holder, and the holder's next same
   call gets it, once. It says that it is a kept one and when it was planned: a refusal may
   have been resolved since, and the call after it plans anew.
5. **What drops it**: whatever makes the holder's call a new one — its new lease, a write
   under its lease after the answer was made, another publish or done of its that starts — and a close by an administrator, a forget,
   the server's stop. Another holder's take and writes do not, and a `take` by who already
   holds the module changes nothing (§2.1) but the refusal after a loss (§2.2, W3). A loss drops a
   kept dry run and a kept refusal, which speak of writes that are gone; the answer of a stored
   revision stays.
6. **Before the right.** Joining the work and getting a kept answer come before §3's step
   3: a `ghidra_done` may have given the module back by then. Nothing is carried out.
7. **Writes during the work** are allowed (P2). An answer says how many came after its
   snapshot and are unpublished. With such writes a `ghidra_done` stores its revision,
   keeps the module in work and says so. The count and the giving back are one step, with
   the module's writes held; so it is for a done that finds nothing to publish. The count
   is the living owner's: one that is silent is waited for by the work, never guessed at.
   M10, choosing an owner to give up its place, passes over one that is silent. A library
   call and `ghidra_ec_reapply` work out their write for a while: §3, step 3 is asked again
   when it is made.
8. **A close by an administrator** ends the work before the journal is written, and the
   holder is told `lease_closed`. From the journal on the close waits for the end of the
   publish, the packing included: the next holder's program is the one packed in the
   store. While a step stays open (§8.2) the project is not moved: the close is `busy`
   and names the step. The same holds for `ghidra_done` with `discard`, and for an earlier
   publish of which only the packing is left. The project is moved only when its owner has
   ended. One that exports, before a journal is written, is ended for it; the caller it
   exported for is told `busy` and to repeat the same call, the holder of a closed lease
   `lease_closed`. One that does not end keeps its folder: the close, the `discard` or the
   `ghidra_forget` is `busy`, the lease stays as it was, and nobody is told that it was
   closed. `lease_closed` and `held_by_another` name
   the last revision with its time.
9. **`ghidra_unpublished`** says of a module `publish: running` with its phase, or how the
   last publish or done ended: the revision with its warnings, or the refusal. Reading it
   uses up no kept answer.
10. **Work nobody waits for** counts as a running call: its owner is not stopped for M10.
    The server's own republish (§8.5) is no client's call and waits to the end, for a place too:
    that all owners are at work is no failure that stops it.

On 2026-12-23 every publish and dry run of a module of 1200 functions timed out at the
client: the revisions were stored, and nobody could read their refusals or type conflicts.

### 8.7 Who published a revision

**P17.** A revision says whose agent published it, in `publisher` beside `by`, which keeps
its meaning. It holds one of three:

| Field | Who |
|---|---|
| `account` | the login of the account that owned the token when the publish's request came |
| `token` | the name of a token that belonged to no account then |
| `job` | the server's own job: `republish` or `retype` |

`by` is what the client says of itself; `publisher` is what the server knows.

- The server fills it from the request's token and from nothing else: an argument, the query, a
  body and the `agent` name a caller gives do not reach it. The local MCP socket has no token,
  and its revisions have no `publisher`.
- It is written once, with the revision, and is no part of what is compared when a publish decides
  whether anything changed (P5): the same content published by another account makes no revision. A
  token given to another account later changes no revision either. A job's revision is a revision of
  its own: the one before it keeps its publisher, and where only the newest revision is shown, the
  last one that is not a job's is named beside it.
- It is the account of the request that started the work, not of a repeat that joined it (P16). The
  revision is prepared with it before the commit, so a publish that the server finishes after a
  restart (P6) has it too.
- A module whose stored analysis another module's publish links anew (P4), or a walk of the store
  writes again, gets no revision by that, and its revisions keep their publishers.
- It holds a login, never the person's name, and never a token's id or secret. Whoever may read the
  store sees it: with a token, signed in to the console, or over the local MCP socket, whose reader
  has the store itself. No other answer holds it, the public card (`SERVER_ACCOUNTS.md` §8) among
  them.
- A revision without it is from before the field, from the local socket, or from a script that
  writes the store directly: it is shown by its `by`, and no user is guessed. A reader that does not
  know the field passes over it.

## 9. The other tools of this part

### 9.1 `ghidra_done`

Publishes when `writes > published_through` or when the review grades stored for the
module differ from today's grades, exactly as `ghidra_publish`, then gives the module back. A
refusal is the publish's, and the module stays in work; so do writes made after its
snapshot keep it (§8.6, rule 7). With nothing to publish it gives
back and makes no revision. With `discard` the changes go to the Trash. A change of the
registry alone is no reason to publish: a link it refuted is listed by `ghidra_library` as
`refuted`, and the next publish of the module settles it.

An agreed proposal of the module's types, or of registry entries it would replace, that waits is
no reason to publish. The answer names it, with its types and entries, in `proposals_waiting`, and
says that `ghidra_publish` settles it, with the module taken again. With `discard` it says the
same, and no proposal is applied or closed. The answer of `ghidra_take`, a second one by the same
holder too, names in `proposals_waiting` what is agreed and says that `ghidra_publish` settles it;
it asks the proposals alone, no owner and no archive.

The answers of `ghidra_take` and `ghidra_done` carry `reports_to_confirm` (§9.6).

### 9.2 `ghidra_library`

Reads only. Every function in a relation to the registry is in exactly one list:
`linked`, `edited`, `to_link`, `several`, `waits_for`, `calls_unknown`, `candidates`, `refuted`, `declined`,
`duplicates`, `taken_out`. `refuted` alone is about the mark, and stands beside what the
function is now. Each row gives the reason in the words of §7.2. With `id`: the
entry.

### 9.3 `ghidra_library_apply`

| Call | On | Does |
|---|---|---|
| no `address` | every `to_link` | F3 each, its own transaction |
| `address` | `own`, `candidate`, `linked` with one entry and no text of a review | F3 |
| `address`, `id` | `several`, or a short body | F3 to that entry |
| `address`, `reason` | other constants, none in a call | F3 as a variant |
| `address`, `take_text` | any with one entry | F3 or F5, the review's text dropped; on `linked` the text only |
| `address`, `decline` | any entry listed for it | F6 |

Refused: `no_entry` (none is identified), `facts_differ` (the call, datum or global),
`reason_needed`, `name_in_module` (another function of the module has the name),
`ambiguous` (several and no `id`, for a decline as well), `edited_text` (D1).

**Declining has consequences and says them.** A function linked to an entry that calls the
declined one no longer agrees with it (§7.2, step 4). The same transaction unlinks these
callers (F9), then the callers of those, as far as it goes, and the answer lists them all. The dry
run lists them beforehand.

### 9.4 `ghidra_library_candidate`

F1, F2 and F14. Refused: `entry_exists` (the function is identified and has no text of its
own to offer, or is `edited` and offers it already), `kind_unknown`, `no_body`.
The bar is not checked here: the publish checks it.

### 9.5 `ghidra_library_cite`

Writes to the registry, not to the module, so it needs no lease. It is allowed for a body
this module holds. Refused: `body_unknown`, `guid`, `file_or_line_missing`. Same file and
line replaces, another adds, `remove` takes away, and the history keeps each.

### 9.6 `ghidra_issues`

- The reports sent with the caller's token, newest first, open and closed. Every session that uses
  the token shares them, so the counts below include what another session sent.
- `status` keeps the reports at the statuses named: `new`, `investigating`, `waiting_for_data`,
  `fixing`, `testing`, `awaiting_go`, `awaiting_window`, `deployed`, `awaiting_confirmation`,
  `resolved`, `no_change`. `id` answers one report, whatever its status and whatever `status` says.
- A page holds at most `limit` reports, 1 to 200 and 50 by default, and at most 80,000 bytes of
  them. A report larger than that is a page of its own: its `arguments`, `answer`, `expected` and
  `note` are left out, and `texts_left_out` says so. `next` is the id of the page's last report,
  or null at the end; given back as `after`, the next page starts behind that report. A
  report sent between two pages moves none of them, and `after` holds when its report has left the
  filter meanwhile. `total` counts what the filter keeps.
- `brief` gives `id`, `at`, `tool`, `module`, `status` and `last_note`, the newest note of its
  history.
- `awaiting_confirmation` counts the token's reports at that status, whatever the filter.
  `ghidra_take` and `ghidra_done` give the same count as `reports_to_confirm`. They leave the field
  out where the count is 0 or cannot be read, and neither call fails for it.
- Refused: a `status` not on the list and an `after` that is none of the token's reports
  (`invalid`), an `id` that is none of them (`not_found`). A report of another token is refused in
  the words of one that does not exist.

### 9.7 `ghidra_review_rules`

The review kit through a tool, for an agent that has no way to read MCP resources: a subagent of
Claude Code gets the tools of a server and not its resources. The app's own MCP server offers it,
to whom it offers the kit (`Design/SERVER_ACCOUNTS.md` §8); it needs no lease and changes nothing.

- `path` names a file of the kit, `ghidra-review/SKILL.md`, or its whole address,
  `byteripper://kit/ghidra-review/SKILL.md`. Its `text` is what the resource of that address gives,
  to the byte, the Mac's name put in. Without `path` the answer lists the files with what each is.
- A page holds whole lines, at most 24,000 bytes of them; a longer line is a page of its own. The
  pages joined are the text. `next` is null on the last page.
- `kit` is the version of the whole kit. A `next` from another version, or of another file, is
  refused: pages of two texts are never joined.
- While the server cannot be reached, the answer is the last copy fetched, as the resources give it.
- Refused: a `path` the kit does not have (`not_found`); an `after` without `path`, or one that is
  not a `next` of this file and this kit (`invalid`); every call while there is no kit (`refused`).
  The app's tool answers with the sentence alone.
- The lead's role names this tool. Where the server's text is from before it, the app adds the
  sentence.

## 10. The cases the tests cover

The tests follow the contract, not the issues. Each line below is a set of tests, and each
combination in it is a case. A case names its rule; a script lists the rules, transitions
and refusal codes that no case names, and fails when there is one.

| Set | Cases |
|---|---|
| Identity | each step of §7.2: agrees, differs, unknown on either side; one, several, none left; with a right, a refuted and no mark, and two marks that contradict each other; normal and short body; an entry without calls; a callee with several entries; thunk and external callees; self-call, tail jump, two functions calling each other, a chain of three; each language |
| Identity is one | the same program asked through `ghidra_library`, apply, dry run, publish and the stored revision gives the same entry for every function |
| Function states | every transition F1–F14; every event in every state it is not for, refused with nothing changed |
| Link or own | for each writer of S1: a library function arrives as text and is stored as a link; the index, another module's analysis and an entry's code unreadable, each answered with nothing written, and the write that replaces the unreadable analysis taken; a taken-out body read through its link, then published, then restored; a split; an entry that learns the bytes that decide between two; a bundle's link to an entry this registry lacks; a caller that waits for a short body; the registry changed between the plan and the commit; stopped after each file of the commit; every stored analysis read afterwards holds links and own functions only |
| Verdicts | every row of §7.5, from the entry's module and from another; decided by proposal, by origin, not decided; the entry changed since the review |
| Admission | every rule of §7.6, alone and for a group of candidates where one fails |
| Publish | first, unchanged, changed; every refusal alone; several at once; with and without review, description, types |
| Publisher (P17) | a caller naming another in every argument it has; a token of nobody's; a token given away after a publish; the local socket; each job, and the revision before it; the same content published again by another; a history from before the field; a request without a token |
| Questions about every module (M14) | a publish learns another module's hold of a type and of an entry, and opens no other analysis; a module published while another publish is planned counts with its new holdings; an analysis that cannot be read ends a type write, a library write and a publish with `store_unreadable`, and the writer's way stays closed, while `ghidra_type_definition` and the remarks go on and `ghidra_type_uses` names the module it could not read; an extract cut half way, with a wrong sum or of an older version is made again; one goes with its object; two calls that need the same extract make it once; a type write while extracts are still being made; a relink of many modules, then a publish; one that cannot be written to disk; a type named only in a comment is found; the most used type of the store is answered within a client's time and names every module; six `ghidra_type_uses` at once: one runs, the others are answered or `busy`, and a publish meanwhile is not held up; a question whose client hung up stops, and the next starts only then; the answers with extracts are those without, for every type and entry of a store, on the copy of the real one too; on Linux the memory after a question is that of before it, give or take a stated amount, and after repeated publishes and dry runs of a large module the process stays within one |
| A published description (M14, 8) | the parts of every page joined, against the stored text: several sections, a heading in a fenced block, no heading, a line longer than a part; one section, a section not there, the outline; no description, with a section asked and without; an object that cannot be read; no owner asked for |
| A held type under a name of Ghidra's (§16.1 L3) | a publish and a take with the copy alone, with another X beside it, with two copies and no X; a second publish that finds nothing to rename; the same text and an older one; its signature in the same category; data that changes its size |
| Another board's type (§16.1 L7) | named by a write of a UEFI module (`c`, a signature, a variable, a datum), with and without EDK2's of that name, and by a take; the module's own board's taken. A chip type made of one: by value, in an array, two levels down, through a pointer, as a signature's parameter, in a circle; two of two boards, both named. In the program already: held, own, on neither list. Boards from a description before the first publish, two boards, other case and spaces, a source without a board, no source. The library under the tag alone; a member without one; records unreadable. Of another size and another board at once. A newer version of a held type that gains one, beside others that are brought on and one that waits for its size. An own copy with the same text, another, a new one, and an own type made of it. One refused item in `items`. A transfer between two boards, and between two modules of one. A proposal by a module that holds the board's type and is not of the board. An entry that names one. The host's call without the boards fails |
| Dry run | for every publish case: the same plan, and nothing changed in program, project, store and `writes` |
| Refusal | for every code of every tool: program, states, store, lease and `writes` compared before and after |
| Writes during a publish | in each phase, on an offered function and on another one |
| Stops | after each step of the commit and of the project phase, before and after the step is noted; the result compared with a publish that was not stopped |
| Failures | each store and owner call failing once, and always |
| An agreed proposal's end (§16.1 L2, §9.1) | each line of the list, by a pure decision; an amendment applied; held already, closed by a publish that is refused, and named by it; a dry run foretells and closes nothing; a done without writes and a take name the one that waits; an enum member left out refused by name, a comment left out kept; a registry field the registry took meanwhile, and one that shows no difference; a stored publish that has not finished: its proposal applied, not closed, and in no list of those that wait; a comment of one type with a description of another; a dropped field the next one moved up over |
| Longer than a client waits (P16) | the repeat joins; a different call meanwhile; a write during a long done; a refusal kept, resolved by an agreed proposal, then the repeat and the call after it; a done repeated after the module was given back, after another holder took it, and before the work ended; a write between the snapshot and the giving back; a stranger's dry run beside the holder's publish, one that ran before it and two that come after it; a close before the journal and after it; a close and a discard between the commit and the packing, and after a packing that failed: the next open has the program of the last revision; a close, a forget, a count of writes and a read of `ghidra_unpublished` while the owner is silent; a library call and a `ghidra_ec_reapply` whose module was given back, and taken by another, before the write; an owner's record that names another process; two puttings away at once; a discard whose client hung up, and its repeat; another's dry run ended by a close; an owner that does not end, for a close, a discard and a forget; the making of the module and the publish within one 40 s |
| Room for an owner (M10, M13) | the order of giving up: a module in nobody's work before one in work, one in work and not used for five minutes before one used since or one just started that has served no call, the idle longest within each, and the last kind too when there is no other; an idle owner gives up its place though its module is in work or holds unpublished writes, and the writes are there when it runs again, with the same count of unpublished ones; one at work never ends; one ended between two writes of a review leaves a dry run, a publish and the undo of a refused call as they were. **A save that fails**: the owner keeps its place and its writes, at a place asked for, at the idle end and at a replacement; a discard goes through. **The line**: served in the order of the calls, two calls of one module as one, which stays while one of them is left; a write cancelled in the line writes nothing; a call for a running owner does not wait; nor does one behind a second analysis that waits for its turn; after 40 s `busy`, nothing written; the 65th is `busy` at once. **Two programs**: two transfers at once over two places, in opposite directions over one, both end; so does one whose source's owner has the extra place when that module's own call needs a second program; a second call that keeps the extra owner at work; a transfer whose export takes longer than 40 s. **Work that outlives its call**: a publish that waits past 40 s is `publish_running` and its repeat gets the revision; the republish goes through while all are at work. The number raised while an analysis waits; short of memory an idle owner gives up its place, with none running one is started, one started within a minute counts; an analysis waits for memory and starts when it is there; a changed value is kept, one outside its bounds changes nothing |
| A call given up (M15) | a write cancelled while the owner answers: it is done once, and the next write, a take and a done go through; a transfer cancelled at its first write: all are written; a publish and a done during it read the program after its last write; a discard and a forget cancelled while the owner saves: it ends by itself, the project is put away, the discard's answer is kept; many reads cancelled as their answers come, and the owner still answers |
| Two writers | two modules offering the same new body, the same name, the same type; each other writer of P9 between the plan and the commit, and between two steps of it; every writer of P9 called from inside a held commit |
| Repetition | each step of the commit and of the project phase done twice |
| `writes` | grows by one for every writing tool; stays for each thing §2.2 names; after a kill it fits the program on the disk |
| Lost writes (§2.2, W1–W3) | saved 10 s after the first change and not put off by further ones; no save without a change; after a slow save, after a long call; a save and a record that fail, told. At a start: many saved writes and one lost, only that one named and gone from `ghidra_unpublished`; killed between the save and the emptying of the record, and between the steps of the start; a loss that cannot be put down; a second loss before the first was told; a project of an earlier build. A write, a publish, a dry run and a done refused, a read marked; a take tells it, a second one too, a write ends it, a refused write and a dry run do not; two agents under one holder; the server restarted in between. `discard`, forget and a close not refused, the next holder sees no loss. A write marked as outside the program. A write during the packing, the pack opened elsewhere: of one moment, no loss, and unpublished without an owner. Killed in the commit with a write after the snapshot, saved and not saved. A kept dry run dropped, a kept revision given. The server's jobs pass over. A stop saves first |
| Leases | every row of §2.1; the owner's token lapsed |
| Letting a project go (§2.1) | each caller — the holder, another, a `review` token of an administrator's account, an administrator, the server's local socket — by published or not, by held by the caller, by another, by nobody, closed; a close, then a forget, then an open; a revision stored between the first question and the turn; a first publish in its journal; an owner that does not end, then a refusal in the turn; a store that cannot be read; an `admin` token whose account has lost the administrator's role or is disabled; the console's route refused to an observer by the server |
| Reports read back (§9.6) | each filter alone; `id` at another status than `status` names; a report sent between two pages, and `after` whose report has left the filter; a page cut by its size, one report over the bound, `next` null at the end; `brief`; an unknown status, an `after` and an `id` of another token; a take and a done with the count above 0, at 0 and unreadable |
| The rules through a tool (§9.7) | every file of the kit, its pages joined, against its resource; no text, no last line end, CRLF, a line over a page; `after` of another file, of another kit, made up, without `path`; no kit; the lead's role with and without the tool's name |
| Schema | each call with a field missing, unknown, of another type |
| Stored forms | each older version of marks, journals and revisions |

Most sets need no Ghidra: identity, plan and commit are pure Swift or run against an owner
that answers from prepared facts. With real Ghidra there is a smaller set: that the owner's
facts are right, that a change arrives in the program, and one publish from end to end for
each of PEI, DXE and EC. In the run that decides about a deploy, a test that cannot find
its Ghidra fixture **fails**. Today such tests are skipped, and the run is green.

## 11. The 43 issues against the rules

| Rule | Issues it answers |
|---|---|
| §7.2, one identity | e4c7b60d, cbffc53d, 787b26b6, 38a7f82b, 8381ceeb, f2573d29, df8c0e9c, dda320fc, 85d04590, dc635a83 |
| M3, F6, decline | 208c50d8, 22b4a577, 93d59e47 |
| M6, P3, one plan | c6aea112, 3676616e, ba552538, a77a320e |
| §7.1, right facts, one reading | d92d6b88, 458a6f76, 42abc327, 6d64f49d, 1c7c8c82 |
| §7.3, candidates and short bodies | 968b956b, 33cc22d2 |
| §7.4, duplicates | a49e77a0 |
| §7.5, §9.4, verdicts and entries without C | 1e5ffc80, 3b9b96b0, 6feea19a |
| §7.6, admission of shared globals | 5b6ade08 |
| §7.5 as applied to types | 8e641998, 7f2d75ae, 7c5142fe, df2e22df, 0e3e55f8, 40feff02 |
| §8.2, what is published and finished | a79e4989, 638be099 |
| §2.1, one lease | ce3740de |
| §3, step 6, a change that arrives whole or not | df74bdc2, 24c094eb |
| §4, the refusal's text | fd3a6fa0 |
| Not answered by this contract alone | ed2c2d6c: writes lost when an owner is killed. The owner saves within ten seconds as a rule and a loss is told (§2.2, W1 to W3). a3cd4090: a wrong citation check, a defect of that check only |

The shared types follow the same verdicts as the registry, by the person's rule of
2026-11-05 and 2026-11-13. Their own contract (what is the same type, an addition, a
placeholder) comes with `ghidra_type`, because the comparison is the same one.

**The types of an EC module** (NDS32, 8051) have a rule of their own, agreed with the EC
reviews' manager on 2026-12-16: they describe a board, and one name's values and texts may
differ between boards for a reason.

- Each processor has its own shared archive: `Nds32`, `I8051`. One rule names it, in the
  host (`archiveBits`) and in the owner (`typeGroup`); a merge that left no file of that
  name stores nothing. A processor that is none of these shares no types.
- The same type is one that says the same everywhere: members, places, packing, values,
  comments and descriptions. An integer is its size and sign, whatever it is called.
- A type that differs in anything, or that is made of one that does or points to one, stays
  its module's. Which these are is settled for all types before any is merged, so neither
  their names' order nor a circle of pointers changes it. The shared type is not changed, the
  publish is not refused for a type that differs — one without a library is refused as §16.1 L1
  says (`type_library`) — and `type_conflicts` lists the name.
- Taking the EC types out of the x86 archives leaves what is not an EC's own: a base type
  (`INT8`, which EDK2's archive for 32-bit modules does not hold), a type a review of a
  module of that archive defined and published, and one a type that stays is made of. A module
  that only uses such a type keeps its own copy, and its next publish shares it as its own.
- A board takes none by itself: a type the program does not hold is not brought in because a
  write names it. The shared one says what another board means by the name, so the review reads
  it with `ghidra_type_definition`, which names the module it is from, and takes it with
  `take_shared` unless it is another board's (§16.1 L7). The refusal says so.
- Only a new or an identical type is shared. A module corrects a shared type it wrote while
  no other module of its width holds it (§16.1 L2), each type for itself, whatever else of it
  differs.

## 12. Order of the work

Each step ends with its set of tests and leaves a working server. The old code of a step is
removed in that step.

1. The schema and generated types for the calls this part uses (§5).
2. The facts in one owner call, and `identify`. The places that decide today are
   replaced by it: the owner's match, the host's plan with its callee check, the stored
   form. The host's marks after a publish and the registry's write are replaced with the
   plan (step 3), which hands both their decision.
   Until step 5 the new identity only *reports* a refuted link; nothing is unlinked in a
   project that today's code would leave.
3. The plan. The dry run answers from it first; then the publish uses it, and the second
   implementation is deleted. The commit of the plan's files came with it, and with that the
   remote writer's end (P11): a draft needs the store's folder. Two plans are the same when
   they decide the same — verdicts, links, revision number, the digests of the artifact and
   the document; the journal's name and the times in the histories differ.
4. The project phase with its recovery; the store-wide lock of a publish removed, so a
   module waits only for itself (P9); changes of the registry put down whole; the route
   and the client's calls that wrote the registry over HTTP removed. Journals of today's form
   may lie in any store of the released app: the code that finishes them stays for them
   alone, for one release.
5. The function states and the tools of §9, F9 included, with the marks of kept projects
   migrated and `writes` moved into the program.
6. The contracts and the rework of variables, types and signatures; then the other tools.

Before step 2 replaces anything, the old and the new identity are both run over copies of
the stored modules, once, and each difference is explained. This is a check of the rework,
not a permanent step of a deploy.

Done on 2026-12-15 over a copy of the live server's 245 modules, 26,235 functions: 56
differ, each explained, and in each the new answer is the one §7.2 asks for.

- 40 lose an entry: a function they call, directly or further down, is not the entry's
  callee. Today's code compares a caller with the callee's body alone and does not ask
  whether that callee was refused; it also never compares an entry that lists its callees
  but has no code (four functions calling another `IsDevicePathValid`).
- 14 gain one: 13 call an unmarked short body, which now counts as possible; one calls its
  callee through a thunk, which now stands for its target.
- 2 carry a mark the old plan passed over in silence: one declined, one taken out.

The stored form was compared the same way on 2026-12-16, over the copy's 463 analyses,
65,094 functions: each of its 5,275 links was put back into instructions and stored again
by the old code and by the new. Both keep every link and add none. The comparison found
one fault of the rule before it was used: a reading with no word of its globals — an old
export — had counted as agreeing with an entry that names one (§7.2, step 3).

## 13. What the code does today against this contract

Found by reading; the ones marked * were not reproduced.

| # | Today | By the contract |
|---|---|---|
| C1 | Five implementations of identity | corrected: §7.2 |
| C2 | A publish links functions in the program **before** the registry decides, so a refused publish has changed the project. The dry run does not link | corrected: the links are made in writes of their own before the program is read, as at any other call, and the dry run lists them |
| C3 | The dry run is a second copy of the publish's decision, and exports without refreshing the registry states the publish refreshes | M6 |
| C4* | The export and the offers are two calls. A write between them is in one and not in the other | P2 |
| C5* | The number recorded as published was read after the store steps, so a write made during the publish counted as published | corrected: the count is read with the program (§2.2) |
| C6 | The steps after the decision decide again: an entry's code can be refused after the publish was accepted | §8.1, commit |
| C7 | Failed steps after the commit are noted as done and reported in a text field | corrected: a failed step stays open (§8.2), and what a publish gave up on is a warning with a code (§8.4) |
| C8 | `library_apply` on an edited function makes it `linked`: the review's text stays in the project and nobody is shown it. The tool's description says so, the answer does not name what was hidden | corrected: D1 |
| C9 | Where several entries match, apply and decline take the first | corrected: both ask for `id` |
| C10 | A linked function whose entry is taken out gets the entry's text; one that declines the entry does not | corrected: the text is copied wherever the project held none (M4) |
| C11 | Any exception in an apply is answered like a refusal | corrected: M9 |
| C12 | The count of writes followed Ghidra's modification number, which also moves with what the host does itself, and a `done` compared whole exports to find out whether anything was written | corrected: the count is an option of the program, moved in the transaction of the change. A project from before takes the number its `writes` file holds. The number each function keeps comes with its state (step 5) |
| C13 | `LIBRARY_REGISTRY_PLAN.md` still describes tags, `replace` and `fill`, which are gone | corrected |
| C14 | Citations, take-outs, restores, splits and relinks do not take the lock a publish holds | P9 |
| C15 | Other modules are relinked by a step that decides after the commit, and applied proposals are noted after the journal is gone | §8.1, commit |
| C16 | The owner looked for `review-types-Ia32.gdt` for every program that is not 64-bit, the host kept an NDS32 program's types as `Nds32`: the merge went into a file nobody read, and the shared NDS32 archive was empty. An 8051 program's types went into the x86 archive `Ia32` (versions 221–227 hold 47 of the Getac EC's) | corrected with the rule of §11 for EC modules; at the next open of a 32-bit x86 module the 47 types leave `Ia32` as a version of its own, all but one an x86 type is made of |

### Decisions

Left to the maintainers by the person on 2026-12-15 and settled after the review.

**D1. Applying an entry to a function with text of a review (C8)** is refused with `edited_text`. The
agent says what it wants: `take_text` drops its text, a publish offers it. It costs one
more call, and nothing a review wrote disappears without being named.

**D2. Declining an entry that linked functions call (§9.3)** is allowed. All callers it
refutes, direct and further up, are unlinked in the same step and listed. Refusing it would
make the agent decline them one by one from the top.

**D3. A link the facts refute, found at a publish (R2)**: the publish goes through, the
function becomes the module's with the entry's text, and the answer names it, with the
entry's version that refuted it and who wrote that. Refusing would stop a review because of
a change someone else made in the registry.

### Outside this part

The activity log and the code index are made after a publish and from it; a failure of
either is logged and changes nothing above.

# Part 3. Variables, signatures and types

Status: reviewed by a second session and settled, 2026-12-16. Order of the work: §14, then §15, then §16.

## 14. `ghidra_rename_variable`

### 14.1 What can be named

Ghidra keeps one variable per storage and first use. The decompiler shows its own symbols,
and only some of them stand on a variable that can be kept. A call names a **place**, and a
place is exactly one of these:

| Place | Given by | Is |
|---|---|---|
| parameter | `ordinal` | one parameter of the prototype |
| slot | `storage` on the stack | the bytes `[offset, offset + size)` of the frame |
| register | `storage`, `first_use` | what the register or pair holds from that instruction on |
| value | `storage` (`HASH:…`), `first_use` | one value of a decompiler temporary, with all values it is joined to by a branch |
| whole storage | `storage`, `shared` | every symbol the decompiler shows on that storage |
| leftover | `storage`, perhaps `first_use` | a variable in the function's table that its C does not show |

**V1. One resolver.** One function turns the arguments into a place, or refuses. The single
call, `items` and a transfer from a sibling module use it. It answers `no_variable` with the
places now on that storage, or `ambiguous` with the first uses to choose from. A slot may be given
by the bytes it is to have, but not with `shared`: where no variable has that offset and size, and
the call's `type` is exactly that long, the shorter local the C shows at that offset is the place, and
§14.3 says what gives way. A `first_use` given has to be that local's; where several
locals still fit, it is `ambiguous`. A parameter is never that local: there it stays `no_variable`. The local is a part of the
new variable like any other inside its extent: a name a review gave it is in `locals_removed`, and a
transfer is refused where a review gave it a name or a type (V9). So an array one module
holds whole goes on a sibling's slot the decompiler split into its parts.

**V2. What cannot be kept is said before the write**: `not_nameable` for a temporary with no
variable behind it, a piece of a parameter the body never sets, a thunk's variables (they are
its target's). The refusal says where the value comes from, when it is known, because that is
what can be typed instead.

### 14.2 The order of one write

1. Resolve the place (V1).
2. Read what is there: the table's variables, the decompiler's symbols, the parameters.
3. Nothing to change — the same name, and the very type the place has: its path in the
   program, not the name it prints, since two types can print alike — answers `unchanged`
   and writes nothing. `writes` does not move.
4. **Plan what gives way** (§14.3), from the places and sizes read in 2. A refusal comes here.
5. In one transaction: remove what gives way, then write the name and the type.
6. Decompile again and check §14.4. Anything that does not hold rolls everything back.
7. Answer what was read in 6.

**V3.** Ghidra is never asked to find out what is in the way. Today the overlap is looked at
after the write, so where Ghidra refuses the write, the rule for it is never reached: that is
`ec5a1b25`, fifteen one-byte slots under one fifteen-byte structure. Where Ghidra refuses
all the same — a rule of its frame the plan does not know — that is `overlap` with what Ghidra
said, never `failed`.

**`items`** are separate writes (M7), each with its own check. The decompile that checks one
is the reading the next starts from, so a call costs one decompile for each item and one
before the first.

### 14.3 What gives way

A type of another size gives a slot another extent. For every other variable on the frame:

| The other variable | Then |
|---|---|
| lies wholly inside the new extent | it is a field of the new type now, and goes; named by a review or not |
| reaches over its edge, named by a review | `overlap`: refused, with the variable and its storage |
| reaches over its edge, the analysis's own | goes: it holds no work, and the decompiler makes what is left of it anew |
| is a parameter or the return address | `overlap` |
| outside | untouched |

For a register: a leftover that the C does not show goes. One the C shows is refused
(`overlap`), for a register pair and its part alike: one of them is named, and the other is
said in a comment.

A value and a whole storage keep their size: another size is `wrong_size`.

**V4.** Everything that went is in `locals_removed`: `name`, `storage`, `first_use`, `type`,
`named` (a review had named it) and `why`: `inside`, `edge` and `leftover` by the plan, and
`replaced` for an unnamed one Ghidra itself took off. An item that names a place
an earlier item of the call took in is `no_variable`, with the variable that holds it now. It replaces `absorbed`,
`replaced_hidden` and today's `locals_removed`.

### 14.4 What holds after a write that is answered as done

- **V5.** The function decompiles, if it did before. A leftover may be renamed or removed in
  a function that does not.
- **V6.** The C prints the name at the place asked for, and the decompiler uses the type.
  For a leftover, `shown: false` says that the C prints nothing of it.
- **V7.** Every other name of a review is still there, on its place, except those in
  `locals_removed`. The parameters are the same in number, order and place. A name that
  stays in the function's table and that the C printed before and prints no more — the
  decompiler dropped the value — is in `locals_hidden`, with the fields of V4 but `why`.
- **V8.** With `shared`, every symbol of that storage has the name.
- **V9.** A name a review gave is changed only by a call that means to change it. A transfer from a
  sibling module does not: where its plan found no name at the place, the write says so
  (`only_unnamed`), and a place whose variable has a review's name by then is refused
  (`named_already`, with the name it has) and nothing is written. Where the name and the type there
  are already the ones sent, nothing is written either and it counts as taken (`unchanged`). A type
  a review set on a variable that has no name yet stays: the name alone is written (`type_kept`).
  A write whose type would take in a variable a review named or gave a type (§14.3) is `named_already`
  too, with that variable's `storage` and `type`, and its name where a review gave one. It is
  about one place: `only_unnamed` with `shared` is `invalid`. The owner decides it, since only the decompiler says which values are one variable: a value inside a named one, a
  named stack slot, two values the write before it in the same transfer joined. The transfer lists
  it among what was not taken.

A write that breaks one of them is refused: `not_kept` (V5, V6, V8) with what the decompiler
did instead, or `would_drop` (V7) with the names. That the decompiler joins two values is
its own decision (§6): the tool says with which variable, and changes nothing.

### 14.5 Answer

The same fields for every place: `function`, `place` (its kind), `name`, `storage`,
`first_use`, `type`, `unchanged`, `shown`, `locals_removed`, `locals_hidden`. With `items`, one such row or a
refusal for each (M7). `stale` is `shown` turned round, and goes.

The refusals of this tool: `no_variable`, `ambiguous` (V1); `not_nameable` (V2); `overlap`
(§14.3, V3); `wrong_size`; `not_kept`, `would_drop` (§14.4); `named_already` (V9); and `name_taken`, when another
symbol of the function holds the name: the answer names it with its storage and first use,
which is how to rename it. A call that names no place, or no name and no type, is `invalid`.

### 14.6 `ghidra_function_locals_reset`

Removes the variables named, or all. It is the way out of V5: it is allowed in a function
that does not decompile, and answers whether it does now. Each removed variable is listed as
in V4. A name that is not there is `no_variable`, and nothing is removed. It is a write of the
review on that function: a linked one is `edited` after it, like after any other.

## 15. `ghidra_signature`

A prototype is these parts: name, return type, parameters (name and type each), convention,
places (`storage`, `return_storage`), registers kept (`unaffected`), `no_return`.

**S1. What is said is set, what is not said stays.**

| Part | Not mentioned in the call |
|---|---|
| name, return type, parameters | always said: they are the C text |
| convention | stays, unless `EFIAPI` or a convention's word is in the text. `unknown` is settled (S4) |
| places | given by hand: they stay while the number and sizes of the parameters are the same, otherwise the convention gives them again and the answer says `storage_reset`. Never by hand: the convention's |
| `unaffected`, `no_return` | stay |

By hand means the places are not those the rule of S2 gives the function's present prototype.
Nothing is marked in the program for it, so a project made before this rule is read the same.
Parameters and result are told apart: either can be by hand while the other is the rule's, and
`storage_reset` names which went. A registry entry's prototype (§7) is taken whole, and keeps
nothing of what stood there.

**S2. Places by rule.** Without places given by hand: a 32-bit UEFI stack has no hole before
a 64-bit value; an 8051 function takes Keil C51's registers. Where the rule has no answer,
the call names the parameter it stops at, says that Keil keeps it in the function's own
segment of XDATA or DATA, asks for `storage`, and changes nothing: `storage_needed`.

**S3. A place fits its type.** The number of places is the number of parameters, each as large
as its type, none used twice. Otherwise `wrong_storage`, with the parameter.

**S4. The convention agrees with the body.** What it takes off the stack is what the
function's returns take. One left `unknown` goes to the first that agrees; if none does,
`convention_stays_unknown` says why. A convention that does not give the places the parameters
have by hand is dropped, and `convention_dropped` names it if the text asked for it. One the text names is set as said (S1), and one that stands
stays: where it does not agree, `convention_disagrees` says what each takes.

**S5. Read back.** The prototype, read from the program after the write, has the types, places,
convention and flags asked for; the function decompiles if it did before. Otherwise
`not_kept`. Every name a review gave to a local is kept, or is in `locals_removed`, as in V4:
`why: parameter` where a parameter now lies on its place.

**S6.** The answer has `before` and `after`, each with every part. What changed is the
difference of the two, so no part needs a field of its own for "was". Where they are equal the
answer says `unchanged`, and a call whose every part stands already writes nothing.

The refusals: `invalid` (the text does not parse, or the language has no such register),
`wrong_storage`, `storage_needed`, `name_taken` (a local holds a parameter's name, or the module
has another symbol of the function's name), `not_kept`.

**S7. A thunk has no prototype.** The call on it signs the target, and `thunk_of` names that;
the name in the text is the thunk's own. A
target linked to the registry follows §2.3, F7: the write is a write on the target.

### 15.1 Where a pointer points

On the 8051 a pointer points into one of several memories, and the type has to say which.
Without it Ghidra takes code memory, and prints a code label for an address in XDATA:
`aa813f60`.

**S8.** In a module of a processor with several data memories, Keil's word before the `*`
names the memory, in a signature, for a variable, in `ghidra_type` and `ghidra_set_data`
alike: `BYTE xdata *Index`.

| Word | Memory | Size of the pointer |
|---|---|---|
| `code` | CODE | 2 |
| `xdata` | EXTMEM | 2 |
| `pdata` | EXTMEM, the page in P2 | 1: refused, the page is not in the type |
| `idata`, `data` | INTMEM | 1: one type, named with `idata` |

- Keil's generic pointer, three bytes with the memory in the first, is no pointer type here:
  the decompiler cannot follow a memory that is known only as the program runs. It is a
  structure of three bytes, and reading through it prints as the call of Keil's helper.
- A two-byte pointer without a word stays what it is today, code memory; the answer says
  `points_into`, so the reader sees which memory was taken.
- The program holds such a pointer as a typedef of Ghidra's own kind for it, named
  `BYTE_xdata_ptr`, and the C prints that name. The name alone, in a text from another program
  (a registry entry's signature), makes the type where it is missing. Tried on 2026-12-16 in Ghidra 12.2: a caller
  then prints the variable in XDATA and no code label, for `xdata` and `idata` alike, and a
  structure's fields are read through it.
- The word is in the type's C as it is read back, and in the shared types. Two types that
  differ in it are different types, also for the comparison of the shared types (§11), which
  prints a pointer without its memory today.
- In a module of another processor these words are refused: `no_such_memory`.

## 16. `ghidra_type`

One call does one of these, and the schema allows no mixture: **define** (`c`), **describe**
(`name` with `description`, `comments`, `display`), **take** (`take_shared`), **delete**
(`delete`), **withdraw** (`delete`, `shared`, `reason`). A definition may carry the
description and comments of what it defines.

**T1. Define.** The C is parsed apart from the program, and the program is written only when
the whole text was read. Today Ghidra's parser writes into the program as it parses, and some
six repairs put back what it overwrote: the fields' comments, the numbered function types,
types the text only mentions, categories, equates, enum widths.

The text is parsed into a set of its own, which looks names up in the program, the shared
types and EDK2. What the text defines is then put into the program in place of what it had;
every other type that came along stands for the program's own and leaves it as it is, also
where the copy differs in a comment. No `.conflict` copy is ever made. A type the program took
from EDK2 and the text defines is replaced in its place and is the review's from then on: there
is one type of a name, not two beside each other. The answer names it in `edk2_replaced`,
because every use of it in the module follows.

The parser numbers the types written inside others — a function pointer, a nested structure, an
enum without a tag — from 1 in every text, and names a callback after its parameter. They are
this text's alone, so they get names of their own before they go in: `STRUCT_Field`,
`STRUCT_Part<offset>` for a member without a name, `FUNCTION_Parameter`; where another type has
that name already, a number follows it. A member renamed or removed takes its type with it, if
nothing else uses it. A function type the
program holds under such a name takes the text's prototype (`member_types_replaced`).

On an 8051 a pointer says its memory here as in a signature (§15.1), also to the structure being
defined, and the C as the program prints it defines the same types again.
Its bit fields go from the least significant bit of their unit, as Keil lays them out, and are
cut into units as Ghidra's parser cuts them: Keil starts a new unit where the type changes, the
parser does not. Where the two would disagree inside a byte the C is refused (`invalid`): fields
of types of different sizes sharing a byte, a field running over its unit's end, and a bit field
directly in a union, which belongs in a structure inside it. Bits without a name stay without
one, on every processor; `: 0` on an 8051 is kept as the bits it leaves unused.

**T2.** Of the program's types, a definition changes those the text defines, and no other. A
type the text only names is looked for in this order: the program, the shared types of its
processor (not an EC module's, §11; not another board's, §16.1 L7), EDK2. If none has it: `unknown_type`, with the name.

**T3. A type keeps what the new text does not speak of**: each field's and member's comment, by
name; the description; the category; an enum's width while its values fit; the equates bound to
members that remain. What could not be kept is listed, each with its reason.

**T4. The same definition is `unchanged`**, and `writes` does not move. "The same" is the one
comparison that the merge into the shared types uses (§11): the publish and this call cannot
disagree about it, and a change of the comparison changes both. What it leaves out on purpose,
such as how a field's value is shown, is compared here beside it.

**T5. Every use follows.** A redefinition that changes a type's size lists the data, the
locals and the structures that hold it by value, since their layout moved. One that would lay
the type over instructions or over another named datum is refused with the places (`overlap`).
No function changes its state by this: a linked function whose C prints the type otherwise is
not edited (§2.3).

**T6. Delete** refuses a type in use, with the uses. **Withdraw** is §7.5's rule for the
shared types and does not touch the program.

**T7. Read back.** The answer has the last type's C, size, alignment and path as the program
holds them now; `definitions`, for each type of the text its name, path, size and whether it is
`new`, `changed` or `unchanged`, and `inline` for one written inside another; and `unchanged` for the whole call. Beside them, where there is
something to say: `comments_kept`, `comments_from_c`, `comments_not_placed`, `not_kept` (T3),
`equates_kept`, `equates_orphaned`, `resized` (T5: `types`, `data`, `structures`, `locals`),
`member_types_replaced`, `edk2_replaced`, `bit_fields_from_lsb`.

**T8. What a call says beside the C.** `library`, `revision`, `group` and `size` are said of every type
the text defines, `size` of each enum among them; a type written inside another is not one of them.
`description`, `comments` and `display` are said of the last. A name and the tag under it (`_X` or
`X_TAG` of `X`) are one type (§16.1 L2): what is said with `typedef struct _X X;` is said of `_X`, also
where the program held `_X` before. So is the only name a review gives a structure or an enum whose
tag is spelled otherwise (`typedef struct _FOO { … } BAR;`). A typedef that only gives another type a
second name (`typedef UINT32 X;`, `typedef EFI_GUID X;`, `typedef EFI_GUID *X;`) keeps no description
or comments: the texts of the type it names are that type's, and a call that gives the name either, an
empty description among them, is refused. A function type's typedef is not such a name. A transfer
carries a description with the type that keeps it, and none for a second name. A width one of the
enums does not fit refuses the call. A raw value in `display`'s `none` is a whole number of 64 bits;
one past the signed range is given as hex text (`"0xFFFFFFFFFFFFFFFF"`), and a number there is refused
(`invalid`), because a client's JSON may have rounded it.

Refusals by name: `invalid` (the text does not parse or declares no type, a typedef of itself, a
width its members do not fit, a description or comments for a second name of a type, two verbs in one
call), `unknown_type`, `overlap`, `not_kept`,
`no_such_memory`, and of shared types `taken_type`, `set_aside` and `other_board` (§16.1).

### 16.1 A shared type is a library's

The person's decisions of 2026-12-20 and 2026-12-21: a type in the shared review archive is a
library type, as a registry entry is a library function, and a library's type lives in the library.
Every type a module's program holds is one of two:

- **a library's type**: the archive holds it — its library named, or awaiting one (L5). No module
  owns it, not even the module that wrote it. Each module whose program holds it holds a copy only
  because Ghidra decompiles from the program's own types. The copy is the archive's: it is brought
  to the archive's version (L3) and changed only as L2 says.
- **the module's own type**: no library has it. Only such a type is on the module's own list and
  is offered by the module's publishes as its own.

An EC module may hold under a name of the archive a type of its own board that differs from the
archive's (`EC_EVENT_CODE` of NM-D711, one value more than NM-D562's): it is the module's own type,
as L5 says. What follows is the two kinds applied case by case.

**L1. One library.** Every type of the shared archive belongs to exactly one library, which an
agent names, and the same list is a library function's:

- the specifications, reference code and toolchains: `edk2`, `amd`, `intel`, `toolchain`, and `standard:<name>` for a
  published standard that is no vendor's (`standard:i8042`, `standard:smbus`);
- the firmware vendors: `insyde`, `ami`, `phoenix`;
- the laptop makers: `lenovo`, `dell`, `getac`, …; the ODMs: `compal`, `quanta`, …;
- the chip and core vendors: `ite`, `nuvoton`, `ene`, `andes`, …;
- `board:<board>` for what only one board's images share (an EC RAM layout of NM-D562 is
  `board:NM-D562`).

The name is definite: an agent that does not know the library does not name one, and there is no
"inferred" library. A type whose name and layout are those of an EDK2 header is `edk2` without
being named; a type that has an EDK2 header's name and another layout is not: it is an older
revision (L6), given with its `revision`; without one, a publish refuses it — as a replacement
where the archive holds the name, and otherwise as `type_layout`, naming the header and the fields
that differ — so `edk2` with another layout never enters the archive. The types a type is
made of that enter the archive with it, and have no library named of their own, take its library.
A publish that would put a type into the archive without its library is refused (`type_library`),
naming the types and how to say it (`ghidra_type` with `library`). The library is part of the type
in the archive: a later version keeps it unless an agent names another with `ghidra_type_library`
(`bits`, `names`, `library`, `reason`), which writes the archive's next version, takes no module,
and is recorded.

**L2. A library's type is held, not owned.** A program holds a library's type by taking it —
`take_shared`, or resolved from the archive by name — or by writing it: a type the module defines
with `c` and a library is offered by its next publish, and once that publish has put it into the
archive the module holds it as every other module does, and no later publish offers it except as
its writer's change (below). A module *holds* a type it has taken or written, at whatever version of the
archive's its copy is, until it edits it; L3 brings the archive's version to those types only. For
the writer's way below, a module whose program has a copy the same as any version of the archive's,
taken or not, counts as a holder too; a module whose program has a type of its own under that name
(an EC board's, L5) does not. `ghidra_type_definition` names the writer of the archive's version and
the modules that hold it.

Taking a type, here and in L3, gives the program's own type of that name the archive's content where
it stands, so every use of it stays, an operand named by an enum's member among them. What it is
made of is the program's: a type the program has of that name stays as it is, whichever category it
is in, and one it lacks comes along; no `.conflict` copy is made. What comes along is held as well,
so a publish brings its next version too (L3), unless it is a typedef of a number, a pointer or
another type. With a structure taken at a revision (L6) comes the member the archive's structure of
that revision is made of, held at the revision that one has. A type named after the structure and
its member (`NAME_Member`) is part of the structure and comes with it, unless it is on the module's
own list, its writer's unpublished change among them: then it stays and is named in
`members_differ`. A part is not listed by itself: a structure whose part has moved in the archive is
no longer the archive's, and a publish takes both (L3). The answer says what the reviewer has to
look at: `members_differ`, the types it is made of that the program has otherwise;
`equates_orphaned`, the operands whose enum member is gone; and, where the size or a field's offset
moved, the functions, locals and data that use it, as in L3.

A type is the archive's when it says the same itself: its fields, their places, names and comments
and the names of their types. What a member's type says is that type's matter, so a structure is
held, and `same`, while a member's type is the module's own; a part (`NAME_Member`) excepted, as
above. A typedef of another named type (`typedef EFI_GUID X;`) says only that name: X takes the
name, and EFI_GUID stays as the program has it.

A take is refused, naming the reason and with nothing changed, where L7 says and in two more cases. A type it is made of by
value has another size in the program: that one is taken first (`member`, and `members` when there
are several); where the program holds it at a revision (L6), the structure is taken at that revision
instead. Or the program's type is of another kind, a structure where the archive has an enum: its
uses are given another type and it is deleted first. A placeholder, a structure without a field or a
typedef of `void *`, is no such case and takes the archive's type whatever its kind; only a
structure cannot become a signature, which nothing holds by value.

A type held under two names, a typedef's and its tag's, is edited under both, whichever the call
says.

A library's type changes in one of two ways, the same as a registry entry (§7.5):

- *By an agreed proposal.* A module that finds a library's type wrong or incomplete proposes the
  type as it should be: `ghidra_type_propose` with `c`, the whole type with its field comments,
  checked as a definition and nothing written, and `description` where a description changes: one
  text for the one type `c` defines, or an object, type name to text, for several. A type whose
  description alone changes is named in the object and need not be in `c`, and `c` may then be left
  out; its C is then the archive's as it stands, not the program's copy and not a type of the
  module's own under that name. A structure or an enum and the typedef of its tag are one type
  with one description, read and written under either name (`X` of `_X` or `X_TAG`): the proposal
  of `typedef struct _NAME { … } NAME;` covers both names. One proposal's types are voted on
  together and applied together or not at all; where the archive's version of one has changed
  since the proposal was filed, none is applied, the answer names that type, and the proposal is
  closed as not applied with that reason, so that a new one can be filed. A proposal of a
  description alone changes nothing of what the proposing module holds: a type of its own under
  that name stays its own. For such a one a changed comment of the archive's version counts as
  changed too; where a proposal changes a type's C, a member's comment written since does not, and
  stays when the proposal is applied, as the publish's refresh reads the archive; only where the
  proposal changed that same comment to another text, or has no such member any more, does it
  count as changed. A description written since counts wherever the proposal gives that type one.
  Voters are shown the archive's and the proposed text of each C and of each description side by
  side, a function type's too. Refused, with nothing filed: one text where `c` defines several
  types or is left out; a name in the object that the archive does not hold, that the module
  neither holds nor has a type of (one whose take L7 refused is allowed), or that it holds at a
  revision (L6: such a type is proposed alone, with its revision); a structure's typedef and its
  tag both named; a typedef that only gives another type a second name, which has no description
  of its own; an empty text; a description over 16 KB, or those of one proposal over 128 KB
  together. A text the archive has already is passed over as a C it has already is, and a proposal
  with nothing left is refused. So is one made without `c` and `description` when it has no
  registry entry and the archive has the layout of each of its types already: such a proposal is of layouts alone
  (line 1 below), so the refusal names the types and what does differ, their comments or their
  description, and that `c` or `description` proposes that. A proposal the publish itself files (L5) is
  no such one, nor is a `change` of the registry (§7.5). The object of `description` is taken
  as a JSON text too, as some clients send it. It is agreed by two agents other than its author, or decided by
  the person in the console. An EC module proposes the same way a type of its own that differs
  from the archive's (L5) when the archive's type is no other board's: its library is a chip's, a
  standard's or a vendor's and the proposed text, its description included, names no board
  (ghidra-ec rule 2a), or it is `board:<board>` of the module's own board (L7); it holds the type
  once a proposal that gives it in `c` is applied. A type of the archive without a library is
  given one first. A type that differs because the boards differ is no proposal but a type of that
  board, under the board's suffix and `board:<board>`. The proposing module's next publish puts
  the text into the archive as its next version, the module holds it as before, and every module
  that holds the type takes it at its own next publish (L3).

  **What becomes of an agreed proposal.** Each publish of the module settles it. One named in the
  journal of a stored publish is applied, whatever step of that publish is still to follow. For
  every other the first line that fits decides, in this order:

  1. *Closed: held already*, when the archive holds all its texts, the C with its comments and
     each description, and the registry each of its entries with the fields proposed. A comment
     written since that the proposal keeps (above) is no difference. The note is "not applied: the
     shared types hold it already, version N"; where the module has the type as its own, it adds
     that `ghidra_type` with `take_shared` takes it.
  2. *Closed: changed since*, as said above, when the archive's version of one of its types is
     neither the one the voters read nor the one proposed, or a field of one of its entries is
     neither.
  3. *Closed: no longer offered*, for a proposal made without `c`, an L5 migration excepted, when
     the module no longer has the layout of any one of its types, or no longer offers one of its
     entries with the fields the voters read: a reason (§7.5) the voters were not shown is such a
     field too. The note names the fields that differ. A comment is no layout. Entries are proposed
     only without `c`, so this line decides for every proposal that has one.
  4. *Applied*, when the publish is stored and leaves the archive with all its texts and the
     registry with all its entries, whatever of them it changed: a type replaced or amended (a
     comment, an added enum member, a name over a placeholder), a description, an entry.
  5. *Waiting*: it stays agreed, and `warnings` says what holds it back. So also when the archive
     moved while the publish was decided; the next publish settles it.

  No agreed proposal takes an enum member out of the archive, nor the comment of a member or field
  that stays. `ghidra_type_propose` refuses a `c` in which a member of the archive's enum has no
  successor, and names each such member. A member's successor is the one of the same name, or else
  one of the same value that is no other member's successor. A comment or a description that `c`
  leaves out is filled in from the archive's when the proposal is filed, and named in `kept`: the
  voters read what will be in force. An L5 migration is filed the same way, the enum members and
  comments only the archive has filled in instead of refused. A structure's or a union's `c` may
  leave a named field out, since layouts are corrected so: `fields_gone`, in the answer and in the
  proposal as its voters read it, names each named field of the archive's text as filed whose
  name is gone, unless a field whose name is new to the type and no placeholder stands in its
  place; of a union, whose members share one place, each whose name is gone and whose type no such
  field has. An L5 migration has `fields_gone` too. A proposal made
  without `c` is the module's own type as its publish offers it: its layout alone is compared in
  lines 1, 2 and 4, its comments are the last publish's, members only the archive has stay, and so
  does a comment of the archive's where the module has none; neither is a difference.

  Lines 1 to 3 are settled before the proposal's text is made the module's own and before any type
  is merged. A closing needs no revision and stays when the publish is refused; the refusal names
  it. A refused publish applies nothing. A dry run foretells each line and changes nothing: one
  that would be applied is in `types_agreed`, an amendment or a description too, and one applied
  for its registry entries alone in `library_agreed`.

  A proposal is about the type the
  module holds, the module's own type of that name, or a type whose take L7 refused: a type held
  at a revision (L6) is proposed with that revision and compared with it; a proposal that names no
  revision for a name the module holds at one is refused. (Code still owed on 2026-12-24: the tool
  refuses every proposal of a type held at a revision, and a function type's description, which
  Ghidra keeps only as a comment the owner does not read yet; those refusals are this gap, not a
  new defect.)
- *By its writer alone.* The module that wrote the archive's current version, while no other module
  of its width holds it, changes it with `ghidra_type` or
  `ghidra_equate`. Its next publish offers the change as a
  replacement that §7.5 decides by its writer, and does not bring the archive's version back over
  it first (L3). A `taken_type` refusal says whether this way is open, and why not.

In a UEFI module any other edit of a library's type, by whichever call — a member, a comment or a
description `ghidra_equate` would give a held enum too; naming a constant with a member the enum
has is no edit — is refused (`taken_type`), naming
`ghidra_type_propose` — an EC module's goes as L5 says — since the next publish would put the archive's version back over it and the fix would be lost. A field's
comment is part of the type's C, after the field (`UINT32 PeimCount; // …`).

**L3. A publish brings the archive's version.** Where the archive holds a newer version of a type
the module holds, the publish puts it into the program before the export, except a change its writer
is offering (L2). A type that cannot be taken (L2) is a warning with its name and the reason; the
others are taken, and one that waited for a member's type after that type. Where the size or a
field's offset or size differs, it still takes it, and its answer lists the type with the functions,
locals and data that use it (`types_refreshed`), and a remark with the old and the new layout is
written on the module's ticket for its verifier. Where the new version renames the type or a field,
the remark also lists each old name with its new one and the functions whose plates, comments or
locals still name the old one, for the module's review to correct. A held type the program has only
under a name Ghidra gave a copy (`X.conflict`) is X again first, here and in a take, and the answer
says so with the old name and the number of its uses (`types_renamed`, `renamed` in the dry run and
in a take). A copy whose own content has the name X beside it gets it too: its signature goes to
`/functions`, its structure under its tag, which the row names (`content`); where that place is taken as well the copy stays, listed
with no other type beside it, and is reported. Where the program has another type named X, whatever
its text, or two such copies and no X, all stay as they are: which is meant is the review's to say.
The answer lists the held one each time, with the others and the number of uses of each
(`types_set_aside`, `set_aside` in the dry run), until the review has renamed or deleted the others;
it does not count against the level, and is a warning as well while it is not the archive's version.
A take of X is of the X the program has; with copies alone — two of them, or one that cannot have
its name back — it is refused (`set_aside`) and names them. A type the archive no longer
holds is the module's again, as it is, and the publish says so:

- *Withdrawn as a library's type* — the withdrawal names the type it is (`is`:
  `PEI_CORE_FV_HANDLE`, with the source file as the reason). The program keeps the old type, listed
  among its own types with the type it is, and it is unfinished review, counted against the
  module's level: the review retypes what uses it with the library's type and deletes it. The name
  never enters the archive again: a publish that offers it lists it in `type_conflicts` as
  withdrawn and shares nothing of it.
- *Taken out* for any other reason — the module's own type, as before it was shared. The name
  stays out of the archive as long as the withdrawal stands; a publish that offers it lists it in
  `type_conflicts` as withdrawn, as above.

**L4. Where it is shown, and what it counts for.** The code panel lists the library's types a
module's program holds with its library functions, under their library (§ the panel's "Shared
Libraries"), types first, the module that wrote one included; a board's library is a node under
the board's name. The module's own types stay under its own, and an EC type stays in the module's
groups (ghidra-ec rule 9) as well. Only the types the module's program holds are listed — those its
code and its types name, with what they are built of — never the rest of an archive. A scalar —
any type of EDK2's ProcessorBind.h, `UINT32` and `BOOLEAN` too — is nobody's to read and is left
out (the person's word, 2026-12-20); a header's alias of one (`EFI_PHYSICAL_ADDRESS`,
`EFI_BOOT_MODE`) is a name the C uses and is shown, and so is `EFI_STATUS`, whose members are the
status codes; Ghidra's name for an anonymous inner structure of a header (`_struct_1336` in
`EFI_FFS_INTEGRITY_CHECK`) is listed with that header's library, since its parent's C names it. A
revision is listed under its library with the revision beside its name.

What a type counts for (the person's decision of 2026-12-21): a library's type counts against the
review of its writer — the module that last wrote its text into the archive; a library named with
`ghidra_type_library`, or the console's own changes, do not change who it is; a proposal the person
agrees in the console makes its author the writer, as any agreed proposal does — until it is complete — every field
named or commented and, where a library's source has it, the library's structure under the
library's name (L6). The first is counted from the type; the second is a reviewer's reading,
which reaches the level as a withdrawal naming the type it is (L3) or a remark on the writer's
ticket. It counts for or against no other module that holds it. An applied proposal, an L5 migration too,
makes its proposing module the writer of the new version, and what that version leaves open
counts against its review from then on; of a type whose description alone it changes, the writer
stays who it was. A type of the archive
whose library no agent has named yet (L5), even when its writer is known, or whose writer is
unknown, counts against the archive, and the module's level does not change for it. One the module
holds (L2) with no library named — a structure, an enum or a function type alike — is listed in
Shared Libraries itself, above the named libraries and under none of them, marked as lacking its
library; it is never among the module's own types (the person's word, 2026-12-21). One whose
library is named and whose writer is unknown is listed under its library. An EC module's own type
under a name the archive holds — a different text, or the same one not taken (L5) — stays among
its own; and an EC type stays in the module's groups (ghidra-ec rule 9) as well, whether its
library is named or not.

**L5. What was shared before these rules.** The archive and the modules held types before L1 and
L2; nothing of it is lost on the way.

- *Types without a library.* `ghidra_type_library` with `bits` alone lists the archive's types that
  have none, those with no record of their writer again under `unrecorded`; the Review Manager
  hands the list out — for the `Nds32` and `I8051` archives the EC reviews' manager — and an agent
  names each with `ghidra_type_library`. A type with no record at
  all — shared before the archive recorded who wrote a type — also takes its library from the
  publish of any module whose copy is the archive's to the letter (`same`) and names one
  (`ghidra_type` with `name` and `library`); a copy that differs names nothing, and who wrote it
  stays unrecorded (PeiCore's `PEI_DEFERRED_FV_INFO`, 2026-12-21).
- *Types a module wrote before L2.* A UEFI module's own type that its earlier publishes put into the
  archive, and whose program's copy is the archive's current version, is held from its next publish on,
  as L2 says of a type it writes now.
- *Types that came along before they were held* (L2) are on neither list, as are those a text
  brought in by naming them. They stay so: a refusal or a warning that names one as a member of
  another size says which to take, and `take_shared` puts it on the list.
- *Copies a module still holds as its own*, unless L7 says otherwise. Where a UEFI module's own list holds a type that the
  archive holds with another text — 139 names on 2026-12-20 — the module's next publish
  (`types_adopted`, `type_migration`) takes a copy the same as the archive's at once, and files
  another as a type proposal for that type before taking the archive's version, so a reviewer
  decides which is right. Each such proposal says so ("L5 migration, the version <module> held at
  revision <rev>"), and none is decided by a vote cast automatically or by the writer's way of L2:
  each waits for a reviewer's reading or the person's decision. Agreed, it is applied as L2 applies
  any agreed proposal: its text becomes the archive's next version, with the enum members and
  comments only the archive has, at the module's next publish, and the module holds it.
- *A type the review defined since the module's last publish* is no such copy. Where the archive
  holds it differently and it is not another board's (L7), the publish refuses it as a replacement (§7.5), naming
  `ghidra_type_propose`, unless the writer's way of L2 decides it.
- *EC modules* (agreed with the EC reviews' manager, the person's decision of 2026-12-21). An EC
  module's own copies are not migrated: two boards can hold different types under one name, and
  the archive of a group holds one. §11's rule for EC types holds beside L2: a type an EC module
  writes or edits that differs from the archive's — a held type too — is not refused but is the
  module's own, listed in `type_conflicts`; only a new or an identical type is shared, a new one
  with its library (L1). An edit of a held type takes it off the module's held types at once, so L3
  does not put the archive's version back over it, and the answer of the call, `ghidra_type` or
  `ghidra_equate`, says that the type
  is no longer the archive's but the module's own. The writer's way of L2 is the exception: an EC
  module that wrote the archive's current version, while no other module of its width holds it,
  changes it as L2 says, and its publish takes the change into the archive. The types an
  EC module holds are brought to the archive's version as L3 says. A board's type takes the
  board's suffix and the library `board:<board>` (ghidra-ec rule 2a); the types that exist are not
  renamed for it all at once. The chip's types an EC module holds as its own and the archive holds
  the same are taken by its review with `take_shared`, another board's never (L7); nothing is converted by itself.

The publish preview (`types_refresh`) lists what the publish would do to the types first — the
names given back, the archive's versions brought in, copies taken or kept as a proposal, the
writer's changes offered, own types held from this publish on — each with both texts, and writes nothing.
What it says of the shared types after that — `types_agreed`, `types_refused`, `types_version`,
`type_conflicts` of the merge — is decided over the program as those steps, the agreed proposals'
texts among them, would leave it. The owner makes them, answers and rolls them back as one call, with
no other call and no save in between: nothing of a holder's work is in the rollback, nobody reads the
program in that state, and `writes` does not move. The C, the digests, `changed` and `revision` are of
the program before those steps: it is not exported a second time. Where there are steps the answer says
so (`before_type_steps: true`), and the publish can store a revision where it says `changed: false`.

**L6. A library's type is the library's structure, under its name.** The person's decision of
2026-12-21, as L1 made of a type what the registry makes of a function. A type whose layout is a
library's — its size, its fields' offsets, widths and roles the same as a structure of the
library's source (EDK2, AGESA, FSP) — is that structure, whatever a review called it. It is held
once, in the archive, under the library's name and field names, with the library and the source
file in its description. The review brings a type it finds to be a library's to that form: it
renames the type and its fields as the source has them, names the library, and withdraws the name
it had invented, naming the type it is (L3). A type invented in place of a library's is unfinished
review of its writer (L4); only a type no library has is the module's own or its board's. PeiCore's
`PEI_CORE_FV_RECORD`, `PEI_DEFERRED_FV_INFO`, `PEI_CORE_MIGRATION_RANGE` and `PEI_FV_PPI_HEADER`
are EDK2's `PEI_CORE_FV_HANDLE`, `PEI_CORE_UNKNOW_FORMAT_FV_INFO`, `HOLE_MEMORY_DATA` and the head
of `PEI_FW_VOL_INSTANCE` field for field (2026-12-21).

- *Records.* Every type of the archive has one record: its library, and who wrote it — a module,
  or unknown for a type shared before writers were recorded. A publish into the archive gives a
  type without a record one; a type of an EDK2 header gets `edk2` (L1), and a name for a plain
  number (`BYTE`, `UINT32`) gets none, since it is nobody's to review.
- *A library's older revision.* A module built from an older revision of the library holds the
  type as that revision has it (`PE_COFF_LOADER_IMAGE_CONTEXT` before `DllCharacteristics`). It is
  the library's type under the library's name, marked with its revision: `ghidra_type` with `c`,
  `library` and `revision`. The revision is the first release tag whose source has that layout
  (`edk2-stable202005`, found from the file's history as ghidra-uefi S13 says), and a description
  of the difference only where no tag can be found (the person's decision of 2026-12-21; S13's
  `_STABLEyyyymm` suffix stays for registry functions only). The archive keeps each revision beside
  the current one under the same name, in a category of its revision, and
  `ghidra_type_definition` lists them (`revisions`). A name alone never resolves to a revision: a
  module that only names the type gets the current one, and takes a revision by asking for it
  (`take_shared` with `revision`). A publish merges a revision only with the same revision, and a
  revision is held and changed as L2 says of any library's type.

**L7. Another board's type enters no module.** (The person's decision of 2026-12-24, issue
fece0f0b.) What only one board's images share says nothing true of another board.

- *Whose it is.* A type is another board's for a module when its library is `board:<board>` and
  that is none of the module's boards. The module's boards are those CATALOG C2 knows for it,
  published or not: of the firmware its sources give and of their dumps' descriptions, a source
  whose firmware was withdrawn giving none (C3), compared without case and surrounding spaces. Every rule that asks for the module's own board means
  these, not the module's name and not what it holds. Where no board is known, every `board:` type
  is another's. The library is that of the type's record, under the typedef's name or its tag's; a
  part (`NAME_Member`) is judged as its structure. A type without a library is no board's and does
  not count here, so nothing is stopped by a type nobody has named a library for (L5).
- *No way in.* A call that would put such a type into the program is refused (`other_board`), with
  nothing changed: a take of it; a take of a type made of it, at any depth, by value or through a
  pointer; and, in a UEFI module, whose types also come by name (T2), a write that names a type
  made of it. A name whose shared type is another board's is passed over in T2's search: EDK2's is
  taken where it has one, and only where nothing else has the name the answer is `other_board`.
  Defining a type of that name with `c` is allowed: it is this module's own. The refusal names each
  such type, its board and what brings it, and says what resolves it:
  - the module's board is not known: name it with `code_catalog_link`;
  - the type is not one board's: correct its library with `ghidra_type_library`; two boards that
    truly share a type show that it is the maker's, the ODM's or the chip's;
  - a chip's, a standard's or a vendor's type is made of a board's: propose it with a type of the
    chip or a plain number in that place; the module holds it once the proposal is applied, though
    it did not before;
  - else define this board's own type, under its suffix.
  Where a take would be refused for `member` too, the answer is this one: the member is not to be
  taken.
- *What is in the program stays*, whether held, the module's own or on neither list (L5): nothing
  comes along for it, so it is no reason to refuse. One held is brought to the archive's version as
  any held type is, by a publish (L3) or a take of it; a take of one that is not held is refused,
  since it would put another board's text over the program's. Nothing is taken out when a module's
  board or a type's library is corrected.
- *At a publish.* A newer version of a held type that would bring another board's type along is not
  taken: the module keeps the version it has, and a warning (`other_board`) names the type, its
  board and the way out, at each publish until it is resolved. An own type under a name the archive
  holds as another board's stays the module's own, whatever its text and whenever it was defined: it
  is not adopted, filed as a proposal, shared or refused as a replacement. Nor is an own type made
  of it, at any depth, shared or proposed: in the archive its member would be the other board's.
  `type_conflicts` lists both, the second with the type that holds it back, and the advice to give
  the first this board's suffix or to correct the library.
- *A transfer from a sibling module* (`ghidra_sibling_transfer`) leaves another board's type behind:
  the row is carried without it and the answer names it. Between two modules of one board the
  board's types and its wiring (the records `gpio` and `smbus_peers`, its port registers) carry as any other: an EC module, which finds no shared type by its name, takes
  first those its rows name.
- *What came along.* Every take lists the types that came with it: name, library if it has one, and
  the type that brought it (`came_along`); so does a publish (`types_came_along`) and its dry run,
  in `types_refresh`.
- *Where it starts.* A publish, an applied proposal or `ghidra_type_library` that leaves a type of
  another library made of a board's says so (`board_member`), a warning to its writer: the next
  board's module will not be able to take it. A registry entry names no board's type (§7.6).
- Records that cannot be read end the call (`store_unreadable`): no library known is not "no
  board's".

## 17. Cases of part 3

| Set | Cases |
|---|---|
| Place | each of the six kinds × found, none, several; a parameter's piece; a thunk; a temporary with no variable |
| Extent | a slot grown over 1 and over 15 slots, named and unnamed; one over the edge; down to the return address; made smaller; the same size |
| Register | a leftover in the way; a pair over its part and the part under its pair |
| Kept | name alone, type alone, both; a name the decompiler drops; a type it does not use; two names on joined values; a function that does not decompile |
| `items` | each item's outcome; an item that removes the place of a later one; the number of decompiles |
| Unchanged | the same name and type; another type that prints the same |
| Signature | each part alone × said, not said; each refusal; a second call with the same text is `unchanged` |
| Places | Keil by position and size; past the third; hand-given, then signed again with the same and with another shape |
| Memory | each word in a signature, a variable, a type, a datum; read back in the C; another processor; two types that differ in the word alone, in the shared types |
| Type | define, define again, × comments, description, category, width, equates; a text of two types; a mention of a third; text with an error after a first good type; a mentioned type whose copy differs in a comment; two texts with an inline function pointer each |
| Uses | a size change under a datum, a local, a structure; delete in use |

## 18. The remaining writers

Labels, function names, comments, data, equates, records, interfaces, groups, code modes, stubs
and the description follow the common rules of §2; this is what was settled when they were
brought in line. Each is written twice and refused in each of its ways by
`Skills/ghidra-uefi/tests/owner/WriterCases.java` (`Scripts/owner-cases.sh`).

**W1. A refusal names its class** where it has no closer name of its own: `invalid` (the request
itself), `not_found`, `refused` (the program as it stands does not allow it), `busy`, `failed`
(a fault of the server, with its stack in the owner's log).

**W2. A call that finds everything as asked is `unchanged`**, the same call again above all: it
answers as the first one did, adds `unchanged: true`, and is no write. It is neither counted nor
listed as unpublished. A write whose effect lies outside the program, such as a withdraw from the
shared types, says `unchanged: false`.

**W3. One call or an item of a list is the same write**, by one path (`Owner.changed`). An
answer to `items` has an outcome with `status` and `code` for each refused item, and `refused`,
their number, in its head. One exception: the `items` of `ghidra_equate` are one change, all or
none, because they are the members of one enum.

**W4. Code decoded again tells what it took along**: the functions that went
(`functions_removed`) and the named ones whose entry now falls inside an instruction
(`entries_inside_instructions`), whether the change was a redecode or a code mode.

**W5. A typedef deleted takes its tag along** (`_NAME`), if nothing else uses it and the review did not define it by itself.

**W6. A name given to a temporary value stays on that value.** Where the decompiler would put it
on the stack over another named variable, the call is refused (`not_kept`): that variable would
leave the C.

**W7. An NDS32 EC module's flash past its image is one block, `eflash_data`, with no bytes.** It ends at
the furthest of three: the end of what a host update rewrites; on a chip read, the end of the
read; and the end of the 1 KB sector with the last address the firmware's code is shown to use as
a flash address, in the ways ghidra-ec E2 names, whether that address was read or not. Only an
instruction the module's program holds shows a use: bytes it holds as data, or has not decoded,
show none (`references_undecoded` lists them). An address that is only computed, from a value the
code does not check, moves nothing. An 8051 module has no such block. An address the server does
not find, one moved through a register copy (E2), moves the end neither, though a review may show
its use: where it lies past the block, the review names it with its evidence in the description's
open questions and reports it (`ghidra_report_issue`). `ghidra_create` makes the block and
`ghidra_ec_reapply` makes one shorter than this grow (`eflash_data` of the answer: `block: grown`,
`was_end`), or refuses with nothing changed; a longer one stays, and so does everything a review
laid in it. That the block reaches past the read says that the firmware uses this flash, never
what is in it.

**W8. A function's body holds the cases of its switches.** A computed jump of the body that does not
refer to every target of its table, or whose targets are not all in the body, is given those of its
table, as the decompiler reads them: they are decoded and join the body with what they flow to, in
the code mode of the jump; the jump refers to them, and the references the analysis makes from code
are made from theirs. A target the jump already had stays, also one its table does not have.
`ghidra_function_create` does it, for a function already there too, `ghidra_redecode` and
`ghidra_code_mode` for the functions they settle, and `ghidra_ec_reapply` for every function of the
module. All of a table's targets are taken or none: one in another function's body, in defined data,
inside an instruction, in another code mode, outside the code or of bytes that do not decode leaves
the jump as it was. The table itself may be typed as data, and the default is no target of the
table. The joining keeps what the body held, a merged part too, and takes nothing another function
holds. A computed jump with several targets is a switch, not a tail call: a function made at one of
them sets no flow override on it.

The answer lists `switches`: each jump (`at`), its function, the number of its table's `targets`, how
many of them it referred to before where there were some (`targets_before`), `targets_outside` where
it refers to places its table does not have, the function's instructions before and now, `reviewed`
where the function had a name, a plate or a comment of the review (they were written without these
cases: read the body and correct them before the next publish), and `linked` where it was a registry
entry's, whose link then changes as F10 says. `switches_not_recovered` lists each jump left without
one of its table's targets, and why: every target another function holds, with that function, or
else the first other place that stopped it (told only once no other function holds a target), no
table, or a flow override set on it, which `ghidra_flow_override` takes off. A jump that has a
target and for which no table is read is not told: an indirect jump to one known place looks the
same. The call is not refused for any of them.

**W9. A gp-relative access refers to the address it reaches.** Where gp has one value over the
program of an NDS32 EC module — the reset code gives it, and no code past the reset code writes
another; an instruction that gives gp back what the function saved (`pop25`, `lmw`) writes none —
`ghidra_ec_reapply` sets that value over the code, and moves each reference the analysis made from a
gp-relative instruction to its bare displacement, the sum without gp, to gp plus the displacement: a
READ for a load, a WRITE for a store, as the analysis makes them where it knows gp from the start; one
that only computes the address keeps its kind. An instruction that writes gp itself is no such one.
Of that instruction's references only that one moves. One a review or an import made stays, also where it names the bare
displacement, and is listed; so do the instruction's references to other places, and the names,
comments and data at both addresses. Where the instruction has none to the address it reaches — the
analysis makes none to a small displacement — one is added, marked as the analysis's: READ or WRITE,
and DATA for one that only computes the address. A review's or an import's reference to that address
is enough, and none is added beside it. An address outside the program's memory gets none, and is
listed as kept. Where code past the reset code writes gp, no reference moves
and none is added. gp is set and these references are moved before the switches are joined (W8),
whose cases are then read with gp known.

*Through a pointer made from gp* the same holds: a load or store through a register that an `addi.gp`
gave its value, with whatever constants the function adds to it on the way, for each address it
reaches. The register's values are followed over every way through the function, a call ending those
it does not keep; a value stored to memory is not followed. This is done after the switches are
joined and before the flash's end is found (W7).
- A reference the analysis made to an address less gp moves where the instruction reaches that
  address, in a loop in any of its rounds. In a loop one is added for the first round only.
- What cannot be settled stays as it is, with nothing added, and is listed in `gp_references_kept`
  with why: the bare address is itself reached on another way; the register comes from an `addi.gp`
  on some way and is not one known value or a few; the access comes after a loop, and the value the
  register leaves it with is not one known value; the address lies outside the program's memory.

A new module gets the same at its creation: the analysis, which knows gp there, refers from loads and
stores but not from an `addi.gp`.

The answer lists the moved and the added ones in `gp_references`: `from`, `was`, `address`, the `function`,
`reviewed` where that function has a name, a plate or a comment of the review, and `was_name` where the
review named the place at `was`. Texts there, and those of the datum at `address`, were written without
these references: read them again before the next publish. An added one has `added`, and neither `was`
nor `was_name`. One reached through a pointer has `through`, every `addi.gp` its value comes from; one
whose register has not the same value in every round of a loop has `loop: true`, for the other places
the loop reaches have no reference unless the analysis made one. Those left are in
`gp_references_kept`, each with why. `gp_loops` lists every access in such a loop. These two lists
are answered at every call, also for a new module, whose creation does not show them. A statement
that nothing reads or writes a datum looks at both, and at what the `DATA` references of `addi.gp`
show: a pointer handed to another function or stored to memory is not followed, and stands in
neither, nor does code only a jump of `switches_not_recovered` reaches. A second call moves and adds none. What a moved or added
reference changes for a registry entry's facts is settled by the next publish (F9).

**W10. A stack variable under Ghidra's own name is unnamed**, in every form of that name: `local_88`,
`local_res10`, and the ones the decompiler makes from the type — `p` for a pointer, `a` for an array,
the first letter of the type's name — `uStack_c4`, `pUStack_b8`, `auStack_28`, `uStackX_14`, with or
without the number that makes a name unique (`uStack_18_00`). A word before `Stack` is a review's name
(`TaskStack_1`). Every rule that asks whether a review named a variable (§14.3, V4, V7, V9) asks the
same: Ghidra's name gives way like any other unnamed one. `ghidra_function` says `named: false` of it,
`leftovers.locals` counts it, and the function is not `full` while it is there; a registry entry's
gaps read by it too. Two kinds of slot are the decompiler's pieces and no gap: one in the function's
own frame that it calls `in_stack_…`, the outgoing copy of a structure passed by value, and one whose
rename was tried and not kept. A slot the function only hands to another by its address is an ordinary
variable. A local the decompiler named after a parameter it is passed to (`Buffer_00`) is
`named: false`, since no review named it, and no gap, since the name says something.

**W11. An NDS32 EC module's `ram` block lies where its reset code puts the data RAM**, not at one
address for the chip family. The reset code is read up to its call of `main`: the stack pointer and gp
it sets, and the constant addresses it stores through.
- Where the stack pointer lies in the family's range above its start, or at its end, the block is the family's range
  (0x80000–0x83000).
- Elsewhere the block ends at the stack pointer, or past it at the end of a run the reset code clears or
  copies to from below it (a loop guarded by the run's length), and begins at the lowest of gp and the addresses
  stored through that lie below it. An address inside the bytes the module was read from, in the
  flash a host update rewrites, or at the registers says nothing of the RAM and is not counted. A
  stack pointer at the registers gives no range, and neither does one over 1 MB.
- Where that gives no range, the block is the family's, and `warnings` has `ec_ram_assumed`, with what
  could not be read.
- Where it gives one but leaves it open, `warnings` has `ec_ram_uncertain`, with the reason: a store
  whose address was not read, a beginning only gp gives, a cleared run whose length was not read, or an address the reset code uses outside the
  block.

The answer of `ghidra_create` gives the block as `ram`: `start`, `end`, and `from`, `reset_code` or
`family`; the same, and the same warning, when the module is opened again by `module`. A module made
before this records no range and answers none. RAM past that end, or
below the lowest address the reset code shows, is not known from it, and the block does not claim it: an
access just outside `ram` is reported (`ghidra_report_issue`), and is no evidence of a register or of a
bad pointer. The module's record keeps the range, and every rule that asks whether an address is the module's RAM (a
sibling's pairs, a similar match, the `.data` copy's target) asks this range, for each of two modules
its own. A module made before this has the family's range, also in `ghidra_ec_reapply`. The `.data` copy is
part of the image's extent, so an image whose copy goes to a RAM elsewhere is, made
again, a module with another SHA-256. An existing block is not moved. A module made with a wrong one, on which nothing was written, is let go (`ghidra_forget`, by §2.1) and
created again; one written on or published keeps its block, and letting it go follows §2.1 too.

**W12. An ITE image is told by the fixed bytes of its signature block**: A5 six times, AA at 12, 55 55 at
14, with the reset jump at 0; or by that jump and the text `ITE EC-V` at 0x50. The other bytes of the
block differ from image to image and are not asked. Where
the UEFI tree shows an EC image of a family these tools know, `ghidra_create` takes it.

**W13. An image of an ENE 8051 controller is a module of family `ene-8051`.** The rule is read from eight
firmwares of Dell, Acer and MSI laptops, built from 2014 to 2023 for the series `904x`, `905x` and `9800`. No datasheet of
these parts is at hand.
- **What tells the family** is the code, not a maker's header: `LJMP` or `SJMP` at 0; the build record
  at 0x0F82 (`00 00`, a byte, the date in BCD, the series as four characters, which the images of 2014 leave empty); an
  `LJMP` in at least half of the 32 vector places; and a stub that selects a flash page (below), all through one register.
  An image that by its calls or its records would be longer than 0x40000 is not of it either (those seen end at 0x28000). An image that lacks one of these is not of this family, and is refused, as every unknown image is: other ENE parts exist.
  The answer of `ghidra_create` gives the record's date and series (`build`), and names no part number: the image has none.
- **Addresses are offsets in the image**, as for `ite-8051`. Page p is the image's 16 KB from 0x4000·p. Pages 0 to 3
  stand in the program at their own addresses, page 4+n is the overlay `BANK<n>`. One of the first four is the window that shows any page:
  0x0000–0x3FFF where the stubs write XDATA 0x1001, 0x4000–0x7FFF where they write 0x1003. The other three are common.
  XDATA is at 0xF00000, IDATA at 0xE00000, SFR at 0xE10000, bit addresses at 0xE20000.
- **A call across banks is a call.** A stub, found by its code, selects the page XDATA 0x1005 holds, plus or less a
  constant. That XDATA 0x1005 holds 2 is inferred: with it nearly every target, in every image, stands right behind a return or
  a jump. The stub is named `BankCall_Page<p>`; the routine it makes its target return through, which selects the caller's page again,
  `BankReturn`. Each row `MOV DPTR,#target; AJMP stub` is a thunk of its target. A row whose target lies outside the
  window, on a common page or past the module's end, or that leads through rows back to itself, is left as code and listed in `far_calls_not_read` of
  `ghidra_create`'s answer; for one past the module's end `warnings` has `ec_image_incomplete`: the file may be cut short.
- **Code that goes from the common pages straight into the window** (a call, a jump, a vector's among them) shows as going to the window's own page of the
  first four, and which page is selected there is not known. The answer lists such places (`window_calls`); a review
  proves the page before it relies on one. Both lists show the first 200, with their counts (`far_calls_not_read_count`, `window_calls_count`).
- **The interrupts are the `LJMP`s at 0x8003 + 8·k, k = 0…31**, named `Isr_Vector<k>`: what raises one is not
  known. (A related part's datasheet, the KB3930's, has a bit that moves the vectors to 0x8000.) A handler of several vectors
  has the name of the first and lists the others in its plate. A place that holds no `LJMP`, or lies past the file's end, is listed
  (`vectors_not_read`). The 8051's own places 0x0003–0x002B are no vectors here; the code at 0 is, or leads to, `ResetEntry`.
- **The image is the pages its code calls**, and the page its records stand in (below) where that is a later one. The module
  is the image from 0 to its records, or to its end where they are not known, cut after the last byte that is not FF and rounded up to 4; its
  identity is the SHA-256 of that. What follows the image is not known to be the EC's: it is no part
  of the module and stays with the file, `ghidra_create` says from where and how many bytes are written there (`after_image`), and in a BIOS dump the
  image's row in the UEFI tree ends before it. 0x0F80 and 0x0F81 count as
  FF where they hold FF, AA or 00: the firmware uses them as a flag (a Dell image's code writes AA AA, an Acer image's tests for FF FF
  and 00 00 at reset). Any other value stays, for nothing shows that it is the flag. `ghidra_create` says what the file of the call held there (`rewritten`), also where the module
  stands already; `ghidra_bytes` gives the module's FF FF, `read` the file's own.
- **The records the firmware writes at run time are no part of the module where its code says where they stand**: a routine that
  computes 0x80·n plus a base gives the base (0x27000 in the Dell images, 0x1F000 in the Acer ones), and from there to the image's
  end the bytes are the run-time area. A file with a byte there that is not FF is a chip read; one with none may be either. A row
  whose target lies in the area refuses the image: its code would be cut off. In an image without that routine the area is not
  known, and `ghidra_create` says so (`warnings`: `ec_runtime_area_unknown`): a chip read and a BIOS copy of one
  firmware may then be two modules.
- **The registers have no names from the server.** The KB3930's blocks lie elsewhere,
  and neither its names nor ITE's stand here, from `ghidra_create`, `ghidra_ec_reapply` or the registry. A register reads by
  its address, as ghidra-ec E8 says. The volatile blocks are XDATA 0x0000–0x2FFF and 0xFC00–0xFFFF, ranges read from
  the code's use (bits set, cleared and tested); XDATA 0xE800–0xFBFF is RAM. An access outside
  them is no evidence of a register or of a bad pointer.
- **The module's name at creation** is the name the image has at 0x4006 behind `41 00` at 0x4003 (`FDQ51`, `Z5WAH`, `GH51G`), or
  `ENE-<series>` where it has none, or `EC` where the series is empty too, and the identity's first eight digits. That name is the firmware's project, the
  same in every version seen, so it is no version: for the catalogue (§20) the module has none. A name a
  review gives stays, whatever is created or reapplied afterwards.
- **The library kind of this family is `toolchain` alone.** `ite` is neither offered nor linked, at creation, by
  `ghidra_library` or by `ghidra_library_apply`: a short body of the two families can be the same bytes, and the address in it
  another register. A function only ENE images share stays the module's own, for `ene` is no function kind yet.
- **The UEFI tree shows such an image**, on any 4 KiB boundary of a block it looks for an ITE image in, and in a file of its own; the shared walk
  (§20) finds it: the walk's version is 2. In a block where 16 places looked like one and were none, no more are tried.
- **A pin is named by its number in hex**, `GPIO00`–`GPIO7F`, in the `gpio` record of this family, as the schematic
  of a board with the KB9542 names it (EC Manager, 2026-12-30). A keyboard-scan pin has such a number too and is written by it, so that one pin
  has one row; its KSO or KSI name goes in the note. ITE's names (`GPD3`, `KSO7`) are refused. For the series `905x` and `9800`
  no schematic has been seen: a pin past `GPIO7F` there is reported, not forced into a row.
- **An SMBus channel is named by its number**, `0`–`5`, in the `smbus_peers` record of this family: the index by
  which the firmware picks the channel's register block. In the KB9542 image read, 0–4 pick 0x1600, 0x1700, 0x2100, 0x2200 and 0x2300, and any
  other number 0x2400 (EC Manager, 2026-12-30). That 0x2400 is channel 5 is inferred from the order: no code there uses it. ITE's letters
  `A`–`E` are refused.
  A channel past 5 on another series is reported, not forced into a row.

**A row the import makes a thunk is one whoever makes it**, in both families. Where such a row has lost it (the function
deleted, by itself or with its target), `ghidra_function_create` at the row makes it the thunk of its target again, also of a
function there that has no name yet, and answers `thunk_of`; a target that is no function is made one, and where that is
refused nothing is made. Which page the row's stub selects is taken from the rows that are thunks still; where none is left,
the code is not known for a row. A row that cannot be a thunk (the other rows disagree, its target lies outside the window or
the module, it leads back to itself) is a plain function, and `row_left_plain` says why.
So is a function that stands there with a name: `ghidra_function_delete` first, then the same call, and the name is gone,
for a row shows its target's.

Everything else of an 8051 module (Keil's switches and inline operands, the six records but for the names of pins and channels, the
shared types `I8051`) is the same for both families.

**W14. On an 8051 no routine is taken for one that never returns.** Ghidra's analyzer guesses it from
the code after a routine's calls, and clears that code everywhere. A Keil C51 helper is followed by an
operand or a table, so the guess fell on the compiler's own routines (a read through a generic pointer, 71
calls in one image) and took the callers' code and the rows of calls across pages with it. The import of an
8051 image, ITE's and ENE's, does not run that analyzer. A review marks a routine that does not return by its signature.
A project made before stays as it is:
a function wrongly marked there stays marked until a review clears it by the signature.

**W15. An address of an 8051 module is one number, also in its published review.** A place in a bank is
its offset in the image; a place in another space stands at that space's base: XDATA at 0xF00000, IDATA at 0xE00000,
SFR at 0xE10000, bit addresses at 0xE20000 (W13). So the tools and the code write them, and so a range of
addresses is read. The review document says it does with
`addresses: "linear"`. A revision an earlier build published lacks that word: its functions, data and
equates stand under the offset in their own space, and of two that share an offset one is missing. The word decides,
not the date. The program and the published code were right all along.
- The next `ghidra_publish` writes the document whole and makes a new revision, also when nothing was written since:
  the document differs. It needs the module in work, as any publish. `ghidra_done` alone does not: it publishes only
  what §9.1 names. Nothing publishes such a module again by itself.
- `ghidra_sibling_transfer` refuses such a revision as its source and says to publish the source again. It would give
  a function of the common code the name of a bank's. Such a revision as the one an earlier carry came from is still
  compared with, but for its functions, data and equates: one of those the source has changed since is a conflict.
- `ghidra_sibling_hint` takes the partner's name from such a revision's code, which is right, and leaves its
  signature out.
- `ghidra_sibling_match`, `ghidra_similar_match` and a transfer without `pairs` compare NDS32 modules only and refuse two
  8051 modules, naming `pairs`.

**W16. Between two 8051 modules a number that code and another space share is not moved in a text.** XDATA, code and the
flash data area each count from 0, so `0xF76B` in a comment may be a countdown in XDATA or a place in the code, and the number does not
say which. For a transfer with `pairs`, in a comment, a name's reason and a record's words:
- A bare number (`0x…`) stays as the source has it when it lies in the XDATA the family names (its RAM and its registers) or in an area the
  source's `eflash_area` record gives (its address and size).
- It is the code's where the text says so: the word `CODE` right before it (`CODE 0xF239`), a link's address
  (`[Name](0xF239)`), brackets right after the name the source's review gives the function there (`Name (0xF239)`), or a comment of the
  8051 pass (`?C?CCASE at 0xE028`, `operand of the call at 0xE028`). Such a number is placed whether or not the review knows it otherwise. Each number needs its own `CODE`: in
  `CODE 0xF0E2–0xF627` the second has none.
- `numbers_left_as_written` lists, by place, each number so left that the review or the pairs name as an address and that has another place here,
  as code or as XDATA, or none; and each name Ghidra made with its space in it (`FUN_CODE_a92c`, `DAT_EXTMEM_0e5a`, `FUN_BANK2__8ae0`), which is not placed. A reviewer reads each. Text that was a conflict is not in it.
- A number outside those ranges, and XDATA written at its linear place (`0xF0F76B`, W15), are placed as between any two firmwares.
- The `address` of an `eflash_area` row is the area's own and stays the source's, also where the row says `in_image`: that tells where the
  bytes lie, not which space the number counts in. Two firmwares may keep their areas at different places; a reviewer checks the address.
- A later run does not put right what a build before this rule moved: a comment is a conflict then, a name's reason stays, and a shifted
  `eflash_area` row stands beside the right one.
- `not_carried` names what the source's review has and a transfer with `pairs` never writes: the description, groups, interfaces, origin, the
  records' status and notes. This holds for every chip, and the short answer of a call with `pairs_file` or `summary` names them too.

**W17. A transfer writes nothing into a description about itself.** Which module and revision a review came from is in
the answer (`carried_from`) and in the store. Readers see the description, and it says what the module is. The lines
`Carried from … rev N.` that earlier builds wrote into a `## Review status` section are left out of what is carried,
and the next transfer takes them out of the target's description, with the section where they were all it held.

## 19. Port writes in the code index

`port_writes` and `post_codes` list each write to an I/O port with the port and the value as far
as the code shows them.

**P1.** A port or a value that a helper takes as a parameter, also with constants added, is read
at each call of the helper, up to four helpers deep.

**P2.** Every port and value the code can reach is listed, one row each. A branch that cannot be
read has a row of its own with the reason (`unresolved`); it is never left out beside the ones
that can.

**P3.** `post_codes` holds the writes to port 0x80, and beside them the writes whose port is not
known, marked `unresolved`, so that a list of the module's codes says where it could not tell.

**P4.** Where a helper's branch chooses the port or the value, the call's constants decide the way
when they can, and only that way has a row. When they cannot, each way has its row, and the row says
that the branch was not decided (`branch_undecided: true`). A branch in the function that supplies the
value is its own choice, not a helper's: its ways are rows without that word.

A branch is decided by a comparison of the helper's parameters and constants. Where such a branch
chooses the port and the value together, the rows are its pairs. Whether a helper writes at all is not
judged: a call of one that writes only on a condition has its row either way.

More than sixteen ways are not kept apart: what is known of them is listed as undecided, and of two
parameters among them one is followed through the calls; the way through the other is a row that says
it was not read (`unresolved`), which may be undecided too.

**P5.** What a local holds is known up to the first call that is given its address and may write
through it. After such a call the value is not known (`unresolved`), until the function stores
another. A call may write through an address unless the code of the called function, and of those it
passes the address on to, shows that it only reads there: a function that is not in the module, or
is called through a pointer, may. A call is given the address also when it is given that of a
structure the local is part of, or of a local that holds the address; once the function keeps the
address in memory, every call after may write. What the code does not show counts as given.

## 20. `code_catalog`

The repository's catalogue as `Design/CATALOG.md` defines it: boards (with the model where a
board's firmware differ by model), their firmware by version or instance, and the published modules linked to each firmware. A
reading tool: it writes nothing, starts no owner, and is on the read-only accounts' list. Every
account reads it, with the devices' notes and the dumps' file names (the person's word,
2026-12-22). The console's Catalogue page and the app's Analysis Server tab read the same
answer (CATALOG C9).

**Changes reach the app at once.** The store's change feed (`GET changes`, the long poll the
code panel follows, `Design/SERVER_PLAN.md`) says `catalogue: true` in the step where the
catalogue's book changed — a link, a source, a device, a firmware, whoever wrote it: the
console, `code_catalog_link`, a create, a publish that links its module (CATALOG C3), the
walk of a dump at upload and the walk the server runs at start with no request behind it.
Every fact the tree shows is in the book or in a module's manifest: a dump's description and
its withdrawal are the book's too. A module's own change — a publish, or any rewrite of its
manifests such as `recount-stats --apply` at an install — is in the step's `modules`.
A publish that also links its module may come as two steps, the module's and then the
book's, a moment apart; the tab shows the first and is right after the second. The app's Analysis Server tab reads the catalogue
again on either, and on a resync, in place: the branches open stay open, the node chosen stays
chosen. No polling while reads succeed. A server from before this field never says it, and the tab then
follows the modules' changes alone; a book change shows at a new connection, which is then the way
to see it (every server installed since 2026-12-23 says the field). The tab has no Refresh button
(the person's word, 2026-12-23): a failed read is tried again by itself while the connection holds —
at the next step of the feed, when the tab comes forward, and after 2 s, then twice as long each time up to
a minute. These retries run only after a failed read and stop at the first read that succeeds: they are
no polling of a catalogue on screen. A failed read leaves a tree already on screen as it is — its
branches, choice and scroll — while it is tried again; only a read with nothing to show puts up the
reason. A branch whose modules could not be read is read again with it.

**Takes** these arguments, all optional, at most one of the first four:

| Argument | What it asks |
|---|---|
| — | every board node, each with its firmware and their counts |
| `board` | one board node by id: its firmware, each with its modules |
| `firmware` | one firmware by id: its modules |
| `module` | one module by SHA-256, or a prefix only one module has, as `ghidra_modules` takes it: its links and its sources |
| `unknown` | true: the modules under "Unknown" (CATALOG C8) |
| `after`, `limit` | a page (`limit` 1–200, default 50) |

**Answers.**
- Every answer carries `catalogue_version`, the book's version (CATALOG C11), and `next`: the
  `after` of the next page, null at the end.
- What is paged:
  - the board nodes, with no argument;
  - a board node's firmware, with `board`;
  - the modules, with `firmware`;
  - the links, with `module`;
  - the modules under "Unknown", with `unknown`.
- With no argument, the answer also carries `unknown`: the count of published modules with no
  link, by readiness, as a firmware's `counts`. It comes on every page, after the boards.

**Cost.** An answer reads the book and a state per published module, kept as publishes change
(its readiness, revision, name and kind). It never reads every module's manifest at the call
(the rule on loops over the store). It starts no owner, decodes no artifact and reads no
dump.

**Fields.**
- A board node (CATALOG "Catalogue"): `id`, `board`, `model` (null for the board's own node;
  set when the board's firmware differ by model and the node holds that model's), `devices[]`
  (each `id`, `vendor`, `model`, `note`), and `firmware[]`. Nodes come by board, a board's own
  node before its models'.
- A firmware:
  - `id`, `version`, `profile` (`uefi`, `ec` or `other`), `chip`, `devices[]` (ids), `counts`
    (`mechanical`, `partial`, `complete`), and, with `board` or `firmware`, its `modules[]`;
  - with no version it is an instance: `version` is null, and `instance` is its name, "BIOS
    dump" or "EC dump" by its profile, with a number when the board has more than one;
  - `identify`: true for an instance "Not identified" (CATALOG C3), which a version or a model
    named for its dump resolves;
  - `conflict`: the ids of the board's other firmware with the same model and version and a
    different composition, for the administrator to resolve (CATALOG, Order 6).
  - An `id` is opaque: a reader never parses one, and keeps one only for the next call.
- A module: `module` (SHA-256), `name`, `kind`, `readiness`, `revision`.
- `readiness` is the code navigator's circle:
  - It is read from the module's newest published manifest by the one function the
    navigator and the UEFI Structure panel's badge use (`ModuleManifest.reviewProgress`).
  - `mechanical`: no review published.
  - `partial`: a review published, but a function short of the bar (`review_level` not
    full, library or no_body), no description, or a record the profile asks for unanswered
    (`ghidra_records`).
  - `complete`: none of these.
  - A module's `review` being closed in `ghidra_modules` does not make it `complete`.
  - Where the rules of a kind ask more of a finished review than this function reads, the
    function is corrected, never the catalogue apart from it.
- With `module`:
  - `links[]`, each `firmware` (id, `version` or `instance`, `devices[]`) and `by`: `console`
    (the dump's description, or the administrator on the Catalogue page), `agent_dump` (an
    agent from the dump's own text), `agent_person` (an agent on the person's word) or
    `agent_context` (an agent from the session's context), with the account, the time and the
    quote;
  - `sources[]`, each the dump's SHA-256, its file note while the dump is on the server, the
    firmware it describes, or null while none is known, and `by`: `create`, `walk` or both
    (CATALOG "Source", C4).
  - A module made on this server but not published answers its sources and no links: it
    has none yet (CATALOG C3).
- With `unknown`: `modules[]`, every published module with no link, each as a firmware's
  modules are, and `has_source`: whether it has a source, made from a dump or found in one (C4).
- **Every published module is listed**: under each firmware it stands under, or under
  "Unknown" (CATALOG "Catalogue").
- **No firmware is empty.** A firmware is listed only while at least one module linked to it
  has a published revision, and a board node only while one of its firmware is listed (CATALOG
  "Catalogue"). A module with no published revision is never listed. A module unpublished
  since it was listed is gone at the next answer: what is published is read, not kept.

**Never `unchanged`**: a read answers what is there.

**Refusals.**

| `code` | Class | When |
|---|---|---|
| `one_subject` | `invalid` | more than one of `board`, `firmware`, `module`, `unknown` |
| `bad_module` | `invalid` | `module` is not hex, or is a prefix more than one module has |
| `no_board_node` | `not_found` | no listed board node has that id |
| `no_firmware` | `not_found` | no listed firmware has that id; one kept but not listed (CATALOG C6) answers so too, and comes back with the same id |
| `no_module` | `not_found` | no module of that SHA-256 was made or published on this server |
| `stale_page` | `invalid` | the catalogue changed since the page `after` came from; ask again without `after` |

**Leaves alone**: projects, owners, leases, the store's modules and their revisions, and the
documents. It reads the book and each published module's state, nothing else.

**Cases** (in memory, over a book and module states made in the test):

1. No argument: board LA-L181P with one firmware of model Nitro 5: one node "LA-L181P"; a second
   firmware of model Predator Helios with a different composition: two nodes, "LA-L181P (Acer
   Nitro 5)" and "LA-L181P (Acer Predator Helios)"; a firmware of that board with no model: on
   the board's own node. Counts by readiness, and the `unknown` counts.
1a. `unknown`: every published module with no link, paged, with `has_source`; a module
   linked since leaves it at the next answer.
2. `board`: a firmware with two published modules; one of them also under a firmware of
   another board, listed under both.
3. A firmware whose only linked module has no published revision: not listed, and its board
   node not listed when that was its only firmware.
4. `module`:
   - a module linked under two firmware of two boards, asked by a unique prefix too, with
     its two sources;
   - a module made but not published: its sources, no links.
5. Two instances of one board from two EC dumps with different EC modules and no version: "EC
   dump 1" and "EC dump 2", `version` null; an instance "Not identified" with `identify` true.
6. Each refusal of the table.
7. Pages until `next` is null; a page, then the catalogue changed, then the next page:
   `stale_page`.
8. `readiness` equals what `reviewProgress` gives for the same manifest, for each of the
   three, with an EC module that has a record unanswered among them.

### 20.1 `code_catalog_link`

A review agent names the firmware of a module's dump, or withdraws a link (CATALOG C2, C3,
C6). It is on the review accounts' list, the ones that may take a module, and not on the
read-only accounts' list. The console does the same through the right `catalog`: on the
dump's description, and on the Catalogue page.

**Takes:**

| Argument | Required | What it says |
|---|---|---|
| `module` | yes | the module's SHA-256, or a prefix only one module has: any module made on this server (`ghidra_create`), published or not, so a review names its firmware as it begins, or published on this server |
| `dump` | no | which source of the module is meant, by the dump's SHA-256; required when the module has more than one source with no firmware known |
| `firmware` | one of | a listed firmware's id |
| `device` | the two | the firmware described: `board` (required), `vendor`, `model`, `version`, `chip` (each optional; no version makes an instance). An agent names the board in every case, and the model where it is shown (CATALOG C2). Where nothing names the board, it does not call: it asks the person, or, as a subagent, says so in its report. For a dump whose composition differs from the board's firmware it names a version, a model, or both, that tell it from them |
| `word` | yes | where the board, the model and the version come from: `dump` (the dump's bytes name them: an SMBIOS/DMI product name, a board id, a BIOS version string), `person` (the person told it in this session) or `context` (the session's context states it: a note the person wrote to the document, or the person's words a brief passes on), with `quote`: the text and, for `dump`, the node or the address it was read at, at most 200 characters. What each kind of evidence names is in CATALOG C2: DMI names a model, seldom a board |
| `withdraw` | no | true: the link to `firmware` is withdrawn; with `dump` and no `firmware`, the agent's description of that dump, as a whole (CATALOG C6) |

**Behaviour.**
- **The source.** The call gives the source its firmware, with `by`, the account, the time
  and `quote`.
  - A source whose dump has the administrator's description is refused (`described`): the
    description is the person's word (CATALOG C2), and the administrator corrects it in the
    console, where a tied dump's description and its firmware are one record (CATALOG C3).
  - A dump with an agent's description is refused (`described`) too, unless `word` is
    `person`: an agent's description is replaced only on the person's word.
  - A dump already tied to a firmware gives that firmware's id to every new source of it; the
    call does not match again (CATALOG C3).
  - **Identifying.** For a dump tied to an instance "Not identified" (CATALOG C3), the call
    names its version, its model, or both: they fill the fields its description left empty,
    whoever described it, and edit that instance. A filled field is not replaced but on the
    person's word; one the administrator filled, only in the console (`described`).
  - When the source's dump has no description and is of the firmware's kind (a BIOS dump for
    a `uefi` firmware, an EC dump for an `ec` one), what the call names becomes the dump's
    description too, marked as the agent's, so every module made from that dump later has its
    firmware. An EC module cut from a BIOS dump never describes the BIOS dump (CATALOG C5).
- **The link** is made by the same rule as at publish (CATALOG C3), and only for a module
  with a published revision. For a module not yet published, the call only records the
  source's firmware, and its first publish makes the link.
- **Finding the firmware** is CATALOG C3's, the same at publish and here:
  - first by composition: a dump whose composition is that of a dump tied to a firmware of
    the same board and profile is that firmware, whatever the model and version named;
  - then by board, model and version (compared without case and surrounding spaces; an empty
    model matches an empty model) with the module's profile;
  - a dump whose composition differs from every firmware of its board and profile, with no
    version or model to tell it from them, goes to an instance "Not identified", and the
    answer carries `identify: true`;
  - otherwise the device, the firmware, or both are made, and the answer says which.
  - Filling a field in later never merges two devices that become equal: the console shows
    them side by side, and only the administrator merges them. A merge carries both devices'
    firmware and links over to the one kept.
  - An EC module with no version goes to the board's `ec` firmware that already holds that
    same module, whichever dump made it, else to a new instance; never to an `ec` firmware
    holding another EC module. This overrides the one instance per dump (CATALOG C5).
- A source whose firmware is already the one named is answered `unchanged`.
- **Withdrawing.** `withdraw` takes the module's link to `firmware` away, and that firmware
  from every source of the module that gave it, so neither the next publish nor a later
  opening from those dumps makes it again. Where the firmware came from an agent's
  description of a dump and no other module's link rests on that dump's tie, the description
  and the tie go too. A firmware left with no link goes, and a device left with no firmware
  (CATALOG C6). An agent withdraws only on the person's word (`word: person`).
- **Withdrawing a description.** `withdraw` with `dump` and no `firmware` takes away the
  agent's description of that dump and its tie, and every link of any module that rests only
  on that tie, `create` or `walk` (CATALOG C6). The sources stay with no firmware. A dump with
  the administrator's description is refused (`described`); one with no agent's description
  is `no_link`.

**Answers:** the module as `code_catalog` with `module` gives it, `made` (any of `device` and
`firmware`, with their ids), `identify` when the dump still has to be told from its board's
other firmware, and `unchanged` when nothing changed.

**Refusals.**

| `code` | Class | When |
|---|---|---|
| `bad_module` | `invalid` | not hex, or a prefix more than one module has |
| `no_module` | `not_found` | no module of that SHA-256 was made or published on this server |
| `no_source` | `invalid` | the module has no source (made with no dump known), or `dump` names none of its sources |
| `which_dump` | `invalid` | `dump` left out, and the module has more than one source with no firmware known |
| `described` | `invalid` | the source's dump has the administrator's description, or an agent's and `word` is not `person` |
| `no_firmware` | `not_found` | `firmware` names no listed firmware; one kept but not listed (CATALOG C6) answers so too |
| `one_target` | `invalid` | both or neither of `firmware` and `device` |
| `wrong_kind` | `invalid` | an EC module and a firmware that is not `ec`, or a PE32/TE module and one that is not `uefi` (CATALOG C5) |
| `no_word` | `invalid` | `word` missing, or `quote` empty: an agent never names a firmware without its evidence (C2); or `withdraw` without `word: person` |
| `no_board` | `invalid` | `device` without `board`: a board is never accepted as not known (CATALOG C2). A model left out is not known; the person's word that it is not known needs no flag |
| `bad_field` | `invalid` | a text empty where it is required, or longer than 200 characters |
| `no_link` | `not_found` | `withdraw` of a link there is not |

**Leaves alone**: the module, its project and revisions, owners and leases. It writes only the
book.

**Cases:**
1. A published module from an undescribed dump and a new device: device, firmware and link
   made, `by: agent_person`, and the dump described as the agent's; the same with
   `word: dump` and a quote naming the DMI node: `by: agent_dump`.
2. The same call again: `unchanged`.
3. A module not yet published: the source gets its firmware, no link, nothing listed; its
   first publish makes the link and lists the firmware.
4. The next module made from that dump: its source has the firmware at once, and its publish
   links it there with no call.
5. `wrong_kind` for an EC module and a `uefi` firmware; `described` for a dump the
   administrator described.
6. `no_word` with an empty quote; `no_board` with a device and no board; a device with no
   model: made with `model` null, and the console setting it later keeps the link.
7. Two BIOS dumps of one board with no version and different compositions, the second named
   with no version or model: the second goes to an instance "Not identified", `identify`
   true; naming its version then edits that instance.
7a. A second BIOS dump of one board whose composition equals a tied dump's, described with
   another model: the same firmware, the model not added.
8. `withdraw` of a firmware's only link: the firmware and its device go; the module's next
   publish makes no link.
9. An EC module cut from a BIOS dump: linked to the board's `ec` firmware already holding it;
   the BIOS dump stays undescribed.
10. One EC module read from two undescribed dumps of one device with no version (two BIOS
   copies, or two chip reads): one "EC dump" instance holds it, not two.
11. A dump tied to firmware F; F's version corrected through the dump's description in the
   console; the next module of that dump goes to F, not to a new firmware.
12. An agent's wrong description withdrawn on the person's word: the dump is undescribed again,
   and the module opened from it again gets no firmware.
12a. An agent's description of a dump that C4 had spread to three published modules,
   withdrawn with `dump` on the person's word: all three links go at once, their sources stay
   with no firmware, the three stand under "Unknown"; the administrator's description of a
   dump: `described`.
13. A module with two sources giving one firmware: one `withdraw` clears both.
14. Two dumps tied to F, a module made from both, one dump's description changed to another
   version: the module stands under F and under the new firmware.
15. An `ec` instance held by a chip read and a BIOS dump's EC cut of one module: a version given
   through either names that instance; no second firmware is made.

### 20.2 `ghidra_create`'s `catalog`

A module is "made from a dump" when the server knows the SHA-256 of the whole document the
image was read from. A document the server holds is known by its bytes. A document open in the
app is known by `dump_sha256`, an optional field the app adds to the create, the SHA-256 of
the document's bytes as read. A create with neither records no source.

- **The composition** (CATALOG "Composition"). For a document the server holds, the server
  walks it once. For one open in the app, the app sends `dump_modules` with `dump_sha256` on
  the first create from that dump: the composition as the shared walk (`UEFICatalogWalk`) gives it,
  every PE32/TE image's identity and not an EC image's, which the walk finds but leaves out (CATALOG C5), and `walk`, the walk's version. A composition
  is kept per dump and walk version. A later one for the same dump and walk version that
  differs is not taken: the create goes on, the composition kept is the first, and the
  answer's `catalog` carries the note `bad_composition`. Compositions are compared only at one
  walk version (CATALOG "Composition").

- **The source.** Each create, and each opening of an existing module again, from a dump
  records a source for that module and dump, once (CATALOG "Source"). When the dump has a
  description, the source's firmware is found from it as CATALOG C3 says, by composition first:
  the description of an EC dump or a BIOS dump for a module of the same kind as it; for an EC
  image cut from a BIOS dump, the BIOS dump's board with the profile `ec` and no version
  (CATALOG C5).
- **The link.** When the module already has a published revision and the source's firmware
  is known, the link is made then (CATALOG C3, C4). Otherwise its publish makes it.
- **The answer** carries `catalog`: the source just recorded, if any; `firmware`, the
  firmware (as `code_catalog` names it) of any source the module has, `create` or `walk` (the
  one just recorded first), or null when none of them has one; the module's links; and
  `identify` (CATALOG C3). It is the same when the module is opened by `module`, with no
  document: what the module already has is answered. A null
  firmware tells the agent to name the board, and the model where it is shown, from the dump's
  text, the person's words or the session's context through `code_catalog_link`; `identify`
  tells it to name the version, the model or both that tell this dump from the board's other
  firmware. Where nothing names the board, the person is asked: by the agent that talks to the
  person, or by the session that briefed a subagent (C2). `catalog` is null only when the
  module has no source and no link.
- **Found in a held dump** (CATALOG C4). A dump the server holds is walked at its upload, and
  at the server's start when it has no walk at the current version. Each module of the store
  the walk finds in it — PE32/TE images, the EC image of an EC dump, an EC image in a BIOS
  flash — gets a source with `by: walk`, and so does a module first made or published here
  later, for each held dump whose walk found it. A create from a dump that already gave a
  `walk` source adds `create` to that source; it is one source.
- Removing a dump makes no source and no link, and takes none away. Describing a dump gives its
  firmware to the sources of it that had none, whichever way they were recorded, and links
  those of published modules (C3). Editing a tied dump's description is editing its
  firmware, or moves the dump, as CATALOG C3 says.
- A source whose firmware was withdrawn (CATALOG C6) is not given it again by a later opening
  or a later walk.
- `catalog` never stops or delays the create.

**Cases:**
1. A module made from a described BIOS dump, then published: its firmware listed with it.
2. The same module made again from a second described dump of another version: two links.
3. A module made from an undescribed dump: `catalog.firmware` null; the dump described in the
   console afterwards: the module, once published, is linked.
4. An EC image cut from a described BIOS dump, while an EC chip read of the same device holds
   the same module: one more link to that `ec` firmware, none to the BIOS.
5. A create with no dump known: `catalog` null, nothing recorded.
6. A dump added and removed that holds no module of the store: the book unchanged.
7. A create from an app's dump with `dump_modules`: the composition kept; a second create from
   that dump with a different list at the same walk version: the module made, the note
   `bad_composition`; at a newer walk version: kept beside the first.
9. Two dumps of one board compared only where both have a composition at one walk version; with
   none in common, by description only, and an empty version never joining another dump's
   instance.
8. A described dump whose composition equals a tied dump's of the same board: its first module
   goes to that firmware, `identify` false.
10. A described BIOS dump uploaded that holds two published modules and one made but never
   published: three `walk` sources, two links, the third linked at its first publish; nothing
   of the three modules' projects or revisions changed.
11. A module in two held dumps of two boards: two `walk` sources, listed under both firmware; a
   create from one of them afterwards: still two sources, that one `by` `create` and `walk`.
12. An undescribed dump: `walk` sources with no firmware, the modules under "Unknown"; the dump
   described: they are linked, without a create.
13. An EC image in a described BIOS dump: a `walk` source to the board's `ec` firmware (C5),
   none to the BIOS's. The walk's identity of an EC image equals `ghidra_create`'s (ghidra-ec
   E1), for an NDS32 image in a padded BIOS region, for a chip read with a data area beyond the
   extent, and for an 8051 image (ghidra-ec 3a).
14. A module published after the upload of a dump that holds it: its first publish gives the
   `walk` source and the link.
15. A held dump with no walk at the current version: walked at the start, in the background,
   once; `code_catalog` answers while it runs; a second start records nothing more.
15a. A create and a publish find their module's held dumps in the walk's index, without walking
   any dump; an app's `dump_modules` gives no `walk` source.
16. A link withdrawn (C6), then the dump walked again: not given again.
17. A dump removed: its `walk` sources and links stay; a module first published afterwards gets
   no source from it.
18. A module made from an undescribed app dump, and found by the walk in a described held dump:
   `catalog.firmware` is the held dump's firmware, not null; opened again by `module` with no
   document: the same `catalog`, and nothing recorded.

## 21. Translations of module descriptions

The `description_` tools (GitHub issue #50). A review writes the description in English; what readers of another language get is a record beside it. The rules have the prefix `L10N`.

### 21.1 The record

**L10N-1.** One file per module, `translations/<module-sha>.json`, in a folder of its own in the store. It is not a field of the
reading: a change there makes a revision, needs the lease, and moves the module's fingerprint, so every client would read
the module again for a corrected comma. The file carries a `version` (§5).

**L10N-2.** Per language (`ru`) it holds two places for a text, and what was last withdrawn. A confirmed text stays with its readers until its successor is confirmed.

| Place | Holds |
|---|---|
| `confirmed` | the sections, `by`, `at`, `writers`, `confirmed_by`, `confirmed_at` |
| `withdrawn` | the last withdrawal of a confirmed text: `text_digest`, `by`, `at`, `note` |
| `draft` | the sections, `by` (the last writer), `at`, `writers` (everyone who has written to it), and `returned`, every remark (`by`, `at`, `note`) it was sent back with since the last write |

**L10N-3.** The text is in the record itself, not an object of the store. So one write is one file under one lock, read again
inside it; no collection can come between; an older build's collection does not touch the folder; and `GET objects/:sha`
cannot give a draft to anybody.

**L10N-4.** A text is kept by sections: `summary`, the reserved name of the part before the first `## ` heading (the title line
and the paragraph the UEFI tree shows), then each `## ` section under its English name. Each section holds its `text` and its
own `source`: the digest of the English section it was made from. A digest is of the section's body without its heading, normalised;
`text_digest` is worked out over the sections in one fixed order, `summary` and then the eight, whatever their order in the
English. One function in shared code splits a text, for the server and the app, and it agrees with the owner's: fenced blocks are
skipped, a `# ` line ends a section too.

**L10N-5.** The English is `reading.description` of the module's newest manifest, the one the app and the catalogue read;
one function decides it, for every caller. A description that is only in the Ghidra project is not translated.
The owner normalises a text before it is stored, so digests are compared and nothing else.

**L10N-6.** At most 256 KiB a text, UTF-8, normalised as the owner normalises, without a zero byte.
Cyrillic takes two bytes a letter: the longest text of today is about 80 KB.

**L10N-7.** `publisher` (P17) is kept beside the names: of the last writer, of who confirmed, returned or withdrew. The last 50 notes are kept.

**L10N-8.** The English a section was made from is kept by the collection, so that `changes` can show what has moved: a section holds
in `english_object` the digest of the whole English text it was read in, and the collection counts it as named. The writer does not send it: the server
puts in the present one, `source` having just been found present. A record that cannot be read
stops the collection, as a manifest does. When a module has neither an analysis nor a history left, the collection drops its
record. `verify` checks the records; an English text only a translation names, dropped by an older
build, is a remark there and no damage.

**L10N-9.** A project file, an exported bundle and a sibling transfer carry no translation.

### 21.2 States

Worked out from the digests at each read, never stored. A section is *current* when its `source` is the digest of the present
English section, else *outdated*. An unchanged section stays current by itself when another one changes.

| State | When |
|---|---|
| `missing` | there is no confirmed text |
| `confirmed` | the confirmed text has every section of the English and all are current |
| `stale` | there is a confirmed text, and a section is outdated, missing or no longer in the English |

A confirmed text whose English has got a heading outside the eight is `stale` too: its readers keep it.

Beside the state, the draft where there is one: `draft` or `returned`, with the names of its sections that are
`missing`, `outdated`, or `extra` (no longer in the English). If the English goes back to an earlier text, its translation is current again.

### 21.3 Tools

Four, for agents at the level `review`. At `analyse` and `read` they are not in the list, and the server refuses them all the same.

| Tool | Does |
|---|---|
| `description_translations` | lists modules for a `language`, filtered by `state`, `draft`, `kind`, `module`; in pages; name, state, sizes, `missing`, `outdated`, `extra`. Modules without an English description are counted, not listed; one whose headings are not the fixed ones is listed with the mark `english_sections` |
| `description_translation` | reads the draft or the confirmed text beside the English, whole or one `section`; with `changes: true`, for each outdated section, what the English has changed |
| `description_translate` | writes a `section` of the draft, or the whole text; `delete: true` takes out a `section`, or drops the draft |
| `description_translation_confirm` | `confirm`, `return` with a `note`, or `withdraw` a confirmed text found wrong, with a `note` (L10N-18) |

What they answer: the list, its rows and the counts by state; the read, the text and the English by section with their digests, the state, the
draft's lists, `returned`, `withdrawn`; a write, the new `text_digest`, the draft's lists and the warnings, or `unchanged`; the last tool,
the new state, the note where there is one and every open warning. A `note` is 1 to 2,000 characters, neither blank nor with a zero byte.

`module` is the whole SHA-256, as for every `ghidra_` tool.

They write without the module's lease: a second exception to §3 step 3, to be named there. They do not move `writes`, make no
revision and touch no readiness.

- **L10N-10.** A write names `source`, the digest of the English section it was made from (of the whole text for a whole write). If it is
  not the present one: `source_changed`, with the present digest.
  The digest of the whole text is the one over the English sections, worked out as `text_digest`; `confirm` names the same as `english`.
- **L10N-11.** A write names `base`, the `text_digest` of the text its author read: the draft, or the confirmed one when there is no
  draft; null only when there is neither. Otherwise `draft_changed`.
- **L10N-12.** The first write over a confirmed text starts the draft from it, every section with its own `source`. So what the author has
  not touched stays marked outdated where the English moved. The confirmed text's `writers` do not pass to it: else whoever once corrected a
word could never confirm that module again.
- **L10N-13.** `confirm` names `text` and `english`, the two digests its reader has read. Either moved: `draft_changed` or
  `source_changed`. Any section missing, outdated or extra: `sections_outdated`, with the three lists. `return` and `delete` name `text` too.
- **L10N-14.** Who confirms is not among `writers`: `own_text`. A correction by the one who reads makes them a writer, a one-letter
  slip included; meant so. Agents are told apart by the name they give, as in tickets; the server cannot prove more on the local socket.
  A `delete` of a section makes its caller a writer too. A writer may `return` their own draft.
- **L10N-15.** `confirm` moves the draft to `confirmed` and empties the draft place. `return` keeps the draft; the next write takes
  `returned` away. The answer of `confirm` repeats every open warning of §21.4.
- **L10N-16.** A repeat of a write whose answer was lost is `unchanged`: the same text with the same `source` already there is asked before
  `base`. "There" is the place a write goes to: the draft, or the confirmed text when there is no draft. The same for a `confirm`, `return` or `withdraw` repeated by the same agent.
- **L10N-17.** `translate` and `confirm` take `dry_run`: the same code, nothing written. A refusal changes nothing; every comparison is made
  inside the lock.
- **L10N-18.** `withdraw` names the confirmed text it means (`confirmed_changed` if another stands there now) and has a `note`. Anybody at `review` may, the
  text's author included: it only takes away. Readers get the English at once. The text becomes the draft, returned with the note and with its `writers`; where a
  draft exists it stays, and the note joins what is in its `returned`, since it probably began from the same mistake, and the withdrawn text's `writers` join the
  draft's: nobody confirms their own sections that way. The record keeps the withdrawal, by which a repeat is told: the confirmed place is looked at first,
  and a text that stands there is withdrawn; only then is the kept withdrawal asked, then `confirmed_changed` or `no_confirmed`.
- **L10N-19.** A returned draft may be confirmed without another write, by somebody not among its `writers`; the answer repeats the note.

**Refusals**

| Code | Class | `next` |
|---|---|---|
| `no_description` | `refused` | the module has no published English description: publish one |
| `no_draft` | `refused` | nothing to confirm or return: read the state |
| `source_changed` | `refused` | read the English section again, carry the change over |
| `draft_changed` | `refused` | read the draft again |
| `no_confirmed` | `refused` | nothing to withdraw: read the state |
| `confirmed_changed` | `refused` | read the confirmed text again |
| `no_module`, `unknown_language`, `unknown_section` | `not_found` | correct the name |
| `sections_outdated` | `refused` | write the sections missing or outdated, take out the extra ones |
| `own_text` | `refused` | another agent confirms |
| `english_sections` | `refused` | `translate` and `confirm` alone give it: the English has a `## ` heading outside the eight, or one twice; put it right in the review. A `return`, a `withdraw` and a `delete` work all the same |
| `check_failed` | `invalid` | each item of §21.4 with its section and both values; of many, the first 20 and how many more |
| `too_long`, `not_text` | `invalid` | split or clean the text |
| `store_unreadable` | `failed` | the file to repair is named |

**Reading in parts.** An agent's answer is bounded. A whole description over the bound comes with its digests, states and sizes and without
its texts (`truncated`), and is read by `section`; a section over it comes in parts that join by a line break; a text that has ended is left out of the parts after. A page of the list is
shortened to fit, and so are the notes of a read, the oldest left out first and counted. A module whose record cannot be read is listed with the mark
`store_unreadable`; the others are listed as ever. A read and a write that is done answer without the English, with the mark `english_unreadable`,
when its text cannot be read: a confirmed text can be withdrawn whatever became of it. A part names the two texts it was cut from; when one
has changed, the next part is refused. A description whose headings are not the fixed ones is read all the same, with the mark `english_sections` and no English: its
confirmed text may have to be withdrawn.

### 21.4 The mechanical check

Run at each write on what is written, and on the whole text at `confirm`. Each difference is named with its section and both values.

**Refused:** another set of `## ` headings, which stand in the stored text in **English** and in the English order (the app draws the interface's
words for the eight); another number or level of `###` headings, whose words are free; another set of `code` spans, link targets and other addresses,
hexadecimal numbers (0x0F and 0Fh alike) or GUIDs; a fenced block changed; an empty section; a title line that only one of the two has; a table with another number of rows or columns.

**Warned of:** a title line in other words: most are a module's name and stay as they are, one of ordinary words ("EC firmware") may be translated; decimal numbers that differ, 80h and 24h among them, since such a one may be hours, compared by their value (3.3 = 3,3; 1,000 = 1 000), a comma in the translation read as the decimal one: in the EC texts the facts a repair needs are
of this kind; the same item another number of times; a paragraph left in English; a length far from the English.

It does not judge the language, nor what may be said in public: a translation is as public as the English, and the rules of a
description's content hold for it. Both are the reader's to look at before `confirm`. The reader sends remarks with `return` and
leaves the writing to the author.
Its time grows with the length of the text and no faster, whatever the text holds: it runs with the store's lock held.

### 21.5 What readers get

**L10N-20.** The store's routes give **confirmed texts only**: no draft, no word that one exists, no note, no `withdrawn`. A module with only a
draft is answered as one with nothing. The app and the site draw no HTML from a translated text, and make a link only of an address §21.4
compares (`TranslationCheck.linkTargets`); any other, and one without a scheme (`www.…`, `//host`), stays plain text.

**L10N-21.** The served form has no names, inside or at the public entrance: none of `by`, `confirmed_by`, `writers`, `publisher`. So both give
the same answer, and there is nothing to leave out at one of them.

**L10N-22.** `GET /cas/v1/translations` (the list, with a tag, through `ReadyLists`) gives per module and language the `text_digest`, each
section's `source` and the time of the confirmation, no texts: all of them would be some 20 MB. The text comes from
`/cas/v1/translations/:module`, when it is shown and the copy's digest is another. A module with nothing confirmed answers an empty record,
never 404, which means an older server. The app's copy keeps the list and the texts in a folder of its own, `served-translations/`, apart from the
records of §21.1; with each new list it drops every text that list no longer names, so a withdrawn text is not shown offline either.

**L10N-23.** The change feed says `translations: true`, and the app reads the list again. The records have their own folder watcher and their own rescan,
which does not walk the modules and reads only the files written since; what is compared is the **served** form: a draft makes no step and wakes nobody. A
step for a translation is no change of the analyses. The list is the one the feed saw last. A record that cannot be read is left out of it and
read again by itself; until then readers have the English.

**L10N-24.** The app: a list in the description's first line, in the catalogue's card beside the module's name, offers English and each language the module
has a confirmed text in; with none there is no list. The choice is one for all modules and is remembered; until it is made the app's language stands. A
module without the language chosen is shown in English, without a word about it. A stale translation is shown as any other: the list's tooltip alone says
that the English is newer. No language is named in the app's code. The fixed headings are drawn in the language where the app speaks it. A mark of what
the last revision changed is shown on the English only. Asking to compare with a revision shows the English, and choosing a translation then ends the comparison. What is on this Mac is
shown at once; a text the server has to be asked for takes its place when it comes. The summary in the UEFI tree follows the choice.
The server console and the public site stay English.

**L10N-25.** `code_query` and `ghidra_description` go on giving English and do not mention translations.

### 21.6 Cost

- A write reads and writes one record and the module's English.
- `description_translations` opens no manifests and no texts of the whole store: the digests and sizes of the English sections are kept in
  memory by the English text's digest, worked out once per changed description, for all modules at the first question after a start, and for this list
  alone: `code_catalog` does not pay for it. The records are kept in memory too.
- The feed's rescan for translations reads that folder alone.

### 21.7 Old and new together

A record of a newer `version` than the build knows is refused (`store_unreadable`), never read in part.

| | |
|---|---|
| Old app, new server | passes over the feed's new field, never asks for the list, shows English |
| New app, old server | the list answers 404: no translations, no error, as with the registries |
| Way back to an old server build | the records stay on disk untouched. The old build's collection may drop an English text only a translation still names: `changes` then says that the earlier text is gone |
