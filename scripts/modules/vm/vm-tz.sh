#!/bin/bash
# vm-tz.sh: keep a server's clock on your clock.
#
# Cron fires in the system timezone. When you travel, a brief scheduled for
# 07:00 at home arrives at 01:00 somewhere else unless the box follows you.
# Setting the SYSTEM timezone rather than rewriting each cron line is the whole
# trick: cron, date, and every log timestamp follow it at once.
#
# The judgment half lives with the nightly, which knows where you are and may
# write an IANA zone name to Agent/.timezone. This script is only the mechanical
# half: compare, validate, apply, say so. vm-bootstrap.sh schedules it after the
# nightly. Linux with systemd only; elsewhere it exits quietly.
set -uo pipefail
VAULT="${BRAIN_VAULT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
LOG="$VAULT/.claude/logs/brain-tz.log"
WANT_FILE="$VAULT/Agent/.timezone"
mkdir -p "$(dirname "$LOG")"

command -v timedatectl >/dev/null 2>&1 || exit 0
[ -r "$WANT_FILE" ] || exit 0
WANT=$(tr -d '[:space:]' < "$WANT_FILE")
[ -n "$WANT" ] || exit 0

# Validate against the system's own list: a made-up zone would otherwise leave
# the box on whatever it had, silently.
#
# Read the whole list BEFORE searching it. `timedatectl list-timezones | grep -q`
# under pipefail fails whenever grep finds the zone and exits while timedatectl
# is still writing: the writer dies of SIGPIPE (141) and a real match reads as
# a refusal.
if ! ZONES=$(timedatectl list-timezones 2>&1) || [ -z "$ZONES" ]; then
  echo "$(date '+%F %T') could not read the zone list, clock unchanged" >> "$LOG"
  exit 1
fi
if ! grep -qxF "$WANT" <<<"$ZONES"; then
  echo "$(date '+%F %T') REFUSED '$WANT', not a real timezone. Clock unchanged." >> "$LOG"
  exit 1
fi

NOW=$(timedatectl show -p Timezone --value 2>/dev/null)
[ "$NOW" = "$WANT" ] && exit 0

sudo -n timedatectl set-timezone "$WANT" || {
  echo "$(date '+%F %T') FAILED to set $WANT (needs passwordless sudo for timedatectl)" >> "$LOG"; exit 1; }
sudo -n systemctl restart cron 2>/dev/null || true
echo "$(date '+%F %T') timezone $NOW -> $WANT (now $(date '+%H:%M %Z'))" >> "$LOG"
echo "timezone changed: $NOW -> $WANT"
