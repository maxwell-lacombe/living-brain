#!/usr/bin/env python3
"""Run the real capture hook on a transcript built here, and check what it wrote.

Why this exists. `.claude/hooks/brain-capture.sh` must never fail loudly, so a
mistake in its jq filter raises nothing: every session just stops being
captured and nobody is told. The gate's syntax check reads .claude/scripts and
.githooks, not .claude/hooks, and `bash -n` could not see inside the jq program
anyway. This is the check that notices.

What it proves, by sending one record of each kind through the hook the way the
harness does (a JSON line on stdin naming a transcript):
  - typed prose, a queued interjection and a message carrying a harness tag
    each become an owner block (headed with BRAIN_OWNER), with the tag stripped;
  - an AskUserQuestion answer becomes a decision block;
  - assistant text becomes a Claude block;
  - a meta record, a plain tool result, a system record and a COMPACTION
    SUMMARY produce nothing. A summary is Claude's prose about the session,
    filed as a type "user" record with isCompactSummary and no isMeta. Emitted
    as your words, it once dominated the human text of long sessions;
  - a session whose only "user" record is a summary writes no capture at all;
  - brain-sessions.py, which mirrors the hook, does not count a summary as a
    turn from the owner.

Nothing touches the brain. BRAIN_CAPTURE_VAULT points the hook at a throwaway folder,
and HOME points the miner at a throwaway transcript root.

This is a proof in Agent/capabilities.md, so gate check 17 runs it on every
commit. Exit 0 means the contract in Agent/capture.md holds. Without jq the
hook bails by design, so this says so and exits 0 rather than fail a machine
the hook cannot run on.

Usage:
  brain-capture-selftest.py                 # the live hook and miner
  brain-capture-selftest.py HOOK [MINER]    # an edited copy, before it goes live

Use the second form when changing the hook. The live file is in force for the
next session that ends, on any project, and a mistake in it is silent. Copy it,
edit the copy, pass this, then replace the live file.
"""

import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
# Installed: <vault>/.claude/scripts/ beside <vault>/.claude/hooks/. In the kit
# repo: scripts/ with hooks/ inside it.
HOOK = os.path.normpath(os.path.join(HERE, "..", "hooks", "brain-capture.sh"))
if not os.path.isfile(HOOK):
    HOOK = os.path.join(HERE, "hooks", "brain-capture.sh")
MINER = os.path.join(HERE, "brain-sessions.py")
REDACT = os.path.join(HERE, "brain_redact.py")
if len(sys.argv) > 1:
    HOOK = os.path.abspath(sys.argv[1])
if len(sys.argv) > 2:
    MINER = os.path.abspath(sys.argv[2])

# Joined from two pieces on purpose. The hook finds a decision by this phrase
# inside a tool result, so a file that spells it out whole is swept into the
# capture of any session that reads the file.
ANSWERED = "The user " + "answered:"
OPENER = "This session is being continued from a previous conversation"


def user(content, **flags):
    return dict({"type": "user", "message": {"role": "user", "content": content}}, **flags)


def assistant(*blocks):
    return {"type": "assistant", "message": {"role": "assistant", "content": list(blocks)}}


def text(t):
    return {"type": "text", "text": t}


def result(t):
    return {"type": "tool_result", "tool_use_id": "toolu_fixture", "content": t}


# The summary restates a tool result, as real ones do. That is the second
# reason it must not reach a capture: the hook drops tool output on purpose.
SUMMARY = user(OPENER + " that ran out of context. FIXTURE-SUMMARY, which"
               " restates FIXTURE-TOOLRESULT.",
               isCompactSummary=True, isVisibleInTranscriptOnly=True)

FULL = [
    user("FIXTURE-TYPED first message"),
    user("<local-command-caveat>FIXTURE-META</local-command-caveat>", isMeta=True),
    assistant(text("FIXTURE-CLAUDE-ONE reply"),
              {"type": "tool_use", "id": "toolu_fixture", "name": "Read", "input": {}}),
    user([result("FIXTURE-TOOLRESULT file contents")]),
    user([result(ANSWERED + ' "FIXTURE-DECISION"')]),
    {"type": "attachment",
     "attachment": {"type": "queued_command", "origin": {"kind": "human"},
                    "prompt": "FIXTURE-QUEUED interjection"}},
    {"type": "system", "subtype": "compact_boundary", "content": "FIXTURE-BOUNDARY"},
    SUMMARY,
    user("<system-reminder>FIXTURE-REMINDER</system-reminder>FIXTURE-AFTER message"),
    assistant(text("FIXTURE-CLAUDE-TWO reply")),
]
# A non-default owner name, so the test proves the hook reads brain.conf rather
# than a hardcoded heading.
OWNER = "Sam Tester"
HEADINGS = [f"### {OWNER}", "### Claude", f"### {OWNER} (decision)", f"### {OWNER}",
            f"### {OWNER}", "### Claude"]
KEPT = ["FIXTURE-TYPED", "FIXTURE-CLAUDE-ONE", "FIXTURE-DECISION", "FIXTURE-QUEUED",
        "FIXTURE-AFTER", "FIXTURE-CLAUDE-TWO"]
DROPPED = ["FIXTURE-META", "FIXTURE-TOOLRESULT", "FIXTURE-BOUNDARY", "FIXTURE-SUMMARY",
           "FIXTURE-REMINDER", OPENER]
# Owner turns the miner should count in FULL: the typed message, the
# decision and the message after the summary. It does not read queued
# attachments, and before the fix it counted the summary as a fourth.
MINER_TURNS = 3

SUMMARY_ONLY = [SUMMARY, assistant(text("FIXTURE-CLAUDE reply after a summary"))]


def write_transcript(path, records):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh:
        for rec in records:
            fh.write(json.dumps(rec) + "\n")


def run_hook(vault, transcript, session):
    """Invoke the hook as the harness does. Returns its exit code and the
    captures it wrote for this session."""
    payload = json.dumps({"transcript_path": transcript, "session_id": session,
                          "cwd": "/selftest"})
    proc = subprocess.run(["bash", HOOK], input=payload, text=True,
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                          env={k: v for k, v in dict(os.environ, BRAIN_CAPTURE_VAULT=vault).items()
                               if k != "BRAIN_NO_CAPTURE"}, timeout=60)
    written = glob.glob(os.path.join(vault, "Daily", "_capture", f"*--{session[:8]}.md"))
    return proc.returncode, written


def main():
    if not os.path.isfile(HOOK):
        print(f"capture selftest: FAIL, hook missing at {HOOK}", file=sys.stderr)
        return 1
    if shutil.which("jq") is None:
        print("capture selftest: skipped, no jq here (the hook bails without it)")
        return 0
    if subprocess.run(["bash", "-n", HOOK], capture_output=True).returncode != 0:
        print("capture selftest: FAIL, the hook does not parse (bash -n)", file=sys.stderr)
        return 1

    problems = []
    tmp = tempfile.mkdtemp(prefix="brain-capture-selftest-")
    try:
        vault = os.path.join(tmp, "vault")
        os.makedirs(os.path.join(vault, ".claude", "scripts"))
        # The hook only runs inside something shaped like a vault, and reads
        # the owner name from brain.conf.
        os.makedirs(os.path.join(vault, "Agent"))
        with open(os.path.join(vault, ".claude", "brain.conf"), "w") as fh:
            fh.write(f'BRAIN_OWNER="{OWNER}"\nBRAIN_TZ="UTC"\n')
        # The redactor rides along so the hook runs its whole path. Nothing
        # else is copied, so the hook's session-signals refresh finds no script
        # in the throwaway vault and does nothing.
        if os.path.isfile(REDACT):
            shutil.copy(REDACT, os.path.join(vault, ".claude", "scripts"))
        else:
            problems.append(f"the redactor is missing at {REDACT}; captures would be written unredacted")

        # 1. One record of each kind.
        full = os.path.join(tmp, "full.jsonl")
        write_transcript(full, FULL)
        code, written = run_hook(vault, full, "fullcase-selftest")
        if code != 0:
            problems.append(f"the hook exited {code}; it must always exit 0")
        if len(written) != 1:
            problems.append(f"expected one capture for the full transcript, found {len(written)}"
                            " (an empty result usually means the jq filter no longer parses)")
        else:
            body = open(written[0]).read()
            got = re.findall(r"(?m)^### (?:" + re.escape(OWNER) + r"(?: \(decision\))?|Claude)$", body)
            if got != HEADINGS:
                problems.append(f"headings were {got}, expected {HEADINGS}")
            for marker in KEPT:
                if marker not in body:
                    problems.append(f"lost from the capture: {marker}")
            for marker in DROPPED:
                if marker in body:
                    problems.append(f"reached the capture and must not: {marker}")
            for field in ("distilled: false", "session: fullcase-selftest", "type: capture"):
                if field not in body.split("\n---", 1)[0]:
                    problems.append(f"frontmatter is missing '{field}'")

        # 2. A summary is not input from you, so it cannot make a session
        #    worth capturing on its own.
        only = os.path.join(tmp, "summary-only.jsonl")
        write_transcript(only, SUMMARY_ONLY)
        code, written = run_hook(vault, only, "sumonly0-selftest")
        if code != 0:
            problems.append(f"the hook exited {code} on the summary-only transcript")
        if written:
            problems.append("a session whose only user record is a compaction summary was captured")

        # 3. The miner mirrors the hook. Point it at a transcript root that
        #    holds the full transcript and nothing else.
        home = os.path.join(tmp, "home")
        write_transcript(os.path.join(home, ".claude", "projects", "selftest", "fullcase.jsonl"),
                         FULL)
        proc = subprocess.run([sys.executable, MINER, "--since", "1"], capture_output=True,
                              text=True, env=dict(os.environ, HOME=home), timeout=60)
        try:
            report = json.loads(proc.stdout)
            if report.get("sessions_scanned") != 1 or report.get("owner_turns") != MINER_TURNS:
                problems.append(
                    f"brain-sessions.py counted {report.get('owner_turns')} owner turns in "
                    f"{report.get('sessions_scanned')} session(s), expected {MINER_TURNS} in 1 "
                    "(4 means it counts the compaction summary)")
        except ValueError:
            problems.append("brain-sessions.py printed no JSON report: "
                            + proc.stderr.strip()[-200:])
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    if problems:
        print("capture selftest: FAIL", file=sys.stderr)
        for p in problems:
            print("  - " + p, file=sys.stderr)
        return 1
    print(f"capture selftest: ok ({len(HEADINGS)} blocks in order, compaction summary dropped, "
          f"summary-only session skipped, miner counts {MINER_TURNS} turns)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
