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
#   - a refused pass never advances its stamp, in the tree or the index
#   - sync failures reach the job's exit code and an alert, against local
#     bare remotes, while a vault with no remote stays a success
#   - --upgrade keeps a customized model-routes across repeated upgrades
#   - an interrupted install leaves nothing behind, and a missing
#     dependency is named with its install command
#   - a resumed session never overwrites a capture already processed
#   - brain-doctor.sh reports health without printing private content
#   - review follow-ups: exit codes stay 0, 1 or 3; a pull that leaves
#     conflicts, a held lock and a signal all stop a job with its stamp
#     put back; install into ".", under a read-only parent, with a broken
#     ~/.claude/settings.json; a German-locale git; an unedited 0.1 routes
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

# ---------------------------------------------------------------- 0.2 regressions
newvault() { "$KIT/install.sh" "$1" --owner "${2:-Test Person}" --tz UTC > "$TMP/install.out" 2>&1 || bad "install of $1 failed" "$(cat "$TMP/install.out")"; }
note_in() { # vault, path: a valid note nothing links to, so the gate refuses every commit
  mkdir -p "$(dirname "$1/$2")"
  printf -- '---\ntype: knowledge\ncreated: 2026-01-01\nupdated: 2026-01-01\ntags: [knowledge]\nsource_grade: stated\nverified: 2026-01-01\n---\n\nUnlinked.\n' > "$1/$2"
}
queue_capture() { # vault, id
  printf -- '---\ntype: capture\ncreated: 2026-01-01\nupdated: 2026-01-01\ndistilled: false\nsession: %s\ntags: [capture]\n---\n\n### Test Person\n\nhello\n' "$2" > "$1/Daily/_capture/2026-01-01--$2.md"
}
done_line() { grep "=== $2 done" "$1/.claude/logs/brain-$2.log" | tail -1; }
# A good pass that works in whatever vault the job runs it from.
cat > "$TMP/fake-good" <<'FAKE'
#!/bin/bash
d=$(date +%F)
for c in Daily/_capture/*.md; do
  [ -e "$c" ] || continue
  sed 's/^distilled: false/distilled: true/' "$c" > "$c.tmp" && mv "$c.tmp" "$c"
done
printf -- '---\ntype: daily\ncreated: %s\nupdated: %s\ntags: [daily]\n---\n\n# %s\n\n## Distillation\n\nok\n' "$d" "$d" "$d" > "Daily/$d.md"
FAKE
chmod +x "$TMP/fake-good"

echo "nightly integrity: a refused pass keeps the last good stamp"
N="$TMP/nvault"; newvault "$N"
echo 2026-01-01 > "$N/Agent/.last-distill"
echo 2026-01-02 > "$N/Agent/.last-brief"
git -C "$N" add -A && git -C "$N" commit -q -m "earlier passes"
echo "a user's own edit" >> "$N/Home.md"
note_in "$N" "Knowledge/Unlinked.md"
CLAUDE_BIN="$TMP/fake-good" bash "$N/.claude/scripts/jobs/nightly.sh"; rc=$?
[ "$rc" -ne 0 ] && ok "a nightly the gate refuses exits non-zero" || bad "refused nightly exited 0"
[ "$(cat "$N/Agent/.last-distill" 2>/dev/null)" = 2026-01-01 ] && ok "refused nightly keeps the previous stamp on disk" \
  || bad "stamp on disk advanced" "$(cat "$N/Agent/.last-distill" 2>/dev/null)"
[ "$(git -C "$N" show :Agent/.last-distill 2>/dev/null)" = 2026-01-01 ] && ok "refused nightly keeps the previous stamp in the index" \
  || bad "stamp in the index advanced" "$(git -C "$N" show :Agent/.last-distill 2>&1)"
grep -q "a user's own edit" "$N/Home.md" && [ -f "$N/Knowledge/Unlinked.md" ] && ok "refused nightly keeps unrelated user changes" || bad "user changes lost"
CLAUDE_BIN="$TMP/fake-good" bash "$N/.claude/scripts/jobs/brief.sh"
[ "$(cat "$N/Agent/.last-brief")" = 2026-01-02 ] && [ "$(git -C "$N" show :Agent/.last-brief)" = 2026-01-02 ] \
  && ok "refused brief keeps the previous stamp on disk and in the index" || bad "brief stamp advanced"
F="$TMP/fvault"; newvault "$F"
note_in "$F" "Knowledge/Unlinked.md"
CLAUDE_BIN="$TMP/fake-good" bash "$F/.claude/scripts/jobs/nightly.sh"
[ ! -e "$F/Agent/.last-distill" ] && ! git -C "$F" ls-files --error-unmatch Agent/.last-distill >/dev/null 2>&1 \
  && ok "a refused first nightly leaves no stamp on disk or in the index" || bad "first-run stamp left behind"
rm "$F/Knowledge/Unlinked.md"
CLAUDE_BIN="$TMP/fake-good" bash "$F/.claude/scripts/jobs/nightly.sh"; rc=$?
[ "$rc" -eq 0 ] && [ "$(git -C "$F" show HEAD:Agent/.last-distill)" = "$(date +%F)" ] \
  && ok "the next good nightly commits the stamp" || bad "good nightly after a refusal" "$(tail -5 "$F/.claude/logs/brain-nightly.log")"
done_line "$F" nightly | grep -q "rc=0 sync=local" && ok "a vault with no remote reports local, not failed" || bad "no-remote done line" "$(done_line "$F" nightly)"
queue_capture "$F" f0
head_before=$(git -C "$F" rev-parse HEAD)
CLAUDE_BIN=/usr/bin/false bash "$F/.claude/scripts/jobs/nightly.sh"
if [ "$(git -C "$F" rev-parse HEAD)" != "$head_before" ] && git -C "$F" log -1 --format=%s | grep -q "nightly distill"; then
  bad "a failed pass was committed as a distill"; else ok "a failed pass is never committed as a distill"; fi

echo "sync failures (local bare remotes)"
R="$TMP/remote.git"; git init -q --bare "$R"
S="$TMP/svault"; newvault "$S"
git -C "$S" remote add origin "$R" && git -C "$S" push -q origin main 2>/dev/null
queue_capture "$S" s1
CLAUDE_BIN="$TMP/fake-good" bash "$S/.claude/scripts/jobs/nightly.sh"; rc=$?
[ "$rc" -eq 0 ] && [ "$(git -C "$R" rev-parse main)" = "$(git -C "$S" rev-parse HEAD)" ] \
  && ok "a nightly with a reachable remote exits 0 and pushes" || bad "reachable remote: rc=$rc" "$(tail -5 "$S/.claude/logs/brain-nightly.log")"
done_line "$S" nightly | grep -q "rc=0 sync=ok" && ok "the done line records sync=ok" || bad "done line" "$(done_line "$S" nightly)"
git -C "$S" remote set-url origin "$TMP/no-such-remote.git"
if bash "$S/.claude/scripts/brain-sync.sh" pull; then bad "brain-sync pull exited 0 on an unreachable remote"; else ok "brain-sync pull reports an unreachable remote"; fi
if (JOB=nightly; . "$S/.claude/scripts/jobs/brain-job.sh"; job_pull) > /dev/null 2>&1; then bad "job_pull returned success on a failed sync"; else ok "job_pull returns failure when the sync fails"; fi
queue_capture "$S" s2
head_before=$(git -C "$S" rev-parse HEAD)
CLAUDE_BIN="$TMP/fake-good" bash "$S/.claude/scripts/jobs/nightly.sh"; rc=$?
[ "$rc" -eq 3 ] && ok "unreachable remote: the nightly exits 3 (processed locally, not synced)" || bad "unreachable remote exited $rc"
[ "$(git -C "$S" rev-parse HEAD)" != "$head_before" ] && git -C "$S" log -1 --format=%s | grep -q "nightly distill" \
  && [ "$(cat "$S/Agent/.last-distill")" = "$(date +%F)" ] && ok "unreachable remote: the pass still commits locally" || bad "no local commit"
grep "ALERT" "$S/.claude/logs/brain-nightly.log" | tail -1 | grep -q "brain-sync.sh" && ok "unreachable remote: the alert names the fix" \
  || bad "sync alert" "$(grep ALERT "$S/.claude/logs/brain-nightly.log" | tail -2)"
done_line "$S" nightly | grep -q "rc=3 sync=failed" && ok "the done line records sync=failed" || bad "done line" "$(done_line "$S" nightly)"
git -C "$S" remote set-url origin "$R"
printf '#!/bin/sh\necho "refused by the test remote" >&2\nexit 1\n' > "$R/hooks/pre-receive"; chmod +x "$R/hooks/pre-receive"
CLAUDE_BIN="$TMP/fake-good" bash "$S/.claude/scripts/jobs/brief.sh"; rc=$?
[ "$rc" -eq 3 ] && [ -n "$(git -C "$S" log origin/main..HEAD --oneline)" ] && ok "a rejected push: the brief exits 3 and keeps its commit" || bad "rejected push exited $rc"
CLAUDE_BIN="$TMP/fake-good" bash "$S/.claude/scripts/jobs/weekly.sh"; rc=$?
[ "$rc" -eq 3 ] && ok "a rejected push: the weekly exits 3" || bad "weekly rejected push exited $rc"
rm "$R/hooks/pre-receive"
printf '#!/bin/bash\ntouch .claude/tmp/pass-ran\n' > "$TMP/fake-marker"; chmod +x "$TMP/fake-marker"
gitdir=$(git -C "$S" rev-parse --absolute-git-dir); mkdir -p "$gitdir/rebase-merge"
head_before=$(git -C "$S" rev-parse HEAD)
CLAUDE_BIN="$TMP/fake-marker" bash "$S/.claude/scripts/jobs/nightly.sh"; rc=$?
[ "$rc" -ne 0 ] && [ ! -e "$S/.claude/tmp/pass-ran" ] && [ "$(git -C "$S" rev-parse HEAD)" = "$head_before" ] \
  && ok "a half-done rebase stops the job before the pass and the commit" || bad "job ran mid-rebase (rc=$rc)"
grep ALERT "$S/.claude/logs/brain-nightly.log" | tail -1 | grep -qi "rebase" && ok "the mid-rebase alert says why" || bad "mid-rebase alert"
rmdir "$gitdir/rebase-merge"
CLAUDE_BIN="$TMP/fake-good" bash "$S/.claude/scripts/jobs/nightly.sh"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$(git -C "$S" log origin/main..HEAD --oneline)" ] && ok "once the remote is back, the next run pushes everything" || bad "recovery exited $rc"

E2="$TMP/e2vault"; newvault "$E2"; R2="$TMP/empty.git"; git init -q --bare "$R2"
git -C "$E2" remote add origin "$R2"
bash "$E2/.claude/scripts/brain-sync.sh" push && [ "$(git -C "$R2" rev-parse main 2>/dev/null)" = "$(git -C "$E2" rev-parse HEAD)" ] \
  && ok "the first sync to a new, empty remote pushes the vault" || bad "first push to an empty remote" "$(tail -3 "$HOME/.claude/brain-sync.log")"

echo "upgrade keeps customized config"
U="$TMP/uvault"; newvault "$U"
sed '/^route  *nightly /s/ high / medium /' "$U/.claude/scripts/model-routes" > "$TMP/mr" && cat "$TMP/mr" > "$U/.claude/scripts/model-routes"
custom=$(grep '^route  *nightly ' "$U/.claude/scripts/model-routes")
git -C "$U" add -A && git -C "$U" commit -q -m "my routes"
"$KIT/install.sh" --upgrade "$U" > "$TMP/o" 2>&1
[ "$(grep '^route  *nightly ' "$U/.claude/scripts/model-routes")" = "$custom" ] && ok "upgrade keeps a customized model-routes" || bad "upgrade overwrote model-routes"
K2="$TMP/kit2"; mkdir -p "$K2"; (cd "$KIT" && tar cf - --exclude .git .) | (cd "$K2" && tar xf -)
sed '/^route  *weekly /s/ high / max /' "$K2/scripts/model-routes" > "$TMP/mr" && cat "$TMP/mr" > "$K2/scripts/model-routes"
"$K2/install.sh" --upgrade "$U" > "$TMP/o" 2>&1
[ "$(grep '^route  *nightly ' "$U/.claude/scripts/model-routes")" = "$custom" ] && ok "upgrade to a kit with new defaults keeps the customization" || bad "custom routes lost on new defaults"
grep -q "model-routes" "$TMP/o" && grep -q "diff" "$TMP/o" && ok "upgrade says how to review the new upstream defaults" || bad "no review instructions" "$(cat "$TMP/o")"
grep -q '^route  *weekly .* max ' "$U/.claude/kit-defaults/model-routes" 2>/dev/null && ok "the new upstream defaults are kept beside the vault's own" || bad "upstream defaults not kept"
gate "$U" && ok "gate CLEAN after an upgrade with custom routes" || bad "gate after upgrade" "$(grep FAIL "$TMP/gate.out")"
sum1=$(cksum "$U/.claude/scripts/model-routes" "$U/.claude/kit-defaults/model-routes")
"$K2/install.sh" --upgrade "$U" > "$TMP/o2" 2>&1
[ "$(cksum "$U/.claude/scripts/model-routes" "$U/.claude/kit-defaults/model-routes")" = "$sum1" ] && ok "a repeated upgrade changes nothing" || bad "repeated upgrade changed routes"
W="$TMP/wvault"; newvault "$W"
"$K2/install.sh" --upgrade "$W" > "$TMP/o" 2>&1
cmp -s "$W/.claude/scripts/model-routes" "$K2/scripts/model-routes" && ok "an untouched model-routes takes the new defaults" || bad "untouched routes not updated"
O="$TMP/ovault"; newvault "$O"
sed '/^route  *nightly /s/ high / low /' "$O/.claude/scripts/model-routes" > "$TMP/mr" && cat "$TMP/mr" > "$O/.claude/scripts/model-routes"
rm -rf "$O/.claude/kit-defaults"   # a vault made by 0.1, which kept no record of the defaults
"$K2/install.sh" --upgrade "$O" > "$TMP/o" 2>&1
grep -q '^route  *nightly .* low ' "$O/.claude/scripts/model-routes" && ok "a 0.1 vault's customized routes survive its first upgrade" || bad "0.1 routes overwritten"

echo "install: dependencies and interruption"
mkdir -p "$TMP/nojq"
for c in git python3 bash sh sed grep cat mkdir cp mv rm rmdir chmod ls dirname basename date tr head tail find sort cksum awk readlink cmp env uname id pwd wc mktemp paste cut xargs perl; do
  p=$(command -v "$c") && ln -sf "$p" "$TMP/nojq/$c"
done
out=$(PATH="$TMP/nojq" /bin/bash "$KIT/install.sh" "$TMP/dvault" --owner D --tz UTC 2>&1); rc=$?
[ "$rc" -ne 0 ] && echo "$out" | grep -q "jq" && echo "$out" | grep -qE "brew install jq|apt-get install -y jq" && ok "a missing dependency is named with its install command" || bad "missing jq message" "$out"
[ ! -e "$TMP/dvault" ] && ok "a failed dependency check creates nothing" || bad "dependency failure left $TMP/dvault"
mkdir -p "$TMP/badgit"
printf '#!/bin/bash\n[ "$1" = "-C" ] && [ "$3" = "init" ] && { echo "simulated crash" >&2; exit 1; }\nexec %s "$@"\n' "$(command -v git)" > "$TMP/badgit/git"; chmod +x "$TMP/badgit/git"
PATH="$TMP/badgit:$PATH" "$KIT/install.sh" "$TMP/ivault" --owner I --tz UTC > /dev/null 2>&1 && bad "install with a crashing git exited 0"
[ -z "$(ls -A "$TMP/ivault" 2>/dev/null)" ] && ok "an interrupted install leaves the target empty" || bad "interrupted install left files" "$(ls -A "$TMP/ivault")"
"$KIT/install.sh" "$TMP/ivault" --owner I --tz UTC > "$TMP/o" 2>&1 && [ -d "$TMP/ivault/.git" ] && gate "$TMP/ivault" \
  && ok "a retry after an interrupted install succeeds" || bad "retry failed" "$(tail -3 "$TMP/o")"
[ -z "$(ls -A "$TMP" | grep -i 'partial\|staging')" ] && ok "no staging folder is left behind" || bad "staging left" "$(ls -A "$TMP")"

echo "first run"
FR="$TMP/frvault"; newvault "$FR"
out=$(CLAUDE_BIN="$TMP/fake-good" bash "$FR/.claude/scripts/brain-schedule.sh" run nightly 2>&1); rc=$?
[ "$rc" -eq 0 ] && ! echo "$out" | grep -q "No such file" && ok "the very first manual run prints no shell errors" || bad "first manual run (rc=$rc)" "$out"
out=$(CLAUDE_BIN="$TMP/fake-claude-noauth" bash "$F/.claude/scripts/brain-schedule.sh" run nightly 2>&1); rc=$?
[ "$rc" -ne 0 ] && echo "$out" | grep -q "FAILED" && echo "$out" | grep -q "setup-token" \
  && ok "a failed manual run says FAILED, names the fix, exits non-zero" || bad "manual run (rc=$rc)" "$out"
queue_capture "$F" f1
out=$(CLAUDE_BIN="$TMP/fake-good" bash "$F/.claude/scripts/brain-schedule.sh" run nightly 2>&1); rc=$?
[ "$rc" -eq 0 ] && echo "$out" | grep -q "OK" && ok "a good manual run says OK" || bad "good manual run (rc=$rc)" "$out"
printf '[user]\n\tuseConfigOnly = true\n' > "$TMP/noident.gitconfig"
queue_capture "$F" f2
( unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL EMAIL
  export GIT_CONFIG_GLOBAL="$TMP/noident.gitconfig"
  CLAUDE_BIN="$TMP/fake-good" bash "$F/.claude/scripts/jobs/nightly.sh" )
a=$(grep ALERT "$F/.claude/logs/brain-nightly.log" | tail -1)
echo "$a" | grep -q "user.email" && ! echo "$a" | grep -q "integrity gate" && ok "a missing git identity is named, not blamed on the gate" || bad "identity alert" "$a"
git -C "$F" checkout -q -- . 2>/dev/null; git -C "$F" clean -qfd Daily 2>/dev/null

echo "capture: a resumed session never overwrites a processed capture"
C="$TMP/cvault"; newvault "$C" "Cap Owner"
T="$TMP/session.jsonl"
printf '%s\n' '{"type":"user","message":{"content":"first request"}}' '{"type":"assistant","message":{"content":[{"type":"text","text":"first answer"}]}}' > "$T"
hook() { printf '{"transcript_path":"%s","session_id":"sess1234-0000","cwd":"%s"}' "$T" "$C" | bash "$C/.claude/hooks/brain-capture.sh"; }
hook
first=$(ls "$C/Daily/_capture/"*--sess1234*.md 2>/dev/null | head -1)
[ -n "$first" ] && ok "the hook writes a capture" || bad "no capture written"
sed 's/^distilled: false/distilled: true/; s/^first answer$/_[pruned 1 assistant block]_/' "$first" > "$TMP/c" && cat "$TMP/c" > "$first"
printf '%s\n' '{"type":"user","message":{"content":"second request"}}' '{"type":"assistant","message":{"content":[{"type":"text","text":"second answer"}]}}' >> "$T"
hook
grep -q "^distilled: true" "$first" && grep -q "_\[pruned" "$first" && ok "a processed capture is never overwritten" || bad "processed capture overwritten" "$(head -12 "$first")"
tail_f=$(grep -l "^distilled: false" "$C/Daily/_capture/"*--sess1234*.md 2>/dev/null | head -1)
[ -n "$tail_f" ] && grep -q "second request" "$tail_f" && ! grep -q "first request" "$tail_f" \
  && ok "a resumed session queues only its new turns" || bad "resumed capture" "$( [ -n "$tail_f" ] && cat "$tail_f")"
n1=$(ls "$C/Daily/_capture/" | grep -c sess1234)
hook; hook
[ "$(ls "$C/Daily/_capture/" | grep -c sess1234)" -eq "$n1" ] && ok "re-running the hook never adds a duplicate" || bad "duplicate captures" "$(ls "$C/Daily/_capture/")"
python3 "$C/.claude/scripts/brain-capture-selftest.py" > "$TMP/o" 2>&1 && ok "capture selftest still passes" || bad "capture selftest" "$(cat "$TMP/o")"
# A capture distilled by 0.1 has no blocks: count. Its continuation repeats it
# from the start, so it must say so, and the nightly prompt must say to compare.
T="$TMP/legacy.jsonl"
printf '%s\n' '{"type":"user","message":{"content":"old request"}}' > "$T"
printf '{"transcript_path":"%s","session_id":"legacy00-0000","cwd":"%s"}' "$T" "$C" | bash "$C/.claude/hooks/brain-capture.sh"
lg=$(ls "$C/Daily/_capture/"*--legacy00.md)
sed -i.bak '/^blocks:/d; s/^distilled: false/distilled: true/' "$lg" && rm -f "$lg.bak"
printf '%s\n' '{"type":"user","message":{"content":"new request"}}' >> "$T"
printf '{"transcript_path":"%s","session_id":"legacy00-0000","cwd":"%s"}' "$T" "$C" | bash "$C/.claude/hooks/brain-capture.sh"
lc=$(ls "$C/Daily/_capture/"*--legacy00-from0.md 2>/dev/null)
[ -n "$lc" ] && grep -q "^from_block: 0" "$lc" && grep -q "compare the two" "$lc" && ! grep -q "holds only what came after" "$lc" \
  && grep -q "from_block: 0" "$C/Agent/distill.md" \
  && ok "a continuation of a 0.1 capture says to compare, and the nightly prompt knows" || bad "legacy continuation" "$( [ -n "$lc" ] && cat "$lc")"

echo "paths with spaces, accents and ampersands"
P="$TMP/Notes & Ideas é/My Brain"
"$KIT/install.sh" "$P" --owner "Zoë" --tz UTC > "$TMP/o" 2>&1 && gate "$P" && ok "install and gate in a path with spaces, & and é" || bad "odd-path install" "$(tail -5 "$TMP/o")"
T2="$TMP/odd.jsonl"
printf '%s\n' '{"type":"user","message":{"content":"café plans"}}' > "$T2"
printf '{"transcript_path":"%s","session_id":"odd00000-1","cwd":"%s"}' "$T2" "$P" | bash "$P/.claude/hooks/brain-capture.sh"
grep -q "### Zoë" "$P/Daily/_capture/"*--odd00000.md 2>/dev/null && ok "capture under a non-ASCII owner in an odd path" || bad "odd-path capture"
CLAUDE_BIN="$TMP/fake-good" bash "$P/.claude/scripts/jobs/nightly.sh" && ok "nightly in an odd path" || bad "odd-path nightly" "$(tail -5 "$P/.claude/logs/brain-nightly.log")"
bash "$P/.claude/scripts/brain-doctor.sh" > "$TMP/o" 2>&1 && ok "doctor in an odd path" || bad "odd-path doctor" "$(cat "$TMP/o")"
mkdir -p "$TMP/fakelaunchd"
printf '#!/bin/bash\necho "$*" >> "$HOME/launchctl.log"\n[ "$1" = print ] && exit 1\nexit 0\n' > "$TMP/fakelaunchd/launchctl"; chmod +x "$TMP/fakelaunchd/launchctl"
PATH="$TMP/fakelaunchd:$PATH" bash "$P/.claude/scripts/brain-schedule.sh" install --backend launchd > "$TMP/o" 2>&1
n=0; for pl in "$HOME/Library/LaunchAgents/"com.living-brain.*.plist; do
  [ -f "$pl" ] || continue
  python3 -c 'import plistlib,sys; d=plistlib.load(open(sys.argv[1],"rb")); assert "Notes & Ideas" in d["ProgramArguments"][1], d' "$pl" 2>/dev/null && n=$((n+1))
done
[ "$n" -eq 3 ] && ok "launchd plists stay valid XML for a path with &" || bad "launchd plists invalid ($n of 3 parse)" "$(cat "$TMP/o")"
PATH="$TMP/fakelaunchd:$PATH" bash "$P/.claude/scripts/brain-schedule.sh" uninstall --backend launchd > /dev/null 2>&1
PATH="$TMP/bin:$PATH" bash "$P/.claude/scripts/brain-schedule.sh" install --backend cron > /dev/null 2>&1
grep -qF "\"$P/.claude/scripts/jobs/nightly.sh\"" "$HOME/crontab.txt" && ok "cron line quotes an odd path" || bad "odd-path cron" "$(cat "$HOME/crontab.txt")"
PATH="$TMP/bin:$PATH" bash "$P/.claude/scripts/brain-schedule.sh" uninstall --backend cron > /dev/null 2>&1
out=$("$KIT/install.sh" "$TMP/tzvault" --owner T --tz America/NewYork 2>&1); rc=$?
[ "$rc" -ne 0 ] && echo "$out" | grep -q "America/NewYork" && [ ! -e "$TMP/tzvault" ] && ok "a mistyped timezone is refused before anything is written" || bad "bad --tz accepted (rc=$rc)" "$out"

echo "doctor"
D="$S"
printf -- '---\ntype: capture\ncreated: 2026-01-01\nupdated: 2026-01-01\ndistilled: false\nsession: canary\ntags: [capture]\n---\n\n### Test Person\n\nCANARY-PRIVATE-TEXT\n' > "$D/Daily/_capture/2026-01-01--canary00.md"
out=$(bash "$D/.claude/scripts/brain-doctor.sh" 2>&1); rc=$?
for k in "install" "capture hook" "scheduler" "last nightly" "pending captures" "sync"; do
  echo "$out" | grep -qi "$k" || bad "doctor has no '$k' line" "$out"
done
echo "$out" | grep -qi "pending captures.*1" && ok "doctor counts the pending capture" || bad "doctor pending count" "$out"
echo "$out" | grep -q "CANARY-PRIVATE-TEXT\|canary00" && bad "doctor printed private content" || ok "doctor prints no capture content or names"
[ "$rc" -eq 0 ] && ok "doctor exits 0 on a healthy vault" || bad "doctor exit $rc on a healthy vault" "$out"
rm "$D/Daily/_capture/2026-01-01--canary00.md"
cp "$F/.claude/settings.json" "$TMP/settings.bak"
printf '{}\n' > "$F/.claude/settings.json"
out=$(bash "$F/.claude/scripts/brain-doctor.sh" 2>&1); rc=$?
[ "$rc" -ne 0 ] && echo "$out" | grep -i "capture hook" | grep -q "FAIL" && ok "doctor fails when the capture hook is not registered" || bad "doctor missed the hook" "$out"
cp "$TMP/settings.bak" "$F/.claude/settings.json"
echo "$out" | grep -i "sync" | grep -qi "local" && ok "doctor treats a vault with no remote as local, not broken" || bad "doctor no-remote" "$out"
git -C "$S" remote set-url origin "$TMP/no-such-remote.git"
CLAUDE_BIN="$TMP/fake-good" bash "$S/.claude/scripts/jobs/nightly.sh" >/dev/null 2>&1
out=$(bash "$S/.claude/scripts/brain-doctor.sh" 2>&1)
echo "$out" | grep -i "sync" | grep -q "FAIL" && ok "doctor reports a failed sync" || bad "doctor missed the failed sync" "$out"
git -C "$S" remote set-url origin "$R"

echo "review follow-ups"
# Exit codes are 0, 1 or 3, whatever the pass returned.
X="$TMP/xvault"; newvault "$X"
CLAUDE_BIN="$TMP/no-such-claude" bash "$X/.claude/scripts/jobs/nightly.sh"; rc=$?
[ "$rc" -eq 1 ] && done_line "$X" nightly | grep -q "rc=1 " && ok "a missing CLI exits 1, as documented" || bad "missing CLI exited $rc" "$(done_line "$X" nightly)"
printf '#!/bin/bash\nexit 7\n' > "$TMP/fake-seven"; chmod +x "$TMP/fake-seven"
CLAUDE_BIN="$TMP/fake-seven" bash "$X/.claude/scripts/jobs/nightly.sh"; rc=$?
[ "$rc" -eq 1 ] && ok "any failed pass exits 1" || bad "pass exit 7 became $rc"
echo 2026-01-01 > "$X/Agent/.last-distill"
out=$(bash "$X/.claude/scripts/brain-doctor.sh" 2>&1)
echo "$out" | grep -i "last nightly" | grep -q FAIL && ok "doctor flags a failed last nightly" || bad "doctor missed a failed nightly" "$out"
git -C "$X" checkout -q -- . 2>/dev/null; rm -f "$X/Agent/.last-distill"

# --global-capture: a settings file it cannot read stops the install before anything is built.
cp "$HOME/.claude/settings.json" "$TMP/user-settings.bak"
printf '{"theme": "dark",}\n' > "$HOME/.claude/settings.json"
"$KIT/install.sh" "$TMP/gcvault" --owner G --tz UTC --global-capture > "$TMP/o" 2>&1; rc=$?
[ "$rc" -ne 0 ] && [ -z "$(ls -A "$TMP/gcvault" 2>/dev/null)" ] && grep -q "settings.json" "$TMP/o" \
  && ok "unreadable ~/.claude/settings.json stops a global-capture install before it builds" || bad "global-capture half install (rc=$rc)" "$(tail -4 "$TMP/o")"
[ "$(cat "$HOME/.claude/settings.json")" = '{"theme": "dark",}' ] && ok "and the user's settings file is untouched" || bad "user settings changed"
cp "$TMP/user-settings.bak" "$HOME/.claude/settings.json"

# Installing into ".", under a parent you cannot write to, and with the usual umask.
mkdir -p "$TMP/dotvault"
(cd "$TMP/dotvault" && "$KIT/install.sh" . --owner Dot --tz UTC > "$TMP/o" 2>&1) && [ -d "$TMP/dotvault/.git" ] && gate "$TMP/dotvault" \
  && ok "install into . works" || bad "install into ." "$(tail -4 "$TMP/o")"
mkdir -p "$TMP/ro/brain"; chmod 555 "$TMP/ro"
"$KIT/install.sh" "$TMP/ro/brain" --owner Ro --tz UTC > "$TMP/o" 2>&1 && [ -d "$TMP/ro/brain/.git" ] \
  && ok "install into an empty folder whose parent is read-only" || bad "read-only parent" "$(tail -4 "$TMP/o")"
chmod 755 "$TMP/ro"
(umask 022; "$KIT/install.sh" "$TMP/umaskvault" --owner U --tz UTC > /dev/null 2>&1)
[ "$(ls -ld "$TMP/umaskvault" | cut -c1-10)" = "drwxr-xr-x" ] && ok "a new vault follows the umask" || bad "vault mode $(ls -ld "$TMP/umaskvault" | cut -c1-10)"
mkdir -p "$TMP/leftover/.claude/tmp" "$TMP/leftover/Agent"; : > "$TMP/leftover/.claude/tmp/install-incomplete"; : > "$TMP/leftover/Agent/soul.md"
out=$("$KIT/install.sh" "$TMP/leftover" --owner L --tz UTC 2>&1); rc=$?
[ "$rc" -ne 0 ] && echo "$out" | grep -q "interrupted" && [ -f "$TMP/leftover/Agent/soul.md" ] \
  && ok "a hard-killed install's leftovers are named, with how to clear them, never deleted" || bad "leftover handling" "$out"

# A pull whose autostash cannot be reapplied leaves conflicts; the job must stop there.
R3="$TMP/r3.git"; git init -q --bare "$R3"
A="$TMP/avault"; newvault "$A"; git -C "$A" remote add origin "$R3"; git -C "$A" push -q origin main 2>/dev/null
git clone -q -b main "$R3" "$TMP/other" 2>/dev/null
echo "a line from the other machine" >> "$TMP/other/Home.md"
git -C "$TMP/other" -c core.hooksPath=/dev/null commit -qam "other machine" && git -C "$TMP/other" push -q origin main 2>/dev/null
echo "a different line typed here" >> "$A/Home.md"
rm -f "$A/.claude/tmp/pass-ran"
CLAUDE_BIN="$TMP/fake-marker" bash "$A/.claude/scripts/jobs/nightly.sh"; rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$A/.claude/tmp/pass-ran" ] && ! git -C "$A" log --format=%s | grep -q "nightly" \
  && ok "a conflict left by the pull stops the job before the pass and the commit" || bad "job ran on a conflicted tree (rc=$rc)"
grep ALERT "$A/.claude/logs/brain-nightly.log" | tail -1 | grep -qi "rebase or merge\|conflict" && ok "and the alert says why" || bad "conflict alert" "$(grep ALERT "$A/.claude/logs/brain-nightly.log" | tail -1)"

# A run skipped because another job holds the lock is a failure, not OK.
mkdir -p "$F/.claude/tmp/brain.lock"; echo $$ > "$F/.claude/tmp/brain.lock/pid"
out=$(BRAIN_LOCK_WAIT=1 CLAUDE_BIN="$TMP/fake-good" bash "$F/.claude/scripts/brain-schedule.sh" run nightly 2>&1); rc=$?
[ "$rc" -ne 0 ] && ! echo "$out" | grep -q "nightly: OK" && echo "$out" | grep -qi "lock" && ok "a run skipped on a held lock says so and exits non-zero" || bad "lock skip (rc=$rc)" "$out"
rm -rf "$F/.claude/tmp/brain.lock"

# A pull that failed but a push that then worked: origin has everything, so exit 0.
git -C "$S" remote set-url origin "$TMP/no-such-remote.git"
printf '#!/bin/bash\ngit remote set-url origin "%s"\nexec "%s"\n' "$R" "$TMP/fake-good" > "$TMP/fake-fixremote"; chmod +x "$TMP/fake-fixremote"
queue_capture "$S" s9
CLAUDE_BIN="$TMP/fake-fixremote" bash "$S/.claude/scripts/jobs/nightly.sh"; rc=$?
[ "$rc" -eq 0 ] && [ "$(git -C "$R" rev-parse main)" = "$(git -C "$S" rev-parse HEAD)" ] && ok "a pull that failed and a push that worked ends in sync, exit 0" || bad "recovered sync exited $rc"
git -C "$S" remote set-url origin "$R"

# A job stopped by a signal mid-commit puts its stamp back.
K="$TMP/kvault"; newvault "$K"
echo 2026-01-01 > "$K/Agent/.last-distill"; git -C "$K" add -A && git -C "$K" commit -q -m "earlier"
printf '#!/bin/bash\nkill -TERM -- -$(ps -o pgid= -p $$ | tr -d " ")\nsleep 5\nexit 0\n' > "$K/.githooks/pre-commit"
CLAUDE_BIN="$TMP/fake-good" perl -e 'setpgrp(0,0); exec @ARGV' bash "$K/.claude/scripts/jobs/nightly.sh"; rc=$?
[ "$rc" -ne 0 ] && [ "$(cat "$K/Agent/.last-distill")" = 2026-01-01 ] && [ "$(git -C "$K" show :Agent/.last-distill)" = 2026-01-01 ] \
  && ok "a job killed during its commit leaves the old stamp on disk and in the index" || bad "killed job (rc=$rc) stamp $(cat "$K/Agent/.last-distill")"
[ ! -d "$K/.claude/tmp/brain.lock" ] && ok "and releases its lock" || bad "lock left behind"

# The doctor never writes, not even git's index.
touch "$S/Home.md"
before=$(cksum < "$(git -C "$S" rev-parse --absolute-git-dir)/index")
bash "$S/.claude/scripts/brain-doctor.sh" > /dev/null 2>&1
[ "$(cksum < "$(git -C "$S" rev-parse --absolute-git-dir)/index")" = "$before" ] && ok "doctor leaves git's index untouched" || bad "doctor rewrote .git/index"

# A non-English git must not break the first push to an empty remote.
E3="$TMP/e3vault"; newvault "$E3"; R4="$TMP/empty4.git"; git init -q --bare "$R4"; git -C "$E3" remote add origin "$R4"
LANG=de_DE.UTF-8 LC_ALL=de_DE.UTF-8 LANGUAGE=de bash "$E3/.claude/scripts/brain-sync.sh" push 2>/dev/null \
  && [ "$(git -C "$R4" rev-parse main 2>/dev/null)" = "$(git -C "$E3" rev-parse HEAD)" ] && ok "first push to an empty remote works in a German locale" || bad "German-locale first push"

# A vault from 0.1 that never edited model-routes takes new defaults.
W2="$TMP/w2vault"; newvault "$W2"; rm -rf "$W2/.claude/kit-defaults"
"$K2/install.sh" --upgrade "$W2" > "$TMP/o" 2>&1
cmp -s "$W2/.claude/scripts/model-routes" "$K2/scripts/model-routes" && ok "an unedited 0.1 model-routes takes new defaults" || bad "unedited 0.1 routes kept stale"

echo
echo "$pass passed, $failed failed"
[ "$failed" -eq 0 ]
