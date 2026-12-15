---
type: agent
created: 2026-12-14
updated: 2026-12-14
tags: [agent, ledger]
---

# retired.md

**The registry of things that must no longer be said.** Every entry is a string that was true once, is false now, and would be believed by anyone who read it.

The instruction behind it: stale references have to be updated, and the brain's understanding of the situation has to stay current, so put a process in place for it. This file plus **gate check 15** is that process. Its sibling [[corrections]] records why something was wrong; this file prevents the wording from coming back.

## The failure this exists to stop

A rule changes in one file and survives in others. The pattern repeats:

- A **capability** is removed (a connector, a script, an integration), but three files keep describing it.
- A **process** changes (a job moves machines, a channel becomes primary), but a prompt still tells the agent the old way.
- A **default** flips, but an instruction still assumes the previous default.

**The shape is always the same.** A fact gets restated in several places for good reasons: instructions need to be readable standalone, and a prompt that assumes you read another file is a fragile prompt. Then one copy gets corrected and the others rot. The rotted copy is indistinguishable from a live one, which is what makes it dangerous rather than merely untidy.

Restatement is not the bug. **Unregistered restatement is.**

## The contract

**When you retire a rule, add its old phrasing here in the same turn.** Not later, not in the nightly. The turn that changes a rule is the only turn that knows what the rule used to say.

Pick a `pattern` that is **specific enough to only match the dead claim**. `push` would match every legitimate mention of pushing; a full sentence fragment from the retired instruction would match only that. A pattern that fires on live prose gets deleted rather than tolerated, and then the check protects nothing.

The gate scans every tracked file except `Daily/_capture/` (a verbatim record of what was said, which may legitimately quote an old rule) and this file itself. A line carrying the marker `retired-ok` is skipped, so a note that explains WHY a rule was retired can still quote the old wording on that line.

## How the gate reads this table

Gate check 15 takes the first column of the table below, one pattern per row, from any line that begins with a pipe, a space and a backtick. Everything else in this file is ignored. The check fails if the table yields no pattern at all, so the table always keeps at least one row.

The first row is a fictional placeholder that matches nothing real. Keep it until a real row exists, then delete it.

## Retired

| Pattern | Retired | Why it is false now | Replaced by |
|---|---|---|---|
| `quasar-sync daemon runs hourly` | 2026-12-14 | Placeholder row: a fictional rule that was never real, shipped so the gate has a pattern to parse. Delete it once you have registered a real one | Nothing |
