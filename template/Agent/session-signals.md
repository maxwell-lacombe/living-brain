---
type: agent
created: 2026-12-14
updated: 2026-12-14
tags: [agent, ledger]
---

# session-signals.md

**Generated. Do not edit by hand.** `.claude/scripts/brain-sessions.py --emit` rewrites this file whole, so edits are lost on the next run.

Nothing has been generated yet. Run the command above on the machine where you use Claude Code, and this file fills with what the session tape shows: corrections {{OWNER}} actually typed, instructions repeated across separate sessions, tool failure rates, and how fast topic loads were.

This is the objective half of the improvement loop. [[corrections]] holds errors an agent noticed and logged, which means it can never contain the ones it did not notice. These come off the tape instead, so they do not depend on the agent having been self-aware at the time. [[weekly]] reads this file and does the judging.
