---
type: agent
created: 2026-12-14
updated: 2026-12-14
tags: [agent, ledger]
---

# question-bank.md

Every stray question {{OWNER}} fires at the brain, its researched answer, and what became of it. The inbound ledger: {{OWNER}} asks, the brain answers. Its outbound sibling is [[questions]], where the brain asks {{OWNER}}. Together they are the complete record of what crossed the gap in both directions.

The standing instruction: keep these as dated logs with status tags, **so there are logs to learn from.** Nothing collected without learning.

## Contract

- Every question {{OWNER}} sends themselves (a chat message, a note, an email to self) gets an entry the night it is captured, even before it is answered. See the question step in [[distill]], and the same-day routing in [[fastpath]].
- Answers are dated, sourced, and written in [[soul]]'s voice: tight, numbers with dates, no hedging.
- `status:` moves `open` -> `researching` -> `answered`. Nothing is deleted; an answered entry is a log line forever.
- When an answer is durable by the six-month test, it is promoted to a linked, tagged `Knowledge/` note and the entry records the link. The bank keeps the quick summary either way.
- The brief's Answers section reads from here and from the staged `## Answers` block in `Daily/`.
- A question only the owner can answer is not research. It belongs in [[questions]] instead.

## What gets learned from this bank

The questions themselves are signal, separate from their answers. The [[weekly]] pass reads recent entries and asks: what is {{OWNER}} circling? A cluster of questions about one topic is an emerging interest the brain should get ahead of, sometimes before it is named as a project. That reading feeds the weekly synthesis and, when it reveals how {{OWNER}} thinks, the decision-patterns note.

## Format

```
### YYYY-MM-DD: <the question, verbatim>
status: open | researching | answered
asked_via: chat | email | notes
answered: YYYY-MM-DD
answer: <tight summary, numbers dated, sources named>
promoted: [[Knowledge note]] | none
```

**A worked example, fictional** (a spec illustration, not a log entry):

```
### 2026-01-15: What is a basis point?
status: answered
asked_via: chat
answered: 2026-01-16
answer: One hundredth of one percent, so 25 bps is 0.25%. Standard market convention for quoting rate and spread changes.
promoted: none
```

---

## Log

