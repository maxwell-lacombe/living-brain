#!/bin/bash
# brain-archive-captures.sh
#
# Moves old, already-distilled captures out of the vault into the archive, so
# Daily/_capture/ stays small without any capture ever being destroyed.
#
# Cleaning up capture files is wanted, but deleting them is the one thing that
# cannot happen: the capture is the audit trail that proves a distilled note
# wrong. Reading the original has caught a decision recorded backwards, and
# scanning the folder has surfaced a leaked credential.
#
# So this moves rather than deletes, and only ever touches captures that are:
#   - distilled: true      (never a queued one; the nightly still needs it)
#   - older than RETAIN_DAYS
#
# Destination is <vault>/../<vaultname>-capture-archive (override with the
# BRAIN_CAPTURE_ARCHIVE env var), outside the vault, so the files leave
# Obsidian's search and graph while staying one directory away on the same disk.
# Pair it with an Obsidian exclusion for the folder, which is what actually
# removes the day-to-day clutter.
#
#   bash brain-archive-captures.sh            # archive using the default window
#   bash brain-archive-captures.sh 30         # custom window in days
#   DRY_RUN=1 bash brain-archive-captures.sh  # show what would move, touch nothing

set -uo pipefail
V="${BRAIN_VAULT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
C="$V/Daily/_capture"
ARCHIVE="${BRAIN_CAPTURE_ARCHIVE:-$(dirname "$V")/$(basename "$V")-capture-archive}"
RETAIN_DAYS="${1:-90}"
DRY_RUN="${DRY_RUN:-0}"

[ -d "$C" ] || { echo "no capture dir at $C"; exit 0; }

cutoff=$(python3 -c "
import datetime, sys
print((datetime.date.today() - datetime.timedelta(days=int(sys.argv[1]))).isoformat())
" "$RETAIN_DAYS" 2>/dev/null) || exit 0

moved=0; skipped_queued=0
[ "$DRY_RUN" = "1" ] || mkdir -p "$ARCHIVE" 2>/dev/null || exit 0

for f in "$C"/*.md; do
  [ -e "$f" ] || continue
  # Date comes from the filename, which every writer sets as YYYY-MM-DD--...
  # Filesystem mtime lies here: pruning and the distilled flag both rewrite the
  # file long after the thought was captured.
  base=${f##*/}
  day=${base:0:10}
  case "$day" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) continue;; esac
  [[ "$day" < "$cutoff" ]] || continue

  # Never move something still queued, however old it looks.
  state=$(awk '/^---$/{n++; next} n==1 && /^distilled:/{print $2; exit}' "$f")
  if [ "$state" != "true" ]; then skipped_queued=$((skipped_queued+1)); continue; fi

  if [ "$DRY_RUN" = "1" ]; then
    echo "  would archive: $base"
  else
    mv "$f" "$ARCHIVE/$base" 2>/dev/null || continue
  fi
  moved=$((moved+1))
done

if [ "$DRY_RUN" = "1" ]; then
  echo "dry run: $moved capture(s) older than $RETAIN_DAYS days would move to $ARCHIVE"
else
  echo "archived: $moved capture(s) older than $RETAIN_DAYS days -> $ARCHIVE"
fi
[ "$skipped_queued" -gt 0 ] && echo "  kept $skipped_queued old but still-undistilled capture(s) in place"
exit 0
