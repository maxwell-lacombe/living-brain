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
# An upgrade replaces files under .claude/scripts and .claude/hooks and nothing
# else: notes, ledgers, prompts, brain.conf and settings.json are yours.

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
vault="$(mkdir -p "$vault" && cd "$vault" && pwd)"

# --- dependencies -------------------------------------------------------------
for c in git python3 jq bash; do
  command -v "$c" >/dev/null 2>&1 || die "$c is required (jq powers the capture hook)"
done
python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' \
  || die "python 3.9 or newer is required"
command -v claude >/dev/null 2>&1 || say "note: the claude CLI is not on PATH. Interactive use needs Claude Code; scheduled jobs need CLAUDE_BIN in .claude/brain.conf."

# --- machinery: what both a new install and an upgrade copy --------------------
install_machinery() {
  local v="$1" conf="$1/.claude/brain.conf"
  mkdir -p "$v/.claude/scripts/jobs" "$v/.claude/hooks"
  cp "$KIT"/scripts/*.py "$KIT"/scripts/*.sh "$KIT"/scripts/model-routes "$v/.claude/scripts/"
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
  report_prompt_drift "$vault"
  say ""
  bash "$vault/.claude/scripts/brain-verify.sh" | tail -1
  exit 0
fi

# --- new vault ------------------------------------------------------------------
[ -z "$(ls -A "$vault" 2>/dev/null)" ] || die "$vault is not empty. Pick a new folder, or use --upgrade on an existing vault."

if [ -z "$owner" ]; then
  if [ -t 0 ]; then read -rp "Your first name (heads your turns in captures): " owner; fi
  [ -n "$owner" ] || die "--owner is required"
fi
case "$owner" in *[/\\\"\`\$]*|"") die "--owner must be a plain name";; esac
if [ -z "$tz" ]; then
  tz=$(readlink /etc/localtime 2>/dev/null | sed -E 's#.*/zoneinfo/##' || true)
  [ -n "$tz" ] || tz=$(cat /etc/timezone 2>/dev/null || echo UTC)
fi
OWNER_NAME="$owner"; TZ_NAME="$tz"

say "Creating vault at $vault for $owner ($tz)"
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
# The project's own capture entries would now capture vault sessions twice.
proj = os.path.join(vault, ".claude", "settings.json")
p = json.load(open(proj))
for event in ("SessionEnd", "PreCompact"):
    p["hooks"][event] = [e for e in p["hooks"].get(event, [])
                         if not any("brain-capture.sh" in h.get("command", "") for h in e.get("hooks", []))]
    if not p["hooks"][event]:
        del p["hooks"][event]
json.dump(p, open(proj, "w"), indent=2)
print(f"  every Claude Code session on this machine is now captured into {vault}")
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
NEXT
[ "$gmail" -eq 1 ] && say "  Gmail: cp .claude/scripts/gmail.env.example ~/.claude/gmail.env, fill it in, chmod 600."
[ "$telegram" -eq 1 ] && say "  Telegram: cp .claude/scripts/telegram.env.example ~/.claude/telegram.env, fill it in, chmod 600."
exit 0
