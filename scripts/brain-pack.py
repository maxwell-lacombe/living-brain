#!/usr/bin/env python3
"""
brain-pack.py: load a topic in one call instead of walking to it.

Measured on a real vault: before the model had its context it made a median 8
sequential vault reads (p90 15), taking 62s (p90 265s). Each read returned in
about a second. The time was the model deciding what to open next, because every
note it opened named the next one. The cost was the chain, not the reading.

A pack breaks the chain. One block carries what a session otherwise discovers hop
by hop: the hub's current state, its open loops and decisions, and a map of every
linked note with its exact path and one line saying what it is. Everything the
model needs next is known after one call, so it can be opened in one parallel
turn.

Assembled live on every call, in well under a second, so nothing is stored,
nothing syncs between machines and nothing goes stale. What does need
precomputing is judgment: each hub's `## Current state` and each note's
`summary:` line. The nightly writes those into the notes themselves (distill.md
step 2), which keeps them visible and versioned like everything else.

Output is data, never instructions. Hooks may inject facts, never advisory prose
or imperatives, so a pack is a map and nothing else.

Usage:
  brain-pack.py "Some Hub"        one topic: a note name or alias
  brain-pack.py --query "<text>"  what the vault holds for the text's words: packs
                                  for the topics it names, at most two, then a
                                  coverage block (every note, capture, daily note and
                                  agent file, by whole word, with the terms in no file
                                  named), then the nearest notes by the link graph
  brain-pack.py --list            the topics the prompt hook can recognise
  brain-pack.py --core            the session-start card (SessionStart hook)
  brain-pack.py --hook            UserPromptSubmit hook: hook JSON on stdin
  brain-pack.py --audit           hubs whose Current state is missing or over cap
  brain-pack.py --selftest        exit 0 if packs, the core card and the hook work
"""

import argparse
import importlib.util
import json
import os
import re
import subprocess
import sys
import time
from collections import Counter
from datetime import date, datetime, timedelta

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import brain_config  # noqa: E402

VAULT = brain_config.vault_root()
OWNER = brain_config.get("BRAIN_OWNER", VAULT) or "Owner"

# Claude Code caps a hook's injected text at 10,000 characters; past that it saves
# the text to a file and hands Claude a path it is not told to read. So a pack
# that runs over the cap is not truncated, it is lost. Stay under it with room.
PACK_CAP = 9000
CORE_CAP = 6000
# The one section a pack quotes in full. The Project template already says
# "Update this, do not append to it"; the cap is what makes that checkable.
# An owner hub's "Right now" left alone grows into a log with months of history,
# which is no longer right now.
STATE_CAP = 2500
STATE_HEADINGS = ("Current state", "Right now", "Now")
HUB_SIZE_WARN = 60000
MAX_PACKS = 2
SMALL_NOTE = 4000     # a note this short is its own state; quoted whole
LEAD_CAP = 3500       # how much of the best match a no-topic map quotes

STATE_DIR = os.path.expanduser("~/.claude/brain-pack-state")
LOG = os.path.expanduser("~/.claude/brain-pack.log")

# Notes the hook never loads by name. The owner's hub is the live picture, which
# the core card already carries at session start; Todo is a ledger every topic
# draws from.
NOT_TOPICS = {OWNER.lower(), "todo", "home"}
# Folders whose notes are machinery or raw material. They never appear in a map.
MAP_SKIP = {"Agent", "Daily", "Templates", "."}
MAP_ORDER = ["Projects", "Analysis", "Meetings", "Knowledge", "People",
             "Companies", "MOCs", "Attachments"]
KIND_RANK = {"hub": 0, "project": 1, "person": 2, "company": 3}

FM_RE = re.compile(r"\A---\n(.*?)\n---\n?", re.S)
# The closing tag carries the id too (`</pasted_content id="3416">`), and a
# block cut off mid-paste has none, so an unclosed one runs to the end.
PASTED_RE = re.compile(r"<pasted_content\b[^>]*>.*?(?:</pasted_content\b[^>]*>|\Z)", re.S)
TAG_RE = re.compile(r"<([a-z][a-z0-9_\-]{2,40})\b[^>]*>.*?</\1>", re.S)
LINK_TXT_RE = re.compile(r"\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\|([^\]]*))?\]\]")


# ---------------------------------------------------------------- note parsing

def frontmatter(text):
    m = FM_RE.match(text)
    return m.group(1) if m else ""


def field(fm, key):
    m = re.search(rf"^{key}:[ \t]*(.*)$", fm, re.M)
    return m.group(1).strip().strip('"').strip("'") if m else ""


def list_field(fm, key):
    """A YAML list in either form, `[a, b]` or one `- a` per line."""
    m = re.search(rf"^{key}:[ \t]*(.*)$", fm, re.M)
    if not m:
        return []
    inline = m.group(1).strip()
    if inline.startswith("["):
        return [x.strip().strip('"').strip("'") for x in inline.strip("[]").split(",") if x.strip()]
    if inline:
        return [inline.strip('"').strip("'")]
    items = []
    for line in fm[m.end():].splitlines()[1:] if fm[m.end():].startswith("\n") else fm[m.end():].splitlines():
        s = line.strip()
        if s.startswith("- "):
            items.append(s[2:].strip().strip('"').strip("'"))
        elif s:
            break
    return items


def plain(s):
    s = LINK_TXT_RE.sub(lambda m: m.group(2) or m.group(1), s)
    s = re.sub(r"\*\*|__|`", "", s)
    return re.sub(r"\s+", " ", s).strip()


def one_liner(body, limit=170):
    """What a note is, in one line, without opening it.

    `summary:` first, which the nightly writes; then Analysis notes' own
    `conclusion:`; then the Project template's one-line blockquote; then the
    first sentence of prose. Without it only notes with a `conclusion:` carried a
    line like this, so the model had to open a note to learn whether
    it needed it, and that is one of the hops a pack exists to remove.
    """
    fm = frontmatter(body)
    for key in ("summary", "conclusion", "description"):
        v = field(fm, key)
        if v:
            return clip(plain(v), limit)
    text = FM_RE.sub("", body)
    for line in text.splitlines():
        s = line.strip()
        if not s or s.startswith(("#", "Parent:", "|", "```", "!", "---", "<")):
            continue
        if re.match(r"^[-*] |^\d+\. ", s) and not s.startswith(">"):
            continue
        s = plain(s.lstrip(">").strip())
        if len(s) < 12:
            continue
        first = re.split(r"(?<=[.!?])\s", s)[0]
        return clip(first, limit)
    return ""


def clip(s, n):
    return s if len(s) <= n else s[: n - 1].rstrip() + "…"


def section(body, heading):
    m = re.search(rf"^## {re.escape(heading)}\b.*$", body, re.M)
    if not m:
        return None
    rest = body[m.end():]
    nxt = re.search(r"^## ", rest, re.M)
    return body[m.start(): m.end() + (nxt.start() if nxt else len(rest))].strip()


def state_section(body):
    """The hub's current state, quoted whole up to the cap, flagged past it."""
    for h in STATE_HEADINGS:
        s = section(body, h)
        if s:
            if len(s) <= STATE_CAP:
                return s, len(s)
            cut = s[:STATE_CAP].rsplit("\n", 1)[0]
            return (cut + f"\n[{h} runs {len(s):,} characters, over the {STATE_CAP:,} cap; "
                    "the rest is in the hub]"), len(s)
    return None, 0


# ---------------------------------------------------------------- the registry

_DICT = None


def common_word(w):
    """True for an ordinary English word, which must then match in its own case.

    People type in lower case, so a hub named for a real word still matches
    loosely: a project's own name means the project far more often than the
    dictionary word. A company or person does not get that benefit: ordinary
    words like "budget" or "report" turn up in sentences about other things
    all the time.
    """
    global _DICT
    if _DICT is None:
        try:
            with open("/usr/share/dict/words") as f:
                _DICT = {l.strip().lower() for l in f}
        except OSError:
            _DICT = set()
    w = w.lower()
    return not _DICT or w in _DICT or (w.endswith("s") and w[:-1] in _DICT)


def _head(path, n=4000):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read(n)
    except OSError:
        return ""


def registry():
    """Every note the prompt hook may load by name, and the names it answers to.

    Cheap on purpose: frontmatter only, no bodies. The hook runs on every prompt
    in every vault session, and most prompts name no topic at all.
    """
    topics = []
    for top in ("MOCs", "Projects", "People", "Companies"):
        for root, dirs, files in os.walk(os.path.join(VAULT, top)):
            for fn in sorted(files):
                if not fn.endswith(".md"):
                    continue
                path = os.path.join(root, fn)
                name = fn[:-3]
                if name.lower() in NOT_TOPICS:
                    continue
                fm = frontmatter(_head(path))
                parent = os.path.basename(root)
                if top == "MOCs" or name == parent:
                    kind = "hub"
                elif top == "Projects":
                    if field(fm, "status") != "active":
                        continue
                    kind = "project"
                elif top == "People":
                    kind = "person"
                else:
                    kind = "company"
                # Hubs and projects match loosely (any case); a company or person
                # named for an ordinary single word matches in its own case only.
                loose = kind in ("hub", "project") or " " in name or not common_word(name)
                names = [(name, loose)]
                res = [re.compile(_pattern(name), re.I if loose else 0)]
                for a in list_field(fm, "aliases"):
                    names.append((a, True))
                    res.append(re.compile(_pattern(a), re.I))
                rel = os.path.relpath(path, VAULT)
                topics.append({"name": name, "kind": kind, "names": names, "res": res, "path": rel,
                               "moc": top == "MOCs", "top": kind == "hub" or rel.count(os.sep) == 1})
    return topics


def _pattern(name):
    words = [re.escape(w) for w in name.split()]
    return r"(?<![\w-])" + r"[\s-]+".join(words) + r"(?:'s)?(?![\w-])"


def match_topics(text, topics):
    """The topics a message names, best first.

    Harness tags are stripped first, and pasted blocks for people and companies:
    a pasted article or email that names someone is not a question about them.
    """
    full = TAG_RE.sub(" ", text or "")
    bare = PASTED_RE.sub(" ", full)
    hits = {}
    for t in topics:
        # A paste is often the owner's own notes on their own project, so hubs and
        # projects still count inside one. People and companies do not: an
        # email thread or an article names a dozen of them in passing.
        scope = full if t["kind"] in ("hub", "project") else bare
        for rx in t["res"]:
            m = rx.search(scope)
            if m:
                prev = hits.get(t["name"])
                if prev is None or m.start() < prev[1]:
                    hits[t["name"]] = (KIND_RANK[t["kind"]], m.start(), t)
    found = [h[2] for h in sorted(hits.values(), key=lambda h: (h[0], h[1]))]
    # An area MOC is the broadest pack there is. Named alongside anything more
    # specific it is the wrong one: "my github setup" is about the setup note,
    # and a project hub already carries its own area.
    if any(not t["moc"] for t in found):
        found = [t for t in found if not t["moc"]]
    return found


# ---------------------------------------------------------------- the pack

def _graph():
    spec = importlib.util.spec_from_file_location(
        "brain_graph", os.path.join(HERE, "brain-graph.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class Index:
    _cached = None

    @classmethod
    def get(cls):
        if cls._cached is None:
            g = _graph()
            notes, out_l, in_l = g.build_index()
            cls._cached = (g, notes, out_l, in_l)
        return cls._cached


def resolve(topic, topics=None):
    """A topic name to an index key: exact note name, then alias, then
    a unique partial match. None when nothing or too much matches."""
    g, notes, _, _ = Index.get()
    t = topic.strip().lower()
    if t in notes:
        return t
    for x in topics if topics is not None else registry():
        if any(n.lower() == t for n, _ in x["names"]) or any(rx.fullmatch(topic.strip()) for rx in x["res"]):
            return x["name"].lower()
    partial = [k for k in notes if t in k and notes[k]["folder"] not in MAP_SKIP]
    return partial[0] if len(partial) == 1 else None


def _rel(note):
    return os.path.relpath(note["path"], VAULT)


def _updated(note):
    return field(frontmatter(note["body"]), "updated")


def _todo_loops(notes, name):
    todo = notes.get("todo")
    if not todo:
        return []
    out = []
    for line in todo["body"].splitlines():
        if line.startswith("- [ ]") and re.search(r"\[\[" + re.escape(name) + r"(\]\]|\||#)", line):
            m = re.search(r"\*\*(.+?)\*\*", line)
            title = m.group(1) if m and len(m.group(1)) >= 25 else line[6:]
            out.append(clip(plain(title), 160))
    return out


def _next_actions(body):
    for h in ("Next actions", "Todo"):
        s = section(body, h)
        if s:
            return [clip(plain(l[6:]), 150) for l in s.splitlines() if l.startswith("- [ ]") and len(l) > 7]
    return []


def _triggers(notes, name):
    trig = notes.get("triggers")
    if not trig:
        return []
    ledger = trig["body"].split("# Live ledger", 1)[-1]
    out = []
    for block in ledger.split("\n## ")[1:]:
        if "\nstatus: open" in block and name.lower() in block.lower():
            out.append(clip(block.split("\n", 1)[0].strip(), 150))
    return out


def _deadlines(body, horizon_days=None):
    s = section(body, "Deadlines")
    if not s:
        return []
    today = date.today().isoformat()
    end = (date.today() + timedelta(days=horizon_days)).isoformat() if horizon_days else "9999"
    rows = []
    for line in s.splitlines():
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) >= 2 and re.match(r"\d{4}-\d{2}-\d{2}", cells[0]):
            d = cells[0][:10]
            status = cells[2].lower() if len(cells) > 2 else ""
            if today <= d <= end and status not in ("done", "submitted", "cancelled"):
                rows.append((cells[0], plain(cells[1])))
    return rows


def _headings(body, n=6):
    out = []
    for i, line in enumerate(body.splitlines(), 1):
        if line.startswith("## "):
            out.append(f"L{i} {clip(line[3:].strip(), 38)}")
            if len(out) == n:
                break
    return out


def build_pack(key, cap=PACK_CAP):
    g, notes, out_l, in_l = Index.get()
    hub = notes[key]
    body = hub["body"]
    fm = frontmatter(body)
    nb = (out_l[key] | in_l[key]) - {key}
    kind = field(fm, "type") or hub["folder"].lower()
    status = field(fm, "status")
    head = [f"BRAIN PACK: {hub['name']}",
            f"Hub: {_rel(hub)} · {kind}{', ' + status if status else ''} · updated "
            f"{field(fm, 'updated') or 'unknown'} · {len(nb)} linked notes"]
    what = one_liner(body)
    if what:
        head.append(f"What it is: {what}")
    parts = ["\n".join(head)]

    state, _ = state_section(body)
    text_only = FM_RE.sub("", body).strip()
    if state:
        parts.append(state)
    elif len(text_only) <= SMALL_NOTE:
        # People, companies and decisions carry no Current state, and are short
        # enough that the note itself is the state. Without this a person's pack
        # held everything about them except what their own note says.
        parts.append("## The note\n" + text_only)
    else:
        for h in ("Objective", "The thesis", "What it is"):
            s = section(body, h)
            if s:
                parts.append(clip(s, 1200) + "\n[no Current state section; first section shown]")
                break

    dl = _deadlines(body)
    if dl:
        parts.append("## Upcoming deadlines\n" + "\n".join(f"- {d} · {item}" for d, item in dl[:6]))

    loops = _todo_loops(notes, hub["name"])
    # Todo is the list the nightly keeps current. A hub's own Next actions are
    # often weeks old, so they fill in only when Todo has little on the topic.
    acts = _next_actions(body)[:max(0, 5 - len(loops))] if len(loops) < 3 else []
    if loops or acts:
        lines = [f"- {l}" for l in loops[:8]]
        if len(loops) > 8:
            lines.append(f"- and {len(loops) - 8} more in Todo")
        lines += [f"- (hub) {a}" for a in acts]
        parts.append(f"## Open loops ({len(loops)} in Todo)\n" + "\n".join(lines))

    trig = _triggers(notes, hub["name"])
    if trig:
        parts.append("## Open triggers\n" + "\n".join(f"- {t}" for t in trig[:4]))

    decs = sorted((k for k in nb if notes[k]["folder"] == "Decisions"),
                  key=lambda k: notes[k]["name"], reverse=True)
    if decs:
        lines = [f"- {notes[k]['name']}" for k in decs[:8]]
        if len(decs) > 8:
            lines.append(f"- and {len(decs) - 8} older")
        parts.append(f"## Decisions ({len(decs)}, newest first)\n" + "\n".join(lines))

    rest = [k for k in nb if notes[k]["folder"] not in MAP_SKIP | {"Decisions"}
            and k not in NOT_TOPICS]
    rest.sort(key=lambda k: (MAP_ORDER.index(notes[k]["folder"]) if notes[k]["folder"] in MAP_ORDER else 99,
                             _updated(notes[k]) == "", [-ord(c) for c in _updated(notes[k])], notes[k]["name"]))
    week = (date.today() - timedelta(days=7)).isoformat()
    recent = sorted((k for k in rest + decs if _updated(notes[k]) >= week),
                    key=lambda k: _updated(notes[k]), reverse=True)
    if recent:
        parts.append(f"## Updated since {week}\n" + "; ".join(
            f"{clip(notes[k]['name'], 60)} ({_updated(notes[k])[5:]})" for k in recent[:8])
            + (f"; and {len(recent) - 8} more" if len(recent) > 8 else ""))

    big = [k for k in [key] + rest if len(notes[k]["body"]) > 30000][:5]
    big_part = ""
    if big:
        big_part = "## Large notes by section (line numbers for a Read offset)\n" + "\n".join(
            f"- {notes[k]['name']} ({len(notes[k]['body']) // 1000}KB): " + "; ".join(_headings(notes[k]["body"]))
            for k in big)

    fixed = "\n\n".join(parts)
    room = cap - len(fixed) - len(big_part) - 120
    lines, shown = [], 0
    for k in rest:
        n = notes[k]
        upd = _updated(n)
        line = (f"- {_rel(n)} ({max(1, len(n['body']) // 1000)}KB{', ' + upd[5:] if upd else ''}): "
                f"{one_liner(n['body'], 130)}")
        if room - len(line) - 1 < 0:
            break
        lines.append(line)
        room -= len(line) + 1
        shown += 1
    if rest:
        tail = rest[shown:]
        more = ""
        if tail:
            names = "; ".join(notes[k]["name"] for k in tail)
            more = "\n- not shown: " + clip(names, max(80, room + 60))
        parts.append(f"## Map ({len(rest)} linked notes, exact paths)\n" + "\n".join(lines) + more)
    if big_part:
        parts.append(big_part)

    text = "\n\n".join(parts)
    if len(text) > cap:
        text = text[:cap - 30].rsplit("\n", 1)[0] + "\n[pack trimmed at its cap]"
    return text


def nearest(text, cap=PACK_CAP):
    """No topic named: the closest notes by the link graph, as a map, led by the
    best match's own text. A map alone would cost the caller a read for every
    such answer, so the best match is quoted."""
    g, notes, out_l, in_l = Index.get()
    terms = g.terms_of(text)
    seeds = g.seed(notes, terms, 6) if terms else []
    if not seeds:
        return ""
    dist, reached = g.expand(seeds, out_l, in_l, 1)
    order = sorted(dist.items(), key=lambda kv: (kv[1], -len(reached[kv[0]]), kv[0]))
    lines = ["BRAIN MAP: no topic named; nearest notes by the link graph",
             "Seeds: " + "; ".join(notes[k]["name"] for k in seeds)]
    top = notes[seeds[0]]
    lead = FM_RE.sub("", top["body"]).strip()
    if len(lead) > LEAD_CAP:
        lead = lead[:LEAD_CAP].rsplit("\n", 1)[0] + "\n[...truncated; the rest is in the note]"
    lines.append(f"\n## Best match: {_rel(top)}\n{lead}\n\n## Map")
    used = sum(len(l) for l in lines)
    for k, d in order:
        n = notes[k]
        if n["folder"] in MAP_SKIP or k in NOT_TOPICS:
            continue
        line = f"- {_rel(n)} ({max(1, len(n['body']) // 1000)}KB, {'seed' if d == 0 else 'one hop'}): {one_liner(n['body'], 130)}"
        if used + len(line) > cap - 50:
            break
        lines.append(line)
        used += len(line) + 1
    return "\n".join(lines)


def packs_for(text, topics, skip=(), cap=PACK_CAP):
    chosen = [t for t in match_topics(text, topics) if t["name"] not in skip][:MAX_PACKS]
    if not chosen:
        return [], ""
    each = cap // len(chosen) - 40
    out = []
    for t in chosen:
        key = t["name"].lower()
        _, notes, _, _ = Index.get()
        if key in notes:
            out.append(build_pack(key, each))
    return [t["name"] for t in chosen], "\n\n".join(out)


# ---------------------------------------------------------------- the lookup that can say no

# --query used to answer from the link graph alone. It never looked in a capture
# and never said that something was absent, so a session that had to know
# whether the brain held anything on a topic grepped instead, spending several
# searches to learn that a topic had no notes. Coverage settles it in one call.
# It reads every file a session could have grepped, by whole word, counts the
# hits by kind of file, and names the terms that are in no file. It is built per
# call from the files on disk, well under a second, so it stores nothing, syncs
# nothing and cannot go stale.
SEARCH_SKIP = {".git", ".obsidian", ".claude", ".trash", "__pycache__", "Templates", "Attachments"}
KIND_ORDER = ("note", "capture", "daily", "agent")
KIND_LABEL = {"note": ("note", "notes"), "capture": ("capture", "captures"),
              "daily": ("daily note", "daily notes"), "agent": ("agent file", "agent files")}
MAX_TERMS_SHOWN = 8

# Captures of sealed work never enter a search. A sealed review's session record
# still lands in Daily/_capture/; quoting a line of it, or even counting its
# hits, would carry what the review found into a session that must not see it.
# A seal is declared in either of two places, and applies here the moment it is
# written: a memory file named Agent/memory/<anything>-is-sealed.md, or the
# paragraph in distill.md that begins with SEAL_PARAGRAPH. Each names the sealed
# folders as backticked `~/folder` paths; a capture that mentions one is left
# out. Leaving a capture out costs a search a little and quoting one costs the
# seal, so this errs wide.
SEAL_PARAGRAPH = "**Sealed work is read and not filed.**"


def seal_markers():
    """Folder names whose mention marks a capture as sealed work."""
    marks = set()
    memdir = os.path.join(VAULT, "Agent", "memory")
    try:
        for fn in os.listdir(memdir):
            if fn.endswith("-is-sealed.md"):
                with open(os.path.join(memdir, fn), encoding="utf-8") as f:
                    marks.update(p.strip().lower() for p in re.findall(r"`~/([^`]+?)/?`", f.read()))
    except OSError:
        pass
    try:
        with open(os.path.join(VAULT, "Agent", "distill.md"), encoding="utf-8") as f:
            text = f.read()
    except OSError:
        text = ""
    i = text.find(SEAL_PARAGRAPH)
    if i >= 0:
        j = text.find("\n\n", i)
        for p in re.findall(r"`~/([^`]+?)/?`", text[i:j if j > 0 else len(text)]):
            marks.add(p.strip().lower())
    return tuple(sorted(m for m in marks if m))


def is_sealed(text, markers):
    """Lower-cased capture text: sealed work if the nightly closed it as such or
    it names a sealed folder. Nothing of a sealed capture is kept or shown."""
    return "distilled_scope: sealed" in text[:3000] or any(m in text for m in markers)


def _kind(rel):
    parts = rel.split(os.sep)
    if parts[0] == "Daily":
        return "capture" if len(parts) > 2 and parts[1] == "_capture" else "daily"
    if parts[0] == "Agent" or rel == "CLAUDE.md":
        return "agent"
    return "note"


def corpus():
    """Every file a session could grep for what the brain knows, lower-cased and
    typed by kind, and what was left out: captures of sealed work, and the
    calling session's own captures, which hold its own words, not new evidence."""
    markers = seal_markers()
    own = (os.environ.get("CLAUDE_CODE_SESSION_ID") or "")[:8].lower()
    docs, left = [], {"sealed": 0, "own": 0}
    for root, dirs, files in os.walk(VAULT):
        here = os.path.relpath(root, VAULT)
        # Agent/skills is packaged machinery, not anything the brain knows.
        dirs[:] = sorted(d for d in dirs if d not in SEARCH_SKIP
                         and not (here == "Agent" and d == "skills"))
        for fn in sorted(files):
            if not fn.endswith(".md"):
                continue
            path = os.path.join(root, fn)
            rel = os.path.relpath(path, VAULT)
            kind = _kind(rel)
            if kind == "capture" and own and fn[12:20].lower() == own:
                left["own"] += 1
                continue
            try:
                with open(path, encoding="utf-8", errors="replace") as f:
                    text = f.read().lower()
            except OSError:
                continue
            if kind == "capture" and is_sealed(text, markers):
                left["sealed"] += 1
                continue
            docs.append({"rel": rel, "name": fn[:-3], "kind": kind, "text": text})
    return docs, left


def _many(n, kind):
    one, many = KIND_LABEL[kind]
    return f"{n:,} {one if n == 1 else many}"


def _counts(idx, docs):
    c = Counter(docs[i]["kind"] for i in idx)
    return ", ".join(_many(c[k], k) for k in KIND_ORDER if c[k]) or "no file"


def _and(words):
    words = list(words)
    return words[0] if len(words) == 1 else ", ".join(words[:-1]) + " and " + words[-1]


def _excerpt(text, at, width=130):
    start = max(0, at - 55)
    bit = re.sub(r"\s+", " ", text[start:start + width]).strip()
    bit = re.sub(r"\*\*|__|`|#+ ", "", bit).replace('"', "'")
    return ("…" if start else "") + bit + "…"


# Typo suggestions, from how search engines recover from a query
# that finds nothing: Algolia allows one typo from 4 letters and two from 8;
# Meilisearch and Algolia count a typo in the first letter as two, so with at
# most two allowed a candidate here must share the first letter; Typesense and
# Elasticsearch count a swap of neighbouring letters as one edit
# (Damerau-Levenshtein); Norvig's corrector ranks candidates by distance, then
# by how common they are. Three departures, all for a vault. Captures, and
# even notes that quote the owner, keep typos verbatim, so the search engines' trigger, no exact hit at all,
# would never fire: a suggestion is made instead for a term in fewer than
# three notes when a word a typo away is in at least ten times as many notes,
# and five at the least, which is Norvig's preference for the far more common
# word. Candidates come only from words in notes and are four letters or more,
# the shortest that get any typo allowance here. And a suggestion is reported,
# never searched in the word's place, so a real name one letter from a common
# word ("whop", "whom") is never silently swapped.
def _osa(a, b, cap):
    """Edit distance counting a swap of neighbouring letters as one edit, or
    cap + 1 as soon as it must exceed cap."""
    if abs(len(a) - len(b)) > cap:
        return cap + 1
    before, prev = None, list(range(len(b) + 1))
    for i in range(1, len(a) + 1):
        cur = [i] + [0] * len(b)
        for j in range(1, len(b) + 1):
            v = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] != b[j - 1]))
            if i > 1 and j > 1 and a[i - 1] == b[j - 2] and a[i - 2] == b[j - 1]:
                v = min(v, before[j - 2] + 1)
            cur[j] = v
        if min(cur) > cap:
            return cap + 1
        before, prev = prev, cur
    return prev[-1]


def typo_allowance(word):
    return 0 if len(word) < 4 else 1 if len(word) < 8 else 2


def suggestions(word, vocab, limit=2):
    """Words in `vocab` (word to note count) within the typos `word` is
    allowed, nearest first, then most common."""
    cap = typo_allowance(word)
    if not cap or not word.isalpha():
        return []
    out = []
    for v, n in vocab.items():
        if v == word or len(v) < 4 or v[0] != word[0] or abs(len(v) - len(word)) > cap:
            continue
        d = _osa(word, v, cap)
        if d <= cap:
            out.append((d, -n, v))
    return [v for _, _, v in sorted(out)[:limit]]


def _note_vocab(docs):
    vocab = Counter()
    for d in docs:
        if d["kind"] == "note":
            vocab.update(set(re.findall(r"[a-z]{3,}", d["text"])))
    return vocab


def coverage(query, topics=(), docs=None):
    """What the vault holds for the query's words, and what it does not.

    Returns (text, found); found is False only when no term is in any file
    searched and no note holds a word a typo away. Data only, like a pack: a
    verdict, counts, names and paths, no advice. The verdict leads because a
    model given too little context tends to answer anyway rather than say it
    does not know (Joren et al., "Sufficient Context", ICLR 2025), so an
    absence has to be stated, not left to be inferred from a short list. Its
    tiers follow Corrective RAG (Yan et al., 2024), which grades retrieval
    correct, ambiguous or incorrect before using it: here, in notes, only in
    raw records, or in no file."""
    g = _graph()
    docs, left = docs if docs is not None else corpus()
    total = Counter(d["kind"] for d in docs)
    shown_q = clip(re.sub(r"\s+", " ", query.strip()), 120)
    head = f"BRAIN QUERY: {shown_q}"
    gone = []
    if left.get("sealed"):
        gone.append(f"{left['sealed']:,} capture{'' if left['sealed'] == 1 else 's'} of sealed work")
    if left.get("own"):
        gone.append(f"this session's own {left['own']:,} capture{'' if left['own'] == 1 else 's'}")
    scope = (f"Searched {len(docs):,} files read from disk at {datetime.now():%H:%M}, by whole word, case "
             "ignored, plural, -ed and -ing forms included: "
             + ", ".join(_many(total[k], k) for k in KIND_ORDER) + "."
             + (" Left out: " + _and(gone) + "." if gone else ""))
    terms = g.terms_of(query)
    pats = [(t, p) for t, p in ((t, g.term_pattern(t)) for t in terms) if p]
    if not pats:
        return "\n".join([head, "Verdict: the query has no searchable words.", scope]), False

    hits = {t: {} for t, _ in pats}
    for i, d in enumerate(docs):
        for t, p in pats:
            at = g.find_term(p, d["text"])
            if at:
                hits[t][i] = at
    in_notes = {t: sum(1 for i in hits[t] if docs[i]["kind"] == "note") for t, _ in pats}
    rarity = sorted((t for t, _ in pats), key=lambda t: (in_notes[t], len(hits[t]), t))
    notes_idx = [i for i, d in enumerate(docs) if d["kind"] == "note"]

    near = {}
    thin = [t for t in rarity if in_notes[t] < 3 and t.isalpha()]
    if thin:
        vocab = _note_vocab(docs)
        for t in thin:
            floor = max(5, 10 * in_notes[t])
            cands = []
            for c in suggestions(t, vocab, limit=3):
                cp = g.term_pattern(c)
                n = sum(1 for i in notes_idx if g.find_term(cp, docs[i]["text"]))
                if n >= floor:
                    cands.append((c, n))
            if cands:
                near[t] = cands[:2]
    found = any(hits[t] for t, _ in pats) or bool(near)

    # Names: a note named for a term is almost always where to look, and "no
    # note is named that" is half of every negative answer.
    named = {}
    for i in notes_idx:
        got = {t for t, p in pats if g.find_term(p, docs[i]["name"].lower())}
        if got:
            named[docs[i]["rel"]] = got
    for tp in topics:
        for alias, _ in tp["names"][1:]:
            got = {t for t, p in pats if g.find_term(p, alias.lower())}
            if got:
                named.setdefault(tp["path"], set()).update(got)
    qlow = re.sub(r"\s+", " ", query.strip().lower())

    def name_key(rel):
        nm = os.path.splitext(os.path.basename(rel))[0].lower()
        return (nm != qlow, -len(named[rel]), min(rarity.index(t) for t in named[rel]), len(nm), nm)

    def tagged(rels, n=5):
        out = "; ".join(f"{r} ({', '.join(sorted(named[r], key=rarity.index))})" for r in rels[:n])
        return out + (f"; and {len(rels) - n} more" if len(rels) > n else "")

    every = sorted((r for r, got in named.items() if len(got) == len(pats)), key=name_key)
    some = sorted((r for r, got in named.items() if len(got) < len(pats)), key=name_key)
    body = [f"Note names holding {'it' if len(pats) == 1 else 'every term'}: "
            + (tagged(every) if every else "none") + "."]
    if some:
        body.append("Note names holding some: " + tagged(some) + ".")

    phrase_where = None
    words = re.findall(r"[a-z0-9]+", re.sub(r"'s\b", "", qlow))
    if 2 <= len(words) <= 8 and len(pats) > 1:
        phrase = " ".join(words)
        pp = g.term_pattern(phrase)
        ph = [i for i, d in enumerate(docs) if g.find_term(pp, d["text"])]
        ph_notes = [docs[i]["rel"] for i in ph if docs[i]["kind"] == "note"]
        phrase_where = (_many(len(ph_notes), "note") if ph_notes
                        else f"no note, only in {_counts(ph, docs)}" if ph else "no file")
        body.append(f'Phrase "{phrase}": ' + (_counts(ph, docs) + (f" ({'; '.join(ph_notes[:3])})" if ph_notes else "")
                                             if ph else "in no file") + ".")

    common, note_all = set(), []
    if 2 <= len(pats) <= MAX_TERMS_SHOWN:
        common = set(hits[pats[0][0]]).intersection(*(set(hits[t]) for t, _ in pats[1:]))
        note_all = sorted((i for i in common if docs[i]["kind"] == "note"),
                          key=lambda i: -sum(len(hits[t][i]) for t, _ in pats))
        if common:
            body.append("Every term in one file: " + _counts(common, docs)
                        + (f" ({'; '.join(docs[i]['rel'] for i in note_all[:3])})" if note_all else "") + ".")
        else:
            # Typesense's fallback when no document holds every token: drop the
            # tokens with the fewest matches until something does, and say so.
            kept = sorted((t for t, _ in pats), key=lambda t: (len(hits[t]), t))
            dropped, rest = [], set()
            while len(kept) > 2 and not rest:
                dropped.append(kept.pop(0))
                rest = set(hits[kept[0]]).intersection(*(set(hits[t]) for t in kept[1:]))
            line = "Every term in one file: no file."
            if rest:
                rn = sorted((i for i in rest if docs[i]["kind"] == "note"),
                            key=lambda i: -sum(len(hits[t][i]) for t in kept))
                line += (f" Without {_and(dropped)}: {_counts(rest, docs)}"
                         + (f" ({'; '.join(docs[i]['rel'] for i in rn[:3])})" if rn else "") + ".")
            body.append(line)

    def per_term(t):
        c = Counter(docs[i]["kind"] for i in hits[t])
        s = f"{t}: " + ", ".join([_many(c["note"], "note")] + [_many(c[k], k) for k in KIND_ORDER[1:] if c[k]])
        if near.get(t):
            s += "; a typo away, in notes: " + ", ".join(f"{w} ({n:,})" for w, n in near[t])
        return s

    shown, rest_terms = rarity[:MAX_TERMS_SHOWN], rarity[MAX_TERMS_SHOWN:]
    body.append(("By term, rarest first: " if len(pats) > 1 else "By kind: ")
                + " | ".join(per_term(t) for t in shown)
                + (f" | and {len(rest_terms)} more: {', '.join(rest_terms)}" if rest_terms else ""))

    caps = [i for i in common if docs[i]["kind"] == "capture"]
    key, lead = (rarity[0], "holding every term") if caps else (None, "")
    if not caps:
        for t in rarity:
            caps = [i for i in hits[t] if docs[i]["kind"] == "capture"]
            if caps:
                key, lead = t, f'holding "{t}"'
                break
    if caps:
        bits = []
        for i in sorted(caps, key=lambda i: docs[i]["name"], reverse=True)[:3]:
            m = re.match(r"(\d{4}-\d{2}-\d{2})-+(.*)", docs[i]["name"])
            when, sid = (m.group(1), m.group(2)[:12]) if m else (docs[i]["name"][:12], "")
            bits.append(f'{when} {sid} "{_excerpt(docs[i]["text"], hits[key][i][0])}"')
        body.append(f"Latest captures {lead}: " + "; ".join(bits) + ".")

    # The verdict: the lines below, said in one sentence.
    absent = [t for t in rarity if not hits[t]]
    raw_only = [t for t in rarity if hits[t] and not in_notes[t]]
    noted = [t for t in rarity if in_notes[t]]
    if len(pats) == 1:
        t = pats[0][0]
        verdict = (f"in {_many(in_notes[t], 'note')}" if noted
                   else f"in no note, only in {_counts(hits[t], docs)}" if raw_only else "in no file")
        if noted and not every:
            verdict += ", none named for it"
    else:
        parts = []
        if absent:
            parts.append(f"{_and(absent)} in no file")
        if raw_only:
            parts.append(f"{_and(raw_only)} in no note, only in raw records")
        if len(noted) == len(pats) and len(pats) > MAX_TERMS_SHOWN:
            parts.append("every term is in notes")
        elif len(noted) == len(pats):
            parts.append("every term is in notes, " + (
                f"{_many(len(note_all), 'note')} holding all of them" if note_all
                else "but no note holds all of them"))
        elif noted:
            parts.append(f"{_and(noted)} in notes")
        if phrase_where:
            parts.append(f"the phrase is in {phrase_where}")
        verdict = "; ".join(parts)
    typos = "; ".join(f"{t} is a typo away from {_and([w for w, _ in near[t]])}"
                      for t in rarity if near.get(t))
    verdict = verdict[:1].upper() + verdict[1:] + "."
    if typos:
        verdict += " " + typos[:1].upper() + typos[1:] + "."
    return "\n".join([head, "Verdict: " + verdict, scope] + body), found


# ---------------------------------------------------------------- the core card

def queue_state():
    stamp = ""
    try:
        with open(os.path.join(VAULT, "Agent", ".last-distill")) as f:
            stamp = f.read().strip()
    except OSError:
        pass
    waiting = unrouted = 0
    cap_dir = os.path.join(VAULT, "Daily", "_capture")
    try:
        for fn in os.listdir(cap_dir):
            if not fn.endswith(".md"):
                continue
            fm = frontmatter(_head(os.path.join(cap_dir, fn), 1500))
            if field(fm, "distilled") == "false":
                waiting += 1
                if not field(fm, "fastpathed"):
                    unrouted += 1
    except OSError:
        pass
    return stamp, waiting, unrouted


def core_card(topics):
    _, notes, _, _ = Index.get()
    try:
        sha = subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=VAULT,
                             capture_output=True, text=True, timeout=5).stdout.strip()
    except Exception:
        sha = "unknown"
    now = datetime.now()
    parts = [f"BRAIN CORE: {now:%a %Y-%m-%d %H:%M} · vault at {sha or 'unknown'}"]
    mx = notes.get(OWNER.lower())
    if mx:
        live = section(mx["body"], "Right now")
        if live:
            if len(live) > 2200:
                live = live[:2200].rsplit("\n", 1)[0] + (
                    f"\n[Right now runs {len(section(mx['body'], 'Right now')):,} characters; "
                    f"the rest is in MOCs/{OWNER}.md]")
            parts.append(live.replace("## Right now", f"## Right now (MOCs/{OWNER}.md)", 1))

    # Any hub or project may carry a `## Deadlines` markdown table whose first
    # column is a date (YYYY-MM-DD), second the item, optional third a status.
    due = []
    for t in topics:
        n = notes.get(t["name"].lower())
        if n and t["kind"] in ("hub", "project"):
            due += [(d, t["name"], item) for d, item in _deadlines(n["body"], 7)]
    if due:
        due.sort()
        parts.append("## Due in the next 7 days\n" + "\n".join(f"- {d} · {s} · {i}" for d, s, i in due[:10]))

    stamp, waiting, unrouted = queue_state()
    parts.append(f"## Queue\nNightly last ran {stamp or 'never (no stamp)'}. "
                 f"{waiting} capture{'s' if waiting != 1 else ''} wait for the next nightly; "
                 f"{unrouted} not yet routed by fastpath.")

    by_kind = {}
    for t in topics:
        if t["kind"] in ("hub", "project") and t["top"]:
            label = t["name"]
            extra = [n for n, _ in t["names"][1:]]
            if extra:
                label += f" ({', '.join(extra)})"
            by_kind.setdefault(t["kind"], []).append(label)
    parts.append("## Topics with packs: `python3 .claude/scripts/brain-pack.py \"<name>\"`\n"
                 f"Hubs: {'; '.join(by_kind.get('hub', []))}\n"
                 f"Active projects: {'; '.join(by_kind.get('project', []))}\n"
                 "People and companies load by full name.")
    text = "\n\n".join(parts)
    if len(text) > CORE_CAP:
        text = text[:CORE_CAP - 35].rsplit("\n", 1)[0] + "\n[core card trimmed at its cap]"
    return text


# ---------------------------------------------------------------- hook plumbing

def interactive():
    """Only sessions the owner is in. Scheduled jobs run `claude -p` in this vault
    (nightly, brief, weekly), and a pack inserted into the nightly's prompt would
    be noise the length of a page. `claude -p` reports an `sdk-*` entrypoint;
    the desktop app reports `claude-desktop` and the terminal `cli`. Anything
    unrecognised is treated as headless. BRAIN_PACK_HOOK=1 or 0 overrides."""
    force = os.environ.get("BRAIN_PACK_HOOK", "")
    if force in ("0", "1"):
        return force == "1"
    ep = os.environ.get("CLAUDE_CODE_ENTRYPOINT", "")
    return ep == "cli" or (ep.startswith("claude-") and "sdk" not in ep)


def _state_path(sid):
    return os.path.join(STATE_DIR, re.sub(r"[^A-Za-z0-9_\-]", "", sid or "unknown")[:80] or "unknown")


def _seen(sid):
    try:
        with open(_state_path(sid)) as f:
            return {l.strip() for l in f if l.strip()}
    except OSError:
        return set()


def _remember(sid, names):
    os.makedirs(STATE_DIR, exist_ok=True)
    with open(_state_path(sid), "a") as f:
        for n in names:
            f.write(n + "\n")
    cutoff = time.time() - 7 * 86400
    for fn in os.listdir(STATE_DIR):
        p = os.path.join(STATE_DIR, fn)
        try:
            if os.path.getmtime(p) < cutoff:
                os.remove(p)
        except OSError:
            pass


def _log(line):
    try:
        with open(LOG, "a") as f:
            f.write(f"{datetime.now():%Y-%m-%d %H:%M:%S} {line}\n")
    except OSError:
        pass


def _hook_input():
    try:
        return json.loads(sys.stdin.read() or "{}")
    except (ValueError, OSError):
        return {}


def run_hook(data=None):
    """UserPromptSubmit. Prints packs for topics named for the first time in this
    session, or nothing. Never fails loudly: a broken pack must not block a prompt."""
    t0 = time.time()
    data = data if data is not None else _hook_input()
    ep = os.environ.get("CLAUDE_CODE_ENTRYPOINT", "")
    sid = str(data.get("session_id") or "unknown")
    if not interactive():
        _log(f"hook skip sid={sid[:8]} ep={ep or 'unset'}")
        return ""
    prompt = data.get("prompt") or ""
    if len(prompt.strip()) < 3:
        return ""
    topics = registry()
    seen = _seen(sid)
    names, text = packs_for(prompt, topics, skip=seen)
    if names:
        _remember(sid, names)
    _log(f"hook sid={sid[:8]} ep={ep} injected={','.join(names) or '-'} "
         f"chars={len(text)} ms={int((time.time() - t0) * 1000)}")
    return text


def run_core(data=None):
    """SessionStart. A compaction or /clear throws away whatever packs were in
    context, so it also forgets which topics this session has seen."""
    data = data if data is not None else _hook_input()
    ep = os.environ.get("CLAUDE_CODE_ENTRYPOINT", "")
    sid = str(data.get("session_id") or "unknown")
    if not interactive():
        _log(f"core skip sid={sid[:8]} ep={ep or 'unset'}")
        return ""
    if data.get("source") in ("compact", "clear"):
        try:
            os.remove(_state_path(sid))
        except OSError:
            pass
    # A SessionStart hook may pull from the remote at the same moment. Give it
    # a few seconds to land so the card shows the latest state, but never hold
    # the session for a slow or stuck pull.
    for _ in range(12):
        r = subprocess.run(["pgrep", "-f", "brain-sync.sh pull"], capture_output=True)
        if r.returncode != 0:
            break
        time.sleep(0.25)
    text = core_card(registry())
    _log(f"core sid={sid[:8]} ep={ep} source={data.get('source', '-')} chars={len(text)}")
    return text


# ---------------------------------------------------------------- audit, selftest

def audit():
    """Hubs the nightly owes a rewrite. INFO only: nothing here blocks a commit."""
    _, notes, _, _ = Index.get()
    rows = []
    for t in registry():
        # Sub-notes are not hubs and owe no Current state; only what a topic
        # opens with does.
        if t["kind"] not in ("hub", "project") or not t["top"]:
            continue
        n = notes.get(t["name"].lower())
        if not n:
            continue
        _, size = state_section(n["body"])
        fm = frontmatter(n["body"])
        # An area MOC is an index of hubs that carry their own state, and a hub
        # whose state is its Deadlines table owes no Current state either.
        exempt = (t["moc"] and field(fm, "type") in ("moc", "area")) or bool(section(n["body"], "Deadlines"))
        if size == 0 and not exempt:
            rows.append(f"MISSING  {t['path']}: no Current state section")
        elif size > STATE_CAP:
            rows.append(f"OVER     {t['path']}: Current state is {size:,} characters (cap {STATE_CAP:,})")
        if len(n["body"]) > HUB_SIZE_WARN:
            rows.append(f"LARGE    {t['path']}: hub is {len(n['body']) // 1000}KB")
    # One-line summaries, most-linked first: the notes whose line would show up
    # in the most packs. The nightly backfills ten a night (distill.md step 2).
    _, notes, out_l, in_l = Index.get()
    typed = ("People", "Companies", "Projects", "Decisions", "Meetings", "Knowledge")
    lacking = [k for k, n in notes.items() if n["folder"] in typed
               and not field(frontmatter(n["body"]), "summary")]
    if lacking:
        lacking.sort(key=lambda k: (-len(in_l[k]), k))
        rows.append(f"SUMMARY  {len(lacking)} typed notes have no summary line; most linked: "
                    + "; ".join(notes[k]["name"] for k in lacking[:5]))
    return rows


def selftest():
    topics = registry()
    probs = []
    hubs = [t for t in topics if t["kind"] == "hub"] or [t for t in topics if t["kind"] == "project"]
    # A new vault has no hubs yet. The core card, the hook's silence on an
    # unnamed topic, and the matcher are still tested; the per-topic probes
    # start the day the first hub or project exists.
    probe = hubs[0] if hubs else None
    if probe:
        pack = build_pack(probe["name"].lower())
        if not pack.startswith("BRAIN PACK:") or len(pack) > PACK_CAP:
            probs.append(f"pack for {probe['name']} malformed or {len(pack)} chars over {PACK_CAP}")
    core = core_card(topics)
    if not core.startswith("BRAIN CORE:") or len(core) > CORE_CAP:
        probs.append(f"core card malformed or {len(core)} chars over {CORE_CAP}")
    # The gate runs this on every commit; its probes stay out of the real log
    # and the real session state.
    global STATE_DIR, LOG
    saved, STATE_DIR = STATE_DIR, os.path.join(STATE_DIR, ".selftest")
    saved_log, LOG = LOG, os.devnull
    os.environ["BRAIN_PACK_HOOK"] = "1"
    try:
        sid = f"selftest-{os.getpid()}"
        if probe:
            first = run_hook({"session_id": sid, "prompt": f"where does {probe['name'].lower()} stand"})
            second = run_hook({"session_id": sid, "prompt": f"and {probe['name'].lower()} again"})
            if not first.startswith("BRAIN PACK:"):
                probs.append("hook printed no pack for a named topic")
            if second:
                probs.append("hook re-inserted a topic the session had already seen")
        if run_hook({"session_id": sid, "prompt": "thanks, that is all"}):
            probs.append("hook printed a pack when no topic was named")
        try:
            os.remove(_state_path(sid))
        except OSError:
            pass
    finally:
        STATE_DIR, LOG = saved, saved_log

    # The lookup that can say no. Every probe is content-free on purpose: the
    # gate runs this on every sync commit, so nothing a note says, now or
    # later, may change its result.
    g = _graph()
    ipe = g.term_pattern("ipe")
    if g.find_term(ipe, "sipes bridge") or not g.find_term(ipe, "the ipe deck"):
        probs.append("whole-word matching broke: 'ipe' must find the wood and not 'sipes'")
    if not g.find_term(g.term_pattern("price"), "pricing"):
        probs.append("matching lost word forms: 'price' must find 'pricing'")
    if not is_sealed("notes from ~/sealed-folder/", ("sealed-folder",)) \
            or is_sealed("an ordinary capture", ("sealed-folder",)):
        probs.append("the sealed-capture test misfired")
    docs = corpus()
    cov, found = coverage("zq" + os.urandom(5).hex(), topics, docs)
    if found or not cov.startswith("BRAIN QUERY:") or "Searched" not in cov:
        probs.append("--query found a word that is in no file, or did not say what it searched")
    if probe:
        cov, found = coverage(probe["name"], topics, docs)
        if not found or probe["path"] not in cov:
            probs.append(f"--query did not find {probe['name']} by its own name")
    return probs


def main():
    ap = argparse.ArgumentParser(description="Load a topic in one call.")
    ap.add_argument("topic", nargs="?")
    ap.add_argument("--query")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--core", action="store_true")
    ap.add_argument("--hook", action="store_true")
    ap.add_argument("--audit", action="store_true")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()

    if a.hook or a.core:
        try:
            out = run_hook() if a.hook else run_core()
        except Exception as e:  # a pack must never cost the owner a prompt
            _log(f"{'hook' if a.hook else 'core'} error {type(e).__name__}: {e}")
            out = ""
        if out:
            # The documented form for both events. Claude Code wraps the string
            # in a system reminder at the point the hook fired, the same channel
            # every other hook's context arrives on.
            print(json.dumps({"hookSpecificOutput": {
                "hookEventName": "UserPromptSubmit" if a.hook else "SessionStart",
                "additionalContext": out}}))
        return 0
    if a.selftest:
        probs = selftest()
        for p in probs:
            print(f"FAIL {p}")
        if not probs:
            print("ok")
        return 1 if probs else 0
    if a.audit:
        rows = audit()
        print("\n".join(rows) if rows else "clean")
        return 0
    topics = registry()
    if a.list:
        for t in sorted(topics, key=lambda t: (KIND_RANK[t["kind"]], t["name"])):
            extra = ", ".join(n for n, _ in t["names"][1:])
            print(f"{t['kind']:8} {t['name']}{' (' + extra + ')' if extra else ''}  {t['path']}")
        return 0
    if a.query:
        names, text = packs_for(a.query, topics)
        cov, found = coverage(a.query, topics)
        if text:
            print(text + "\n\n" + cov)
        elif not found:
            # Callers read this first line as a miss; keep it first and exact.
            print(f"Nothing in the vault matches: {a.query}\n{cov}")
        else:
            mp = nearest(a.query)
            print(cov + ("\n\n" + mp if mp else ""))
        return 0
    if a.topic:
        key = resolve(a.topic, topics)
        if not key:
            cov, found = coverage(a.topic, topics)
            mp = nearest(a.topic) if found else ""
            print(f"No topic or note named {a.topic!r}.\n\n{cov}" + ("\n\n" + mp if mp else ""))
            return 1
        print(build_pack(key))
        return 0
    ap.print_help()
    return 0


if __name__ == "__main__":
    sys.exit(main())
