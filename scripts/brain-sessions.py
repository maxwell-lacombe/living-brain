#!/usr/bin/env python3
"""Mine the Claude Code session corpus for PROCESS signal, not content.

The nightly already reads every session for what the owner said: decisions, people,
companies. Nothing reads them for how the work actually went. That gap is why
`Agent/corrections.md` is a biased sample: it holds 44 entries and every one is
an error the agent noticed and chose to log. The errors it did not notice are
in the tape and nowhere else.

This is the deterministic half. It finds candidates cheaply and objectively:
corrections the owner typed, instructions they have had to repeat across sessions, and
tools that fail a lot. The weekly's Job 4c does the judging. Splitting it that
way is the same shape as brain-mail.py extracting and the nightly interpreting,
and it means the expensive model pass reads the highest-signal slices instead
of 400MB of transcript.

Extraction follows the two traps implemented in the capture hook
(hooks/brain-capture.sh):
  1. AskUserQuestion answers are tool_result blocks, not text. Dropping them
     loses the highest-signal turns in the session.
  2. 71.6% of apparent user prose is harness injection. Strip it or the
     repetition detector will "discover" that <system-reminder> recurs a lot.

Usage:
  brain-sessions.py                  # JSON report to stdout
  brain-sessions.py --since 14       # widen the window
  brain-sessions.py --emit           # write Agent/session-signals.md
"""

import argparse
import glob
import json
import math
import os
import re
import sys
import time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import brain_config  # noqa: E402
OWNER = brain_config.get("BRAIN_OWNER") or "Owner"
from collections import Counter, defaultdict
from datetime import datetime, timedelta, timezone

# Harness-injected tags. Mirrors the capture hook's list; if that list grows,
# grow this one in the same edit or the repetition detector starts reporting
# the harness talking to itself as the owner repeating themselves.
NOISE_TAGS = [
    "system-reminder", "task-notification", "local-command-stdout",
    "local-command-stderr", "local-command-caveat",
    "diagnostics", "ci-monitor-event", "preview-annotation-context",
    "command-name", "command-message", "command-args",
]
NOISE_RE = re.compile(
    "|".join(rf"<{t}>.*?</{t}>" for t in NOISE_TAGS), re.DOTALL)
# The general guard, and the reason this file does not rely on the list above
# being complete. A first run once reported `<local-command-caveat>` as
# the single most repeated thing the owner says, because the tag was missing from the
# list. Enumerating harness tags is a losing game: the harness adds them and
# nothing tells us. So a turn whose remaining text still OPENS with a tag is
# treated as noise regardless of whether we know the tag's name.
RESIDUAL_TAG_RE = re.compile(r"^<[a-z][a-z0-9\-]{2,40}>")
# Machine-generated turn bodies that carry no human intent. Terminal pastes are
# genuinely sent by the owner, so they belong in a verbatim capture, but they are not
# the owner saying something and they wreck the repetition detector.
MACHINE_BODY_RE = re.compile(
    r"^\s*(?:\[Image:|<!--\s*attach:|\[Request interrupted|\["
    r"(?:pasted|Pasted) text)", re.IGNORECASE)

# Scrubbing runs before ANY excerpt reaches the vault. Deliberately generic:
# it drops long high-entropy blobs and anything sitting next to a sensitive
# label, rather than enumerating the formats of specific providers. A list of
# known prefixes only protects against the issuers someone thought to list,
# and this file's whole job is handling text nobody has read yet.
LABELLED_RE = re.compile(
    r"(?i)\b(pass(?:word|wd)?|secret|token|api[_\-]?key|credential|bearer|auth)\b"
    r"\s*[:=]?\s*\S{6,}")
BLOB_RE = re.compile(r"\b[A-Za-z0-9_\-\.]{24,}\b")


def looks_random(s):
    """High Shannon entropy over a long unbroken run reads as a secret.

    English words in a 24+ character run sit well under 3.5 bits per character;
    random identifiers sit above it.
    """
    if len(s) < 24:
        return False
    counts = Counter(s)
    n = len(s)
    entropy = -sum((c / n) * math.log2(c / n) for c in counts.values())
    return entropy > 3.5


def scrub(text):
    text = LABELLED_RE.sub("[scrubbed]", text)
    return BLOB_RE.sub(lambda m: "[scrubbed]" if looks_random(m.group()) else m.group(),
                       text)


# Correction markers, anchored near the start of a turn. Anchoring is the whole
# reason this is usable: "no" unanchored matches half the corpus, while a turn
# STARTING with "no," is almost always the owner pushing back. A noisy check is worse
# than no check, because it trains everyone to skim past failures.
CORRECTION_RE = re.compile(
    r"^\W*("
    r"no\b|nope\b|nah\b|wrong\b|incorrect\b|actually\b|"
    r"that'?s (?:not|wrong|incorrect|still)|"
    r"i (?:said|meant|asked|told you)|"
    r"you (?:didn'?t|did not|forgot|missed|broke|keep|already)|"
    r"don'?t |stop |revert|undo|"
    r"why (?:did|are|is|would) you"
    r")", re.IGNORECASE)

STOPWORDS = set("""a an and are as at be but by can could do does for from get go
has have how i if in into is it its just like make me my need not of on or our
so than that the their them then there these they this to up us was we were what
when where which who will with would you your yours am been being had he her him
his more most no now only other out over said same see should some such take
than too use very want way well why also any because before after both each few
here itself let may might must own per since still thing things through
under until while""".split())


def strip_noise(text):
    text = NOISE_RE.sub("", text).strip()
    if RESIDUAL_TAG_RE.match(text) or MACHINE_BODY_RE.match(text):
        return ""
    return text


def is_compact_summary(rec):
    """True for the summary the harness writes when a long session compacts.

    It is a type "user" record flagged isCompactSummary, with no isMeta, and its
    body is Claude's prose about the whole session. the capture hook drops it on
    the same flag; if that test changes, change this one in the
    same edit. Counted as a turn it inflates the owner's turn count, lowers every
    correction rate, and can stand in as a session's first prompt.
    """
    return bool(rec.get("isCompactSummary"))


def user_text(msg):
    """Pull genuine owner prose out of one user record.

    Content is a bare string for typed turns and a list of blocks otherwise.
    The list case is where AskUserQuestion answers hide, as tool_result blocks
    carrying 'The user answered:'. A naive .type=="text" filter drops them, and
    they are the turns where the owner made an actual choice.
    """
    content = msg.get("content")
    if isinstance(content, str):
        return strip_noise(content)
    if not isinstance(content, list):
        return ""
    parts = []
    for block in content:
        if not isinstance(block, dict):
            continue
        if block.get("type") == "text":
            parts.append(block.get("text", ""))
        elif block.get("type") == "tool_result":
            c = block.get("content")
            if isinstance(c, list):
                c = "\n".join(b.get("text", "") for b in c
                              if isinstance(b, dict) and b.get("type") == "text")
            if isinstance(c, str) and "The user answered:" in c:
                parts.append(c)
    return strip_noise("\n".join(parts))


def content_words(text):
    words = re.findall(r"[a-z][a-z0-9'\-]{2,}", text.lower())
    return {w for w in words if w not in STOPWORDS}


def transcript_files():
    """Depth-2 files only.

    Depth 3 is vercel-plugin/skill-injections.jsonl with zero human turns, and
    depth 4 is subagents/, where 'user' turns are prompts Claude wrote to its
    own subagents. Counting either as the owner would be a straightforward way to
    measure the agent talking to itself and call it user friction.
    """
    root = os.path.expanduser("~/.claude/projects")
    return sorted(glob.glob(os.path.join(root, "*", "*.jsonl")))


def scan(since_days):
    cutoff = datetime.now(timezone.utc) - timedelta(days=since_days)
    sessions, turns = [], []
    tool_errors, tool_calls = Counter(), Counter()

    for path in transcript_files():
        try:
            if datetime.fromtimestamp(os.path.getmtime(path), timezone.utc) < cutoff:
                continue
        except OSError:
            continue

        sid = os.path.basename(path)[:-6]
        project, n_user, n_asst, corrections, first_ts = None, 0, 0, [], None
        pending = {}

        try:
            fh = open(path, errors="ignore")
        except OSError:
            continue
        with fh:
            for line in fh:
                try:
                    rec = json.loads(line)
                except (ValueError, TypeError):
                    continue
                if rec.get("isSidechain"):
                    continue
                rtype = rec.get("type")
                if project is None and rec.get("cwd"):
                    project = rec["cwd"]
                if first_ts is None and rec.get("timestamp"):
                    first_ts = rec["timestamp"][:10]

                if rtype == "assistant":
                    n_asst += 1
                    msg = rec.get("message") or {}
                    for block in (msg.get("content") or []):
                        if isinstance(block, dict) and block.get("type") == "tool_use":
                            tool_calls[block.get("name", "?")] += 1
                            pending[block.get("id")] = block.get("name", "?")

                elif rtype == "user":
                    if is_compact_summary(rec):
                        continue
                    msg = rec.get("message") or {}
                    content = msg.get("content") if isinstance(msg, dict) else None
                    # A failed tool's result rides in the NEXT user record and
                    # names only the call id, so map it back through pending.
                    if isinstance(content, list):
                        for block in content:
                            if isinstance(block, dict) and block.get("is_error"):
                                tool_errors[pending.get(
                                    block.get("tool_use_id"), "unknown")] += 1
                    text = user_text(msg) if isinstance(msg, dict) else ""
                    if len(text) < 3:
                        continue
                    n_user += 1
                    turns.append({"session": sid, "project": project, "text": text})
                    if CORRECTION_RE.match(text[:90]):
                        corrections.append(scrub(text)[:200].replace("\n", " "))

        if n_user:
            sessions.append({
                "session": sid, "project": project or "?", "date": first_ts,
                "user_turns": n_user, "assistant_turns": n_asst,
                "corrections": corrections,
                "correction_rate": round(len(corrections) / n_user, 3),
            })
    return sessions, turns, tool_calls, tool_errors


def find_repeats(turns, min_sessions=3):
    """Instructions the owner has had to give in several separate sessions.

    Inverted index first so this compares only messages that already share rare
    vocabulary. Comparing every pair would be O(n^2) over thousands of turns for
    a result dominated by pairs sharing nothing but 'the'.
    """
    # Length is the second boilerplate discriminator, and it is about what the
    # signal means rather than about parsing. A thing the owner has to keep saying is
    # short, because the owner is typing it again by hand. A 900-character structured
    # block recurring across sessions is a skill or slash-command body loading,
    # and reporting it back as "the owner keeps saying this" would send the weekly off
    # to fix a rule that nobody is missing.
    cand = [t for t in turns
            if len(t["text"]) <= 400 and len(content_words(t["text"])) >= 5]
    for t in cand:
        t["_w"] = content_words(t["text"])

    index = defaultdict(list)
    for i, t in enumerate(cand):
        for w in t["_w"]:
            index[w].append(i)
    # A word in almost every turn tells us nothing and makes the buckets huge.
    common = {w for w, ids in index.items() if len(ids) > len(cand) * 0.3}

    seen, groups = set(), []
    for i, t in enumerate(cand):
        if i in seen:
            continue
        neighbours = Counter()
        for w in t["_w"] - common:
            for j in index[w]:
                if j > i:
                    neighbours[j] += 1
        members = [i]
        for j, shared in neighbours.items():
            if j in seen or shared < 3:
                continue
            u, v = t["_w"], cand[j]["_w"]
            if len(u | v) and len(u & v) / len(u | v) >= 0.55:
                members.append(j)
        sess = {cand[m]["session"] for m in members}
        if len(sess) >= min_sessions:
            seen.update(members)
            # Near-identical recurrence is a machine, not a person. Skill bodies,
            # agent prompts and slash-command text get injected verbatim every
            # time they load, so they cluster at ~1.0 similarity; a human asking
            # for the same thing twice words it differently. Without this the
            # detector's loudest finding was the code-review skill's own prompt,
            # reported as something the owner kept saying.
            sim = []
            for a in range(len(members)):
                for b in range(a + 1, len(members)):
                    u, v = cand[members[a]]["_w"], cand[members[b]]["_w"]
                    if u | v:
                        sim.append(len(u & v) / len(u | v))
            if sim and sum(sim) / len(sim) >= 0.9:
                continue
            groups.append({
                "sessions": len(sess),
                "occurrences": len(members),
                "projects": sorted({(cand[m]["project"] or "?").split("/")[-1]
                                    for m in members}),
                "example": scrub(cand[i]["text"])[:200].replace("\n", " "),
            })
    groups.sort(key=lambda g: (-g["sessions"], -g["occurrences"]))
    return groups


# Topic load speed. Before topic packs existed, a session's
# first turn made a median of about 8 sequential vault reads and spent about a
# minute on them before it produced anything, because each note it opened named
# the next one. These are the same numbers, recomputed on every run and split by whether brain-pack.py had put a pack in
# front of the first prompt, so the weekly can see whether the fix is holding.
PRODUCE_TOOLS = {"Write", "Edit", "NotebookEdit", "Agent", "Task", "AskUserQuestion",
                 "Workflow", "Skill"}
HARNESS_TOOLS = {"mcp__ccd_turn__update_plan", "ToolSearch", "mcp__ccd_session__mark_chapter"}
VAULT_TOUCH_RE = re.compile(
    r"Agent/|MOCs/|Projects/|Companies/|People/|Decisions/|Knowledge/|Analysis/|"
    r"Meetings/|Home\.md|Daily/|brain-pack\.py|\.last-distill|fastpath")


def _epoch(stamp):
    return datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()


def _first_turn_load(path):
    """Vault reads, their seconds and characters, from the first prompt until the
    session first produces something (a write, a delegation, a question, or a
    reply over 400 characters). A vault read's cost is the model's gap before it
    plus its own run time: the gap is where the time goes."""
    start = last = None
    packed, done = False, False
    calls, order = {}, []
    with open(path, errors="ignore") as fh:
        for line in fh:
            try:
                rec = json.loads(line)
            except (ValueError, TypeError):
                continue
            if rec.get("isSidechain") or not rec.get("timestamp"):
                continue
            rtype = rec.get("type")
            if start is None:
                if (rtype == "user" and not is_compact_summary(rec)
                        and user_text(rec.get("message") or {})):
                    start = last = _epoch(rec["timestamp"])
                continue
            if rtype == "attachment":
                att = rec.get("attachment") or {}
                if att.get("type") == "hook_additional_context" and "BRAIN PACK:" in json.dumps(att.get("content")):
                    packed = True
                continue
            if done:
                break
            msg = rec.get("message") or {}
            if rtype == "assistant":
                for block in msg.get("content") or []:
                    if not isinstance(block, dict):
                        continue
                    if block.get("type") == "text" and len(block.get("text", "")) > 400:
                        done = True
                    if block.get("type") != "tool_use" or block.get("name") in HARNESS_TOOLS:
                        continue
                    if block.get("name") in PRODUCE_TOOLS:
                        done = True
                        break
                    c = {"at": _epoch(rec["timestamp"]), "res": None, "chars": 0,
                         "vault": bool(VAULT_TOUCH_RE.search(json.dumps(block.get("input") or {})[:3000]))}
                    calls[block.get("id")] = c
                    order.append(c)
                if done:
                    end = _epoch(rec["timestamp"])
                    break
            elif rtype == "user" and isinstance(msg.get("content"), list):
                for block in msg["content"]:
                    if isinstance(block, dict) and block.get("tool_use_id") in calls:
                        c = calls[block["tool_use_id"]]
                        c["res"] = _epoch(rec["timestamp"])
                        body = block.get("content")
                        c["chars"] = len(body) if isinstance(body, str) else len(json.dumps(body or ""))
    if start is None or not done:
        return None
    trips = secs = chars = 0
    prev = start
    for c in order:
        run = (c["res"] or c["at"]) - c["at"]
        if c["vault"]:
            trips += 1
            secs += (c["at"] - prev) + run
            chars += c["chars"]
        prev = max(prev, c["res"] or c["at"])
    return {"packed": packed, "trips": trips, "secs": round(secs), "chars": chars,
            "to_output": round(end - start)}


def topic_load(since_days):
    """First-turn load numbers for this vault's sessions, with and without a pack."""
    vault = brain_config.vault_root()
    proj = os.path.join(os.path.expanduser("~/.claude/projects"), re.sub(r"[^A-Za-z0-9]", "-", vault))
    cutoff = time.time() - since_days * 86400
    runs = []
    for path in glob.glob(os.path.join(proj, "*.jsonl")):
        try:
            if os.path.getmtime(path) < cutoff:
                continue
            r = _first_turn_load(path)
        except OSError:
            continue
        if r and r["to_output"] < 3600:
            runs.append(r)
    out = {}
    for label, grp in (("with_pack", [r for r in runs if r["packed"]]),
                       ("without_pack", [r for r in runs if not r["packed"]])):
        if grp:
            mid = lambda k: sorted(r[k] for r in grp)[len(grp) // 2]
            out[label] = {"sessions": len(grp), "vault_reads": mid("trips"), "vault_seconds": mid("secs"),
                          "vault_chars": mid("chars"), "seconds_to_output": mid("to_output")}
    return out


def build(since_days):
    sessions, turns, tool_calls, tool_errors = scan(since_days)
    repeats = find_repeats(turns)
    friction = sorted([s for s in sessions if s["corrections"]],
                      key=lambda s: -len(s["corrections"]))
    err = []
    for name, n in tool_errors.most_common(8):
        total = tool_calls.get(name, 0)
        err.append({"tool": name, "errors": n, "calls": total,
                    "rate": round(n / total, 3) if total else None})
    return {
        "generated": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC"),
        "window_days": since_days,
        "host": os.uname().nodename,
        "sessions_scanned": len(sessions),
        "owner_turns": len(turns),
        "owner": OWNER,
        "corrections_total": sum(len(s["corrections"]) for s in sessions),
        "friction_sessions": friction[:12],
        "repeated_instructions": repeats[:12],
        "tool_errors": err,
        "topic_load": topic_load(since_days),
    }


def to_markdown(r):
    today = datetime.now().strftime("%Y-%m-%d")
    L = [
        # host and generated are frontmatter rather than prose because the
        # overwrite guard in main() reads them. Parsing them back out of a
        # sentence would break the first time the sentence was reworded.
        "---", "type: agent", f"created: {today}", f"updated: {today}",
        f"host: {r['host']}", f"generated: {r['generated']}",
        "tags: [agent, meta]", "---", "",
        "# session-signals.md", "",
        "**Generated. Do not edit by hand.** `.claude/scripts/brain-sessions.py --emit`",
        "rewrites this file whole, so edits are lost on the next run.", "",
        f"Scanned **{r['sessions_scanned']} sessions** on `{r['host']}` over the last "
        f"{r['window_days']} days: {r['owner_turns']} turns from {r['owner']}, "
        f"**{r['corrections_total']} corrections**. Generated {r['generated']}.", "",
        "This is the objective half of the improvement loop. [[corrections]] holds "
        "errors an agent noticed and logged, which means it can never contain the "
        "ones it did not notice. These come off the tape instead, so they do not "
        "depend on the agent having been self-aware at the time. "
        "[[weekly]] Job 4c reads this file and does the judging.", "",
        "## Instructions the owner has repeated across sessions", "",
    ]
    if r["repeated_instructions"]:
        L += ["Each was said in three or more separate sessions. That is either a "
              "missing rule, a missing default, or an automation candidate.", ""]
        for g in r["repeated_instructions"]:
            L.append(f"- **{g['sessions']} sessions** ({', '.join(g['projects'])}), "
                     f"{g['occurrences']}x: {g['example']}")
    else:
        L.append("None. Nothing recurred across three or more separate sessions.")

    L += ["", "## Sessions where the owner corrected the agent most", ""]
    if r["friction_sessions"]:
        for s in r["friction_sessions"]:
            proj = (s["project"] or "?").split("/")[-1]
            L.append(f"- `{s['session'][:8]}` {s['date']} **{proj}**, "
                     f"{len(s['corrections'])}/{s['user_turns']} turns "
                     f"(rate {s['correction_rate']})")
            for c in s["corrections"][:4]:
                L.append(f"    - {c}")
    else:
        L.append("None.")

    L += ["", "## Tool failures", ""]
    if r["tool_errors"]:
        for e in r["tool_errors"]:
            rate = f", {int(e['rate'] * 100)}% of calls" if e["rate"] else ""
            L.append(f"- `{e['tool']}` {e['errors']} errors of {e['calls']} calls{rate}")
    else:
        L.append("None.")

    L += ["", "## Topic load speed, first turns", "",
          "Medians over this vault's sessions in the window. Compare the with-pack "
          "and without-pack rows: a pack should cut vault reads and seconds to the "
          "first output.", ""]
    tl = r.get("topic_load") or {}
    for label, name in (("with_pack", "With a pack at the first prompt"),
                        ("without_pack", "Without one")):
        g = tl.get(label)
        if g:
            L.append(f"- **{name}** ({g['sessions']} sessions): {g['vault_reads']} vault reads, "
                     f"{g['vault_seconds']}s on them, {g['vault_chars']:,} characters, "
                     f"{g['seconds_to_output']}s to the first output")
    if not tl:
        L.append("No first turns in the window.")

    L += ["", "## Links", "",
          "- [[weekly]] Job 4c reads this file and proposes machinery changes",
          "- [[corrections]] the self-reported ledger this exists to correct for",
          "- [[capabilities]] the register this file's generator is proven in", ""]
    return "\n".join(L)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--since", type=int, default=7)
    ap.add_argument("--emit", action="store_true")
    args = ap.parse_args()

    t0 = time.time()
    report = build(args.since)
    report["scan_seconds"] = round(time.time() - t0, 1)

    if args.emit:
        # Derive the vault from this script's location, never a pinned path.
        vault = brain_config.vault_root()
        out = os.path.join(vault, "Agent", "session-signals.md")

        # Refuse to clobber a fresher digest written by a different machine.
        #
        # Only the machine the owner works on sees them working. A server's
        # transcripts are its own scheduled runs, so a scan there measures the
        # brain talking to itself and would report, accurately and uselessly,
        # that the owner never corrects anything. A comment saying "run this on
        # the workstation" is easy to miss; this is the part that survives.
        if os.path.exists(out):
            prior_host, prior_gen = None, None
            with open(out, errors="ignore") as fh:
                for line in fh:
                    if line.startswith("host: "):
                        prior_host = line[6:].strip()
                    elif line.startswith("generated: "):
                        prior_gen = line[11:].strip()
                    elif line.startswith("# "):
                        break
            if prior_host and prior_host != report["host"]:
                age_days = None
                try:
                    prior_dt = datetime.strptime(
                        prior_gen, "%Y-%m-%d %H:%M UTC").replace(tzinfo=timezone.utc)
                    age_days = (datetime.now(timezone.utc) - prior_dt).days
                except (ValueError, TypeError):
                    pass
                if age_days is not None and age_days < 10:
                    print(f"refusing to overwrite: {out} was written {age_days}d ago "
                          f"by {prior_host}, and this is {report['host']}. "
                          f"Only the machine the owner works on has real signal.",
                          file=sys.stderr)
                    return 1

        with open(out, "w") as fh:
            fh.write(to_markdown(report))
        print(f"wrote {out} ({report['sessions_scanned']} sessions, "
              f"{report['scan_seconds']}s)")
    else:
        json.dump(report, sys.stdout, indent=2)
        print()
    return 0


if __name__ == "__main__":
    sys.exit(main() or 0)
