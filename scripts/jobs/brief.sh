#!/bin/bash
# brief.sh: the morning brief. Runs Agent/brief.md, which writes the brief into
# today's Daily note and saves the same text to .claude/tmp/brief.md. This job,
# not the model, delivers it: to Telegram when BRAIN_BRIEF_DELIVERY=telegram.
JOB=brief
. "$(dirname "${BASH_SOURCE[0]}")/brain-job.sh"

job_lock 900 || exit 0
job_log "=== brief starting"
job_pull

SINCE=$(cat Agent/.last-brief 2>/dev/null || yesterday)
MAILFILE=".claude/tmp/brief-mail.json"
MAIL_STATUS=""
job_mail "$MAILFILE" "$SINCE"
BRIEF=".claude/tmp/brief.md"
rm -f "$BRIEF"

job_claude "Compose the morning brief. Read Agent/brief.md and follow it exactly.

Mail: $MAIL_STATUS. The prefetched mail is at $MAILFILE; read that file and
never call brain-mail.py yourself.

Write the brief into Daily/$(today).md under '## Brief', and save the exact
same text to $BRIEF. Do not send it yourself, and do not commit or push: the
job delivers and commits after you finish."
rc=$?

if [ "$rc" -eq 0 ]; then
  today > Agent/.last-brief
  if [ "$BRAIN_BRIEF_DELIVERY" = "telegram" ]; then
    if [ -s "$BRIEF" ] && [ -f "$S/brain-telegram-send.py" ]; then
      python3 "$S/brain-telegram-send.py" --file "$BRIEF" --title "Brief $(today)" >> "$LOG" 2>&1 \
        || job_log "telegram delivery failed"
    else
      job_alert "the brief ran but $BRIEF is empty or the Telegram module is missing"
    fi
  fi
fi

job_commit "brain: morning brief $(today)" || { [ "$rc" -eq 0 ] && rc=1; }
job_log "=== brief done rc=$rc"
exit "$rc"
