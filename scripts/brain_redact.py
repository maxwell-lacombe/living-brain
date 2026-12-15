#!/usr/bin/env python3
"""
brain_redact.py

Strips credentials out of capture text before it is ever written into the vault.

A capture pipeline ingests whatever the owner sends themselves, and people paste
credentials into chats. That is not a mistake to train out of anyone, it is a
permanent property of a system that ingests everything, so the pipeline handles
it instead.

This is the one sanctioned exception to the verbatim-capture rule, and it is
narrow on purpose: the marker records that a credential was present and what
kind, so the audit trail still proves what was sent. What it does not do is keep
a working key in a git repo. Captures are .md files, so a .gitignore that
protects *.env does nothing for them; this is the layer that does.

Used as a module by the sweeps, or as a filter:  cat x | python3 brain_redact.py
"""

import re
import sys

# Ordered most specific first. Each pattern is anchored on a distinctive prefix
# or shape so ordinary prose is never touched: the cost of a false positive is a
# silently mangled thought, which is worse than the leak this prevents.
PATTERNS = [
    ("private-key-block",
     re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----",
                re.S)),
    ("anthropic-api-key",   re.compile(r"\bsk-ant-[A-Za-z0-9_-]{20,}")),
    ("openai-api-key",      re.compile(r"\bsk-(?:proj-|svcacct-|admin-)?[A-Za-z0-9_-]{32,}")),
    ("aws-access-key-id",   re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    ("google-api-key",      re.compile(r"\bAIza[0-9A-Za-z_-]{35}\b")),
    ("github-token",        re.compile(r"\bgh[pousr]_[A-Za-z0-9]{36,}")),
    ("slack-token",         re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}")),
    ("telegram-bot-token",  re.compile(r"\b\d{8,10}:[A-Za-z0-9_-]{30,}")),
    ("jwt",                 re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}")),
    ("bearer-token",        re.compile(r"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]{20,}")),
    # Passwords generated as six dashed groups of four hex digits (24 hex digits).
    # The shape is distinctive enough that prose never matches.
    ("dashed-hex-secret",   re.compile(r"\b[0-9a-fA-F]{4}(?:-[0-9a-fA-F]{4}){5}\b")),
    # Assignment form catches keys whose own shape is unremarkable, e.g.
    # AZURE_OPENAI_API_KEY=<32 hex>. Requires the variable name to say secret.
    ("assigned-secret",     re.compile(
        r"(?i)\b([a-z0-9_]*(?:token|secret|api[_-]?key|password|passwd|credential)[a-z0-9_]*)"
        r"\s*[:=]\s*[\"']?([A-Za-z0-9._~+/=-]{16,})[\"']?")),
]


def _looks_like_a_key(v):
    """
    Only for the assignment form, whose variable-name trigger is loose enough to
    catch prose. Real credentials are dense alphanumeric strings; the things that
    trip this rule and should not are shell fragments and paths, which carry
    punctuation. In practice a 64-char hex token has zero non-alphanumeric
    characters, while a sentence about reading an API key variable from the
    environment has several in forty.
    Erring toward the false negative here is deliberate: the shape-specific
    patterns above catch the named vendors regardless, and a redaction marker
    landing in the middle of a real thought is its own kind of data loss.
    """
    punct = sum(not c.isalnum() for c in v)
    return punct <= 3 and punct / len(v) <= 0.15


def redact(text):
    """Returns (clean_text, [kinds_found]). Idempotent: markers are never re-hit."""
    found = []

    def mark(kind):
        if kind not in found:
            found.append(kind)
        return f"[redacted: {kind}]"

    for kind, rx in PATTERNS:
        if kind == "assigned-secret":
            # Keep the variable name. Which key leaked is the useful half, and
            # it is what tells you what to rotate.
            def sub(m):
                if m.group(2).startswith("[redacted") or not _looks_like_a_key(m.group(2)):
                    return m.group(0)
                return f"{m.group(1)}={mark(kind)}"
            text = rx.sub(sub, text)
        else:
            text = rx.sub(lambda m: mark(kind), text)
    return text, found


if __name__ == "__main__":
    out, kinds = redact(sys.stdin.read())
    sys.stdout.write(out)
    if kinds:
        sys.stderr.write("redacted: " + ", ".join(kinds) + "\n")
