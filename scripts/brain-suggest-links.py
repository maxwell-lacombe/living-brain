#!/usr/bin/env python3
"""Rank the links that SHOULD exist but do not, so the weekly stops hunting blind.

THE PROBLEM THIS SOLVES
-----------------------
On a real vault, a week of work aimed squarely at connecting notes still left
only about 4% of edges joining two non-hub notes, and the share fell as the vault
grew. Notes arrive faster than anything connects them, and asking the weekly to
fix that by sampling pairs at random and thinking hard about each one does not
scale: 124 notes make 7,626 possible pairs, of which perhaps 37 are worth making.
Those odds do not improve by trying harder.

So this does the searching, and the weekly does the judging. Same division as
mail extraction and the nightly interpreting, and brain-sessions.py finding
candidates for the weekly's process review.

WHY ADAMIC-ADAR
---------------
The naive method is to count shared neighbours: two notes that both link to the
same third note are probably related. That fails badly here, because a typical graph
is a few dozen hubs and everything links to [[Todo]]. Counting neighbours would rank
every pair of notes as related, via a hub, forever.

Adamic-Adar weights each shared neighbour by 1/log(degree). A neighbour with
degree 64 contributes almost nothing; a neighbour with degree 3 contributes a
lot. The intuition is social and it is exactly right for a second brain: being
introduced by someone with two friends means far more than being introduced by
someone with a thousand.

That property is why this is the correct algorithm rather than a convenient one.
Hub suppression, which brain-graph.py hand-codes as a threshold, falls
out of the arithmetic here for free and with no cutoff to tune.

    score(u,v) = sum over shared neighbours w of  1 / log(degree(w))

WHAT IT DOES NOT DO
-------------------
It cannot tell you whether a link is worth making. It tells you where to look.
Every candidate is a hypothesis for a reader to accept or reject, and the
expected answer to most of them is no. A high score on two notes that merely
share vocabulary is a false positive, and the weekly is told to expect them.

Usage:
  brain-suggest-links.py            # top 12 candidates, human readable
  brain-suggest-links.py --top 25
  brain-suggest-links.py --json
"""

import argparse
import collections
import json
import math
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import brain_config  # noqa: E402

VAULT = brain_config.vault_root()

# Folders whose notes are chronological or structural rather than substantive.
# A daily note linking two ideas means they happened on the same Tuesday, which
# is the precise mistake that produces a graph made almost entirely of hub edges.
SKIP_DIRS = {"Templates", "Attachments", "_capture", "Daily", "MOCs"}
# Ledgers everything touches. Left in the graph as neighbours (they carry real
# signal about co-occurrence) but never proposed as an endpoint.
NEVER_PROPOSE = {"Todo", "triggers", "questions", "question-bank", "corrections",
                 "retired", "capabilities", "tags", "soul", "user", "identity",
                 "capture", "distill", "brief", "weekly", "Home", "CLAUDE",
                 "global-claude", "vocabulary", "session-signals", "fastpath"}


def load_graph():
    """Return (adjacency, folder_of, title_of). Undirected: a link is a relation."""
    adj = collections.defaultdict(set)
    folder = {}
    for root, dirs, files in os.walk(VAULT):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d not in SKIP_DIRS]
        for f in files:
            if not f.endswith(".md"):
                continue
            src = f[:-3]
            folder[src] = os.path.relpath(root, VAULT).split(os.sep)[0]
            try:
                body = open(os.path.join(root, f), errors="ignore").read()
            except OSError:
                continue
            for raw in re.findall(r"\[\[([^\]|#]+)", body):
                dst = raw.strip()
                if dst and dst != src:
                    adj[src].add(dst)
                    adj[dst].add(src)
    return adj, folder


def adamic_adar(adj, folder, top_n):
    """Score every non-adjacent pair that shares at least one neighbour.

    Only pairs sharing a neighbour can score above zero, so this walks
    neighbours-of-neighbours rather than all pairs. On a graph this size that is
    the difference between instant and pointless.
    """
    degree = {n: len(v) for n, v in adj.items()}
    # A neighbour of degree 1 gives log(1)=0 and divides by zero; a neighbour of
    # degree 0 cannot be shared. Both are meaningless as evidence anyway: a node
    # connecting exactly two things tells you nothing about the wider graph.
    weight = {n: 1.0 / math.log(d) for n, d in degree.items() if d > 1}

    scores = collections.defaultdict(float)
    shared = collections.defaultdict(list)
    for w, neighbours in adj.items():
        if w in NEVER_PROPOSE:
            # A ledger is structural, not semantic. Two notes both touching
            # corrections.md have nothing in common except that something went
            # wrong near each of them, and letting that count as evidence is how
            # you rediscover the hub problem one abstraction layer up.
            continue
        if w not in weight or len(neighbours) > 40:
            # A neighbour linked from 40+ notes is a hub by any reading. Adamic
            # Adar already discounts it to near zero; skipping it outright saves
            # the quadratic blowup of pairing everything it touches.
            continue
        ns = sorted(neighbours)
        for i, u in enumerate(ns):
            for v in ns[i + 1:]:
                if v in adj[u]:
                    continue                      # already linked, nothing to propose
                key = (u, v)
                scores[key] += weight[w]
                shared[key].append(w)

    out = []
    for (u, v), s in scores.items():
        if u in NEVER_PROPOSE or v in NEVER_PROPOSE:
            continue
        if u not in folder or v not in folder:
            continue                              # a link to a note that does not exist
        out.append({
            "a": u, "b": v,
            "a_folder": folder[u], "b_folder": folder[v],
            "score": round(s, 3),
            "via": sorted(shared[(u, v)], key=lambda w: degree.get(w, 0))[:4],
            "cross_folder": folder[u] != folder[v],
        })
    # Cross-folder pairs first at equal score: A Zettelkasten-style archive runs ~70% of its
    # connections across sections, and a link inside one folder is usually a
    # thing the reader would have found anyway.
    out.sort(key=lambda c: (-c["score"], not c["cross_folder"]))
    return out[:top_n]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--top", type=int, default=12)
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()

    adj, folder = load_graph()
    cands = adamic_adar(adj, folder, args.top)

    if args.json:
        json.dump({"candidates": cands, "notes": len(folder)}, sys.stdout, indent=2)
        print()
        return

    if not cands:
        print("No candidate links. Either the graph is well connected or too small.")
        return
    print(f"{len(cands)} candidate links, ranked. Each is a HYPOTHESIS: most should "
          f"be rejected.\nScored by Adamic-Adar, so a shared hub counts for almost "
          f"nothing and a shared\nrare note counts for a lot.\n")
    for i, c in enumerate(cands, 1):
        tag = "cross-folder" if c["cross_folder"] else f"both in {c['a_folder']}"
        print(f"{i:2d}. [{c['score']:.2f}] {c['a']}  <->  {c['b']}   ({tag})")
        print(f"     both connect to: {', '.join(c['via'])}")


if __name__ == "__main__":
    main()
