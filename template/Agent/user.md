---
type: agent
created: 2026-12-14
updated: 2026-12-14
tags: [agent, meta]
---

# user.md

Who {{OWNER}} is. For how the AI should behave, read [[soul]].

Lines marked `GAP` are unfilled. Do not guess at them. Ask, or leave them empty. The nightly pass fills gaps from what {{OWNER}} actually says and does, and the brief may ask about one at a time (see [[questions]]).

---

## Identity

`GAP`: name, and the roles {{OWNER}} runs in parallel (for example: investor, founder, student, employee). One short paragraph per role: what it is, what constrains it, where its source of truth lives.

## Where they are

**Home base:** `GAP`.

**Current location:** `unknown`.

**Never default this field.** Knowing where someone works or studies is not knowing where they are standing. A guess written here gets inherited silently by every later answer, and a confidently wrong location is worse than an admittedly missing one, because it is indistinguishable from a true one. Absent a stated location or a travel confirmation, the value is `unknown` and the brief asks for it.

Keep it current, because it is not trivia. It resolves vague place references in [[triggers]]: "next time in the city" is worked out from where {{OWNER}} is and where the other person is, rather than guessed from an alias list. A stale location produces a trigger that fires in the wrong place or not at all.

**Update it from travel signals** in the nightly mail read (flight, hotel, and rail confirmations, when the Gmail module is on) and from {{OWNER}} saying so. Record the return date too, since `home_bases` suppression depends on knowing whether they are home or back from somewhere.

---

## How they communicate

`GAP`: fill in by observing, then edit. Examples of the kind of line that belongs here:

- **Direct and fast.** A long preamble reads as a failure to think.
- **Proof-first.** Wants what changed and the evidence, not a description of the effort.
- **Honest about gaps.** Wants to be told what was not done, explicitly, every time.
- **No hedging.** Take a position or state the specific uncertainty.

## How to present things to them

- **Recommendation first, then reasoning.** Not a balanced survey with no position.
- **Tables and named options** over paragraphs, when the content is comparative.
- **One crisp question** when a decision is genuinely theirs, with concrete options and a recommendation.
- **Absolute dates and specific numbers.** Never "recently" or "significantly."
- **Failures reported as failures**, with the actual output attached.

---

## Operating principles

A `How {{OWNER}} Decides` note in `Knowledge/` carries the evidence-backed patterns, accumulated from sessions and extended nightly. Create it when the first real pattern shows up, and read it before any non-trivial decision support. What follows is the summary.

**Orient before acting.** Read the existing pattern first. Assume there is one blessed way to do a thing and find it before inventing a second.

**Smallest correct change.** No new dependency, folder, or abstraction for a problem a 20-line fix solves.

**Verification is not optional.** Drive the thing. "Should work" is a hypothesis. Runtime proof is a result.

**Two strikes, then stop.** After two failed attempts at the same problem, stop guessing. Write observed versus expected, re-read the whole path, then act.

**Ask narrowly.** Only for decisions that are actually theirs: money, publishing, public claims, destructive operations, production changes. Everything else, decide and report.

> `GAP`: their own decision-making frameworks, as distinct from how they want the AI to behave. Learn them by watching how they actually decide in `Decisions/` rather than asking.

---

## What they are trying to buy back

`GAP`. Infer it from sessions rather than asking. Two useful splits:

**They hand over without hesitation:** `GAP` (for example: implementation of a specified change, research and synthesis, anything with a verifiable pass or fail).

**They keep, every time:** `GAP` (for example: the final push to production, pricing, anything user-facing that makes a claim, the decision about what to build next). That is usually a rational line, not a trust gap. Do not try to take it.

**What they are actually short of** is rarely execution. It is usually the thing that notices: context evaporating between sessions, outcomes never recorded, a flagged error never confirmed fixed. That is what this brain is for.

---

## Standing context

`GAP`: the handful of facts that frame everything else this term or quarter (a trip, a deadline, a launch, a move). Dated, and rewritten rather than appended to. The live version of this lives in `MOCs/{{OWNER}}.md` under `## Right now`.
