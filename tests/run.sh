#!/bin/bash
# tests/run.sh: end-to-end tests for the kit. No network, no model calls.
#
# Installs fresh vaults into a temp dir and checks that:
#   - the gate is CLEAN on a new vault, and FAILS on each planted defect
#   - the capture hook, topic packs and model router pass their selftests
#   - --upgrade never touches notes, ledgers or config
#   - --global-capture edits only a sandboxed HOME, with a backup
#   - the nightly job's plumbing works end to end, driven by a fake claude
#   - the scheduler writes and removes its cron lines (sandboxed crontab)
#
# Exit 0 when every test passes.

set -uo pipefail
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME/.claude"
export GIT_AUTHOR_NAME="Test" GIT_AUTHOR_EMAIL="test@example.com"
export GIT_COMMITTER_NAME="Test" GIT_COMMITTER_EMAIL="test@example.com"
export BRAIN_TZ="UTC" TZ="UTC"

pass=0; failed=0
ok()   { pass=$((pass+1)); printf '  ok    %s\n' "$1"; }
bad()  { failed=$((failed+1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/        /' | head -20; }
gate() { bash "$1/.claude/scripts/brain-verify.sh" > "$TMP/gate.out" 2>&1; }
expect_fail() { # vault, label, pattern
  if gate "$1"; then bad "$2: gate stayed CLEAN"
  elif grep -q "$3" "$TMP/gate.out"; then ok "$2"
  else bad "$2: failed for another reason" "$(grep FAIL "$TMP/gate.out")"; fi
}

echo "install"
V="$TMP/vault"
if out=$("$KIT/install.sh" "$V" --owner "Test Person" --tz UTC 2>&1); then ok "install.sh creates a vault"
else bad "install.sh failed" "$out"; exit 1; fi
[ -f "$V/MOCs/Test Person.md" ] && ok "owner hub renamed" || bad "owner hub missing"
grep -rq "{{OWNER}}\|{{TZ}}" "$V" --include='*.md' --include='brain.conf' && bad "placeholders left in vault" || ok "placeholders substituted"
[ -n "$(git -C "$V" log --oneline 2>/dev/null)" ] && ok "first commit made through the pre-commit gate" || bad "no first commit"

echo "gate"
gate "$V" && ok "gate CLEAN on a fresh vault" || bad "gate failed on a fresh vault" "$(grep FAIL "$TMP/gate.out")"

note() { # path, body
  mkdir -p "$(dirname "$V/$1")"
  printf -- '---\ntype: knowledge\ncreated: 2026-01-01\nupdated: 2026-01-01\ntags: [knowledge]\nsource_grade: stated\nverified: 2026-01-01\n---\n\n%s\n' "$2" > "$V/$1"
}
note "Knowledge/Planted.md" "Links to [[No Such Note]]."
echo "- [[Planted]]" >> "$V/MOCs/Test Person.md"
expect_fail "$V" "broken wikilink is caught" "broken\|BROKEN\|No Such Note"
rm "$V/Knowledge/Planted.md"; git -C "$V" checkout -q -- "MOCs/Test Person.md"

note "Knowledge/Orphan.md" "Nobody links here."
expect_fail "$V" "orphan note is caught" "Orphan"
rm "$V/Knowledge/Orphan.md"

note "Knowledge/Tagged.md" "Tagged note."
sed 's/tags: \[knowledge\]/tags: [knowledge, not-a-registered-tag]/' "$V/Knowledge/Tagged.md" > "$TMP/t" && mv "$TMP/t" "$V/Knowledge/Tagged.md"
echo "- [[Tagged]]" >> "$V/MOCs/Test Person.md"
expect_fail "$V" "unregistered tag is caught" "not-a-registered-tag"
rm "$V/Knowledge/Tagged.md"; git -C "$V" checkout -q -- "MOCs/Test Person.md"

printf 'BRAIN_BANNED_STRINGS="zzbanned"\n' >> "$V/.claude/brain.conf"
echo "zzbanned" >> "$V/Home.md"
expect_fail "$V" "configured banned string is caught" "BANNED"
git -C "$V" checkout -q -- Home.md .claude/brain.conf

# Assembled at run time so the repo itself holds no secret-shaped literal.
printf '%s_%s_%s=%s%s\n' aws secret access_key AKIA IOSFODNN7EXAMPLEKEY1234567890abcd > "$V/Attachments/leak.txt"
git -C "$V" add Attachments/leak.txt
expect_fail "$V" "credential in a tracked file is caught" "leak\|LEAK\|secret"
git -C "$V" rm -q --cached Attachments/leak.txt; rm "$V/Attachments/leak.txt"
gate "$V" && ok "gate CLEAN again after cleanup" || bad "gate not clean after cleanup" "$(grep FAIL "$TMP/gate.out")"

echo "selftests"
python3 "$V/.claude/scripts/brain-capture-selftest.py" > "$TMP/o" 2>&1 && ok "capture hook selftest" || bad "capture hook selftest" "$(cat "$TMP/o")"
python3 "$V/.claude/scripts/brain-pack.py" --selftest > "$TMP/o" 2>&1 && ok "topic pack selftest" || bad "topic pack selftest" "$(cat "$TMP/o")"
python3 "$V/.claude/scripts/brain_models.py" check > "$TMP/o" 2>&1 && ok "model router check" || bad "model router check" "$(cat "$TMP/o")"

echo "upgrade"
snap() { (cd "$V" && find . -path ./.git -prune -o -path ./.claude/scripts -prune -o -path ./.claude/hooks -prune -o -path ./.claude/logs -prune -o -path ./.claude/tmp -prune -o -type f -print | sort | xargs -I{} cksum "{}"); }
snap > "$TMP/before"
"$KIT/install.sh" --upgrade "$V" > "$TMP/o" 2>&1 || bad "upgrade failed" "$(cat "$TMP/o")"
snap > "$TMP/after"
cmp -s "$TMP/before" "$TMP/after" && ok "upgrade leaves notes, ledgers and config byte-identical" \
  || bad "upgrade changed user files" "$(diff "$TMP/before" "$TMP/after")"

echo "global capture"
G="$TMP/gvault"
printf '{"theme": "dark"}\n' > "$HOME/.claude/settings.json"
"$KIT/install.sh" "$G" --owner Gee --tz UTC --global-capture > "$TMP/o" 2>&1 || bad "global-capture install failed" "$(cat "$TMP/o")"
if python3 - "$HOME/.claude/settings.json" "$G" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
assert s.get("theme") == "dark", "existing settings lost"
for ev in ("SessionEnd", "PreCompact"):
    cmds = [h["command"] for e in s["hooks"][ev] for h in e["hooks"]]
    assert any(sys.argv[2] in c and "brain-capture.sh" in c for c in cmds), ev
p = json.load(open(sys.argv[2] + "/.claude/settings.json"))
assert not any("brain-capture.sh" in h["command"] for ev in p["hooks"].values() for e in ev for h in e["hooks"]), "project still captures"
PY
then ok "user settings merged, existing keys kept, no double capture"; else bad "global capture settings wrong"; fi
ls "$HOME/.claude/"settings.json.bak-* >/dev/null 2>&1 && ok "settings backup written" || bad "no settings backup"

echo "modules"
M="$TMP/mvault"
"$KIT/install.sh" "$M" --owner Mo --tz UTC --gmail --telegram > "$TMP/o" 2>&1 && ok "install with gmail and telegram" || bad "module install failed" "$(cat "$TMP/o")"
gate "$M" && grep -q "7 capabilities proven" "$TMP/gate.out" && ok "module capability proofs pass" || bad "module gate" "$(grep -A3 capability "$TMP/gate.out")"
echo "import smtplib" >> "$M/.claude/scripts/brain-mail.py"
expect_fail "$M" "a mail write path is caught" "Gmail is read-only"
git -C "$M" checkout -q -- .claude/scripts/brain-mail.py
sed 's/ap.add_argument("--caption"/ap.add_argument("--chat", help="x"); ap.add_argument("--caption"/' "$M/.claude/scripts/brain-telegram-send.py" > "$TMP/t" && cat "$TMP/t" > "$M/.claude/scripts/brain-telegram-send.py"
expect_fail "$M" "a Telegram destination argument is caught" "Telegram send cannot target"

echo "nightly job (fake claude)"
cat > "$TMP/fake-claude" <<'FAKE'
#!/bin/bash
# Stands in for `claude -p`: does what a good nightly would, deterministically.
cd "$BRAIN_VAULT_UNDER_TEST" || exit 1
d=$(date +%F)
for c in Daily/_capture/*.md; do
  [ -e "$c" ] || continue
  sed 's/^distilled: false/distilled: true/' "$c" > "$c.tmp" && mv "$c.tmp" "$c"
done
printf -- '---\ntype: daily\ncreated: %s\nupdated: %s\ntags: [daily]\n---\n\n# %s\n\n## Distillation\n\nOne capture read.\n' "$d" "$d" "$d" > "Daily/$d.md"
echo "args: $*" >> .claude/logs/fake-claude-args.log
FAKE
chmod +x "$TMP/fake-claude"
export BRAIN_VAULT_UNDER_TEST="$V"
printf -- '---\ntype: capture\ncreated: 2026-01-01\nupdated: 2026-01-01\ndistilled: false\nsession: test\ntags: [capture]\n---\n\n### Test Person\n\nhello\n' > "$V/Daily/_capture/2026-01-01--testtest.md"
git -C "$V" add -A && git -C "$V" commit -q -m "queue one capture"
CLAUDE_BIN="$TMP/fake-claude" bash "$V/.claude/scripts/jobs/nightly.sh"
[ "$(cat "$V/Agent/.last-distill" 2>/dev/null)" = "$(date +%F)" ] && ok "nightly stamped Agent/.last-distill" || bad "no stamp" "$(tail -5 "$V/.claude/logs/brain-nightly.log")"
grep -q "distilled: true" "$V/Daily/_capture/2026-01-01--testtest.md" && ok "capture flipped to distilled" || bad "capture not flipped"
git -C "$V" log -1 --format=%s | grep -q "nightly distill" && ok "nightly committed through the gate" || bad "no nightly commit" "$(tail -8 "$V/.claude/logs/brain-nightly.log")"
grep -q -- "--model" "$V/.claude/logs/fake-claude-args.log" && ok "model came from model-routes" || bad "router args missing"
[ -z "$(ls "$V/Daily/_capture/" | grep -v testtest | grep -v .gitkeep)" ] && ok "the job's own session was not captured" || bad "job captured itself"

echo "failed pass"
printf '#!/bin/bash\necho "Failed to authenticate: OAuth session expired" >&2\nexit 1\n' > "$TMP/fake-claude-noauth"
chmod +x "$TMP/fake-claude-noauth"
if CLAUDE_BIN="$TMP/fake-claude-noauth" bash "$V/.claude/scripts/jobs/nightly.sh"; then bad "a failed pass exited 0"; else ok "a failed pass exits non-zero"; fi
grep -q "could not sign in to Claude" "$V/.claude/logs/brain-nightly.log" && ok "a sign-in failure names its fix" || bad "sign-in failure not explained"

# A pass that exits 0 but writes nothing must not commit a stamp: check 19
# refuses it, and the job must say so with its exit code.
E="$TMP/evault"
"$KIT/install.sh" "$E" --owner Em --tz UTC > /dev/null 2>&1
if CLAUDE_BIN=/usr/bin/true bash "$E/.claude/scripts/jobs/nightly.sh"; then bad "an empty pass exited 0"
else grep -q "commit was refused" "$E/.claude/logs/brain-nightly.log" && ok "an empty pass is refused by the gate and exits non-zero" || bad "empty pass not refused"; fi

echo "sync inside a job"
echo "dirty" >> "$V/Home.md"
head_before=$(git -C "$V" rev-parse HEAD)
BRAIN_NO_CAPTURE=1 bash "$V/.claude/scripts/brain-sync.sh" push
[ "$(git -C "$V" rev-parse HEAD)" = "$head_before" ] && ok "a session hook inside a job does not commit" || bad "hook sync committed inside a job"
BRAIN_NO_CAPTURE=1 BRAIN_SYNC_FROM_JOB=1 bash "$V/.claude/scripts/brain-sync.sh" push
[ "$(git -C "$V" rev-parse HEAD)" != "$head_before" ] && ok "the job's own sync still commits" || bad "job sync did not commit"
git -C "$V" reset -q --hard "$head_before"

echo "scheduler (sandboxed crontab)"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/crontab" <<'CRON'
#!/bin/bash
f="$HOME/crontab.txt"
if [ "${1:-}" = "-l" ]; then [ -f "$f" ] && cat "$f" || exit 1
elif [ "${1:-}" = "-" ]; then cat > "$f"; fi
CRON
chmod +x "$TMP/bin/crontab"
PATH="$TMP/bin:$PATH" bash "$V/.claude/scripts/brain-schedule.sh" install --backend cron --nightly 02:30 --weekly Sun@18:00 > "$TMP/o" 2>&1
n=$(grep -c "living-brain $V" "$HOME/crontab.txt" 2>/dev/null || echo 0)
[ "$n" -eq 3 ] && grep -q "^30 2 \* \* \* " "$HOME/crontab.txt" && grep -q "^0 18 \* \* 0 " "$HOME/crontab.txt" \
  && ok "cron lines written (nightly 02:30, weekly Sun 18:00)" || bad "cron lines wrong" "$(cat "$HOME/crontab.txt" 2>/dev/null)"
PATH="$TMP/bin:$PATH" bash "$V/.claude/scripts/brain-schedule.sh" install --backend cron > /dev/null 2>&1
[ "$(grep -c "living-brain $V" "$HOME/crontab.txt")" -eq 3 ] && ok "reinstall replaces, never duplicates" || bad "duplicate cron lines"
PATH="$TMP/bin:$PATH" bash "$V/.claude/scripts/brain-schedule.sh" uninstall --backend cron > /dev/null 2>&1
grep -q "living-brain" "$HOME/crontab.txt" && bad "uninstall left cron lines" || ok "uninstall removes cron lines"

echo
echo "$pass passed, $failed failed"
[ "$failed" -eq 0 ]
