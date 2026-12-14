---
name: review-roles
description: The review roles of a Mac that reviews firmware modules on a remote analysis server through the ByteRipper app — one session, the lead, that runs reviewer and checker subagents. Not run as a skill on this Mac: byteripper-server serves these texts, with the rules of ghidra-review, ghidra-uefi and ghidra-ec, as the review kit, and the app's MCP offers them as a prompt and resources.
---

# Review roles

A Mac with ByteRipper and no checkout reviews modules on a remote
`byteripper-server` through the app's MCP server `byteripper`. It runs one
Claude Code session, the lead, which starts a reviewer subagent for each
module or pass and checks what it reports. Its role and its rules come from
the server, so they are always of the version the server's tools run:

| file | served as | what it is |
|---|---|---|
| `roles/review.md` | prompt `review` (`/mcp__byteripper__review`) | the lead: orders, briefs, checks, remarks, closes, reports; writes no review |
| `roles/reviewer.md` | resource `byteripper://kit/review-roles/roles/reviewer.md` | what a reviewer subagent is held to: takes the module, reviews, publishes, reports back |
| `roles/verifier.md` | resource `byteripper://kit/review-roles/roles/verifier.md` | how a review is checked and closed, by the lead or a checker subagent |
| `../ghidra-review/SKILL.md`, `reference/*.md` | resources `byteripper://kit/ghidra-review/…` | the rules every review follows, read first by every agent |
| `../ghidra-uefi/…`, `../ghidra-ec/…` | resources `byteripper://kit/…` | the rules of one kind of module, read once the module is chosen |

`{{mac}}` in a role is replaced by the Mac's name when the app gives the
prompt or the resource. It names the agents on the server's console: a
reviewer writes as `Reviewer · <mac>`, the lead remarks and closes as
`Verifier · <mac>`. The two names keep the rule that the agent which took a
module never verifies or closes its own review.

The server's own Mac runs the same pattern in its install's
`.claude/skills/review-manager`: one session that briefs reviewer subagents,
checks them, and also grants ByteRipper Coder its deploy windows. A remote
Mac has no Coder and grants no deploy windows. No reviewer, here or there,
replaces what other reviews share.

The server reads this folder, `ghidra-review`, `ghidra-uefi` and `ghidra-ec` from `skills/`
beside its binary (`Scripts/make-agent-dist.sh` puts them there), or from the
checkout it was built from. Only Markdown is served.
