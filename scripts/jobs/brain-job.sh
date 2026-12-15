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
  local wait="${1:-900}" waited=0 pid
  while ! mkdir "$LOCKDIR" 2>/dev/null; do
    pid=$(cat "$LOCKDIR/pid" 2>/dev/null || true)
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then rm -rf "$LOCKDIR"; continue; fi
    [ "$waited" -ge "$wait" ] && { job_log "lock held by ${pid:-unknown} for ${wait}s, skipping"; return 1; }
    sleep 5; waited=$((waited + 5))
  done
  echo $$ > "$LOCKDIR/pid"
  trap 'rm -rf "$LOCKDIR"' EXIT
}

# Telegram, to your own chat only, and only if the module is on.
job_alert() {
  job_log "ALERT: $*"
  if [ "$BRAIN_MODULE_TELEGRAM" = "1" ] && [ -f "$S/brain-telegram-send.py" ]; then
    printf '%s' "$*" | python3 "$S/brain-telegram-send.py" --title "brain $JOB" >/dev/null 2>&1 || true
  fi
}

job_pull() {
  [ -f "$S/brain-sync.sh" ] && BRAIN_SYNC_FROM_JOB=1 bash "$S/brain-sync.sh" pull >> "$LOG" 2>&1
  return 0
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
# integrity gate, so a commit can be refused; that is reported, never forced.
job_commit() {
  local msg="$1"
  if [ -n "$(git status --porcelain 2>/dev/null)" ]; then
    git add -A
    if ! git commit -q -m "$msg" >> "$LOG" 2>&1; then
      job_alert "the $JOB commit was refused, most likely by the integrity gate. Run .claude/scripts/brain-verify.sh"
      return 1
    fi
  fi
  if [ -f "$S/brain-sync.sh" ]; then
    BRAIN_SYNC_FROM_JOB=1 bash "$S/brain-sync.sh" push >> "$LOG" 2>&1 || job_log "push failed"
  fi
  return 0
}
