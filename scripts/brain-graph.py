#!/usr/bin/env python3
"""
brain-graph.py: retrieval that walks the link graph instead of only grepping.

On whether the brain needs a vector database: the honest answer is that it
already has an index, and a better one. The wikilinks, the
MOCs and the tag registry are a curated semantic index where every edge carries
a REASON, built by the nightly. Embeddings would find two notes similar; only
the graph knows why they relate. What is easy to miss is using it at the
moment of answering. Grepping for text and stopping there leaves the
connections the nightly spends every night building invisible when it matters.

The method, in three steps:

  SEED    find the query's real terms as whole words, score by where they hit,
          how often, and how rare each term is
  EXPAND  walk [[links]] out from the seeds, and backlinks in, one or two hops
  RENDER  emit the notes in relevance order, under a character budget

Why backlinks count as much as outbound links: a Decision that cites a Knowledge
note is evidence about that note, and Obsidian's own value is that the edge
works in both directions. Grep alone would only ever find the one you named.

Deliberately not embeddings. A small vault (around fifty typed notes), where grep
is exhaustive and exact, and an embedding index is a second source of truth that
drifts from the first every time a note is edited. Revisit at several hundred
notes, when the failure mode becomes "cannot name what I am looking for" rather
than "did not follow the link".

Usage:
  brain-graph.py --query "how do we price the product"
  brain-graph.py --query "..." --hops 2 --budget 60000
"""

import argparse
import math
import os
import re
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import brain_config  # noqa: E402

VAULT = brain_config.vault_root()

# Folders whose contents are raw material rather than knowledge. Captures are
# verbatim transcripts, often tens of thousands of words, and seeding on them
# buries every real note under the conversation that produced it.
SKIP_DIRS = {".git", ".obsidian", ".claude", ".trash", "_capture",
             "skills", "agents", "Templates", "__pycache__"}

# A note's type says how much it is worth surfacing. Decisions and Knowledge are
# conclusions; a Daily note is a log of one day. Same term hit means less there.
TYPE_WEIGHT = {
    "Decisions": 1.5, "Knowledge": 1.4, "People": 1.3, "Companies": 1.3,
    "Projects": 1.2, "MOCs": 1.2, "Meetings": 1.0, "Agent": 0.5, "Daily": 0.5,
}

# The ledgers are machinery that records everything the brain has ever touched,
# so they match every query and answer none of them. In a first run,
# `corrections` outranked the actual pricing decision for "how do we price
# the product", purely because it logs a correction that mentions pricing.
# They stay reachable through links; they just stop winning the seed contest.
LEDGERS = {"corrections", "todo", "questions", "question-bank", "triggers",
           "retired", "capabilities", "tags", "distill", "brief", "weekly",
           "capture", "fastpath", "vocabulary", "soul", "user", "identity"}
LEDGER_PENALTY = 0.15

# A note linking to more than this is a hub: Todo, a project hub, an MOC. Hubs are useful
# destinations and terrible bridges, because everything is one hop from them, so
# expanding THROUGH one drags in the whole vault. One hop from six seeds once reached
# nearly the whole vault before this existed, which is not retrieval, it is the vault.
HUB_DEGREE = 12

STOPWORDS = {
    "the", "and", "for", "are", "but", "not", "you", "your", "with", "that",
    "this", "have", "has", "was", "were", "what", "when", "where", "which",
    "who", "how", "why", "did", "does", "can", "could", "would", "should",
    "about", "from", "into", "our", "out", "get", "got", "any", "all", "some",
    "its", "it's", "i'm", "i've", "we", "us", "me", "my", "is", "of", "to",
    "in", "on", "at", "a", "an", "do", "be", "or", "if", "so", "up", "am",
}

LINK_RE = re.compile(r"\[\[([^\]|#]+)")


def walk_notes():
    """Every markdown note that carries knowledge, as (path, name, folder)."""
    for root, dirs, files in os.walk(VAULT):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for fn in files:
            if not fn.endswith(".md"):
                continue
            path = os.path.join(root, fn)
            rel = os.path.relpath(path, VAULT)
            folder = rel.split(os.sep)[0] if os.sep in rel else "."
            yield path, fn[:-3], folder


def build_index():
    """
    name -> {path, folder, body}, plus the link graph in both directions.

    Links resolve by FILENAME, case-insensitively, because that is exactly how
    Obsidian resolves them and how the vault's own uniqueness rule is written.
    Matching on path instead would silently break the moment a note moved into
    a project folder, which is the migration this vault already did once.
    """
    notes, out_links, in_links = {}, defaultdict(set), defaultdict(set)
    for path, name, folder in walk_notes():
        try:
            with open(path, encoding="utf-8") as f:
                body = f.read()
        except OSError:
            continue
        notes[name.lower()] = {"name": name, "path": path,
                               "folder": folder, "body": body}
    for key, note in notes.items():
        for raw in LINK_RE.findall(note["body"]):
            target = raw.strip().lower()
            if target in notes and target != key:
                out_links[key].add(target)
                in_links[target].add(key)
    return notes, out_links, in_links


def terms_of(query):
    """The words worth searching for, each once. Quoted phrases survive intact."""
    phrases = re.findall(r'"([^"]+)"', query)
    rest = re.sub(r'"[^"]+"', " ", query)
    words = [w for w in re.findall(r"[A-Za-z0-9'-]{3,}", rest.lower())
             if w not in STOPWORDS]
    return list(dict.fromkeys(phrases + words))


# Whole words, not substrings. A term matching anywhere inside a word lets a
# short term ("ipe", a kind of wood) seed a person's note whose name merely
# contains it, ahead of the note it belongs to. A word still matches its plural,
# past and -ing forms, so "pricing" finds "price". The matcher errs toward
# matching more, because brain-pack.py --query reports a term it finds in no
# file as absent, and that report has to be true: a miss must never come from
# a form of the word the matcher left out. Light on purpose: Harman (1991,
# "How Effective Is Suffixing?") found heavier stemmers bought no retrieval
# gain, and -ation and -ment, tried first, joined words like rely and relation.
# A bare -e or -ly needs a stem of four letters, as Porter's rules require a
# longer stem before removing a final e, or "hers" would count every "here".
STRIP = ("ings", "ing", "ers", "ies", "ied", "er", "ed", "es", "ly", "s", "e", "y")
LONG_STEM_ONLY = {"e", "ly"}


def stem(word):
    """The part a word's forms share: price, prices and pricing give pric."""
    for s in STRIP:
        if word.endswith(s) and len(word) - len(s) >= (4 if s in LONG_STEM_ONLY else 3):
            return word[:-len(s)]
    return word


def suffix_re(base):
    """The endings a stem may take. Always a superset of what stem() strips
    from a stem that long, so every word matches itself."""
    forms = ["ings?", "ers?", "ies", "ied", "ed", "es", "s", "y"]
    if len(base) >= 4:
        forms += ["e", "ly"]
    if base.endswith("e"):
        forms += ["d", "r", "rs"]
    return "(?:" + "|".join(forms) + ")?"


def term_pattern(term):
    """(literal, regex) for one term or quoted phrase, matched as whole words.

    Every match contains the literal, and a plain `in` test for it skips most
    files far faster than the regex can. The regex starts with the literal
    rather than a lookbehind, because a leading lookbehind stops Python from
    scanning for it (0.5s a term over the vault instead of 0.03s); find_term
    checks the word boundary before each match instead."""
    words = re.findall(r"[a-z0-9]+", re.sub(r"'s\b", "", term.lower()))
    if not words:
        return None
    body = r"[^a-z0-9]+".join(re.escape(stem(w)) + suffix_re(stem(w)) for w in words)
    return stem(words[0]), re.compile(body + r"(?![a-z0-9])")


def find_term(pattern, text):
    """Offsets of the term's whole-word matches in lower-cased text."""
    lit, rx = pattern
    if lit not in text:
        return []
    return [m.start() for m in rx.finditer(text)
            if m.start() == 0 or not text[m.start() - 1].isalnum()]


# Rarer terms count for more, and a long note's many mentions for less: BM25's
# term weighting (Robertson and Zaragoza, "The Probabilistic Relevance
# Framework: BM25 and Beyond", 2009). Counting every term alike, a query like
# "alice interview prep" led with a decision about customer interviews, because
# "interview" is common in the vault and counted as much as the name of the
# person asked about. B is the length penalty: without it one huge map note led
# every query by mentioning everything. B=0.5 and the textbook 0.75 gave the
# same best match on twelve test queries; 0.5 is the milder of the two.
K1, B = 1.2, 0.5


def seed(notes, terms, limit=6):
    """
    Score every note against the query terms.

    Title hits count far more than body hits: a note NAMED for the thing you
    asked about is almost always the right starting point, and one whose body
    mentions it in passing usually is not.
    """
    pats = [p for p in (term_pattern(t) for t in terms) if p]
    if not pats:
        return []
    rows, df = {}, [0] * len(pats)
    for key, note in notes.items():
        title, body = note["name"].lower(), note["body"].lower()
        row = []
        for i, p in enumerate(pats):
            hit = (bool(find_term(p, title)), len(find_term(p, body)))
            if hit[0] or hit[1]:
                df[i] += 1
            row.append(hit)
        rows[key] = (row, len(body))
    n = len(notes)
    avg = sum(size for _, size in rows.values()) / n or 1
    idf = [math.log(1 + (n - d + 0.5) / (d + 0.5)) for d in df]
    scored = []
    for key, (row, size) in rows.items():
        norm = K1 * (1 - B + B * size / avg)
        score = 0.0
        for (in_title, hits), weight in zip(row, idf):
            # Saturating, so one note repeating a word cannot outrank three
            # notes that each genuinely discuss it; a body still counts at
            # most 6 against a title's 10, as it did before.
            body_part = 6.0 * hits / (hits + norm) if hits else 0.0
            score += weight * ((10.0 if in_title else 0.0) + body_part)
        if score:
            score *= TYPE_WEIGHT.get(notes[key]["folder"], 1.0)
            if key in LEDGERS:
                score *= LEDGER_PENALTY
            scored.append((score, key))
    scored.sort(reverse=True)
    return [k for _, k in scored[:limit]]


def expand(seeds, out_links, in_links, hops):
    """
    Walk outward from the seeds, keeping how far each note is.

    Co-citation is the useful signal here: a note reached from several different
    seeds is more likely to be the thing that actually connects them, so it is
    ranked above one reached from a single seed at the same distance.
    """
    dist = {k: 0 for k in seeds}
    reached_from = defaultdict(set)
    frontier = list(seeds)
    for hop in range(1, hops + 1):
        nxt = []
        for key in frontier:
            neighbours = out_links[key] | in_links[key]
            # Never traverse THROUGH a hub. It is still included if something
            # reached it, but it does not get to pull its own hundred edges in
            # behind it. Seeds are exempt: if the query genuinely named the hub,
            # its neighbourhood is the answer rather than noise.
            # Always, including when the hub is a seed. Exempting seeds seems
            # right (a query naming a hub wants its neighbourhood), but a hub
            # that links to everything then drags most of the vault to distance
            # 1, where it competes on equal footing with genuinely related
            # notes. Anything about the hub that matters mentions it, so the
            # seed scorer finds it directly.
            if len(neighbours) > HUB_DEGREE:
                continue
            for nb in neighbours:
                reached_from[nb].add(key)
                if nb not in dist:
                    dist[nb] = hop
                    nxt.append(nb)
        frontier = nxt
        if not frontier:
            break
    return dist, reached_from


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--query", required=True)
    ap.add_argument("--hops", type=int, default=1)
    ap.add_argument("--budget", type=int, default=45000,
                    help="max characters of note text to emit")
    ap.add_argument("--seeds", type=int, default=6)
    a = ap.parse_args()

    notes, out_links, in_links = build_index()
    terms = terms_of(a.query)
    if not terms:
        print("No searchable terms in the query.")
        return 0

    seeds = seed(notes, terms, a.seeds)
    if not seeds:
        print(f"Nothing in the vault matches: {' '.join(terms[:8])}")
        return 0

    dist, reached_from = expand(seeds, out_links, in_links, a.hops)

    # Seeds keep the order the scorer gave them; everything else sorts by
    # distance, then by how many different seeds reached it. Co-citation is the
    # signal that a note is the thing actually connecting the query's pieces
    # rather than a coincidence of one link.
    seed_rank = {k: i for i, k in enumerate(seeds)}
    order = sorted(
        dist.items(),
        key=lambda kv: (kv[1], seed_rank.get(kv[0], 0) if kv[1] == 0 else 0,
                        -len(reached_from[kv[0]]), kv[0]),
    )

    print(f"GRAPH RETRIEVAL for: {a.query}")
    print(f"Seeds: {', '.join(notes[k]['name'] for k in seeds)}")
    print(f"Reached {len(order)} notes within {a.hops} hop(s).\n")

    spent = 0
    for key, d in order:
        note = notes[key]
        if d == 0:
            why = "matched the query directly"
        else:
            via = ", ".join(notes[s]["name"] for s in sorted(reached_from[key])[:3])
            why = f"{d} hop from {via}"
        header = f"\n{'=' * 70}\n{note['name']}  ({note['folder']}, {why})\n{'=' * 70}\n"
        body = note["body"]
        # Truncate the tail of a long note rather than dropping it entirely: the
        # frontmatter and opening paragraphs carry the claim, the tail carries
        # supporting detail, and half a relevant note beats none of it.
        room = a.budget - spent - len(header)
        if room <= 0:
            print(f"\n[budget reached; {len(order) - order.index((key, d))} more notes not shown]")
            break
        if len(body) > room:
            body = body[:room] + "\n[...truncated]"
        print(header + body)
        spent += len(header) + len(body)
    return 0


if __name__ == "__main__":
    sys.exit(main())
