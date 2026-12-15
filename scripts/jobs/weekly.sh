#!/bin/bash
# weekly.sh: the synthesis pass. Runs Agent/weekly.md: merges fragments,
# suggests links, reviews due decisions, re-verifies the stalest notes, and
# mines the corrections ledger for causes that recur.
JOB=weekly
. "$(dirname "${BASH_SOURCE[0]}")/brain-job.sh"

job_lock 1800 || exit 0
job_log "=== weekly starting"
job_pull

JOB_TIMEOUT=5400 job_claude "Run the weekly synthesis. Read Agent/weekly.md and follow it exactly.

Do not commit or push. The job does that after you finish."
rc=$?

job_commit "brain: weekly synthesis $(today)" || { [ "$rc" -eq 0 ] && rc=1; }
job_log "=== weekly done rc=$rc"
exit "$rc"
