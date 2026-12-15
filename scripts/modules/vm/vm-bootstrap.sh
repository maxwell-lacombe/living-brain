#!/bin/bash
# vm-bootstrap.sh: stand up an always-on box that runs the brain's jobs.
#
# Run ON THE SERVER (fresh Ubuntu or Debian), as a normal user with sudo:
#   bash vm-bootstrap.sh git@github.com:<you>/<your-vault>.git
#
# What it does: swap, packages, node, Claude Code, an SSH deploy key, a clone of
# your vault, Claude settings with session upload off, and the cron schedule.
#
# What it deliberately does NOT do:
#   - store any credential in the repo (they go to ~/.claude/*.env, mode 600)
#   - configure any MCP connector: the jobs need none, and a box with no
#     connectors has nothing extra to reach if it is ever compromised
#   - enable session upload or remote control
#   - stop jobs scheduled elsewhere. Run the jobs in ONE place, or the same
#     queue gets distilled twice: on your laptop run
#     `.claude/scripts/brain-schedule.sh uninstall` once this box is live.

set -euo pipefail

REPO="${1:-}"
[ -n "$REPO" ] || { echo "usage: bash vm-bootstrap.sh <git clone URL of your vault>" >&2; exit 2; }
NAME=$(basename "$REPO" .git)
VAULT="${BRAIN_VAULT:-$HOME/$NAME}"

echo "==> swap"
# Claude Code is a Node process; the model runs on Anthropic's servers, so the
# box only needs headroom for Node plus file I/O. On a 1 GB instance that is
# tight, and swap absorbs the spikes. A nightly nobody is waiting on can afford
# to swap; it cannot afford to be OOM-killed halfway through writing notes.
if ! swapon --show | grep -q .; then
  sudo fallocate -l 2G /swapfile
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile >/dev/null
  sudo swapon /swapfile
  echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
  sudo sysctl -q vm.swappiness=20
  echo 'vm.swappiness=20' | sudo tee /etc/sysctl.d/99-brain.conf >/dev/null
fi
free -h | awk '/Mem:|Swap:/{printf "   %-6s total %s  used %s\n", $1, $2, $3}'

echo "==> packages"
sudo apt-get update -qq
sudo apt-get install -y -qq git python3 jq curl ca-certificates cron >/dev/null

echo "==> node (Claude Code needs it)"
if ! command -v node >/dev/null; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash - >/dev/null
  sudo apt-get install -y -qq nodejs >/dev/null
fi
node --version

echo "==> claude code"
if ! command -v claude >/dev/null; then
  sudo npm install -g @anthropic-ai/claude-code >/dev/null 2>&1
fi
claude --version || true

echo "==> ssh key for the vault repo"
mkdir -p "$HOME/.ssh"
if [ ! -f "$HOME/.ssh/id_ed25519" ]; then
  ssh-keygen -t ed25519 -N "" -f "$HOME/.ssh/id_ed25519" -C "brain-server" >/dev/null
  echo
  echo "    Add this as a DEPLOY KEY on your vault repo"
  echo "    (Settings > Deploy keys > Add, and tick 'Allow write access'):"
  echo
  cat "$HOME/.ssh/id_ed25519.pub"
  echo
  read -rp "    Press enter once the key is added... " _
fi
ssh-keyscan -t ed25519 github.com >> "$HOME/.ssh/known_hosts" 2>/dev/null

echo "==> clone the vault"
[ -d "$VAULT/.git" ] || git clone "$REPO" "$VAULT"
git -C "$VAULT" config user.name "brain-server"
git -C "$VAULT" config user.email "brain-server@localhost"
git -C "$VAULT" config core.hooksPath .githooks

echo "==> claude settings: no session upload, no remote control"
mkdir -p "$HOME/.claude"
python3 - <<'PY'
import json, os
p = os.path.expanduser("~/.claude/settings.json")
try:
    s = json.load(open(p))
except Exception:
    s = {}
# Nothing about this machine should mirror back to the Claude account.
s["autoUploadSessions"] = False
s["remoteControlAtStartup"] = False
json.dump(s, open(p, "w"), indent=2)
print("   autoUploadSessions=false, remoteControlAtStartup=false")
PY

echo "==> credentials"
for mod in gmail telegram; do
  ex="$VAULT/.claude/scripts/$mod.env.example"
  if [ -f "$ex" ] && [ ! -f "$HOME/.claude/$mod.env" ]; then
    cp "$ex" "$HOME/.claude/$mod.env"; chmod 600 "$HOME/.claude/$mod.env"
    echo "   created ~/.claude/$mod.env, fill it in"
  fi
done

echo "==> schedule"
bash "$VAULT/.claude/scripts/brain-schedule.sh" install --backend cron
# Follow your timezone after each nightly (see vm-tz.sh).
( crontab -l 2>/dev/null | grep -vF "vm-tz.sh" || true
  echo "30 4 * * * /bin/bash \"$VAULT/.claude/scripts/vm-tz.sh\" # living-brain $VAULT" ) | crontab -
crontab -l | grep -F "living-brain" || echo "   CRON FAILED TO INSTALL"

cat <<'DONE'

==> Remaining, all on you:

  1. claude setup-token, then put the token in ~/.claude/claude.env as
       CLAUDE_CODE_OAUTH_TOKEN=...
     (chmod 600). The jobs source it; it never goes in the repo.
  2. Fill in any ~/.claude/*.env the modules you enabled need.
  3. On your laptop, stop its schedule so the jobs run in one place:
       .claude/scripts/brain-schedule.sh uninstall
  4. Test one pass now:
       bash <vault>/.claude/scripts/brain-schedule.sh run nightly

DONE
