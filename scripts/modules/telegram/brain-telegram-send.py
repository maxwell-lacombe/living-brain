#!/usr/bin/env python3
"""
brain-telegram-send.py

Sends a message to you on Telegram. Reads the text on stdin.

This is the delivery half of the morning brief and the jobs' alert channel. It
works while your laptop is shut, which a draft in a mailbox never does.

HARD-SCOPED TO YOU. The destination is TELEGRAM_ALLOWED_CHAT_ID and there is no
argument or flag that redirects it. The rule: the only thing the brain can send
is addressed to you. A send tool with a destination parameter is one
prompt-injection away from being a send-to-anyone tool; this one cannot be
pointed elsewhere without editing the file.

  echo "text" | brain-telegram-send.py
  brain-telegram-send.py --file brief.md
  brain-telegram-send.py --file brief.md --dry-run   # print payloads, send nothing
  brain-telegram-send.py --document report.pdf --caption "text"   # attach a file

Exit 0 on success, 1 on failure, and it prints why. A failed send must be loud:
the nightly writes the brief into Daily/ regardless, so a silent failure would
leave you with a brief you never saw and no sign anything went wrong.

DOCUMENTS. --document sends one file (a finished PDF, say) so it lands on your
phone and you can forward it yourself. It uses the same env-only
chat id as text; there is still no destination argument anywhere in this file.

FORMATTING. Everything below exists because Telegram is a
different medium from a note, and the brief was being written for the note.

The vault copy stays plain Markdown, because it is an Obsidian note and has to
stay one. This script is the only place that knows about Telegram, so the
rendering lives here rather than in Agent/brief.md. Writing the brief as HTML at
the source would corrupt the archive to suit the transport.

  - parse_mode=HTML, not MarkdownV2. HTML escapes three characters (& < >);
    MarkdownV2 escapes eighteen, including . - ( ) + = ! and #, every one of
    which appears in an ordinary brief ("$500B", "up 13%", "2026-01-31").
    MarkdownV2 would mean a brief that silently fails to send on a decimal point.
  - One message per section, because Telegram has no headings. Bubble
    boundaries are the only structural device the medium actually has, so the
    sections become the bubbles.
  - Only the first message notifies. Seven pings at 06:00 trains you to mute
    the bot, which costs the entire channel.
"""

import argparse
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

ENVF = os.path.expanduser(os.environ.get("TELEGRAM_ENV", "~/.claude/telegram.env"))
LIMIT = 3800  # Telegram hard-caps at 4096; leave room for the section label

# A section starts at a Markdown heading or at a bolded numbered heading, which
# is the shape Agent/brief.md's seven sections actually use.
SECTION_RE = re.compile(
    r"^(?:#{1,6}\s+(?P<h>.+?)|\*\*(?P<n>\d+)\.\s+(?P<t>[^*]+?)\*\*)\s*:?\s*$"
)


def load_env():
    if not os.path.exists(ENVF):
        sys.exit(f"No credentials at {ENVF}")
    env = {}
    with open(ENVF) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip().strip('"').strip("'")
    if not env.get("TELEGRAM_BOT_TOKEN"):
        sys.exit(f"TELEGRAM_BOT_TOKEN missing from {ENVF}")
    if not env.get("TELEGRAM_ALLOWED_CHAT_ID"):
        sys.exit(f"TELEGRAM_ALLOWED_CHAT_ID missing from {ENVF}; refusing to send")
    return env


def strip_frontmatter(text):
    """Drop a leading YAML block, so a whole daily note can be piped in as-is."""
    if text.startswith("---\n"):
        end = text.find("\n---", 4)
        if end != -1:
            return text[end + 4:].lstrip("\n")
    return text


def to_html(text):
    """
    Markdown to the subset of HTML Telegram accepts.

    Order is load-bearing. Escape first, or a literal < in the text closes a tag
    that was never opened and Telegram rejects the whole message. Stash code
    spans second, so bold markers inside `code` are left alone: <code> cannot be
    combined with any other entity, and a stray <b> inside it is a hard reject.
    """
    text = text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

    spans = []

    def stash(m):
        spans.append(m.group(1))
        return f"\x00{len(spans) - 1}\x00"

    text = re.sub(r"`([^`\n]+)`", stash, text)
    text = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", text, flags=re.S)

    # [[Wikilinks]] are vault syntax and mean nothing here, but the note name is
    # the citation and the citation is the point: it is how you catch a wrong
    # note instead of believing it. Keep the name, drop the brackets.
    text = re.sub(r"\[\[([^\]|]+?)(?:\|[^\]]+?)?\]\]", r"<i>\1</i>", text)

    out = []
    for line in text.split("\n"):
        stripped = line.lstrip()
        indent = len(line) - len(stripped)
        if stripped.startswith(("- ", "* ")):
            line = " " * indent + "• " + stripped[2:]
        out.append(line)
    text = "\n".join(out)

    for i, span in enumerate(spans):
        text = text.replace(f"\x00{i}\x00", f"<code>{span}</code>")
    return text


def split_sections(text):
    """
    Split into (label, body) on section headings. Anything before the first
    heading is the preamble and rides with the first section rather than
    becoming a lonely bubble.
    """
    sections, label, buf = [], None, []
    for line in text.split("\n"):
        m = SECTION_RE.match(line)
        if m:
            if label is not None or any(l.strip() for l in buf):
                sections.append((label, "\n".join(buf).strip()))
            label = m.group("h") or f"{m.group('n')} · {m.group('t').strip()}"
            buf = []
            continue
        buf.append(line)
    if label is not None or any(l.strip() for l in buf):
        sections.append((label, "\n".join(buf).strip()))

    # A preamble with no heading of its own merges into the section after it.
    if len(sections) > 1 and sections[0][0] is None:
        head, nxt = sections[0], sections[1]
        sections[1] = (nxt[0], f"{head[1]}\n\n{nxt[1]}".strip())
        sections = sections[1:]
    return [(lbl, body) for lbl, body in sections if body]


def hard_wrap(body, limit):
    """Last resort for a section that will not fit: split on blank lines."""
    if len(body) <= limit:
        return [body]
    parts, cur = [], ""
    for para in body.split("\n\n"):
        while len(para) > limit:
            parts.append(para[:limit])
            para = para[limit:]
        if len(cur) + len(para) + 2 > limit:
            parts.append(cur.rstrip())
            cur = ""
        cur += para + "\n\n"
    if cur.strip():
        parts.append(cur.rstrip())
    return parts


def select_section(text, name):
    """
    Return one top-level section of a note, headings and all.

    A daily note holds the nightly's working sections as well as the brief, and
    the brief is the only part addressed to you. Without this, delivering
    Daily/YYYY-MM-DD.md ships you the distillation's own run log.
    """
    lines = text.split("\n")
    start = depth = None
    out = []
    for line in lines:
        m = re.match(r"^(#{1,6})\s+(.+?)\s*$", line)
        if m and start is None:
            if m.group(2).strip().lower() == name.strip().lower():
                start, depth = True, len(m.group(1))
            continue
        if m and start and len(m.group(1)) <= depth:
            break
        if start:
            out.append(line)
    if start is None:
        sys.exit(f"no section titled {name!r} in the input")
    return "\n".join(out).strip()


def build_messages(text, title=None):
    """Return the exact list of message bodies, already rendered to HTML."""
    text = strip_frontmatter(text.strip())
    sections = split_sections(text)
    if not sections:
        return []

    messages = []
    for label, body in sections:
        head = f"<b>{to_html(label)}</b>\n\n" if label else ""
        chunks = hard_wrap(body, LIMIT - len(head) - 40)
        for i, chunk in enumerate(chunks):
            prefix = head if i == 0 else f"<b>{to_html(label or '')} (cont.)</b>\n\n"
            messages.append(prefix + to_html(chunk))

    if title:
        messages[0] = f"<b>{to_html(title)}</b>\n\n" + messages[0]
    return messages


def send_document(path, caption, dry_run=False):
    """Send one file to your chat. Same hard scope as text: the chat id comes
    only from the env file, never from an argument."""
    if not os.path.isfile(path):
        sys.exit(f"no such file: {path}")
    size = os.path.getsize(path)
    if size > 50 * 1024 * 1024:
        sys.exit(f"{path} is {size} bytes; Telegram bots cap documents at 50 MB")
    caption = (caption or "")[:1024]
    name = os.path.basename(path).replace('"', "")
    if dry_run:
        print(f"dry run: would send {name} ({size} bytes), caption {caption!r}")
        return
    env = load_env()
    api = f"https://api.telegram.org/bot{env['TELEGRAM_BOT_TOKEN']}"
    chat = env["TELEGRAM_ALLOWED_CHAT_ID"]  # not a parameter, deliberately
    b = uuid.uuid4().hex
    body = b""
    for k, v in (("chat_id", chat), ("caption", caption)):
        body += f'--{b}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'.encode()
    body += (f'--{b}\r\nContent-Disposition: form-data; name="document"; filename="{name}"\r\n'
             f"Content-Type: application/octet-stream\r\n\r\n").encode()
    with open(path, "rb") as f:
        body += f.read()
    body += f"\r\n--{b}--\r\n".encode()
    req = urllib.request.Request(f"{api}/sendDocument", data=body,
                                 headers={"Content-Type": f"multipart/form-data; boundary={b}"})
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            payload = json.load(r)
            if not payload.get("ok"):
                sys.exit(f"telegram rejected the document: {payload}")
    except urllib.error.HTTPError as e:
        sys.exit(f"document send failed: {e.code} {e.read().decode()[:400]}")
    except (urllib.error.URLError, TimeoutError, OSError) as e:
        sys.exit(f"document send failed: {e}")
    print(f"sent {name} to your chat")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--file", help="read from a file instead of stdin")
    ap.add_argument("--title", help="header line prepended to the first message")
    ap.add_argument("--section", help="send only this top-level section, e.g. Brief")
    ap.add_argument("--dry-run", action="store_true",
                    help="print what would be sent and exit without sending")
    ap.add_argument("--no-split", action="store_true",
                    help="send as one message per 3800 chars, not one per section")
    ap.add_argument("--document", help="send this file as a document (still only to your chat)")
    ap.add_argument("--caption", help="plain-text caption for --document, max 1024 chars")
    a = ap.parse_args()

    if a.document:
        send_document(a.document, a.caption, a.dry_run)
        return

    text = open(a.file, encoding="utf-8").read() if a.file else sys.stdin.read()
    if not text.strip():
        sys.exit("nothing to send")

    if a.section:
        text = select_section(strip_frontmatter(text.strip()), a.section)

    if a.no_split:
        stripped = strip_frontmatter(text.strip())
        parts = [to_html(p) for p in hard_wrap(stripped, LIMIT)]
    else:
        parts = build_messages(text, a.title)

    if not parts:
        sys.exit("nothing to send after parsing")

    if a.dry_run:
        for n, part in enumerate(parts, 1):
            print(f"--- message {n}/{len(parts)}  ({len(part)} chars, "
                  f"notify={'yes' if n == 1 else 'no'}) ---")
            print(part)
            print()
        print(f"dry run: {len(parts)} message(s), nothing sent")
        return

    env = load_env()
    api = f"https://api.telegram.org/bot{env['TELEGRAM_BOT_TOKEN']}"
    chat = env["TELEGRAM_ALLOWED_CHAT_ID"]  # not a parameter, deliberately

    for n, part in enumerate(parts, 1):
        data = urllib.parse.urlencode({
            "chat_id": chat,
            "text": part,
            "parse_mode": "HTML",
            "disable_web_page_preview": "true",
            # One ping for the whole brief. Seven would train you to mute it.
            "disable_notification": "false" if n == 1 else "true",
        }).encode()
        try:
            with urllib.request.urlopen(f"{api}/sendMessage", data=data, timeout=30) as r:
                payload = json.load(r)
                if not payload.get("ok"):
                    sys.exit(f"telegram rejected message {n}: {payload}")
        except urllib.error.HTTPError as e:
            # A parse_mode failure arrives as 400 with the offending byte offset.
            # Print it: "can't parse entities" with no detail is unfixable.
            sys.exit(f"send failed on message {n}: {e.code} {e.read().decode()[:400]}")
        except (urllib.error.URLError, TimeoutError, OSError) as e:
            sys.exit(f"send failed on message {n}: {e}")
        if n < len(parts):
            time.sleep(0.5)  # Telegram throttles a single chat near 1 msg/sec

    print(f"sent {len(parts)} message(s) to your chat")


if __name__ == "__main__":
    main()
