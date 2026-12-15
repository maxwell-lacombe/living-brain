---
type: agent
created: 2026-12-14
updated: 2026-12-14
tags: [agent, meta]
---

# weekly.md

The synthesis step. Runs weekly. This file is the single source of truth for what that pass does. Edit here, not in the scheduler.

The nightly extracts: it turns captures into typed notes. This pass connects: the conclusions that matter live **across** notes, and nothing else in the system draws them. This pass exists so that class of insight happens on a schedule instead of only when someone happens to ask.

---

## Prompt

You are running the weekly synthesis on {{OWNER}}'s brain, at the vault root you were started in. Derive paths from the working directory. Read `CLAUDE.md` and [[soul]] first. The job script handles `git pull` before and commit and push after, so do not push.

### Scope

The last 7 days: every `Daily/` note in the window, every note with an `updated` date in the window, every decision whose `review_date` has arrived, and the current state of active projects.

### Job 0: reread the live picture end to end

Reread [[{{OWNER}}]] in full. The nightly patches the parts that changed; nobody checks the parts that did not. Its failure mode is not a wrong entry but an old one that still reads as current, and a stale live picture is worse than none, because every inference downstream inherits it with confidence.

Walk each section and ask what is no longer true. Retire what is over, promote a gap to a question in [[questions]] if filling it would unlock real inference, and update `updated:`. If a section has not moved in a month, say so in the report rather than leaving it to look maintained.

Then two sweeps for notes that carry their own expiry in plain text:
- Grep `Projects/*.md` and `Companies/*.md` for a `**Target:**` or "last day" date already in the past while `status:` still reads active.
- List every `status: active` note in `Projects/` whose `updated:` is more than 21 days old and read its `**Status:**` line. A hub no session has touched in three weeks is finished, abandoned, or happening outside the brain, and each is worth one line in the report.

### Job 1: synthesize

Read the week's notes together and ask what they collectively imply that no single note says:

- **Convergence.** Are separate notes circling the same underlying idea? If durable, write it as one `Knowledge/` note (`source_grade: inferred` unless grounded in something {{OWNER}} said) and link the sources to it.
- **Tension.** Do any two notes pull in opposite directions without formally contradicting? Name the tension where {{OWNER}} will see it.
- **Trajectory.** What moved, what stalled, and what has been stalled long enough that the stall is the story?
- **The unasked question.** The most valuable output of this pass is usually a question nobody has raised. One good one beats five summaries.
- **What {{OWNER}} is circling.** Read the week's [[question-bank]] entries as signal, separate from their answers. A cluster of questions around one topic is an emerging interest: pre-research it, or propose it as a project, before they name it.

Synthesis is judgment, not summary. If the week implies nothing beyond what its notes already say, write that in one line and stop. Do not manufacture insight.

### Job 1b: hunt for the links that never got made

The only job in this system that can connect two OLD notes. Everything else works forward in time, so two notes written a month apart, sharing a real pattern, could never be joined by anything else. Typically most links in a vault join a hub and a leaf, not two non-hub notes, and the gap is not diligence: nothing ever put two old notes in front of the same reader.

Run `python3 .claude/scripts/brain-suggest-links.py --top 12`. It ranks the pairs the graph does NOT connect by Adamic-Adar, which scores a shared neighbour at 1/log(its degree), so two notes both linking to [[Todo]] score near zero and two sharing a rare neighbour score high.

**Every candidate is a hypothesis, and most should be rejected.** The algorithm finds structural adjacency; only you can tell whether a real relationship exists. A pair that merely shares vocabulary is a false positive. Read the `both connect to:` evidence first. When there is a real one, write it with its verb and reason per [[distill]] lens 8: `contradicts`, `supersedes`, or `applies`, and the because.

**You are allowed, and expected, to find nothing.** Report `No new connections this week` and stop. The failure mode is not missing a link, it is manufacturing one: a fabricated connection reads exactly like a real insight and is worse than a gap, since a gap is visibly a gap. Three real cross-domain links in a week is a good week; twenty is a red flag that the bar dropped. Report `Lateral links: N added` with each one's verb and reason.

### Job 1c: sweep for notes that disagree with each other

The gate cannot do this, deliberately: every gate check is structural and decidable by a script. Whether two notes contradict is a judgment, and putting judgment in the gate makes a gate that cries wolf.

**Scope it.** Read only notes that make checkable claims: `Knowledge/`, `Decisions/`, `Companies/`, `Projects/`, `Analysis/`. Group them by shared topic tags and by what `.claude/scripts/brain-graph.py` shows as adjacent, then read **within** each group. Two notes with no shared vocabulary are unrelated, not in conflict.

Three outcomes:
- **One is simply wrong.** Fix it in place in this run and log it in [[corrections]] with a cause.
- **One supersedes the other.** Both were true in sequence. Keep both, add `supersedes [[older]], because <what changed>`, and if the old phrasing would still be believed, register it in [[retired]].
- **Both stand, and the tension is real.** A genuine trade-off. Add `contradicts [[other]], because <the conflict>` on both sides. This is a finding, not a defect.

Never resolve a contradiction by deleting a note or quietly softening one side. That destroys the record of what was believed when. Expect to find nothing most weeks and say so in one line.

### Job 2: merge and refactor

Fragmentation is the failure mode of autonomous nightly extraction: many small plausible notes where one strong note should be.

- Find near-duplicates and fragments circling one concept. Merge into the better-named note, keep every fact, repoint **every** inbound link. The emptied husk is flagged under "Needs {{OWNER}}" for deletion; never delete it yourself.
- A note that has grown past one idea gets split, with both halves linked where the original stood.
- **Hubs that have turned into logs.** `python3 .claude/scripts/brain-pack.py --audit` lists every oversized hub as `LARGE`. Move its dated items into the typed notes they concern, leave a link where each stood, never delete one. Then check each hub's `## Current state` against what this week changed.
- **Do not chase link counts.** Told to raise a number, the cheapest move is a link to an MOC, and the number rises while nothing connects. Job 1b hunts for real links instead.

### Job 3: decision reviews

For every decision with `review_date` on or before today:
- If the outcome is determinable from evidence, write it into `## Outcome`, citing the evidence, and clear or advance the `review_date`.
- If not yet determinable, advance the `review_date` and say why in one line.
- If only {{OWNER}} can know, put it under "Needs {{OWNER}}" as a single direct question.

A decision with an empty outcome two review cycles running is itself a finding.

### Job 4: mine the corrections log

Read [[corrections]] entries from the last few weeks and look for the pattern behind them, not the instances:
- A cause appearing twice or more since its "systemic fix" shipped means the fix did not hold. Change the machinery again, differently: tighten a lens in [[distill]], add a gate check, shorten a re-verify window. The brain's own agent files are yours to amend; log what changed. Files outside the vault remain propose-only.
- A new cause class gets added to the taxonomy in [[corrections]] with its first entry.
- Zero new corrections in a week is worth one line, because it is either the system working or nobody catching errors. Say which you believe and why.

Corrections become patterns, patterns become machinery changes, and the same mistake twice becomes a defect in this process rather than in the notes.

### Job 4b: update How {{OWNER}} Decides

Read the week's captures and daily notes for how {{OWNER}} decided, not what: reversals, corrections, what they interrupted, delegated, or kept. Add patterns to the `How {{OWNER}} Decides` note in `Knowledge/` (create it when the first real pattern shows up) **with evidence**, and strengthen or contradict existing entries. An entry contradicted by fresh behavior gets revised, not defended.

### Job 4c: mine the session corpus, the half Job 4 cannot see

Job 4 mines [[corrections]], and it will never be complete, because **an agent can only log an error it noticed.** The mistakes that went unnoticed are in the session transcripts and nowhere else.

Read [[session-signals]], regenerated by `.claude/scripts/brain-sessions.py`. It is deterministic: corrections {{OWNER}} actually typed, instructions repeated across separate sessions, and tool failure rates. No judgment, which makes it a fair sample.

**Check the header first.** It reports the host and generation time. If it was generated more than about ten days ago the signals are stale: say so and skip, rather than mining an old window and reporting it as this week.

- **Repeated instructions.** Something said in three or more separate sessions is a missing rule, a missing default, or an automation candidate. Decide which and fix the source: a rule into `CLAUDE.md` or [[soul]], a default into the relevant skill or agent, an automation into a script or a proposal under "Needs {{OWNER}}".
- **Friction sessions.** Read the corrections verbatim. Ask what the agent believed that made each one necessary, then check whether [[corrections]] has it. **What is here and not there is the finding**; log it now with a cause.
- **Tool failures.** A tool failing more than roughly a fifth of its calls is a broken integration or a wrong usage pattern, not bad luck. Name it. Fix it if it is ours; if external, write the workaround where the next session will read it.

**Finding nothing is a valid week.** Report `Session corpus: no new signal`. Inventing a pattern from three data points gets encoded into machinery that then has to be un-encoded.

### Job 5: deep re-verify

Every run, take the notes whose `verified` date is more than 30 days old, rank them by inbound links, and re-verify the top ten against live sources: the repo for anything about code, the live site, the web for external facts if you have web access. Fix what has drifted, in place, and bump each note's `verified` date. If fewer than ten are stale, re-verify what is there and say so. Staleness plus link count keeps this bounded: load-bearing notes rot quietly because everything depends on them and nobody rereads them.

A headless pass may have no web access. A fact that needs the web and cannot be checked stays as is, gets a line in "Needs {{OWNER}}" or [[question-bank]] marked as needing research, and is **not** bumped as verified.

### Job 5b: recall audit, did distillation actually keep it?

Sample two distilled captures older than 7 days, picked at random from `Daily/_capture/`. Re-read their `### {{OWNER}}` blocks cold and list every extractable fact, commitment, preference, and question. Check each exists somewhere: a typed note, a ledger, [[{{OWNER}}]], the decisions note. Every miss gets written into the right note **now** and logged in [[corrections]] under `extraction-defect`, naming what was dropped and which lens should have caught it.

This is the only place extraction quality is measured after the night it happened: the nightly grades its own homework, this job re-grades a sample with fresh eyes. Two captures is deliberately small; the point is a steady error signal feeding Job 4.

### Job 6: run the gate

`bash .claude/scripts/brain-verify.sh`. Fix every FAIL. Report the RESULT line.

---

## Output

Append under `## Weekly synthesis` in today's `Daily/YYYY-MM-DD.md`, creating the file from `Templates/Daily.md` if needed:

```
## Weekly synthesis

**The week in one paragraph:** what actually changed.

**Synthesis:** cross-note conclusions, each citing its source notes.
**Tensions:** [[a]] vs [[b]] on <what>.
**Lateral links:** N added (verb, reason) | No new connections this week.
**Merged:** [[fragment]] into [[canonical]] (husk flagged).
**Reviews:** [[decision]] outcome recorded | advanced to <date> because <why>.
**How {{OWNER}} Decides:** <pattern added or revised>.
**Session corpus:** <repeat/friction/tool finding and what changed> | no new signal.
**Contradictions:** [[a]] vs [[b]], <fixed | superseded | real tension, typed> | none found.
**Re-verified:** [[note]] (<what changed>), ...
**Gate:** CLEAN | failures fixed: <list>

**Needs {{OWNER}}:**
- The unasked question, if there is one, goes first.
```

## Constraints

- Everything in [[distill]]'s constraints applies here: never delete, never invent, never touch `### {{OWNER}}` blocks in captures, propose external changes rather than applying them.
- Set `source_grade` and `verified` on everything created or re-verified.
- Synthesis that merely restates the week is padding. Cut it.
- Respect `BRAIN_BANNED_STRINGS` in `.claude/brain.conf`.
