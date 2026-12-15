#!/bin/bash
# brain-verify.sh
#
# Deterministic integrity gate for the brain. Run by the pre-commit hook, the
# nightly distill and the weekly synthesis; safe to run by hand any time.
#
# Exit 0 = clean. Exit 1 = at least one FAIL.
#
# Every check here exists because its failure mode actually happened in a real
# brain: an app re-creating a moved note as an empty duplicate so links went
# ambiguous, a shell redirect leaving 0-byte files at the root, captures marked
# distilled without being read. The rest (links, orphans, frontmatter) were
# manual checks promoted into a gate, per the house rule: burned once, build a
# gate, not a habit.
#
# Configurable checks read .claude/brain.conf: banned strings (check 6), the
# remote owner (check 14), and the sections a nightly must write (check 19).

set -uo pipefail
# Derive the vault root from this script's own location rather than hardcoding
# a path. A pinned path makes the gate fail on any other machine, and because
# the pre-commit hook runs this, a gate that cannot find the vault blocks every
# commit the nightly tries to make: the distillation could not save itself.
# BRAIN_VAULT overrides, for anyone running the script from outside the repo.
V="${BRAIN_VAULT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
cd "$V" || { echo "FAIL vault missing: $V"; exit 1; }
[ -f "$V/CLAUDE.md" ] || { echo "FAIL not a vault root: $V"; exit 1; }

# Defaults that never override a value already in the environment.
: "${BRAIN_OWNER:=Owner}" "${BRAIN_REMOTE_OWNER:=}" "${BRAIN_BANNED_STRINGS:=}"
: "${BRAIN_REQUIRED_NIGHTLY_SECTIONS:=Distillation}" "${BRAIN_TZ:=}"
# shellcheck disable=SC1091
# The environment wins over brain.conf, as in brain_config.py, so a test or a
# one-off run can override any key.
_env=$(export -p | grep -E '^(declare -x|export) (BRAIN_|CLAUDE_BIN)' || true)
[ -f .claude/brain.conf ] && . .claude/brain.conf
eval "$_env"
[ -n "$BRAIN_TZ" ] && export TZ="$BRAIN_TZ"

fail=0
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# All content files, machinery excluded. Agent/skills and Agent/agents are
# packaged machinery (duplicate SKILL.md basenames by design), so they are
# excluded from note-graph checks while staying visible in Obsidian.
find . \( -path './.obsidian*' -o -path './.claude*' -o -path './.trash*' -o -path './.git' -o -path './Agent/skills*' -o -path './Agent/agents*' \) -prune -o \
  -type f \( -name '*.md' -o -name '*.canvas' -o -name '*.pdf' \) -print > "$T/files.txt"

# Link-resolution targets: basenames with and without .md
while IFS= read -r f; do b=${f##*/}; printf '%s\n%s\n' "${b%.md}" "$b"; done < "$T/files.txt" | sort -u > "$T/targets.txt"

section() { printf '\n== %s ==\n' "$1"; }

# 1. Duplicate filenames, CASE-FOLDED. Obsidian resolves [[links]] by name and
#    case-insensitively, so Acme.md and acme.md in different folders collide
#    even though exact-case comparison says they are distinct.
section "duplicate filenames (case-insensitive)"
dups=$(sed 's|.*/||' "$T/files.txt" | tr '[:upper:]' '[:lower:]' | sort | uniq -d)
ok=1
while IFS= read -r d; do
  [ -z "$d" ] && continue
  # .gitkeep-style placeholders are not notes.
  case "$d" in .gitkeep) continue;; esac
  hits=$(grep -iF "/$d" "$T/files.txt")
  fail=1; ok=0; printf '%s\n' "$hits" | sed 's/^/  FAIL DUP: /'
done <<< "$dups"
[ "$ok" -eq 1 ] && echo "  clean"

# 2. Zero-byte notes. Always an artifact (app auto-create or shell redirect).
section "zero-byte notes"
zb=$(find . \( -path './.obsidian*' -o -path './.claude*' -o -path './.trash*' -o -path './.git' \) -prune -o -type f -name '*.md' -size 0 -print)
if [ -n "$zb" ]; then fail=1; echo "$zb" | sed 's/^/  FAIL EMPTY: /'; else echo "  clean"; fi

# 3. Root cleanliness. Root holds Home.md, CLAUDE.md, and dot-machinery
#    (.gitignore), nothing else.
section "root cleanliness"
stray=$(find . -maxdepth 1 -type f -not -name '.*' -not -name 'Home.md' -not -name 'CLAUDE.md')
if [ -n "$stray" ]; then fail=1; echo "$stray" | sed 's/^/  FAIL STRAY: /'; else echo "  clean"; fi

# Checks 4, 5, 7, 7b, 8, 9 and 10 run in brain-verify-scan.py, one pass each.
# One shell command per link, per note or per key made this gate take minutes on
# a few hundred notes, and the gate runs inside a commit that holds the sync
# lock. The file lists are still made here, by find or a glob, so notes are read
# in the same order and fail on the same lines. A scan that cannot run FAILs: a
# check that silently stopped would read as clean.
scan() {
  if python3 .claude/scripts/brain-verify-scan.py "$@" > "$T/scan.out" 2> "$T/scan.err"; then
    [ -s "$T/scan.out" ] && { fail=1; ok=0; cat "$T/scan.out"; }
  else
    fail=1; ok=0; echo "  FAIL brain-verify-scan.py $1 could not run:"
    tail -3 "$T/scan.err" | sed 's/^/       /'
  fi
  return 0
}

# 4. Broken wikilinks (code blocks stripped; raw captures excluded).
section "broken wikilinks"
ok=1
find . \( -path './.obsidian*' -o -path './.claude*' -o -path './.trash*' -o -path './.git' -o -path ./Daily/_capture \) -prune -o \
  -type f -name '*.md' -print0 > "$T/linknotes"
scan broken "$T/targets.txt" < "$T/linknotes"
[ "$ok" -eq 1 ] && echo "  clean"

# 5. Reachability, and separately, connection. These are different things and
#    conflating them produces a graph that is nearly all hubs.
#
#    Measured on a real brain at 88 notes and 565 edges: only 7% of edges
#    joined two non-hub notes. Luhmann's archive, analysed at 73,715 cards, ran
#    roughly 70% cross-domain the other way. The difference is not diligence,
#    it is this check: it demanded one inbound link, and the cheapest way to
#    satisfy that is a link from a Daily note or an MOC. A floor gets exactly
#    what floors produce, minimum viable compliance at scale.
#
#    So Daily notes DO NOT COUNT as inbound links. A daily note linking to a
#    decision does not mean the decision relates to anything; it means it
#    happened on a Tuesday. Chronological co-occurrence is not relatedness.
#
#    FAIL is reserved for genuinely unreachable notes. Being reachable only
#    through a hub is reported as INFO, deliberately not enforced: forcing a
#    link that does not exist manufactures exactly the junk this check created.
#
#    A note counts as linked by [[Name]] or [[Name|alias]], exact case, from any
#    .md outside .obsidian, .claude and _capture folders other than itself. A
#    linker counts as lateral unless it is a Daily note or an MOC.
section "reachability"
ok=1
find . -type d \( -name .obsidian -o -name .claude -o -name _capture -o -name .git \) -prune -o \
  -type f -name '*.md' -print0 > "$T/linkers"
find . \( -path './.obsidian*' -o -path './.claude*' -o -path './.trash*' -o -path './.git' -o -path './Templates/*' -o -path './Daily/*' -o -path './Agent/skills*' -o -path './Agent/agents*' -o -path './Agent/memory*' \) -prune -o \
  -type f -name '*.md' -print0 > "$T/reachnotes"
hubonly=0
scan reachable "$T/linkers" "$T/hubonly" < "$T/reachnotes"
[ -s "$T/hubonly" ] && read -r hubonly < "$T/hubonly"
[ "$ok" -eq 1 ] && echo "  clean"
echo "  INFO reachable only through a hub: $hubonly (not a defect; forcing a link would manufacture one)"

# 6. Banned strings. A house-style rule you want enforced, not hoped for: set
#    BRAIN_BANNED_STRINGS in .claude/brain.conf (pipe-separated). Raw captures
#    are verbatim records and exempt; so are skills and agents, which may carry
#    a banned string as a detector literal.
section "banned strings"
if [ -z "$BRAIN_BANNED_STRINGS" ]; then
  echo "  INFO none configured (BRAIN_BANNED_STRINGS)"
else
  ok=1
  IFS='|' read -r -a banned <<< "$BRAIN_BANNED_STRINGS"
  for s in "${banned[@]}"; do
    [ -z "$s" ] && continue
    hit=$(grep -rlF -e "$s" --include='*.md' --exclude-dir=.obsidian --exclude-dir=.claude --exclude-dir=.git --exclude-dir=_capture --exclude-dir=skills --exclude-dir=agents . 2>/dev/null)
    if [ -n "$hit" ]; then fail=1; ok=0; echo "$hit" | sed "s/^/  FAIL BANNED '$s': /"; fi
  done
  [ "$ok" -eq 1 ] && echo "  clean"
fi

# 7. Frontmatter. Every note needs type/created/updated/tags. Exempt: CLAUDE.md
#    (instruction file) and Agent/memory/MEMORY.md (the memory index carries no
#    frontmatter by harness contract).
section "frontmatter completeness"
ok=1
find . \( -path './.obsidian*' -o -path './.claude*' -o -path './.trash*' -o -path './.git' -o -path './Agent/skills*' -o -path './Agent/agents*' \
          -o -path ./CLAUDE.md -o -path ./Agent/memory/MEMORY.md \) -prune -o \
  -type f -name '*.md' -print0 > "$T/fmnotes"
scan frontmatter < "$T/fmnotes"
[ "$ok" -eq 1 ] && echo "  clean"

# 7b. Tag registry. Every tag on every note must exist in Agent/tags.md.
#     Freeform tags rot into unreliable retrieval; the registry only grows by
#     deliberate edit. Templates carry placeholders and captures are verbatim,
#     so both are exempt.
section "tag registry"
ok=1
if [ -f "Agent/tags.md" ]; then
  # Bracket expression, not a backslash escape. In GNU grep ERE, \` is a GNU
  # extension meaning "start of buffer", so '\`[a-z0-9-]+\`' matches NOTHING on
  # Linux while working fine against BSD grep on a Mac: the registry parsed
  # empty and every tag was reported unregistered. A bracket expression is a
  # literal backtick in both.
  grep -oE '[`][a-z0-9-]+[`]' Agent/tags.md | tr -d '`' | sort -u > "$T/registry.txt"
  [ -s "$T/registry.txt" ] || { fail=1; ok=0; echo "  FAIL registry parsed empty from Agent/tags.md"; }
  find . \( -path './.obsidian*' -o -path './.claude*' -o -path './.trash*' -o -path './.git' -o -path './Agent/skills*' -o -path './Templates/*' -o -path './Daily/_capture/*' \) -prune -o \
    -type f -name '*.md' -print0 > "$T/tagnotes"
  scan tags "$T/registry.txt" < "$T/tagnotes"
else
  fail=1; ok=0; echo "  FAIL registry missing: Agent/tags.md"
fi
[ "$ok" -eq 1 ] && echo "  clean"

# 7c. Memory index. If Claude Code's memory folder lives in the vault
#     (Agent/memory, see docs/architecture.md), Agent/memory/MEMORY.md is the
#     index the harness loads into every session; a memory file with no line
#     there never loads, so no session ever reads it. Matched on the link
#     target `](name.md)`, so a filename merely mentioned in prose does not count.
section "memory index"
ok=1
MI="Agent/memory/MEMORY.md"
if [ ! -d Agent/memory ]; then
  echo "  INFO no Agent/memory folder (optional)"
elif [ -f "$MI" ]; then
  for f in Agent/memory/*.md; do
    [ -e "$f" ] || continue
    b=${f##*/}
    [ "$b" = "MEMORY.md" ] && continue
    grep -qF "]($b)" "$MI" || { fail=1; ok=0; echo "  FAIL UNINDEXED: $f is not linked from $MI"; }
  done
  [ "$ok" -eq 1 ] && echo "  clean"
else
  fail=1; ok=0; echo "  FAIL index missing: $MI"
fi

# 8. Provenance. Knowledge, Decisions, Companies, Projects and Analysis notes
#    carry source_grade + verified. Decisions also carry review_date.
section "provenance (source_grade / verified / review_date)"
ok=1
find ./Knowledge ./Decisions ./Companies ./Projects ./Analysis -type f -name '*.md' -print0 2>/dev/null > "$T/provnotes"
scan provenance < "$T/provnotes"
[ "$ok" -eq 1 ] && echo "  clean"

# 9. Company taxonomy. Untyped company notes make the folder unfilterable.
section "company taxonomy"
ok=1
printf '%s\0' Companies/*.md > "$T/companies"
scan companies < "$T/companies"
[ "$ok" -eq 1 ] && echo "  clean"

# 10. Queue integrity. A capture still queued must not have been pruned, and the
#     queue depth is reported so a backlog is never silent.
section "capture queue"
ok=1; q=0; tot=0
printf '%s\0' Daily/_capture/*.md > "$T/captures"
scan queue "$T/queue" < "$T/captures"
[ -s "$T/queue" ] && read -r q tot < "$T/queue"
[ "$ok" -eq 1 ] && echo "  clean"
echo "  INFO queue: $q of $tot captures awaiting distillation"

# 10b. Capture landmines (INFO only). Raw captures quote [[wikilink]] syntax
#      verbatim; strings that resolve to no note are one Obsidian click away from
#      auto-creating an empty orphan. The record stays immutable, so these are
#      counted rather than edited; checks 2 and 5 catch and flag any note a click
#      actually creates. Counted with one grep against targets.txt.
section "capture landmines (info)"
grep -rhoE '\[\[[^]|#]+' Daily/_capture/*.md 2>/dev/null | sed 's/^\[\[//;s/[[:space:]]*$//' | sort -u > "$T/landmines"
lt=$(wc -l < "$T/landmines" | tr -d ' ')
lu=$(grep -cvxF -f "$T/targets.txt" "$T/landmines")
echo "  INFO wikilink strings in captures: $lt, unresolved (click-to-create risk): $lu"

# 11. Retrieval audit (INFO only). Sessions today that never read a vault note.
#     The brain pays off at read time; zero-retrieval sessions mean it is failing
#     silently no matter how good the notes are. Matched on this machine's actual
#     vault root, never a literal folder name.
#     Only meaningful with global capture: with project-scoped capture the
#     brain is not meant to reach sessions in other folders, so counting them
#     would report a failure every night that is really a choice.
section "retrieval audit (info)"
if grep -qF "$V/.claude/hooks/brain-capture.sh" "$HOME/.claude/settings.json" 2>/dev/null; then
  today=0; used=0
  while IFS= read -r j; do
    today=$((today+1))
    grep -qlF "$V" "$j" 2>/dev/null && used=$((used+1))
  done < <(find "$HOME/.claude/projects" -mindepth 2 -maxdepth 2 -name '*.jsonl' -mtime -1 2>/dev/null)
  echo "  INFO sessions in last 24h: $today, of which touched the vault: $used"
else
  echo "  INFO capture is project-scoped; sessions outside the vault are out of scope"
fi

# 12. Trigger ledger integrity. A trigger missing surfaces_as cannot be surfaced
#     correctly by an agent with no memory of the night it was written, and a
#     location trigger missing home_bases fires every day you are simply at home.
#     Both are silent failures: the ledger looks fine and never usefully fires.
#     Scoped to the live ledger so the format documentation above it is not parsed.
section "trigger ledger"
ok=1
TR="Agent/triggers.md"
if [ ! -f "$TR" ]; then
  fail=1; ok=0; echo "  FAIL ledger missing: $TR"
elif ! grep -q '^# Live ledger' "$TR"; then
  fail=1; ok=0; echo "  FAIL $TR has no '# Live ledger' heading, so no trigger would ever be read"
else
  awk '
    function emit(   need, i, n) {
      n = split("status created class match commitment source surfaces_as", need, " ")
      for (i = 1; i <= n; i++)
        if (fields !~ ("(^| )" need[i] "( |$)"))
          print "  FAIL TRIGGER " id ": missing field " need[i]
      if (cls !~ /^(location|date|person|state|topic|habit)$/)
        print "  FAIL TRIGGER " id ": bad class \"" cls "\""
      if (st !~ /^(unconfirmed|open|fired|done|expired|dropped)$/)
        print "  FAIL TRIGGER " id ": bad status \"" st "\""
      if (cls == "location" && fields !~ /(^| )home_bases( |$)/)
        print "  FAIL TRIGGER " id ": location class without home_bases (would fire at home)"
      if (cls == "person" && fields !~ /(^| )mode( |$)/)
        print "  FAIL TRIGGER " id ": person class without mode"
      # A habit nudge with no completion field can never be suppressed, so it
      # eventually fires at you for something you already did. That is worse
      # than silence.
      if (cls == "habit") {
        n = split("cadence window last_done last_nudged", hneed, " ")
        for (i = 1; i <= n; i++)
          if (fields !~ ("(^| )" hneed[i] "( |$)"))
            print "  FAIL TRIGGER " id ": habit class without " hneed[i]
      }
    }
    /^# Live ledger/ { live = 1; next }
    !live { next }
    /^## T-/ {
      if (id != "") emit()
      id = $2; sub(/:$/, "", id)
      fields = ""; cls = ""; st = ""
      next
    }
    id != "" && /^[a-z_]+:/ {
      k = $1; sub(/:$/, "", k)
      fields = fields " " k
      if (k == "class")  cls = $2
      if (k == "status") st = $2
    }
    END { if (id != "") emit() }
  ' "$TR" > "$T/trigfails.txt"
  if [ -s "$T/trigfails.txt" ]; then fail=1; ok=0; cat "$T/trigfails.txt"; fi
fi
[ "$ok" -eq 1 ] && echo "  clean"
if [ -f "$TR" ]; then
  to=$(awk '/^# Live ledger/{l=1} l && /^status: open/{n++} END{print n+0}' "$TR")
  tf=$(awk '/^# Live ledger/{l=1} l && /^status: fired/{n++} END{print n+0}' "$TR")
  echo "  INFO triggers: $to open, $tf fired and awaiting $BRAIN_OWNER"
fi

# 13. Credential leak. The capture hook redacts at write time, but that only
#     covers the channel it owns; email, anything pasted into a note by hand and
#     anything another tool writes all bypass it. Scope is `git ls-files`,
#     meaning exactly what would be committed. Shares its patterns with
#     brain_redact.py so a pattern added in one place is enforced in both.
section "credential leak"
ok=1
if python3 .claude/scripts/brain-verify-scan.py leaks > "$T/leaks.txt" 2>/dev/null
then :; else echo "  WARN leak scan could not run"; fi
if [ -s "$T/leaks.txt" ]; then fail=1; ok=0; cat "$T/leaks.txt"; fi
[ "$ok" -eq 1 ] && echo "  clean"

# 14. Remote ownership. A personal brain must only ever push to the account you
#     meant. With several GitHub accounts on one machine (personal, work, one
#     shared with a co-founder), `gh repo create` under the wrong active account
#     succeeds, reports success, and puts the whole brain where someone else can
#     read it. Set BRAIN_REMOTE_OWNER in .claude/brain.conf to the GitHub owner
#     the vault belongs under. Also verifies the active gh account, since a
#     correct remote pushed by the wrong identity is the same failure.
section "remote ownership"
ok=1
if [ -z "$BRAIN_REMOTE_OWNER" ]; then
  echo "  INFO BRAIN_REMOTE_OWNER not set; check skipped"
elif url=$(git remote get-url origin 2>/dev/null); then
  case "$url" in
    *[/:]"$BRAIN_REMOTE_OWNER"/*) echo "  remote: $url" ;;
    *) fail=1; ok=0; echo "  FAIL REMOTE not under $BRAIN_REMOTE_OWNER: $url"
       echo "       a vault under the wrong account is readable by whoever shares that account" ;;
  esac
  if command -v gh >/dev/null 2>&1; then
    active=$(gh auth status 2>/dev/null | awk '/Logged in/{u=$7} /Active account: true/{print u; exit}')
    if [ -n "$active" ] && [ "$active" != "$BRAIN_REMOTE_OWNER" ]; then
      fail=1; ok=0; echo "  FAIL gh active account is '$active', not '$BRAIN_REMOTE_OWNER'"
    fi
  fi
  [ "$ok" -eq 1 ] && echo "  clean"
else
  echo "  INFO no origin remote configured"
fi

# 15. Stale references. A retired rule left standing somewhere is
#     indistinguishable from a live rule, which is what makes it dangerous
#     rather than untidy: one rule change can leave stale copies in three files
#     at once. Agent/retired.md is the registry; this check enforces it.
section "stale references"
ok=1
if [ -f "Agent/retired.md" ]; then
  # Patterns live in the first column of the Retired table, backticked.
  awk -F'|' '/^\| `/ {gsub(/^ *`|` *$/,"",$2); print $2}' Agent/retired.md > "$T/retired.txt"
  if [ ! -s "$T/retired.txt" ]; then
    echo "  INFO retired.md lists no phrases yet"
  else
    # One read of the tree finds the files that hold any phrase at all, and
    # the grep per phrase below reads those alone.
    find . \( -path ./.git -o -path ./.claude/worktrees -o -path ./Daily/_capture -o -name __pycache__ \) -prune -o \
      -type f -print0 > "$T/scanfiles"
    if python3 .claude/scripts/brain-verify-scan.py retired "$T/retired.txt" < "$T/scanfiles" > "$T/holders" 2> "$T/scan.err"; then
      while IFS= read -r pat; do
        [ -z "$pat" ] && continue
        # Line-based, not file-based. A note explaining WHY a rule was retired
        # has to quote the old wording, and a file-level check makes that
        # impossible to write. Any line carrying the marker `retired-ok` is a
        # deliberate quotation and is skipped. .claude/worktrees/ is skipped
        # too: each worktree is a full checkout with its own retired.md.
        hits=$(xargs -0 -r grep -HnF -e "$pat" < "$T/holders" 2>/dev/null \
                 | grep -v '^\./\.claude/worktrees/' \
                 | grep -v '^\./Daily/_capture/' \
                 | grep -v '^\./Agent/retired\.md:' \
                 | grep -v '^\./\.git/' \
                 | grep -v '__pycache__' \
                 | grep -v 'retired-ok')
        if [ -n "$hits" ]; then
          fail=1; ok=0
          echo "  FAIL RETIRED '$pat' still live at:"
          printf '       %s\n' "$hits" | cut -c1-140
        fi
      done < "$T/retired.txt"
    else
      fail=1; ok=0; echo "  FAIL brain-verify-scan.py retired could not run:"
      tail -3 "$T/scan.err" | sed 's/^/       /'
    fi
    [ "$ok" -eq 1 ] && echo "  clean"
  fi
else
  fail=1; ok=0; echo "  FAIL registry missing: Agent/retired.md"
fi

# 16. Script syntax. The brain is mostly machinery, and a job script broken by
#     one stray apostrophe passes every note check, deploys, and then fails
#     silently at night with a cron job writing to a log nobody reads. Every
#     other check here guards the notes; this one guards the thing that writes them.
section "script syntax"
ok=1
while IFS= read -r -d '' f; do
  bash -n "$f" 2>"$T/synerr" || { fail=1; ok=0; echo "  FAIL SYNTAX: $f"; sed 's/^/       /' "$T/synerr"; }
done < <(find .claude/scripts .claude/hooks .githooks -type f -name '*.sh' -print0 2>/dev/null)
# One interpreter parses every .py first; only a file it could not parse gets
# its own, so the FAIL shows that interpreter's error.
find .claude/scripts -type f -name '*.py' -print0 2>/dev/null > "$T/pyfiles"
python3 .claude/scripts/brain-verify-scan.py parses < "$T/pyfiles" > "$T/unparsed" 2>/dev/null \
  || cp "$T/pyfiles" "$T/unparsed"
while IFS= read -r -d '' f; do
  python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$f" 2>"$T/synerr" \
    || { fail=1; ok=0; echo "  FAIL SYNTAX: $f"; tail -2 "$T/synerr" | sed 's/^/       /'; }
done < "$T/unparsed"
[ "$ok" -eq 1 ] && echo "  clean"

# 17. Capability inventory. retired.md catches phrasings that are no longer
#     true; this catches CLAIMS ABOUT WHAT THE MACHINERY CAN DO that the code
#     stopped supporting. A rule about a capability can outlive the capability,
#     restated in several files, every word grammatical and wrong. Each row in
#     Agent/capabilities.md pairs a documented capability with an executable
#     proof; a failing proof means the docs promise something the code cannot do.
section "capability inventory"
ok=1
if [ -f "Agent/capabilities.md" ]; then
  n=0
  while IFS= read -r line; do
    cap=$(printf '%s' "$line" | awk -F'|' '{print $2}' | sed 's/^ *//;s/ *$//')
    proof=$(printf '%s' "$line" | awk -F'|' '{print $4}' | sed 's/^ *`//;s/` *$//')
    [ -z "$proof" ] && continue
    case "$cap" in Capability|---*|"") continue;; esac
    n=$((n+1))
    if ! bash -c "$proof" >/dev/null 2>&1; then
      fail=1; ok=0
      echo "  FAIL CAPABILITY LOST: $cap"
      echo "       proof failed: $proof"
    fi
  done < <(grep '^| ' Agent/capabilities.md)
  [ "$n" -eq 0 ] && { fail=1; ok=0; echo "  FAIL capabilities.md has no parseable rows"; }
  [ "$ok" -eq 1 ] && echo "  clean ($n capabilities proven)"
else
  fail=1; ok=0; echo "  FAIL register missing: Agent/capabilities.md"
fi

# 18. Deployment integrity. Every check above verifies the CODE; none verifies
#     that anything actually runs it. A systemd unit whose ExecStart points at a
#     path a heredoc mangled exits 127 every few minutes while
#     `systemctl is-active` reports "active", because a timer is active whether
#     or not the service it fires succeeds. Cron has the same invisibility.
#     Checked where systemd or a crontab exists; launchd jobs are checked by
#     brain-schedule.sh status.
section "deployment integrity"
ok=1
checked=0
if command -v systemctl >/dev/null 2>&1; then
  checked=1
  for unit in /etc/systemd/system/brain-*.service; do
    [ -e "$unit" ] || continue
    for target in $(grep -h '^ExecStart=' "$unit" 2>/dev/null | tr ' ' '\n' | grep '^/'); do
      case "$target" in %*) continue;; esac
      [ -e "$target" ] || { fail=1; ok=0
        echo "  FAIL $(basename "$unit") runs a file that does not exist: $target"; }
    done
  done
fi
if crontab -l >/dev/null 2>&1; then
  checked=1
  for target in $(crontab -l 2>/dev/null | grep -F "$V" | grep -oE '/[^ "]*\.sh' | sort -u); do
    [ -e "$target" ] || { fail=1; ok=0
      echo "  FAIL a cron job runs a file that does not exist: $target"; }
  done
fi
if [ "$checked" -eq 1 ]; then [ "$ok" -eq 1 ] && echo "  clean"
else echo "  INFO no systemd or crontab here"; fi

# 19. Nightly output completeness. Exit code 0 means the model stopped without
#     erroring, not that it did the work. A nightly can return 0 having skipped
#     a whole step because one tool call was refused, and every other check
#     passes. So: if the nightly stamped today, today's Daily note must carry
#     every section in BRAIN_REQUIRED_NIGHTLY_SECTIONS. distill.md writes each
#     section even on a quiet night, so an absent one is always a skipped step.
section "nightly output completeness"
ok=1
stamp=$(cat Agent/.last-distill 2>/dev/null || echo "")
if [ -z "$stamp" ]; then
  echo "  INFO no nightly has stamped yet"
elif [ "$stamp" != "$(date +%F)" ]; then
  echo "  INFO last nightly was $stamp, nothing to check for today"
else
  note="Daily/$(date +%F).md"
  if [ ! -f "$note" ]; then
    fail=1; ok=0; echo "  FAIL nightly stamped $stamp but $note does not exist"
  else
    IFS='|' read -r -a wants <<< "$BRAIN_REQUIRED_NIGHTLY_SECTIONS"
    for w in "${wants[@]}"; do
      [ -z "$w" ] && continue
      grep -qF "## $w" "$note" || { fail=1; ok=0
        echo "  FAIL nightly ran today but $note has no '## $w' section"; }
    done
    [ "$ok" -eq 1 ] && echo "  clean"
  fi
fi

# 20. Merge conflict markers. A sync left mid-rebase, followed by later syncs
#     that `git add -A`, commits the markers into ledgers, and nothing else here
#     looks. Tracked files only, so mail fetched into .claude/tmp cannot trip
#     it. Raw captures are verbatim records, reported rather than failed.
section "merge conflict markers"
cm=$(git grep -lIE '^(<<<<<<<|>>>>>>>)( |$)' -- . ':!Daily/_capture' 2>/dev/null)
if [ -n "$cm" ]; then fail=1; echo "$cm" | sed 's/^/  FAIL CONFLICT MARKERS: /'; else echo "  clean"; fi
git grep -lIE '^(<<<<<<<|>>>>>>>)( |$)' -- Daily/_capture 2>/dev/null | sed 's/^/  INFO conflict markers in a verbatim record: /'

# 21. Model routing. Left alone, every script chooses its own model or none:
#     jobs run on whatever the CLI defaults to, and a pinned model outlives its
#     successor by months. One table, .claude/scripts/model-routes, decides.
#     This fails on a model named anywhere else, a `claude -p` that does not ask
#     the router, or a typo or legacy model in a route.
section "model routing"
python3 .claude/scripts/brain_models.py check 2>&1 | sed 's/^/  /' > "$T/models"
if grep -q '^  FAIL' "$T/models"; then fail=1; fi
cat "$T/models"

# 22. Hub size (info). A session that names a topic is handed that hub's
#     Current state before it starts, so a hub that grows into a log costs every
#     session that touches it. INFO only, never FAIL: this runs on every sync
#     commit, and a hub growing must not stop syncing. The nightly rewrites what
#     it lists and the weekly moves dated items out of large hubs.
section "hub size (info)"
hub=$(python3 .claude/scripts/brain-pack.py --audit 2>&1)
if [ "$hub" = "clean" ]; then echo "  clean"; else printf '%s\n' "$hub" | sed 's/^/  INFO /'; fi

printf '\n== RESULT: %s ==\n' "$([ "$fail" -eq 0 ] && echo CLEAN || echo FAILURES)"
exit "$fail"
