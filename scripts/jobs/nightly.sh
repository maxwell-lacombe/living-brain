#!/bin/bash
# nightly.sh: the consolidation pass. Turns the day's captures into typed,
# linked notes by running Agent/distill.md, then commits and pushes.
# Scheduled by brain-schedule.sh (launchd on a Mac, cron on Linux).
JOB=nightly
. "$(dirname "${BASH_SOURCE[0]}")/brain-job.sh"

job_start 900

SINCE=$(cat Agent/.last-distill 2>/dev/null || yesterday)
MAILFILE=".claude/tmp/nightly-mail.json"
MAIL_STATUS=""
job_mail "$MAILFILE" "$SINCE"

SECTIONS=$(printf '%s' "$BRAIN_REQUIRED_NIGHTLY_SECTIONS" | sed 's/|/, /g')

job_claude "Run the nightly distillation. Read Agent/distill.md and follow it exactly.

Mail: $MAIL_STATUS. The prefetched mail is at $MAILFILE; read that file and
never call brain-mail.py yourself. If it is {} say so in your report.

Today's Daily note (Daily/$(today).md) must end with these sections, each
present even on a quiet night: $SECTIONS. The integrity gate fails when one is
missing, so a skipped step is never invisible.

Do not commit, push, or write Agent/.last-distill. The job does that after you
finish."
rc=$?

# Stamp the run mechanically, not by asking the model to remember. A pass can
# run cleanly and never write the stamp, and then everything downstream reports
# a nightly that never happened. The shell knows the pass succeeded, and
# job_commit puts the old stamp back if the gate then refuses the commit.
[ "$rc" -eq 0 ] && job_stamp Agent/.last-distill

job_commit "$(job_msg "$rc" "nightly distill")"
job_finish "$rc" $?
