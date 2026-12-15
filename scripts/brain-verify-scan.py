#!/usr/bin/env python3
"""
brain-verify-scan.py: the per-file checks of brain-verify.sh, each in one pass.

The gate used to run these one shell command at a time: a grep per link
(check 4), a recursive grep of the vault per note (check 5), an awk or a grep
per note, key or tag (checks 7 to 10), and a recursive grep of the whole tree
per retired phrase (check 15). On a vault of a few hundred notes that made a run
take 10 minutes or more. A push holds the sync lock while the pre-commit hook
runs the gate, and a session-start pull waits only 10 seconds for it, so pulls
gave up: every Claude Code session on the machine, in any project, started late
and without the other machine's latest changes.

The gate still decides what is checked. Each subcommand reads the file list the
gate's own `find -print0` or glob wrote, visits the files in that order, and
prints only FAIL lines, worded exactly as the shell printed them, so a clean run
prints nothing and the gate's output does not change. `retired` and `parses`
print file names instead, for the gate to run its old command on alone.

  broken TARGETS           check 4   [[links]] that name no line of TARGETS
  reachable LINKERS COUNT  check 5   notes no file in LINKERS links to; the
                                     hub-only count is written to COUNT
  frontmatter              check 7   notes missing type, created, updated, tags
  tags REGISTRY            check 7b  frontmatter tags not listed in REGISTRY
  provenance               check 8   notes missing source_grade, verified,
                                     or (Decisions) review_date
  companies                check 9   company notes missing company_type or
                                     relation
  queue COUNT              check 10  queued captures that were pruned; the
                                     queued and total counts go to COUNT
  leaks                    check 13  tracked files holding a credential
  retired PATTERNS         check 15  prints, NUL-separated, the files holding
                                     any phrase; the gate then greps only those
  parses                   check 16  prints, NUL-separated, the .py files that
                                     fail to parse; the gate re-checks only those

Reads files, writes stdout and COUNT, nothing else.
"""

import ast
import os
import re
import subprocess
import sys
from concurrent.futures import ProcessPoolExecutor


def decode(raw):
    """Bytes to text that encodes back to the same bytes. A note with a stray
    invalid byte still has its FAIL line printed exactly as grep would have."""
    return raw.decode("utf-8", "surrogateescape")


def encode(text):
    return text.encode("utf-8", "surrogateescape")


def listed(stream):
    """The NUL-separated paths `find -print0` wrote, in find's order."""
    return [decode(p) for p in stream.read().split(b"\0") if p]


def text_of(path):
    """A file's whole text, or None when it cannot be read, which is when the
    shell's perl or awk printed nothing for it."""
    try:
        with open(encode(path), "rb") as f:
            return decode(f.read())
    except OSError:
        return None


def lines_of(path):
    """A list file's lines, compared whole, as grep -qxF compared them."""
    return set((text_of(path) or "").split("\n"))


def say(line):
    sys.stdout.buffer.write(encode(line) + b"\n")


def frontmatter(text):
    """The gate's definition, awk '/^---$/{n++; next} n==1{print} n>=2{exit}':
    the lines between the first two lines that are exactly ---, wherever in the
    file those fall. Lines split on newline only, as awk splits them, so a
    `---` ending in a carriage return is not a delimiter here either."""
    lines = text.split("\n")
    if text.endswith("\n"):
        lines.pop()
    out, n = [], 0
    for line in lines:
        if line == "---":
            n += 1
        elif n == 1:
            out.append(line)
        elif n >= 2:
            break
    return out


def has(fm, key):
    """grep -q '^key:' over the frontmatter lines."""
    prefix = key + ":"
    return any(line.startswith(prefix) for line in fm)


# Check 4 took its links from `perl -0pe 's/```.*?```//gs; s/`[^`\n]*`//g'`
# (fenced blocks out, then inline code), then grep -oE '\[\[[^]|#]+', then
# sed 's/^\[\[//;s/[[:space:]]*$//'. Same three steps, same order.
FENCED = re.compile(r"```.*?```", re.S)
INLINE = re.compile(r"`[^`\n]*`")
LINK = re.compile(r"\[\[([^\]|#\n]+)")
SPACE = " \t\n\v\f\r"  # sed's [[:space:]], as the C locale defines it


def sort_u(items):
    """The `sort -u` the shell piped each note's links through, run as is, so
    FAIL lines keep its order and its idea of a duplicate under whatever
    locale the gate runs in. Only a note with a broken link gets this far."""
    r = subprocess.run(["sort", "-u"], input=encode("".join(i + "\n" for i in items)),
                       stdout=subprocess.PIPE, check=True)
    return decode(r.stdout).split("\n")[:-1]


def broken(targets_path):
    targets = lines_of(targets_path)
    for path in listed(sys.stdin.buffer):
        text = text_of(path)
        if text is None:
            continue
        text = INLINE.sub("", FENCED.sub("", text))
        links = [m.group(1).rstrip(SPACE) for m in LINK.finditer(text)]
        if all(not link or link in targets for link in links):
            continue
        for link in sort_u(links):
            if link and link not in targets:
                say(f"  FAIL BROKEN in {path}: [[{link}]]")


# Check 5 asked, once per note, grep -rlE '\[\[<name>(\]\]|\|)'. These find,
# for every note at once, each [[ and each place after it that a ]] or a |
# begins, and look up the text between. Lookaheads, so [[[Name]] still counts.
OPENS = re.compile(r"(?=\[\[)")
CLOSES = re.compile(r"(?=\]\]|\|)")
HUBS = re.compile(r"\./(Daily|MOCs)/")


def linked_names(text, names, longest):
    """Every name in `names` that text links as [[name]] or [[name|alias]].
    Matched as literal text, case-sensitive, within one line, as grep did."""
    found = set()
    for m in OPENS.finditer(text):
        start = m.start() + 2
        eol = text.find("\n", start)
        if eol < 0:
            eol = len(text)
        seg = text[start:min(eol, start + longest + 2)]
        for c in CLOSES.finditer(seg):
            name = seg[:c.start()]
            if name in names:
                found.add(name)
    return found


def reachable(linkers_path, count_path):
    notes = listed(sys.stdin.buffer)
    name_of = {}
    for path in notes:
        name = path.rsplit("/", 1)[-1]
        name_of[path] = name[:-3] if name.endswith(".md") else name
    names = set(name_of.values())
    longest = max((len(n) for n in names), default=0)
    with open(encode(linkers_path), "rb") as f:
        linkers = listed(f)
    linked_from = {}
    for src in linkers:
        text = text_of(src)
        if text is None:
            continue
        for name in linked_names(text, names, longest):
            linked_from.setdefault(name, []).append(src)
    hubonly = 0
    for path in notes:
        name = name_of[path]
        if name in ("Home", "CLAUDE", "global-claude"):
            continue
        # The shell dropped a linker with `grep -vF "$f"`, any path containing
        # this note's path, which in practice is the note itself.
        srcs = [s for s in linked_from.get(name, ()) if path not in s]
        if not srcs:
            say(f"  FAIL UNREACHABLE: {path}")
        elif all(HUBS.match(s) for s in srcs):
            hubonly += 1
    with open(count_path, "w") as f:
        f.write(f"{hubonly}\n")


def frontmatter_keys():
    for path in listed(sys.stdin.buffer):
        fm = frontmatter(text_of(path) or "")
        for key in ("type", "created", "updated", "tags"):
            if not has(fm, key):
                say(f"  FAIL FM({key}): {path}")


# Check 7b turned each frontmatter `tags:` line into tags with
# awk 'gsub(/tags: \[|\]/,""); gsub(/, /,"\n")', no trimming after.
TAG_SYNTAX = re.compile(r"tags: \[|\]")


def tags(registry_path):
    registry = lines_of(registry_path)
    for path in listed(sys.stdin.buffer):
        for line in frontmatter(text_of(path) or ""):
            if not line.startswith("tags:"):
                continue
            for tag in TAG_SYNTAX.sub("", line).replace(", ", "\n").split("\n"):
                if tag and tag not in registry:
                    say(f"  FAIL TAG '{tag}' not in registry: {path}")


def provenance():
    for path in listed(sys.stdin.buffer):
        fm = frontmatter(text_of(path) or "")
        if not has(fm, "source_grade"):
            say(f"  FAIL NO-GRADE: {path}")
        if not has(fm, "verified"):
            say(f"  FAIL NO-VERIFIED: {path}")
        if path.startswith("./Decisions/") and not has(fm, "review_date"):
            say(f"  FAIL NO-REVIEW-DATE: {path}")


def starts_a_line(text, prefix):
    """grep -q '^prefix' over a whole file."""
    return text.startswith(prefix) or ("\n" + prefix) in text


def companies():
    for path in listed(sys.stdin.buffer):
        if not os.path.exists(encode(path)):
            continue
        text = text_of(path) or ""
        if not starts_a_line(text, "company_type:"):
            say(f"  FAIL NO-TYPE: {path}")
        if not starts_a_line(text, "relation:"):
            say(f"  FAIL NO-RELATION: {path}")


def awk_field(line, n):
    """awk's $n under the default field separator: runs of space, tab and
    newline split, and leading and trailing ones are ignored."""
    fields = [f for f in re.split(r"[ \t\n]+", line) if f]
    return fields[n - 1] if len(fields) >= n else ""


def queue(count_path):
    queued = total = 0
    for path in listed(sys.stdin.buffer):
        if not os.path.exists(encode(path)):
            continue
        total += 1
        text = text_of(path) or ""
        flag = next((awk_field(line, 2) for line in frontmatter(text)
                     if line.startswith("distilled:")), "")
        if flag == "false":
            queued += 1
            if "_[pruned" in text:
                say(f"  FAIL PRUNED-BUT-QUEUED: {path}")
    with open(count_path, "w") as f:
        f.write(f"{queued} {total}\n")


def retired(patterns_path):
    """Every listed file whose bytes hold any phrase, binary files included.
    That is every file `grep -F` could match, since grep matches within a line
    and no phrase holds a newline, so the gate's per-phrase grep over these
    alone prints what it printed over the whole tree. Plain `grep -rF -f` is no
    substitute on macOS: BSD grep tries each pattern on each line, and one
    such pass over the vault took 227 seconds."""
    pats = [encode(p) for p in (text_of(patterns_path) or "").split("\n") if p]
    out = sys.stdout.buffer
    for path in listed(sys.stdin.buffer):
        try:
            with open(encode(path), "rb") as f:
                data = f.read()
        except OSError:
            continue
        if any(p in data for p in pats):
            out.write(encode(path) + b"\0")


def leak_kinds(p):
    """One tracked file, skipped, read and redacted exactly as check 13 always
    did it, so the pool below changes when files are read and nothing else."""
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from brain_redact import redact
    if not p or not os.path.isfile(p):
        return None
    if p.endswith((".png", ".jpg", ".jpeg", ".pdf", ".gif", ".webp")):
        return None
    try:
        s = open(p, encoding="utf-8").read()
    except (OSError, UnicodeDecodeError):
        return None
    _, kinds = redact(s)
    return kinds


def leaks():
    """Check 13 over a few processes. In one it can take 10 to 20 seconds on a
    vault holding a few multi-megabyte HTML files, so the files are shared out;
    lines still print in git ls-files order.
    A process pool, not multiprocessing.Pool: when a worker dies, the pool
    raises rather than waiting forever on its task, and a gate that never
    returns would hold the sync lock indefinitely."""
    files = subprocess.run(["git", "ls-files", "-z"], capture_output=True, text=True).stdout.split("\0")
    try:
        with ProcessPoolExecutor(min(4, os.cpu_count() or 1)) as pool:
            found = list(pool.map(leak_kinds, files, chunksize=16))
    except Exception:
        # No worker processes here, or one died: one process reads them all,
        # which is all this check ever did.
        found = [leak_kinds(p) for p in files]
    for p, kinds in zip(files, found):
        if kinds:
            print(f"  FAIL SECRET in {p}: {', '.join(kinds)}")


def parses():
    """Check 16's Python half in one interpreter: prints, NUL-separated, the
    files whose parse raised. The gate re-runs only those the old way, one
    interpreter each, so a FAIL still shows that interpreter's own last lines."""
    out = sys.stdout.buffer
    for path in listed(sys.stdin.buffer):
        try:
            ast.parse(open(path).read())
        except Exception:
            out.write(encode(path) + b"\0")


COMMANDS = {
    "broken": broken,
    "reachable": reachable,
    "frontmatter": frontmatter_keys,
    "tags": tags,
    "provenance": provenance,
    "companies": companies,
    "queue": queue,
    "leaks": leaks,
    "retired": retired,
    "parses": parses,
}


def main(argv):
    if len(argv) < 2 or argv[1] not in COMMANDS:
        sys.stderr.write(__doc__)
        return 2
    COMMANDS[argv[1]](*argv[2:])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
