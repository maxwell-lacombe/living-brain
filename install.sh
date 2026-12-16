#!/bin/bash
# install.sh: create a living-brain vault, or upgrade the machinery in one.
#
#   ./install.sh <vault-path> [options]       create a new vault
#   ./install.sh --upgrade <vault-path>       refresh scripts and hooks only
#
# Options for a new vault:
#   --owner NAME          your first name (asked if omitted)
#   --tz ZONE             IANA timezone, e.g. America/New_York (default: this machine's)
#   --gmail               enable the read-only Gmail module
#   --telegram            enable the Telegram send-to-self module
#   --remote-owner GH     GitHub owner the vault's remote must live under (gate check 14)
#   --global-capture      capture EVERY Claude Code session on this machine, not
#                         only sessions opened in the vault (edits ~/.claude/settings.json,
#                         after a timestamped backup)
#   --schedule            put the nightly, brief and weekly on this machine's clock
#   --no-commit           skip the initial commit
#
# An upgrade replaces the kit's code under .claude/scripts and .claude/hooks and
# nothing else: notes, ledgers, prompts, brain.conf, settings.json and
# .claude/scripts/model-routes are yours. The kit's current model-routes is kept
# at .claude/kit-defaults/model-routes so you can diff what changed upstream.

set -euo pipefail
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() { echo "install: $*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

upgrade=0; vault=""; owner=""; tz=""; gmail=0; telegram=0; remote_owner=""
global_capture=0; schedule=0; commit=1
while [ $# -gt 0 ]; do
  case "$1" in
    --upgrade) upgrade=1; shift;;
    --owner) owner="$2"; shift 2;;
    --tz) tz="$2"; shift 2;;
    --gmail) gmail=1; shift;;
    --telegram) telegram=1; shift;;
    --remote-owner) remote_owner="$2"; shift 2;;
    --global-capture) global_capture=1; shift;;
    --schedule) schedule=1; shift;;
    --no-commit) commit=0; shift;;
    -h|--help) sed -n '2,22p' "$0"; exit 0;;
    -*) die "unknown option $1";;
    *) [ -z "$vault" ] && vault="$1" || die "one vault path only"; shift;;
  esac
done
[ -n "$vault" ] || { sed -n '2,22p' "$0"; exit 2; }

# --- dependencies -------------------------------------------------------------
# Checked before anything is written, and every missing one is named at once
# with the command that installs it, so a first install is one round trip.
install_hint() {
  if [ "$(uname -s)" = Darwin ]; then
    case "$1" in git) echo "xcode-select --install   (or: brew install git)";; *) echo "brew install $1";; esac
  else
    echo "sudo apt-get install -y $1   (Fedora: sudo dnf install -y $1)"
  fi
}
missing=""
for c in git python3 jq; do
  command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
done
if [ -n "$missing" ]; then
  echo "install: missing:$missing" >&2
  for c in $missing; do
    case "$c" in
      jq) why="the capture hook reads session transcripts with it";;
      git) why="the vault is a git repository, and every commit runs the integrity gate";;
      python3) why="the gate, topic packs and scheduler scripts are Python";;
    esac
    printf '  %-8s %s\n           install: %s\n' "$c" "$why" "$(install_hint "$c")" >&2
  done
  exit 1
fi
python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' \
  || die "python 3.9 or newer is required (found $(python3 --version 2>&1)). Install: $(install_hint python3)"
command -v claude >/dev/null 2>&1 || say "note: the claude CLI is not on PATH. Interactive use needs Claude Code (https://claude.com/claude-code); scheduled jobs need CLAUDE_BIN in .claude/brain.conf."

# The absolute path, without creating anything yet. "." and "~/x" both work.
vault="$(python3 -c 'import os, sys; print(os.path.abspath(os.path.expanduser(sys.argv[1])))' "$vault")"

# --- machinery: what both a new install and an upgrade copy --------------------
install_machinery() {
  local v="$1" conf="$1/.claude/brain.conf"
  mkdir -p "$v/.claude/scripts/jobs" "$v/.claude/hooks"
  cp "$KIT"/scripts/*.py "$KIT"/scripts/*.sh "$v/.claude/scripts/"
  install_routes "$v"
  cp "$KIT"/scripts/hooks/*.sh "$v/.claude/hooks/"
  cp "$KIT"/scripts/jobs/*.sh "$v/.claude/scripts/jobs/"
  cp "$KIT"/scripts/modules/scheduler/*.sh "$KIT"/scripts/modules/vm/*.sh "$v/.claude/scripts/"
  # Modules follow brain.conf, so an upgrade keeps exactly what was enabled.
  if grep -qE '^BRAIN_MODULE_GMAIL="?1' "$conf" 2>/dev/null; then
    cp "$KIT"/scripts/modules/gmail/brain-mail.py "$KIT"/scripts/modules/gmail/gmail.env.example "$v/.claude/scripts/"
  fi
  if grep -qE '^BRAIN_MODULE_TELEGRAM="?1' "$conf" 2>/dev/null; then
    cp "$KIT"/scripts/modules/telegram/brain-telegram-send.py "$KIT"/scripts/modules/telegram/telegram.env.example "$v/.claude/scripts/"
  fi
  chmod +x "$v"/.claude/scripts/*.sh "$v"/.claude/scripts/*.py "$v"/.claude/scripts/jobs/*.sh "$v"/.claude/hooks/*.sh
  rm -rf "$v/.claude/scripts/__pycache__"
}

# model-routes is configuration, not machinery: which model each job runs on is
# yours to tune, and an upgrade must not undo that. The kit's own copy is kept
# at .claude/kit-defaults/model-routes (tracked, outside .claude/scripts so the
# gate's model-name check never reads it). Comparing against that record is
# what separates a file you edited from one that is merely an older default:
#   missing                      -> the kit's copy
#   equal to the recorded default -> you never touched it: take the new default
#   anything else                 -> yours: kept, and you are told how to diff
#                                    the new default when it changed
ROUTES_NOTE=""
install_routes() {
  local v="$1" live="$1/.claude/scripts/model-routes" base="$1/.claude/kit-defaults/model-routes" new="$KIT/scripts/model-routes"
  mkdir -p "$v/.claude/kit-defaults"
  # A vault made by 0.1 recorded no default. Its first commit of the file is
  # the default it was installed with, which is as good a record.
  if [ ! -f "$base" ] && [ -f "$live" ]; then
    local first
    first=$(git -C "$v" rev-list --reverse HEAD -- .claude/scripts/model-routes 2>/dev/null | head -1 || true)
    if [ -n "$first" ]; then
      git -C "$v" show "$first:.claude/scripts/model-routes" > "$base" 2>/dev/null || rm -f "$base"
    fi
  fi
  if [ ! -f "$live" ]; then
    cp "$new" "$live"
  elif cmp -s "$live" "$new"; then
    :
  elif [ -f "$base" ] && cmp -s "$live" "$base"; then
    cp "$new" "$live"
    ROUTES_NOTE="model-routes: updated to this kit's defaults (you had not edited it)."
  elif [ -f "$base" ] && cmp -s "$base" "$new"; then
    ROUTES_NOTE="model-routes: your edited copy is kept; the kit's defaults have not changed."
  else
    ROUTES_NOTE="model-routes: your edited copy is kept. The kit's defaults differ from it; to review them:
  diff \"$live\" \"$base\""
  fi
  cp "$new" "$base"
}

# Prompts are yours after install, so an upgrade only reports which ones differ
# from the kit's current versions; merge by hand what you want.
report_prompt_drift() {
  local v="$1" f n=0
  for f in "$KIT"/template/Agent/*.md "$KIT"/template/CLAUDE.md; do
    rel="${f#"$KIT"/template/}"
    [ -f "$v/$rel" ] || continue
    if ! cmp -s <(sed "s/{{OWNER}}/$OWNER_NAME/g; s#{{TZ}}#$TZ_NAME#g" "$f") "$v/$rel"; then
      [ $n -eq 0 ] && say "Prompts and ledgers that differ from this kit version (yours are kept):"
      say "  $rel   (compare: diff \"$f\" \"$v/$rel\")"; n=$((n+1))
    fi
  done
  [ $n -eq 0 ] && say "Prompts match this kit version."
  return 0
}

if [ "$upgrade" -eq 1 ]; then
  [ -f "$vault/.claude/brain.conf" ] || die "$vault is not a living-brain vault (no .claude/brain.conf)"
  install_machinery "$vault"
  OWNER_NAME=$(python3 "$vault/.claude/scripts/brain_config.py" get BRAIN_OWNER)
  TZ_NAME=$(python3 "$vault/.claude/scripts/brain_config.py" get BRAIN_TZ)
  say "Upgraded scripts and hooks in $vault"
  [ -n "$ROUTES_NOTE" ] && say "$ROUTES_NOTE"
  report_prompt_drift "$vault"
  say ""
  bash "$vault/.claude/scripts/brain-verify.sh" | tail -1
  exit 0
fi

# --- new vault ------------------------------------------------------------------
MARK=".claude/tmp/install-incomplete"
if [ -e "$vault" ] && [ -n "$(ls -A "$vault" 2>/dev/null)" ]; then
  if [ -f "$vault/$MARK" ]; then
    die "$vault holds an install that was interrupted before it finished, so it is incomplete. Nothing was removed. If nothing of yours is in it, clear it and run this again:
  rm -rf \"$vault\""
  fi
  die "$vault is not empty. Pick a new folder, or use --upgrade on an existing vault."
fi
[ ! -e "$vault" ] || [ -d "$vault" ] || die "$vault exists and is not a folder."

if [ -z "$owner" ]; then
  if [ -t 0 ]; then read -rp "Your first name (heads your turns in captures): " owner; fi
  [ -n "$owner" ] || die "--owner is required"
fi
case "$owner" in *[/\\\"\`\$]*|"") die "--owner must be a plain name";; esac
# A mistyped zone is not an error to date(1): it silently becomes UTC, and
# every date in the brain is then off by hours. Checked against the zone
# database, the same one the jobs use.
tz_ok() { python3 -c 'import sys
from zoneinfo import ZoneInfo
ZoneInfo(sys.argv[1])' "$1" 2>/dev/null; }
if [ -n "$tz" ]; then
  tz_ok "$tz" || die "unknown timezone '$tz'. Use an IANA name such as America/New_York or Europe/London."
else
  tz=$(readlink /etc/localtime 2>/dev/null | sed -E 's#.*/zoneinfo/##' || true)
  [ -n "$tz" ] || tz=$(cat /etc/timezone 2>/dev/null || echo UTC)
  tz_ok "$tz" || { say "note: could not read this machine's timezone ('$tz'); using UTC. Pass --tz to set it."; tz=UTC; }
fi
OWNER_NAME="$owner"; TZ_NAME="$tz"

# --global-capture edits ~/.claude/settings.json at the end. Read it now: a file
# that is not valid JSON must stop the install before anything is built, not
# after the vault's own capture hooks were already removed.
if [ "$global_capture" -eq 1 ] && [ -f "$HOME/.claude/settings.json" ]; then
  err=$(python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$HOME/.claude/settings.json" 2>&1 | tail -1) \
    || die "--global-capture needs to edit ~/.claude/settings.json, which is not valid JSON ($err). Fix it, then run this again. Nothing was changed."
fi

say "Creating vault at $vault for $owner ($tz)"
# The target was empty or absent a moment ago, so everything in it from here on
# is this install's. If the install stops (an error, Ctrl-C, a failed gate),
# it is all removed and a plain retry works, instead of leaving a half-made
# vault that --upgrade would accept with no git repository and no gate. A
# marker in .claude/tmp (git-ignored) names the case the trap cannot cover, a
# machine that died mid-install, so a retry can say so instead of "not empty".
created=0
[ -d "$vault" ] || { mkdir -p "$vault"; created=1; }
cleanup_install() {
  find "$vault" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null
  [ "$created" -eq 1 ] && rmdir "$vault" 2>/dev/null
  return 0
}
trap cleanup_install EXIT
trap 'exit 130' INT TERM HUP
mkdir -p "$vault/.claude/tmp" && : > "$vault/$MARK"
cp -R "$KIT/template/." "$vault/"
mv "$vault/MOCs/{{OWNER}}.md" "$vault/MOCs/$owner.md"

# Placeholders, in Python so a name with spaces or accents survives intact.
python3 - "$vault" "$owner" "$tz" "$gmail" "$telegram" "$remote_owner" <<'PY'
import os, sys
vault, owner, tz, gmail, telegram, remote = sys.argv[1:7]
for root, dirs, files in os.walk(vault):
    dirs[:] = [d for d in dirs if d != ".git"]
    for f in files:
        if not (f.endswith(".md") or f == "brain.conf"):
            continue
        p = os.path.join(root, f)
        s = open(p, encoding="utf-8").read()
        t = s.replace("{{OWNER}}", owner).replace("{{TZ}}", tz)
        if t != s:
            open(p, "w", encoding="utf-8").write(t)
conf = os.path.join(vault, ".claude", "brain.conf")
s = open(conf, encoding="utf-8").read()
s = s.replace("BRAIN_MODULE_GMAIL=0", f"BRAIN_MODULE_GMAIL={gmail}")
s = s.replace("BRAIN_MODULE_TELEGRAM=0", f"BRAIN_MODULE_TELEGRAM={telegram}")
s = s.replace('BRAIN_REMOTE_OWNER=""', f'BRAIN_REMOTE_OWNER="{remote}"')
open(conf, "w", encoding="utf-8").write(s)
PY

install_machinery "$vault"

# With global capture, the user-level hook captures vault sessions too, so the
# project's own capture entries would capture them twice. Removed here, in the
# new vault, so the change is part of the first commit.
if [ "$global_capture" -eq 1 ]; then
  python3 - "$vault" <<'PY'
import json, os, sys
vault = sys.argv[1]
# The project's own capture entries would now capture vault sessions twice.
proj = os.path.join(vault, ".claude", "settings.json")
p = json.load(open(proj))
for event in ("SessionEnd", "PreCompact"):
    p["hooks"][event] = [e for e in p["hooks"].get(event, [])
                         if not any("brain-capture.sh" in h.get("command", "") for h in e.get("hooks", []))]
    if not p["hooks"][event]:
        del p["hooks"][event]
json.dump(p, open(proj, "w"), indent=2)
PY
fi

# --- git --------------------------------------------------------------------------
git -C "$vault" init -q -b main
git -C "$vault" config core.hooksPath .githooks
say ""
say "Integrity gate on the fresh vault:"
if bash "$vault/.claude/scripts/brain-verify.sh" > "$vault/.claude/tmp-gate.txt" 2>&1; then
  say "  CLEAN"
else
  cat "$vault/.claude/tmp-gate.txt"
  rm -f "$vault/.claude/tmp-gate.txt"
  die "the gate failed on a fresh vault. That is a kit bug: please report it."
fi
rm -f "$vault/.claude/tmp-gate.txt"

if [ "$commit" -eq 1 ]; then
  if git -C "$vault" add -A && git -C "$vault" commit -q -m "living-brain: new vault" 2>/dev/null; then
    say "  first commit made"
  else
    say "  no commit made (set git user.name and user.email, then commit)"
  fi
fi

# Complete.
rm -f "$vault/$MARK"
trap - EXIT INT TERM HUP

# --- capture scope --------------------------------------------------------------
if [ "$global_capture" -eq 1 ]; then
  python3 - "$vault" <<'PY'
import json, os, shutil, sys, time
vault = sys.argv[1]
hook = os.path.join(vault, ".claude", "hooks", "brain-capture.sh")
user = os.path.expanduser("~/.claude/settings.json")
os.makedirs(os.path.dirname(user), exist_ok=True)
if os.path.exists(user):
    backup = f"{user}.bak-{time.strftime('%Y%m%d-%H%M%S')}"
    shutil.copy(user, backup)
    print(f"  backed up {user} to {backup}")
    s = json.load(open(user))
else:
    s = {}
cmd = f'bash "{hook}"'
entry = {"hooks": [{"type": "command", "command": cmd, "timeout": 20,
                    "statusMessage": "Capturing session to the brain", "async": True}]}
hooks = s.setdefault("hooks", {})
for event in ("SessionEnd", "PreCompact"):
    lst = hooks.setdefault(event, [])
    if not any(h.get("command") == cmd for e in lst for h in e.get("hooks", [])):
        lst.append(entry)
json.dump(s, open(user, "w"), indent=2)
print(f"  every Claude Code session on this machine is now captured into {vault}")
PY
fi

if [ "$schedule" -eq 1 ]; then
  say ""
  bash "$vault/.claude/scripts/brain-schedule.sh" install
fi

cat <<NEXT

Done. Next:
  1. Open the vault in Claude Code:   cd "$vault" && claude
     Every session you run there is captured when it ends.
  2. Fill in Agent/user.md and MOCs/$owner.md, so the brain knows who it works for.
  3. Give scheduled jobs a login that lasts: run  claude setup-token  and put the
     token in ~/.claude/claude.env as CLAUDE_CODE_OAUTH_TOKEN=... (chmod 600).
  4. Run the nightly once by hand:    bash .claude/scripts/brain-schedule.sh run nightly
  5. Put it on a clock if you have not: bash .claude/scripts/brain-schedule.sh install
  6. Push it to a PRIVATE repo you own. It will hold your life.
  Any time something looks wrong:      bash .claude/scripts/brain-doctor.sh
NEXT
[ "$gmail" -eq 1 ] && say "  Gmail: cp .claude/scripts/gmail.env.example ~/.claude/gmail.env, fill it in, chmod 600."
[ "$telegram" -eq 1 ] && say "  Telegram: cp .claude/scripts/telegram.env.example ~/.claude/telegram.env, fill it in, chmod 600."
exit 0
