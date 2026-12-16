#!/bin/bash
# brain-schedule.sh: put the brain's jobs on a clock.
#
#   brain-schedule.sh install [--backend launchd|cron] [--nightly HH:MM]
#                             [--brief HH:MM|off] [--weekly DAY@HH:MM|off]
#   brain-schedule.sh uninstall
#   brain-schedule.sh status
#   brain-schedule.sh run <nightly|brief|weekly>     run one job now, in the foreground
#
# Defaults: nightly 02:00, brief 07:00, weekly Sun@18:00. Times are in this
# machine's clock. Backend: launchd on macOS, cron everywhere else.
#
# Run the jobs in ONE place. Two machines both scheduling the nightly will
# distill the same queue twice and fight over the push.
#
# launchd on a laptop: a calendar job missed while the machine slept runs when
# it wakes, so a closed lid delays the nightly rather than skipping it. A
# machine that is off all night still misses it; that is what the VM module is for.

set -uo pipefail
VAULT="${BRAIN_VAULT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
JOBS_DIR="$VAULT/.claude/scripts/jobs"
LOGS="$VAULT/.claude/logs"
[ -d "$JOBS_DIR" ] || { echo "no jobs at $JOBS_DIR; is this a living-brain vault?" >&2; exit 1; }

# One label per vault, so two vaults on one machine never collide.
slug=$(basename "$VAULT" | tr -c 'A-Za-z0-9' '-' | sed 's/-*$//' | tr '[:upper:]' '[:lower:]')
hash=$(printf '%s' "$VAULT" | cksum | awk '{print $1}')
PREFIX="com.living-brain.${slug}-${hash}"
MARK="# living-brain $VAULT"

backend=""; nightly="02:00"; brief="07:00"; weekly="Sun@18:00"
cmd="${1:-status}"; shift || true
while [ $# -gt 0 ]; do
  case "$1" in
    --backend) backend="$2"; shift 2;;
    --nightly) nightly="$2"; shift 2;;
    --brief) brief="$2"; shift 2;;
    --weekly) weekly="$2"; shift 2;;
    nightly|brief|weekly) job_arg="$1"; shift;;
    *) echo "unknown argument: $1" >&2; exit 2;;
  esac
done
if [ -z "$backend" ]; then
  [ "$(uname -s)" = "Darwin" ] && backend=launchd || backend=cron
fi

hh() { printf '%d' "$((10#${1%%:*}))"; }
mm() { printf '%d' "$((10#${1##*:}))"; }
valid_time() { [[ "$1" =~ ^([01]?[0-9]|2[0-3]):[0-5][0-9]$ ]]; }
day_num() {
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
    sun*) echo 0;; mon*) echo 1;; tue*) echo 2;; wed*) echo 3;;
    thu*) echo 4;; fri*) echo 5;; sat*) echo 6;; *) echo "";;
  esac
}

# job -> "minute hour weekday" (weekday "*" for daily), or empty when off.
spec() {
  local job="$1" v d t
  case "$job" in
    nightly) v="$nightly";; brief) v="$brief";; weekly) v="$weekly";;
  esac
  [ "$v" = "off" ] && return 0
  if [ "$job" = weekly ]; then
    d=$(day_num "${v%@*}"); t="${v#*@}"
    [ -n "$d" ] && valid_time "$t" || { echo "bad --weekly '$v' (want Sun@18:00)" >&2; exit 2; }
    echo "$(mm "$t") $(hh "$t") $d"
  else
    valid_time "$v" || { echo "bad --$job '$v' (want HH:MM)" >&2; exit 2; }
    echo "$(mm "$v") $(hh "$v") *"
  fi
}

plist_path() { echo "$HOME/Library/LaunchAgents/$PREFIX.$1.plist"; }
# A path goes into the plist as XML text: an & or < in a folder name would
# otherwise make launchd reject the file.
xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

install_launchd() {
  mkdir -p "$HOME/Library/LaunchAgents" "$LOGS"
  local job s m h d p cal
  for job in nightly brief weekly; do
    p=$(plist_path "$job")
    launchctl bootout "gui/$(id -u)/$PREFIX.$job" >/dev/null 2>&1 || true
    rm -f "$p"
    s=$(spec "$job"); [ -z "$s" ] && { echo "  $job: off"; continue; }
    read -r m h d <<< "$s"
    cal="<key>Hour</key><integer>$h</integer><key>Minute</key><integer>$m</integer>"
    [ "$d" != "*" ] && cal="$cal<key>Weekday</key><integer>$d</integer>"
    cat > "$p" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$PREFIX.$job</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$(xml "$JOBS_DIR/$job.sh")</string></array>
  <key>StartCalendarInterval</key>
  <dict>$cal</dict>
  <key>StandardOutPath</key><string>$(xml "$LOGS/launchd-$job.log")</string>
  <key>StandardErrorPath</key><string>$(xml "$LOGS/launchd-$job.log")</string>
  <key>ProcessType</key><string>Background</string>
</dict>
</plist>
PLIST
    if launchctl bootstrap "gui/$(id -u)" "$p" 2>/dev/null; then
      printf '  %s: %02d:%02d%s (launchd %s)\n' "$job" "$h" "$m" "$([ "$d" != "*" ] && echo " weekday $d")" "$PREFIX.$job"
    else
      echo "  $job: FAILED to load $p" >&2
    fi
  done
}

uninstall_launchd() {
  local job
  for job in nightly brief weekly; do
    launchctl bootout "gui/$(id -u)/$PREFIX.$job" >/dev/null 2>&1 || true
    rm -f "$(plist_path "$job")"
  done
  echo "  launchd jobs removed"
}

install_cron() {
  local job s m h d lines=""
  for job in nightly brief weekly; do
    s=$(spec "$job"); [ -z "$s" ] && { echo "  $job: off"; continue; }
    read -r m h d <<< "$s"
    lines="$lines$m $h * * $d /bin/bash \"$JOBS_DIR/$job.sh\" $MARK"$'\n'
    printf '  %s: %02d:%02d%s (cron)\n' "$job" "$h" "$m" "$([ "$d" != "*" ] && echo " weekday $d")"
  done
  # `|| true` is load-bearing: on a box with no crontab yet, grep matches
  # nothing and exits 1, which would abort the pipeline before the install.
  { crontab -l 2>/dev/null | grep -vF "$MARK" || true; printf '%s' "$lines"; } | crontab -
}

uninstall_cron() {
  { crontab -l 2>/dev/null | grep -vF "$MARK" || true; } | crontab -
  echo "  cron lines removed"
}

status() {
  echo "vault: $VAULT"
  echo "backend: $backend"
  local job
  for job in nightly brief weekly; do
    if [ "$backend" = launchd ]; then
      if launchctl print "gui/$(id -u)/$PREFIX.$job" >/dev/null 2>&1; then st="scheduled"; else st="not scheduled"; fi
    else
      if crontab -l 2>/dev/null | grep -F "$MARK" | grep -qF "/$job.sh"; then st="scheduled"; else st="not scheduled"; fi
    fi
    last=$(grep -E "=== $job done" "$LOGS/brain-$job.log" 2>/dev/null | tail -1)
    printf '  %-8s %-14s last: %s\n' "$job" "$st" "${last:-never}"
  done
  echo "  stamps: nightly $(cat "$VAULT/Agent/.last-distill" 2>/dev/null || echo never), brief $(cat "$VAULT/Agent/.last-brief" 2>/dev/null || echo never)"
}

case "$cmd" in
  install)
    echo "installing ($backend):"
    if [ "$backend" = launchd ]; then install_launchd; else install_cron; fi ;;
  uninstall)
    if [ "$backend" = launchd ]; then uninstall_launchd; else uninstall_cron; fi ;;
  status) status ;;
  run)
    [ -n "${job_arg:-}" ] || { echo "run which job? nightly, brief or weekly" >&2; exit 2; }
    # The job writes only to its log, so this says how it went: a run by hand
    # is how a new user finds out whether the setup works, and "done" printed
    # over a failed pass told them it did.
    log="$LOGS/brain-$job_arg.log"
    seen=0; [ -f "$log" ] && seen=$(wc -l < "$log" | tr -d ' ')
    echo "running the $job_arg pass; this can take several minutes (log: $log)"
    bash "$JOBS_DIR/$job_arg.sh"; rc=$?
    alerts=$(tail -n +"$((seen + 1))" "$log" 2>/dev/null | grep "ALERT:" | sed -E 's/^.*ALERT: /  /')
    case "$rc" in
      0) echo "$job_arg: OK" ;;
      3) echo "$job_arg: OK on this machine, but NOT synced with origin"; [ -n "$alerts" ] && echo "$alerts" ;;
      *) echo "$job_arg: FAILED (exit $rc)"
         if [ -n "$alerts" ]; then echo "$alerts"; else echo "  see $log"; fi ;;
    esac
    exit "$rc" ;;
  *) sed -n '2,12p' "$0"; exit 2 ;;
esac
