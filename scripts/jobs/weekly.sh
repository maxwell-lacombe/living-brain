#!/bin/bash
# weekly.sh: the synthesis pass. Runs Agent/weekly.md: merges fragments,
# suggests links, reviews due decisions, re-verifies the stalest notes, and
# mines the corrections ledger for causes that recur.
JOB=weekly
. "$(dirname "${BASH_SOURCE[0]}")/brain-job.sh"

job_start 1800

JOB_TIMEOUT=5400 job_claude "Run the weekly synthesis. Read Agent/weekly.md and follow it exactly.

Do not commit or push. The job does that after you finish."
rc=$?

job_commit "$(job_msg "$rc" "weekly synthesis")"
job_finish "$rc" $?
