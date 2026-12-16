#!/bin/bash
# brain-capture.sh
#
# Fires on SessionEnd (and PreCompact) for Claude Code sessions. Extracts the
# human signal from the session transcript and writes it into the brain as a raw
# capture, flagged for that night's distillation.
#
# This script does NO interpretation. It is the encoding step: fast,
# deterministic, free, and hard to get wrong. All meaning-making happens in the
# nightly distill pass, which is the only place a model is involved.
#
# Contract: Agent/capture.md in the vault.
# It must never fail loudly. A broken capture must not break a session exit.

set -uo pipefail

# The vault is the folder two levels above this hook (<vault>/.claude/hooks/).
# Derived, never pinned, so the same file works on any machine and at any path.
# BRAIN_CAPTURE_VAULT overrides it, and only the selftest sets it: it points the
# real hook at a throwaway folder so it can be run end to end without writing a
# capture into the brain.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || exit 0
VAULT="${BRAIN_CAPTURE_VAULT:-$(cd "$HERE/../.." 2>/dev/null && pwd)}"
CAPTURE_DIR="$VAULT/Daily/_capture"

# The scheduled jobs (nightly, brief, weekly) are Claude Code sessions too. They
# set BRAIN_NO_CAPTURE so the brain never captures itself talking to itself:
# a nightly that captured its own run would hand tomorrow's nightly a transcript
# of the brain, not of you, and the queue would grow without anything new in it.
[ -n "${BRAIN_NO_CAPTURE:-}" ] && exit 0

# Bail silently if the brain is not where we expect it.
[ -d "$VAULT/Agent" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

: "${BRAIN_TZ:=}"
# shellcheck disable=SC1091
# The environment wins over brain.conf, as in brain_config.py, so a test or a
# one-off run can override any key.
_env=$(export -p | grep -E '^(declare -x|export) (BRAIN_|CLAUDE_BIN)' || true)
[ -f "$VAULT/.claude/brain.conf" ] && . "$VAULT/.claude/brain.conf" 2>/dev/null
eval "$_env"
OWNER="${BRAIN_OWNER:-Owner}"

input=$(cat 2>/dev/null) || exit 0
[ -n "$input" ] || exit 0

transcript=$(printf '%s' "$input" | jq -r '.transcript_path // empty' 2>/dev/null)
session=$(printf '%s'  "$input" | jq -r '.session_id // empty'     2>/dev/null)
cwd=$(printf '%s'      "$input" | jq -r '.cwd // empty'            2>/dev/null)

[ -n "$transcript" ] && [ -f "$transcript" ] || exit 0
[ -n "$session" ] || session="unknown"

# One JSON array of blocks, in transcript order. Counting blocks is what lets a
# session that grows after its capture was distilled be captured again without
# repeating what was already read (see below).
blocks=$(jq -n -c --arg owner "$OWNER" '
# Strip harness artifacts that land inside user-type messages. These are not
# your words: task notifications, slash-command echoes, injected reminders.
# Measured on a real backfill, about 70% of raw "user" volume was this noise.
def scrub:
  gsub("(?s)<task-notification>.*?</task-notification>"; "")
  | gsub("(?s)<local-command-stdout>.*?</local-command-stdout>"; "")
  | gsub("(?s)<system-reminder>.*?</system-reminder>"; "")
  | gsub("(?s)<diagnostics>.*?</diagnostics>"; "")
  | gsub("(?s)<ci-monitor-event>.*?</ci-monitor-event>"; "")
  | gsub("(?s)<preview-annotation-context>.*?</preview-annotation-context>"; "")
  | gsub("(?s)<command-name>.*?</command-name>"; "")
  | gsub("(?s)<command-message>.*?</command-message>"; "")
  | gsub("(?s)<command-args>.*?</command-args>"; "")
  | gsub("^[[:space:]]+"; "") | gsub("[[:space:]]+$"; "");

($owner) as $who | [inputs |

# A compaction summary is written to the transcript as type "user" with
# isCompactSummary true and no isMeta. It is Claude prose about the whole
# session, not something you typed, and it can restate tool output this filter
# drops on purpose. Left in, it dominated the "human" text of every long session.
# It is dropped, not relabelled: every record it restates sits earlier in this
# same transcript and is already in the capture.
if .type=="user" and ((.isMeta//false)==false) and ((.isCompactSummary//false)==false) then
  (.message.content as $c
   | if ($c|type)=="string" then
       (($c|scrub) as $s | if ($s|length)>0 then "### " + $who + "\n\n" + $s else empty end)
     elif ($c|type)=="array" then
       ((($c|map(select(.type=="text")|.text)|join("\n"))|scrub) as $t
        | (($c|map(select(.type=="tool_result")
             | (.content | if type=="string" then . elif type=="array" then (map(select(.type=="text")|.text)|join("\n")) else "" end))
             |join("\n"))) as $r
        | if ($t|length)>0 then "### " + $who + "\n\n" + $t
          elif ($r|test("The user answered")) then "### " + $who + " (decision)\n\n" + $r
          else empty end)
     else empty end)
elif .type=="attachment" and ((.attachment.type//"")=="queued_command")
     and ((.attachment.origin.kind//"")=="human") then
  # Messages typed while the agent is still working arrive here, not as
  # .type=="user". They never reappear as user messages, so without this branch
  # they are lost outright, including the ones that settle a correction. The
  # audit trail is only an audit trail if it has your words in it.
  (.attachment.prompt as $p
   | (if ($p|type)=="string" then $p
      elif ($p|type)=="array" then ($p|map(select(.type=="text")|.text)|join("\n"))
      else "" end) as $q
   | ($q|scrub) as $s
   | if ($s|length)>0 then "### " + $who + "\n\n" + $s else empty end)
elif .type=="assistant" then
  (.message.content | if type=="array" then (map(select(.type=="text")|.text)|join("\n")) else "" end
   | if length>0 then "### Claude\n\n" + . else empty end)
else empty end]
' "$transcript" 2>/dev/null) || exit 0
total=$(printf '%s' "$blocks" | jq 'length' 2>/dev/null) || exit 0
[ "${total:-0}" -gt 0 ] || exit 0

# A capture already distilled is never rewritten. The nightly has read it,
# flagged it and pruned it; rewriting it with the whole session flagged
# distilled: false would queue everything again, and the session would be
# distilled twice. That happens whenever a session continues after the nightly
# ran: a resume, or a PreCompact checkpoint before the run and SessionEnd after.
# So find how far this session's closed captures reach (their blocks: field),
# and capture only what came after, in a file of its own.
s8="${session:0:8}"
from=0; closed=""
for f in "$CAPTURE_DIR/"*--"$s8"*.md; do
  [ -f "$f" ] || continue
  fm=$(awk 'NR==1 && $0!="---" {exit} NR>1 && $0=="---" {exit} NR>1 {print}' "$f" 2>/dev/null)
  printf '%s\n' "$fm" | grep -qxF "session: $session" || continue
  printf '%s\n' "$fm" | grep -qxF "distilled: true" || continue
  closed="$f"
  # A capture written before blocks: existed covers an unknown extent: start
  # from 0 and let the nightly compare it with the closed copy, per distill.md.
  b=$(printf '%s\n' "$fm" | sed -n 's/^blocks: *\([0-9][0-9]*\)$/\1/p')
  [ -n "$b" ] && [ "$b" -gt "$from" ] && from="$b"
done
[ "$from" -lt "$total" ] || exit 0
body=$(printf '%s' "$blocks" | jq -r --argjson from "$from" '.[$from:] | join("\n")' 2>/dev/null) || exit 0

# Redact credentials before anything reaches the vault. Session transcripts are
# the channel most likely to carry a pasted key or token. Fails open, because a
# capture that loses the redactor is still worth more than no capture at all.
if command -v python3 >/dev/null 2>&1; then
  scrubbed=$(printf '%s' "$body" | python3 "$VAULT/.claude/scripts/brain_redact.py" 2>/dev/null) \
    && [ -n "$scrubbed" ] && body="$scrubbed"
fi

# Skip sessions with nothing from you. One-liners and aborted starts are noise.
owner_blocks=$(printf '%s' "$body" | grep -cF "### $OWNER" 2>/dev/null || true)
[ "${owner_blocks:-0}" -ge 1 ] || exit 0

mkdir -p "$CAPTURE_DIR" 2>/dev/null || exit 0

if [ -n "${BRAIN_TZ:-}" ]; then export TZ="$BRAIN_TZ"; fi
day=$(date +%Y-%m-%d)
stamp=$(date +%H:%M)
if [ -n "$closed" ]; then
  out="$CAPTURE_DIR/${day}--${s8}-from${from}.md"
else
  out="$CAPTURE_DIR/${day}--${s8}.md"
fi
# Written aside and moved into place, so a reader (the nightly, a sync) never
# sees half a file, and the PreCompact and SessionEnd runs of one session never
# interleave their writes.
tmp="$VAULT/.claude/tmp/capture.$$.md"
mkdir -p "$VAULT/.claude/tmp" 2>/dev/null || exit 0

{
  printf -- "---\n"
  printf -- "type: capture\n"
  printf -- "created: %s\n" "$day"
  printf -- "updated: %s\n" "$day"
  printf -- "distilled: false\n"
  printf -- "session: %s\n" "$session"
  printf -- "project: %s\n" "${cwd:-unknown}"
  printf -- "captured_at: %s\n" "$stamp"
  printf -- "blocks: %s\n" "$total"
  if [ -n "$closed" ]; then
    printf -- "from_block: %s\n" "$from"
    printf -- "continues: %s\n" "$(basename "$closed")"
  fi
  printf -- "tags: [capture]\n"
  printf -- "---\n\n"
  printf -- "# Capture %s %s\n\n" "$day" "$stamp"
  printf -- "> Raw session capture. Verbatim and uninterpreted. The nightly distill pass reads this, extracts meaning into typed notes, then sets distilled to true. Do not edit by hand.\n\n"
  printf -- "**Working directory:** %s\n\n" "${cwd:-unknown}"
  printf -- "---\n\n"
  if [ -n "$closed" ] && [ "$from" -gt 0 ]; then
    printf -- "_Continues %s, which is already distilled: this file holds only what came after its block %s._\n\n" "$(basename "$closed")" "$from"
  elif [ -n "$closed" ]; then
    printf -- "_Continues %s, which is already distilled but recorded no block count: this file repeats it from the start, so compare the two and read only what is new._\n\n" "$(basename "$closed")"
  fi
  printf -- "%s\n" "$body"
} > "$tmp" 2>/dev/null || { rm -f "$tmp"; exit 0; }
mv -f "$tmp" "$out" 2>/dev/null || { rm -f "$tmp"; exit 0; }

# Refresh the process-signal digest (Agent/session-signals.md) off the back of
# the session that just ended. Backgrounded and time-limited: a capture that
# already succeeded must never be lost to a slow scan. Failure is silent.
miner="$VAULT/.claude/scripts/brain-sessions.py"
if [ -f "$miner" ]; then
  if command -v timeout >/dev/null 2>&1; then
    ( timeout 25 python3 "$miner" --since 30 --emit >/dev/null 2>&1 & ) >/dev/null 2>&1
  else
    ( python3 "$miner" --since 30 --emit >/dev/null 2>&1 & ) >/dev/null 2>&1
  fi
fi

exit 0
