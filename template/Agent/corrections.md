---
type: agent
created: 2026-12-14
updated: 2026-12-14
tags: [agent, ledger]
---

# corrections.md

Every time this brain gets something wrong, one entry lands here: what was wrong, why, and what systemic change prevents the class. The scope is not only wrong **notes** but wrong **process**: the machinery misfiring, a step skipped, a gate with a blind spot. The [[weekly]] pass mines this log for patterns and **changes the machinery**, not just the notes.

The rule, from `CLAUDE.md`: any session that corrects a factual error or catches a process failure appends an entry here in the same turn. A correction without a logged cause is a repair; a correction with one is learning.

**Its sibling is [[retired]].** This file records what was wrong and why. That one records the exact wording that must never appear again, and the gate enforces it. A correction explains; a retirement prevents. When a fix changes a **rule** rather than a **fact**, both files get an entry, because the wrong rule is usually restated in more places than the turn fixing it will remember to check.

**Its objective counterpart is [[session-signals]].** An agent can only log an error it noticed, so this ledger can never contain the ones nobody caught. The session tape does not depend on anyone being self-aware.

## Cause taxonomy

| Cause | Meaning |
|---|---|
| `stale-external` | An external source (memory file, doc) was trusted after reality moved |
| `extraction-defect` | The capture or backfill machinery mangled or dropped signal |
| `process-skip` | A step was asserted done without being done |
| `app-artifact` | Software side effect (auto-created files, sync ghosts) |
| `misread` | The source was right and was read wrong |
| `superseded` | {{OWNER}} reversed a decision and only the earlier instruction was recorded |
| `gate-gap` | A new surface entered the brain without the gate learning to check it |
| `assumed` | A default or plausible inference was written down as observed fact. The most dangerous cause on this list, because the note reads exactly like a true one and every later answer inherits it with confidence |
| `illustrative` | An example was recorded as a real instruction. {{OWNER}} says "something like X" or "an example scenario" to describe a capability they want, and X gets stored as a fact, a commitment, or a person. Distinct from `assumed`: nothing was inferred, the source was simply misread as a statement rather than an illustration |
| `unescalated-flag` | An item was correctly flagged as open, wrong, or incomplete, and stayed correctly flagged, but nothing in the machinery escalates by age, so it re-appears unresolved night after night until an unrelated pass happens to catch it |

A new cause class gets added to this table, with its first entry, when a failure fits none of the existing ones.

## Row schema

One row per correction, newest at the bottom. Columns:

- **Date**: absolute, `YYYY-MM-DD`.
- **Note**: the note or machinery file that was wrong, as a `[[wikilink]]` when it is a note.
- **What was wrong**: the claim as it stood, and the truth. Specific enough that a reader with no memory can see the gap.
- **Cause**: one value from the taxonomy above. Add a second only when two genuinely apply.
- **Systemic fix**: what changed so the class of error is harder to repeat (a gate check, a prompt rule, a retired phrase). "Fixed the note" alone is a repair and not a fix; say what changed in the machinery, or say that nothing should.

Keep pipe characters out of the cells, since the table is markdown.

## Log

| Date | Note | What was wrong | Cause | Systemic fix |
|---|---|---|---|---|
