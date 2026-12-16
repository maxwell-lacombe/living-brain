#!/bin/bash
# brain-sync.sh [pull|push|both]
#
# Keeps every machine that holds the vault (your workstation, and a server if
# you run the scheduler module) on the same commit.
#
# Two writers, one repo, no conflict resolution on the headless side. That is a
# real hazard, and the mitigation is frequency rather than cleverness: sync often
# enough that the two sides never accumulate divergent work worth merging.
#
#   pull   before doing anything, so a session starts from the remote's latest
#   push   after writing, so the other machine sees it within one cron tick
#   both   a server's own periodic reconciliation
#
# Nothing here is allowed to be fatal. A failed sync must never stop a session
# from starting or a capture from being written; losing the thought is worse
# than being briefly out of date, and the next tick fixes the latter anyway.

set -uo pipefail
# Inside a scheduled job (BRAIN_NO_CAPTURE is set), the session hooks must not
# sync: the job pulls before the model runs and commits after its own stamps,
# and a hook commit in between would split one pass across two commits. The
# job's own calls carry BRAIN_SYNC_FROM_JOB.
if [ -n "${BRAIN_NO_CAPTURE:-}" ] && [ -z "${BRAIN_SYNC_FROM_JOB:-}" ]; then exit 0; fi
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
V="${BRAIN_VAULT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
_env=$(export -p | grep -E '^(declare -x|export) (BRAIN_|CLAUDE_BIN)' || true)
[ -f "$V/.claude/brain.conf" ] && . "$V/.claude/brain.conf"
eval "$_env"
BRANCH="${BRAIN_GIT_BRANCH:-main}"
cd "$V" 2>/dev/null || exit 0
[ -d .git ] || exit 0
# A vault with no remote is a valid setup (one machine, history kept locally).
# Pulls are skipped and pushes stop after the commit, quietly: a missing remote
# is a choice, not a failure.
HAS_REMOTE=1
git remote get-url origin >/dev/null 2>&1 || HAS_REMOTE=0

MODE="${1:-both}"
LOG="$HOME/.claude/brain-sync.log"
say() { echo "$(date '+%F %T') $*" >> "$LOG"; }

# One sync at a time on this machine. Scheduled passes may already share
# ~/.claude/brain.lock, but a workstation runs this from SessionStart and
# SessionEnd hooks, and sessions that start or end together run it side by side.
# Without a lock that causes spurious failures: parallel runs fought over
# index.lock and FETCH_HEAD ("Cannot rebase onto multiple branches", "Cannot
# autostash", "cannot lock ref"), and one run's rebase --abort unstaged
# another's changes, so its commit found nothing to
# commit. flock (Linux) and lockf (macOS) are kernel locks, released when the
# holder dies, so a killed sync never locks out the next one. A pull waits only
# briefly, because SessionStart blocks the session on it and the run holding
# the lock is pulling anyway; a push waits out a slow gate.
if [ -z "${BRAIN_SYNC_LOCKED:-}" ]; then
  export BRAIN_SYNC_LOCKED=1
  lock="$(git rev-parse --absolute-git-dir)/brain-sync.lock"
  wait=600; [ "$MODE" = "pull" ] && wait=10
  rc=0
  if command -v flock >/dev/null 2>&1; then
    flock -w "$wait" -E 75 "$lock" bash "$SELF" "$@" 2>>"$LOG" || rc=$?
  elif command -v lockf >/dev/null 2>&1; then
    # -k keeps the file: removing it on exit lets a waiter lock a dead inode.
    lockf -k -t "$wait" "$lock" bash "$SELF" "$@" 2>>"$LOG" || rc=$?
  else
    bash "$SELF" "$@" || rc=$?
  fi
  [ "$rc" -eq 75 ] && say "$MODE skipped: another sync held the lock for ${wait}s"
  exit "$rc"
fi

# The outcome of this run, one line, for brain-doctor.sh: when, ok / failed /
# local, and the mode. No reasons and no file names: those can name your notes,
# and they are in the sync log for whoever needs them.
record_status() {
  local st=ok
  if [ "$1" -ne 0 ]; then st=failed; elif [ "$HAS_REMOTE" != 1 ]; then st=local; fi
  mkdir -p "$V/.claude/logs" 2>/dev/null
  printf '%s %s %s\n' "$(date '+%F %T')" "$st" "$MODE" > "$V/.claude/logs/brain-sync.status" 2>/dev/null
}
trap 'record_status $?' EXIT

# Name what stopped a git step, from git's own words. The git calls whose words
# are read here run with LANGUAGE=en, so a translated git still matches. Guessing "offline, most
# likely" or "most likely the integrity gate" sends whoever reads the log
# repairing the wrong cause.
why() {
  case "$1" in
    *"Commit blocked by the integrity gate"*)
      echo "the integrity gate refused it, FAIL lines above" ;;
    *index.lock*|*"cannot lock ref"*|*"could not write index"*|*"Cannot autostash"*|*"multiple branches"*)
      echo "another git process was using the repo at the same moment" ;;
    *"nothing to commit"*|*"no changes added to commit"*|*"nothing added to commit"*)
      echo "nothing was staged to commit" ;;
    *"[remote rejected]"*|*"[rejected]"*|*"protected branch"*|*"permission"*|*"denied"*)
      echo "origin rejected the push: check that you can write to it and that the branch is not protected" ;;
    *"Could not resolve host"*|*"Could not read from remote"*|*"unable to access"*|*"timed out"*|*"Network is unreachable"*|*"Connection refused"*)
      echo "offline, the remote could not be reached" ;;
    *)
      local last
      last=$(printf '%s\n' "$1" | grep -E '^(fatal|error):' | tail -1)
      echo "git said: ${last:-nothing, see the lines above}" ;;
  esac
}

rebasing() {
  [ -d "$(git rev-parse --git-path rebase-merge)" ] || [ -d "$(git rev-parse --git-path rebase-apply)" ]
}

# Tell the owner, at most once per six hours per distinct message, when the
# Telegram module is on and its sender exists. Otherwise just log. A log alone is
# what lets a sync failure run for days: nobody opens brain-sync.log.
alert() {
  say "ALERT: $1"
  [ "${BRAIN_MODULE_TELEGRAM:-0}" = "1" ] || return 0
  [ -f "$V/.claude/scripts/brain-telegram-send.py" ] || return 0
  local state="$HOME/.claude/brain-sync.alerted" now fp prev="" at=0
  now=$(date +%s)
  fp=$(printf '%s' "$1" | cksum | cut -d' ' -f1)
  [ -r "$state" ] && read -r prev at < "$state"
  [ "$fp" = "$prev" ] && [ $(( now - ${at:-0} )) -lt 21600 ] && return 0
  printf '%s' "$1" | python3 "$V/.claude/scripts/brain-telegram-send.py" >/dev/null 2>&1 \
    && echo "$fp $now" > "$state"
}

# Pull with rebase, and never leave a rebase half done.
#
# The failure mode this prevents: a pull conflicts in a ledger file, the failure
# is logged and the repo is left mid-rebase, so every later sync runs `git add -A`
# over the conflict markers, commits them onto a detached HEAD, and fails to
# push. Hours of work never reach the other machine while every session looks
# normal. A rebase this script starts and
# cannot finish is now aborted on the spot: --abort restores the branch, the
# local commits, and the autostashed edits, so the worst case is "not synced
# yet", never "corrupted".
pull() {
  # --autostash so an in-progress edit never blocks the rebase. --rebase so the
  # history stays linear and a server's scheduled commits do not spawn merge commits.
  # Stdout goes to the log too: git prints CONFLICT and autostash lines there,
  # and a workstation runs this as a SessionStart hook, whose stdout lands in context.
  local out rc=0
  out=$(LANGUAGE=en git pull --rebase --autostash --quiet origin "$BRANCH" 2>&1) || rc=$?
  [ -n "$out" ] && printf '%s\n' "$out" >> "$LOG"
  [ "$rc" -eq 0 ] && return 0
  # A new, empty remote has no branch to pull yet. That is the first push
  # waiting to happen, not a failure: without this, a vault pointed at a fresh
  # repository could never send it anything.
  case "$out" in
    *"couldn't find remote ref"*) say "$1: origin has no $BRANCH yet, nothing to pull"; return 0 ;;
  esac
  if rebasing; then
    local files
    files=$(git diff --name-only --diff-filter=U 2>/dev/null | paste -sd, - | sed 's/,/, /g')
    git rebase --abort >>"$LOG" 2>&1
    say "$1: conflict with origin in ${files:-unknown files}. Rebase aborted, local commits kept, needs hands."
    alert "The brain on $(hostname -s) cannot sync: its changes conflict with the other machine's in ${files:-some files}. Nothing is lost and work carries on locally, but the two stay apart until it is resolved. Open a Claude session in the vault and ask it to fix the sync."
  else
    say "$1 FAILED: $(why "$out")"
  fi
  return 1
}

# A rebase someone else left half done: a person resolving a conflict, or a run
# that died. Touch nothing. Committing now is exactly the half-done-rebase failure above, and
# aborting could throw away a resolution in progress.
if rebasing; then
  say "a rebase is in progress, sync skipped until it is finished"
  alert "A git rebase on $(hostname -s) was left unfinished, so the brain there is not syncing. If you are not in the middle of fixing it, open a Claude session in the vault and ask it to fix the sync."
  exit 1
fi

# Exit status: 0 when every step that ran worked (a vault with no remote skips
# the remote steps and still exits 0), 1 when any step failed. Not fatal to the
# caller, but never silent: a scheduled job turns 1 into an alert and exit 3,
# and a session hook's non-zero exit shows as a hook warning.
status=0
if { [ "$MODE" = "pull" ] || [ "$MODE" = "both" ]; } && [ "$HAS_REMOTE" = 1 ]; then
  pull "pull" || status=1
fi

if [ "$MODE" = "push" ] || [ "$MODE" = "both" ]; then
  if [ -n "$(git status --porcelain)" ]; then
    git add -A
    # The pre-commit hook runs the integrity gate, but a commit can also fail
    # for having nothing staged or for a lock. Say which, because a silent
    # no-op looks identical to having nothing to sync.
    if ! out=$(LANGUAGE=en git commit -q -m "brain: sync from $(hostname -s) $(date '+%Y-%m-%d %H:%M')" 2>&1); then
      [ -n "$out" ] && printf '%s\n' "$out" >> "$LOG"
      reason=$(why "$out")
      if [ "$reason" != "nothing was staged to commit" ]; then
        say "commit refused: $reason. Nothing pushed."
        exit 1
      fi
    fi
  fi
  # Rebase onto whatever landed since, THEN push. Without this, any push that
  # races another writer is rejected as non-fast-forward and the commit simply
  # stays local: a server may write every few minutes, so with two active
  # machines that is the normal case rather than an edge one, and the commit sits
  # unpushed while both sides look healthy.
  # Rebase FIRST, then measure. The previous order fetched and then called
  # `git pull --rebase`, which fetches again, and that double fetch is what
  # produced "There is no candidate for rebasing against among the refs that you
  # just fetched". `git pull` already fetches; doing it twice is
  # not belt and braces, it is a second chance to disagree about refs.
  [ "$HAS_REMOTE" = 1 ] || exit "$status"
  pull "rebase before push" || exit 1
  range="origin/$BRANCH..HEAD"
  git rev-parse -q --verify "refs/remotes/origin/$BRANCH" >/dev/null || range=HEAD
  if [ -n "$(git log "$range" --oneline 2>/dev/null)" ]; then
    n=$(git log "$range" --oneline | wc -l | tr -d ' ')
    if out=$(LANGUAGE=en git push -q -u origin "$BRANCH" 2>&1); then
      say "pushed $n commit(s)"
    else
      [ -n "$out" ] && printf '%s\n' "$out" >> "$LOG"
      # Exit non-zero so a caller that only reads status knows. The silent
      # version of this is what let a commit go missing in the first place.
      say "push FAILED ($(why "$out")), $n commit(s) still local"
      exit 1
    fi
  fi
fi
exit "$status"
