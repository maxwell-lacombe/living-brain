#!/bin/bash
# brain-job.sh: shared plumbing for the scheduled jobs (nightly.sh, brief.sh,
# weekly.sh). Sourced, never run directly. Portable to macOS and Linux: no
# flock, no GNU date, no /usr/bin/time -v, so the same job runs under launchd
# on a laptop and under cron on a server.
#
# What lives here is everything deterministic around a pass: lock, pull, the
# model call through the router, commit, push, alert. The model does only the
# part that needs judgment. A step that can be done in code is done in code,
# because a model told to "fetch the mail, then stamp the date" will one night
# do neither and still exit 0.

set -uo pipefail
: "${JOB:?set JOB before sourcing brain-job.sh}"

# <vault>/.claude/scripts/jobs/brain-job.sh, so the vault is three levels up.
VAULT="${BRAIN_VAULT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
cd "$VAULT" || exit 0
S="$VAULT/.claude/scripts"

# Defaults that never override a value already in the environment.
: "${BRAIN_OWNER:=Owner}" "${BRAIN_TZ:=}" "${BRAIN_MODULE_GMAIL:=0}" "${BRAIN_MODULE_TELEGRAM:=0}"
: "${BRAIN_BRIEF_DELIVERY:=daily}" "${BRAIN_GIT_BRANCH:=main}" "${CLAUDE_BIN:=claude}"
: "${BRAIN_REQUIRED_NIGHTLY_SECTIONS:=Distillation}"
# shellcheck disable=SC1091
# The environment wins over brain.conf, as in brain_config.py, so a test or a
# one-off run can override any key.
_env=$(export -p | grep -E '^(declare -x|export) (BRAIN_|CLAUDE_BIN)' || true)
[ -f "$VAULT/.claude/brain.conf" ] && . "$VAULT/.claude/brain.conf"
eval "$_env"
[ -n "$BRAIN_TZ" ] && export TZ="$BRAIN_TZ"

# launchd and cron start with a bare PATH. Add the usual homes of node, the
# claude CLI and Homebrew so CLAUDE_BIN="claude" resolves without an absolute path.
export PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:$HOME/.local/bin:$HOME/.npm-global/bin:$HOME/.claude/local"

# The brain's own passes must never be captured as if they were you.
export BRAIN_NO_CAPTURE=1

mkdir -p "$VAULT/.claude/tmp" "$VAULT/.claude/logs"
LOG="$VAULT/.claude/logs/brain-$JOB.log"

job_log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }

# Today and yesterday in the configured timezone, without GNU date.
today() { date +%F; }
yesterday() { python3 -c 'import datetime; print(datetime.date.today() - datetime.timedelta(days=1))'; }

# Run a command with a time limit. coreutils timeout where it exists (Linux,
# Homebrew), perl's alarm otherwise (stock macOS has perl, not timeout).
with_timeout() {
  local secs="$1"; shift
  if command -v timeout >/dev/null 2>&1; then timeout "$secs" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then gtimeout "$secs" "$@"
  else perl -e 'alarm shift; exec @ARGV' "$secs" "$@"; fi
}

# A token from `claude setup-token` lets a headless box authenticate. On a
# machine where the CLI is already logged in, none is needed. Sourced, never
# baked into a script or the repo.
if [ -r "$HOME/.claude/claude.env" ]; then
  set -a; . "$HOME/.claude/claude.env"; set +a
fi

# A mkdir lock: atomic on every filesystem, no flock needed. Waits rather than
# skips by default, because a nightly that declined to run because something
# held the lock for two seconds is a missed night for no reason. A lock whose
# owner is dead is cleared.
LOCKDIR="$VAULT/.claude/tmp/brain.lock"
job_lock() {
  local wait="${BRAIN_LOCK_WAIT:-${1:-900}}" waited=0 pid
  while ! mkdir "$LOCKDIR" 2>/dev/null; do
    pid=$(cat "$LOCKDIR/pid" 2>/dev/null || true)
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then rm -rf "$LOCKDIR"; continue; fi
    [ "$waited" -ge "$wait" ] && { job_log "lock held by ${pid:-unknown} for ${wait}s, skipping"; return 1; }
    sleep 5; waited=$((waited + 5))
  done
  echo $$ > "$LOCKDIR/pid"
  trap 'rm -rf "$LOCKDIR"' EXIT
  # Stopped by logout, shutdown or Ctrl-C: put back any stamp this run wrote
  # but did not commit, then exit (which releases the lock).
  trap 'job_unstamp; job_log "=== $JOB done rc=1 sync=stopped (signal)"; exit 1' TERM INT HUP
}

# Telegram, to your own chat only, and only if the module is on.
job_alert() {
  job_log "ALERT: $*"
  if [ "$BRAIN_MODULE_TELEGRAM" = "1" ] && [ -f "$S/brain-telegram-send.py" ]; then
    printf '%s' "$*" | python3 "$S/brain-telegram-send.py" --title "brain $JOB" >/dev/null 2>&1 || true
  fi
}

# Sync state for the whole run. A pass can succeed on this machine while origin
# stays out of reach, and that must not look like either success or a failed
# pass: job_finish turns it into exit 3 and "sync=failed" on the done line.
HAS_REMOTE=0
git remote get-url origin >/dev/null 2>&1 && HAS_REMOTE=1
SYNC_FAILED=0

# The last thing brain-sync.sh said, without its timestamp: its own words for
# why a pull or push failed (offline, conflict, rejected).
sync_reason() {
  local r
  r=$(tail -n 3 "$HOME/.claude/brain-sync.log" 2>/dev/null | tail -1 | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} //')
  echo "${r:-no detail in ~/.claude/brain-sync.log}"
}

# A rebase or merge someone left unfinished. Committing on top of it with
# `git add -A` would bury the conflict markers in a commit.
job_repo_busy() {
  local g
  g=$(git rev-parse --git-dir 2>/dev/null) || return 1
  [ -d "$g/rebase-merge" ] || [ -d "$g/rebase-apply" ] || [ -f "$g/MERGE_HEAD" ] \
    || [ -n "$(git diff --name-only --diff-filter=U 2>/dev/null)" ]
}

# 0: up to date with origin, or no origin to sync with.
# 1: the pull failed. The pass may still run on this machine's copy.
# 2: the repo is mid-rebase or mid-merge. The job must not run at all.
job_pull() {
  if job_repo_busy; then
    job_alert "the $JOB pass did not run: a git rebase or merge is unfinished in the vault, and a commit now would bury the conflict. Finish it, or undo it with: git rebase --abort (or git merge --abort). Then run: bash .claude/scripts/brain-schedule.sh run $JOB"
    return 2
  fi
  [ "$HAS_REMOTE" = 1 ] && [ -f "$S/brain-sync.sh" ] || return 0
  local rc=0
  if ! BRAIN_SYNC_FROM_JOB=1 bash "$S/brain-sync.sh" pull >> "$LOG" 2>&1; then
    SYNC_FAILED=1
    job_alert "the $JOB pass is running on this machine's copy: the pull from origin failed ($(sync_reason)). Nothing is lost. To retry: bash .claude/scripts/brain-sync.sh pull"
    rc=1
  fi
  # A pull with --autostash exits 0 even when your uncommitted edits cannot be
  # put back on top of what arrived: the files are left with conflict markers.
  # Running the pass and `git add -A` over them would commit the markers.
  if job_repo_busy; then
    job_alert "the $JOB pass did not run: the pull from origin conflicts with uncommitted edits made here. Nothing is lost: both versions are in the conflicted files, and yours is also in git stash list. Open a Claude session in the vault and ask it to resolve the sync conflict, then run: bash .claude/scripts/brain-schedule.sh run $JOB"
    return 2
  fi
  return "$rc"
}

# Lock, log, pull. Every job starts here.
job_start() {
  if ! job_lock "${1:-900}"; then
    job_alert "the $JOB pass did not run: another brain job held the lock for too long. It runs at its next scheduled time, or now: bash .claude/scripts/brain-schedule.sh run $JOB"
    job_log "=== $JOB done rc=1 sync=skipped"
    exit 1
  fi
  job_log "=== $JOB starting"
  job_pull
  [ $? -ge 2 ] && job_finish 1
  return 0
}

# Write today's date to a stamp file, remembering the stamp exactly as it was,
# in the working tree and in the index. A stamp that advances without its pass
# being committed tells the next run, the brief and the doctor that a day was
# processed when it was not, and the next nightly then reads mail from the
# wrong date.
STAMPED=""
job_stamp() {
  local f="$1" k
  k=$(basename "$f")
  if [ -f "$f" ]; then cp "$f" ".claude/tmp/$k.prev"; else rm -f ".claude/tmp/$k.prev"; fi
  git ls-files -s -- "$f" > ".claude/tmp/$k.index" 2>/dev/null || : > ".claude/tmp/$k.index"
  STAMPED="$STAMPED $f"
  STAMP_HEAD=$(git rev-parse -q --verify HEAD 2>/dev/null || true)
  today > "$f"
}

# Put every stamp this run wrote back the way it was: the old date, or no file
# at all on a first run; the old index entry, or none. Nothing else is touched,
# so your own uncommitted edits stay exactly as you left them.
job_unstamp() {
  local f k line
  for f in $STAMPED; do
    k=$(basename "$f")
    # Committed by this run (a signal that landed just after the commit): keep it.
    if [ "$(git rev-parse -q --verify HEAD 2>/dev/null || true)" != "${STAMP_HEAD:-}" ] \
       && [ "$(git show "HEAD:$f" 2>/dev/null)" = "$(cat "$f" 2>/dev/null)" ]; then
      continue
    fi
    if [ -f ".claude/tmp/$k.prev" ]; then cp ".claude/tmp/$k.prev" "$f"; else rm -f "$f"; fi
    line=$(cat ".claude/tmp/$k.index" 2>/dev/null)
    if [ -n "$line" ]; then
      # "mode sha stage<TAB>path"
      set -- $line
      git update-index --add --cacheinfo "$1,$2,$f" 2>/dev/null
    else
      git rm -q --cached --ignore-unmatch -- "$f" > /dev/null 2>&1
    fi
    job_log "stamp $f put back: the pass was not committed"
  done
  STAMPED=""
}

# The commit message says what happened. A failed pass still commits what it
# left (captures, partial notes the gate accepts), but never under the name of
# a pass that worked.
job_msg() {
  if [ "$1" -eq 0 ]; then echo "brain: $2 $(today)"
  else echo "brain: $JOB pass failed $(today), state kept for the next run"; fi
}

# Why git refused a commit, in words that point at the fix.
commit_why() {
  case "$1" in
    *"Commit blocked by the integrity gate"*)
      echo "the integrity gate found problems. To see them: bash .claude/scripts/brain-verify.sh" ;;
    *"Please tell me who you are"*|*"auto-detect email"*|*"no email was given"*|*"no name was given"*|*"empty ident"*)
      echo "git does not know who you are. In the vault, run: git config user.name \"Your Name\" && git config user.email you@example.com" ;;
    *index.lock*)
      echo "another git process was using the repo at the same moment; the next run retries" ;;
    *)
      local l
      l=$(printf '%s\n' "$1" | grep -E '^(fatal|error):' | tail -1)
      echo "${l:-git refused it}; see .claude/logs/brain-$JOB.log" ;;
  esac
}

# One exit for every job. PASS_RC is the model pass; COMMIT_RC is job_commit's.
#   0  processed, committed, and synced (or no origin to sync with)
#   1  the pass failed or its commit was refused; stamps are unchanged
#   3  processed and committed here, but origin was not reached
job_finish() {
  local rc="${1:-0}" crc="${2:-0}" sync pass=""
  # The pass's own code (127 no CLI, 124 or 142 timeout, anything from claude)
  # is logged, and the job's exit code stays within the documented three.
  if [ "$rc" -ne 0 ]; then pass=" pass=$rc"; rc=1; fi
  [ "$crc" -eq 1 ] && rc=1
  if [ "$HAS_REMOTE" != 1 ]; then sync=local
  elif [ "$SYNC_FAILED" = 1 ]; then sync=failed
  else sync=ok; fi
  [ "$rc" -eq 0 ] && [ "$sync" = failed ] && rc=3
  job_log "=== $JOB done rc=$rc sync=$sync$pass"
  exit "$rc"
}

# Read-only mail, prefetched by the shell so the model never touches
# credentials and never has to remember to fetch. Writes {} when the module is
# off or the fetch fails, and the prompt is told which.
job_mail() {
  local out="$1" since="$2"
  if [ "$BRAIN_MODULE_GMAIL" = "1" ] && [ -f "$S/brain-mail.py" ] && [ -r "${GMAIL_ENV:-$HOME/.claude/gmail.env}" ]; then
    if with_timeout 600 python3 "$S/brain-mail.py" --inbox --self --travel --since "$since" --limit 300 > "$out" 2>>"$LOG"; then
      job_log "mail prefetch: $(wc -c < "$out" | tr -d ' ') bytes since $since"
      MAIL_STATUS="fetched since $since"
      return 0
    fi
    job_log "mail prefetch failed, continuing without it"
    MAIL_STATUS="UNAVAILABLE: the prefetch failed tonight"
  else
    MAIL_STATUS="not configured (BRAIN_MODULE_GMAIL is off)"
  fi
  echo "{}" > "$out"
}

# The model call. Model, effort and fallback come from model-routes, never
# from this file, so changing a model is one edit in one table.
job_claude() {
  local prompt="$1" args rc
  args=$(python3 "$S/brain_models.py" args "$JOB" 2>>"$LOG")
  job_log "route $JOB: ${args:-default model}"
  if ! command -v "$CLAUDE_BIN" >/dev/null 2>&1 && [ ! -x "$CLAUDE_BIN" ]; then
    job_alert "the claude CLI was not found (CLAUDE_BIN=$CLAUDE_BIN); the $JOB pass did not run"
    return 127
  fi
  # The tool allowlist goes on the command line, not only in settings.json:
  # Claude Code ignores a project's permissions.allow until someone has
  # accepted the folder's trust dialog interactively, and a server never does.
  # Without this the pass runs but cannot run the gate, and says so politely.
  # shellcheck disable=SC2086
  with_timeout "${JOB_TIMEOUT:-3600}" "$CLAUDE_BIN" -p "$prompt" $args \
    --permission-mode acceptEdits \
    --allowedTools "Read" "Edit" "Write" "Glob" "Grep" \
      "Bash(git:*)" "Bash(bash .claude/scripts/:*)" "Bash(python3 .claude/scripts/:*)" \
    >> "$LOG" 2>&1
  rc=$?
  if [ "$rc" -ne 0 ]; then
    # A lapsed login is the commonest first-night failure; name the fix.
    if tail -n 20 "$LOG" | grep -qiE "failed to authenticate|not logged in|oauth|invalid api key"; then
      job_alert "the $JOB pass could not sign in to Claude. Run 'claude setup-token' and put CLAUDE_CODE_OAUTH_TOKEN in ~/.claude/claude.env (chmod 600)."
    else
      job_alert "the $JOB pass exited $rc; see .claude/logs/brain-$JOB.log"
    fi
  fi
  return "$rc"
}

# Commit whatever the pass wrote, then push. The pre-commit hook runs the
# integrity gate, so a commit can be refused; that is reported, never forced,
# and the run's stamps are put back.
#   0  committed (or nothing to commit) and pushed, or no origin
#   1  the commit was refused
#   3  committed here, but the push to origin failed
job_commit() {
  local msg="$1" out
  if [ -n "$(git status --porcelain 2>/dev/null)" ]; then
    git add -A
    if ! out=$(LANGUAGE=en git commit -q -m "$msg" 2>&1); then
      printf '%s\n' "$out" >> "$LOG"
      job_unstamp
      # Identity by exit code, so a translated git message cannot hide it.
      if ! git var GIT_COMMITTER_IDENT >/dev/null 2>&1; then
        out="Please tell me who you are"
      fi
      job_alert "the $JOB commit was refused: $(commit_why "$out")"
      return 1
    fi
  fi
  STAMPED=""
  [ "$HAS_REMOTE" = 1 ] && [ -f "$S/brain-sync.sh" ] || return 0
  if ! BRAIN_SYNC_FROM_JOB=1 bash "$S/brain-sync.sh" push >> "$LOG" 2>&1; then
    SYNC_FAILED=1
    job_alert "the $JOB pass is committed on this machine but did not reach origin ($(sync_reason)). Nothing is lost: it goes up with the next sync that works. To push now: bash .claude/scripts/brain-sync.sh push"
    return 3
  fi
  # The push rebases onto origin first, so a pull that failed earlier in this
  # run is now made good: origin and this machine hold the same history.
  SYNC_FAILED=0
  return 0
}
