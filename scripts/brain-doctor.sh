#!/bin/bash
# brain-doctor.sh: is this brain healthy? One command, plain answers.
#
#   bash .claude/scripts/brain-doctor.sh
#
# Checks the install, the capture hook, the scheduler, the last successful
# nightly, the capture queue, git and sync with origin, and the integrity gate.
# Every problem comes with the command that fixes it.
#
# Read-only, and it prints no private content: counts, dates and states only.
# Never a note's text, a capture's text, a note or capture name, or a remote URL
# (a URL can carry a token). Exit 0 when nothing FAILs; WARNs do not fail it.

set -uo pipefail
# git status refreshes .git/index (and takes its lock) unless told not to; a
# read-only check must not, and must never race a job's commit for that lock.
export GIT_OPTIONAL_LOCKS=0
V="${BRAIN_VAULT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
cd "$V" 2>/dev/null || { echo "doctor: cannot open the vault at $V" >&2; exit 1; }
S="$V/.claude/scripts"

_env=$(export -p | grep -E '^(declare -x|export) (BRAIN_|CLAUDE_BIN)' || true)
# shellcheck disable=SC1091
[ -f .claude/brain.conf ] && . .claude/brain.conf 2>/dev/null
eval "$_env"
: "${BRAIN_TZ:=}" "${BRAIN_GIT_BRANCH:=main}" "${CLAUDE_BIN:=claude}"
[ -n "$BRAIN_TZ" ] && export TZ="$BRAIN_TZ"
# The PATH the scheduled jobs get, so "can the jobs find claude" is answered
# for the jobs, not for this terminal.
JOB_PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:$HOME/.local/bin:$HOME/.npm-global/bin:$HOME/.claude/local"

fails=0; warns=0
line() { printf '  %-5s %-17s %s\n' "$1" "$2" "$3"; [ -n "${4:-}" ] && printf '  %-5s %-17s fix: %s\n' "" "" "$4"; return 0; }
ok()   { line ok "$1" "$2"; }
warn() { warns=$((warns + 1)); line WARN "$1" "$2" "${3:-}"; }
fail() { fails=$((fails + 1)); line FAIL "$1" "$2" "${3:-}"; }
hint() {
  if [ "$(uname -s)" = Darwin ]; then echo "brew install $1"; else echo "sudo apt-get install -y $1"; fi
}
days_since() { # YYYY-MM-DD -> whole days until today, or empty
  python3 -c 'import datetime,sys
try: print((datetime.date.today() - datetime.date.fromisoformat(sys.argv[1])).days)
except Exception: pass' "$1" 2>/dev/null
}

echo "living-brain doctor: $V"

# --- install ----------------------------------------------------------------------
missing=""
for f in .claude/brain.conf .claude/scripts/brain-verify.sh .claude/scripts/jobs/nightly.sh \
         .claude/hooks/brain-capture.sh .claude/scripts/model-routes .githooks/pre-commit Agent/distill.md; do
  [ -e "$f" ] || missing="$missing $f"
done
if [ -n "$missing" ]; then
  fail "install" "missing:$missing" "from your living-brain checkout: ./install.sh --upgrade \"$V\""
else
  ok "install" "vault files in place"
fi
for c in git python3 jq; do
  command -v "$c" >/dev/null 2>&1 || fail "install" "$c is not installed" "$(hint "$c")"
done
if command -v python3 >/dev/null 2>&1 && ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null; then
  fail "install" "python 3.9 or newer is required ($(python3 --version 2>&1))" "$(hint python3)"
fi

# --- capture hook -------------------------------------------------------------------
where=$(python3 - "$V" "$HOME/.claude/settings.json" <<'PY' 2>/dev/null
import json, os, sys
vault, user = sys.argv[1], sys.argv[2]
def has(path, needle):
    try:
        s = json.load(open(path))
    except Exception:
        return False
    for e in s.get("hooks", {}).get("SessionEnd", []):
        for h in e.get("hooks", []):
            c = h.get("command", "")
            if "brain-capture.sh" in c and needle in c:
                return True
    return False
out = []
if has(os.path.join(vault, ".claude", "settings.json"), ""):
    out.append("project")
if has(user, vault):
    out.append("global")
print(",".join(out))
PY
)
if [ -z "$where" ]; then
  fail "capture hook" "not registered: sessions are not being captured" \
    "restore .claude/settings.json from git (git checkout -- .claude/settings.json), or reinstall"
elif ! command -v jq >/dev/null 2>&1; then
  fail "capture hook" "registered ($where), but jq is missing, so every capture is skipped" "$(hint jq)"
else
  newest=$(ls -t Daily/_capture/*.md 2>/dev/null | head -1)
  if [ -n "$newest" ]; then
    last=$(python3 -c 'import os,sys,datetime; print(datetime.date.fromtimestamp(os.path.getmtime(sys.argv[1])))' "$newest" 2>/dev/null)
    ok "capture hook" "registered ($where); last capture written $last"
  else
    ok "capture hook" "registered ($where); no capture yet: open the vault in Claude Code, talk, then exit"
  fi
fi

# --- scheduler ----------------------------------------------------------------------
sched=$(bash "$S/brain-schedule.sh" status 2>/dev/null)
n_on=$(printf '%s\n' "$sched" | grep -cE '^  (nightly|brief|weekly) +scheduled' || true)
backend=$(printf '%s\n' "$sched" | sed -n 's/^backend: //p')
if [ "${n_on:-0}" -gt 0 ]; then
  ok "scheduler" "$n_on of 3 jobs scheduled ($backend)"
else
  warn "scheduler" "no jobs on a clock: nothing runs unless you run it" "bash .claude/scripts/brain-schedule.sh install"
fi
if command -v "$CLAUDE_BIN" >/dev/null 2>&1 || PATH="$JOB_PATH" command -v "$CLAUDE_BIN" >/dev/null 2>&1 || [ -x "$CLAUDE_BIN" ]; then
  :
elif [ "${n_on:-0}" -gt 0 ]; then
  fail "scheduler" "the jobs cannot find the claude CLI ($CLAUDE_BIN)" "set CLAUDE_BIN in .claude/brain.conf to the output of: command -v claude"
else
  warn "scheduler" "the claude CLI ($CLAUDE_BIN) is not installed or not on PATH" "install Claude Code: https://claude.com/claude-code"
fi
tok="$HOME/.claude/claude.env"
if [ -r "$tok" ] && grep -q '^CLAUDE_CODE_OAUTH_TOKEN=.' "$tok" 2>/dev/null; then
  perm=$(ls -l "$tok" | cut -c1-10)
  case "$perm" in
    -rw-------|-r--------) ok "job login" "a lasting token is set for scheduled jobs" ;;
    *) warn "job login" "$tok is readable by other users" "chmod 600 ~/.claude/claude.env" ;;
  esac
elif [ "${n_on:-0}" -gt 0 ]; then
  warn "job login" "no lasting token: scheduled jobs fail once the CLI login lapses" \
    "run claude setup-token, put CLAUDE_CODE_OAUTH_TOKEN=... in ~/.claude/claude.env, chmod 600"
fi

# --- last nightly -------------------------------------------------------------------
stamp=$(cat Agent/.last-distill 2>/dev/null | tr -d '[:space:]')
lastdone=$(grep "=== nightly done" .claude/logs/brain-nightly.log 2>/dev/null | tail -1)
lastrc=$(printf '%s' "$lastdone" | sed -n 's/.* rc=\([0-9]*\).*/\1/p')
if [ -z "$stamp" ]; then
  warn "last nightly" "none has succeeded yet" "bash .claude/scripts/brain-schedule.sh run nightly"
else
  age=$(days_since "$stamp")
  if [ -n "$age" ] && [ "$age" -gt 1 ] && [ "${n_on:-0}" -gt 0 ]; then
    warn "last nightly" "$stamp, $age days ago: runs were missed or failed" "bash .claude/scripts/brain-schedule.sh run nightly"
  else
    ok "last nightly" "$stamp"
  fi
fi
if [ -n "$lastrc" ] && [ "$lastrc" != 0 ] && [ "$lastrc" != 3 ]; then
  alert=$(grep "ALERT:" .claude/logs/brain-nightly.log 2>/dev/null | tail -1)
  case "$alert" in
    *"sign in"*) fix="run claude setup-token and put the token in ~/.claude/claude.env (chmod 600)" ;;
    *"git does not know who you are"*) fix="in the vault: git config user.name \"Your Name\" && git config user.email you@example.com" ;;
    *"integrity gate"*) fix="bash .claude/scripts/brain-verify.sh, then fix each FAIL" ;;
    *"was not found"*) fix="set CLAUDE_BIN in .claude/brain.conf to the output of: command -v claude" ;;
    *"rebase or merge is unfinished"*) fix="git rebase --abort (or finish the rebase), then run the nightly again" ;;
    *"conflicts with uncommitted edits"*) fix="open a Claude session in the vault and ask it to resolve the sync conflict" ;;
    *"held the lock"*) fix="bash .claude/scripts/brain-schedule.sh run nightly" ;;
    *) fix="read .claude/logs/brain-nightly.log" ;;
  esac
  fail "last nightly" "the most recent run failed ($(printf '%s' "$lastdone" | cut -c1-10))" "$fix"
fi

# --- pending captures -----------------------------------------------------------------
res=$(python3 - <<'PY' 2>/dev/null
import glob
n, oldest = 0, ""
for p in glob.glob("Daily/_capture/*.md"):
    try:
        lines = open(p, encoding="utf-8", errors="replace").read(4000).split("\n")
    except OSError:
        continue
    if not lines or lines[0] != "---":
        continue
    fm = {}
    for l in lines[1:]:
        if l == "---":
            break
        k, _, v = l.partition(":")
        fm[k.strip()] = v.strip()
    if fm.get("distilled") == "false":
        n += 1
        c = fm.get("created", "")
        if c and (not oldest or c < oldest):
            oldest = c
print(n, oldest or "-")
PY
)
pending=${res%% *}; oldest=${res#* }
case "$pending" in ''|*[!0-9]*) pending=0; oldest="-";; esac
if [ "$pending" -eq 0 ]; then
  ok "pending captures" "0: everything captured has been processed"
else
  age=$(days_since "$oldest")
  if [ -n "$age" ] && [ "$age" -gt 2 ]; then
    warn "pending captures" "$pending waiting, oldest from $oldest" "bash .claude/scripts/brain-schedule.sh run nightly"
  else
    ok "pending captures" "$pending waiting for the next nightly (oldest $oldest)"
  fi
fi

# --- git and sync -----------------------------------------------------------------------
if ! git rev-parse --git-dir >/dev/null 2>&1; then
  fail "git" "the vault is not a git repository: no history, no gate, no sync" "cd into the vault, then: git init -b main && git config core.hooksPath .githooks"
else
  g=$(git rev-parse --git-dir); before=$fails
  if [ -d "$g/rebase-merge" ] || [ -d "$g/rebase-apply" ] || [ -f "$g/MERGE_HEAD" ]; then
    fail "git" "a rebase or merge is unfinished, so nothing syncs and the jobs will not run" "finish it, or: git rebase --abort"
  fi
  [ "$(git config core.hooksPath)" = .githooks ] \
    || fail "git" "commits skip the integrity gate (core.hooksPath is not .githooks)" "git config core.hooksPath .githooks"
  GIT_TERMINAL_PROMPT=0 git var GIT_COMMITTER_IDENT >/dev/null 2>&1 \
    || fail "git" "git does not know who you are, so the jobs cannot commit" "git config user.name \"Your Name\" && git config user.email you@example.com"
  dirty=$(git status --porcelain 2>/dev/null | wc -l | tr -d ' ')
  [ "$fails" -eq "$before" ] && ok "git" "repository ok; $dirty uncommitted change(s)"

  if ! git remote get-url origin >/dev/null 2>&1; then
    ok "sync" "local only: no origin remote, history stays on this machine"
  else
    st=$(cat .claude/logs/brain-sync.status 2>/dev/null)
    when=$(printf '%s' "$st" | cut -d' ' -f1-2); state=$(printf '%s' "$st" | cut -d' ' -f3); mode=$(printf '%s' "$st" | cut -d' ' -f4)
    ahead=0
    if git rev-parse -q --verify "refs/remotes/origin/$BRAIN_GIT_BRANCH" >/dev/null 2>&1; then
      ahead=$(git rev-list --count "origin/$BRAIN_GIT_BRANCH..HEAD" 2>/dev/null || echo 0)
    else
      ahead=$(git rev-list --count HEAD 2>/dev/null || echo 0)
    fi
    if [ "$state" = failed ]; then
      fail "sync" "the last sync with origin failed ($mode, $when); $ahead commit(s) not on origin. Nothing is lost." \
        "bash .claude/scripts/brain-sync.sh both   (why it failed: tail ~/.claude/brain-sync.log)"
    elif [ -z "$state" ]; then
      warn "sync" "origin is set but this vault has not synced with it yet" "bash .claude/scripts/brain-sync.sh both"
    elif [ "$ahead" -gt 0 ]; then
      warn "sync" "$ahead commit(s) not on origin yet (last sync ok, $when)" "bash .claude/scripts/brain-sync.sh push"
    else
      ok "sync" "in step with origin (last sync $when)"
    fi
  fi
fi

# --- integrity gate -----------------------------------------------------------------------
if [ -f "$S/brain-verify.sh" ]; then
  gate_out=$(bash "$S/brain-verify.sh" 2>&1)
  if printf '%s\n' "$gate_out" | grep -q "RESULT: CLEAN"; then
    ok "integrity gate" "CLEAN"
  else
    n=$(printf '%s\n' "$gate_out" | grep -c '^[[:space:]]*FAIL' || true)
    fail "integrity gate" "$n problem(s); the next commit will be refused" "bash .claude/scripts/brain-verify.sh, then fix each FAIL"
  fi
fi

echo
if [ "$fails" -eq 0 ] && [ "$warns" -eq 0 ]; then echo "healthy"
elif [ "$fails" -eq 0 ]; then echo "working, $warns warning(s)"
else echo "$fails problem(s), $warns warning(s)"; fi
[ "$fails" -eq 0 ]
