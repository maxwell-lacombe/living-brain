---
type: agent
created: 2026-12-14
updated: 2026-12-14
tags: [agent, meta]
---

# fastpath.md

The same-day pass. Runs at the start of any real session and on demand, and makes a thought captured at 2pm usable at 4pm instead of invisible until the nightly.

[[capture]] and [[distill]] split cheap encoding from expensive consolidation, which is correct and stays. The flaw it fixes is making the nightly the **only** path, so anything captured after a session ended sat unreadable for up to a day. A brain that cannot tell you what you told it this morning is not a brain yet.

## What this is not

**Not distillation.** It writes no `Knowledge/` notes, draws no conclusions, merges nothing, and never sets `distilled: true`. The nightly still does all of that over the same captures, with full context and proper cross-note reasoning.

The division: **fastpath routes, the nightly understands.** Routing is cheap, mechanical, and safe to get slightly wrong because tonight corrects it. Understanding is expensive and worth doing once, properly, over the whole day at once.

Concretely, fastpath answers one question per capture: *does this change what {{OWNER}} should be doing or thinking about today?* If yes, put it somewhere they will see it today. If no, leave it for the nightly.

## The pass

**In a session, the core card already holds Steps 0 and 1's answers.** The `BRAIN CORE` block that the session-start hook adds says when the nightly last ran and how many captures are still unrouted. When it says 0 unrouted, this pass has nothing to do, so skip it rather than spending turns rediscovering that.

### Step 0: did the nightly actually run?

Read `Agent/.last-distill`. A missing file means the nightly has not run since the stamp was introduced, which is not a gap: say nothing. If the date is present and older than yesterday and the queue is not empty, the nightly was missed, usually because the machine was asleep or off at its scheduled time. The failure is silent: nothing errors, the queue just grows.

Say so plainly and offer to run it:

```
The nightly last ran 2026-08-09. 14 captures are queued, 6 from yesterday.
Want me to run distillation now?
```

**Do not run it unprompted.** A full pass is long, it rewrites notes, and starting one in the middle of whatever {{OWNER}} sat down to do is the wrong trade. Surfacing it costs one line; deciding is theirs. A missed pass is only ever late: captures sit in the queue until read, so the cost is latency and never data.

### Step 1: read the fresh queue

Every capture with `distilled: false` **and** no `fastpathed:` key. Newest first, because same-day relevance decays fast.

The two flags are independent on purpose. `fastpathed: true` means routed for today; `distilled: true` means understood and closed. A capture carries both by tomorrow morning, and a mid-run failure on either leaves the other's work intact.

### Step 2: classify, do not interpret

Each capture is one or more of:

| Kind | Tell | Goes to |
|---|---|---|
| **Action** | Something {{OWNER}} or the brain must do | [[Todo]], and the project's own todo list if it belongs to one |
| **Conditional** | A want gated on something happening | [[triggers]], per lens 9 in [[distill]] |
| **Question** | They asked something nobody answered | [[question-bank]], `status: open` |
| **System change** | A request to change how the brain works | [[Todo]] under `## The brain itself` |
| **Context** | A fact, a name, a preference, an observation | Leave it. The nightly owns meaning. |

A capture is often several of these. "Add a weekly report and make sure old drafts are deleted" is one action and one destructive request needing confirmation.

**Do not write `Knowledge/` notes here, and do not rewrite existing notes.** The temptation is to do a little distillation while you are already reading. Resist it: half-distilling at 2pm and fully distilling at night produces two versions of the same idea and no record of which is current.

### Step 3: tag as you route

Every todo carries its domain tag from [[tags]] and links its project. Untagged todos are how a master list becomes a pile nobody opens. A new tag means editing [[tags]] in the same turn.

### Step 4: flag, do not close

Set `fastpathed: true` on each capture processed. Never touch `distilled:`. The nightly must still see every one of these.

### Step 5: say what moved

One line, in the session, before answering whatever {{OWNER}} actually asked:

```
Fastpath: 3 captures routed. 2 todos, 1 trigger. Queue for tonight: 8.
```

Silence when nothing was queued. A pass that reports every time it did nothing trains them to skip the line that matters.

## When it runs

**At the start of any real session**, per the retrieval contract in `CLAUDE.md`. This is the case that matters: {{OWNER}} opens a session at 4pm and what they captured at 2pm is already in front of them.

**On demand**, whenever they ask what is on their plate.

**Never on a schedule.** Its whole value is being current at the moment they are working, and the nightly already covers everything else.

## Constraints

- Never sets `distilled: true`. Only [[distill]] closes the queue.
- Never deletes anything, including captures.
- Never writes `Knowledge/`, never merges notes, never resolves contradictions. Those need the full pass.
- A capture whose meaning is unclear is left entirely for the nightly. Guessing at 2pm to save hours is a bad trade.
- Scoped or sealed work, if {{OWNER}} has told the brain to keep something out of the vault, becomes no todo, trigger, or question here either.
