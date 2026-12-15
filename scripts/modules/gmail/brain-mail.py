#!/usr/bin/env python3
"""
brain-mail.py

Reads your Gmail over IMAP, so the brain does not depend on an account-scoped
connector for personal mail.

Why this exists rather than a Gmail connector: connectors are configured on the
Claude account, so a connector authenticated to your mailbox is usable from any
session on that account, including one that is not yours if the account is
shared. No rule in the vault fixes that, because rules live in this vault and
other sessions never read it. Credentials you hold, on a machine you own, remove
the thing to reach. It is also the only version that survives a headless cron
run, where interactive OAuth does not.

READ-ONLY, STRUCTURALLY. Every mailbox is opened with readonly=True, so the
server refuses flag changes rather than this file promising not to make them.
Fetches use BODY.PEEK, which never sets \\Seen even on a writable mailbox. There
is no smtplib import, no store, no copy, no expunge: it cannot label, archive,
move, delete, mark read, send, or draft. The brain's only outbound channel is
Telegram to your own chat, and this file has no part in it.

Search goes through Gmail's own index via X-GM-RAW rather than raw IMAP SEARCH.
The full reasoning, and the ways this fails silently, is in
docs/modules/gmail.md in the living-brain kit. Read that before changing any query.

  --self     from:me to:me, the self-note capture channel
  --travel   confirmations that feed location triggers in Agent/triggers.md
  --inbox    recent mail for the brief's mail and radar section
  --query    an arbitrary Gmail search string, for ad-hoc work
"""

import argparse
import email
import email.policy
import imaplib
import json
import os
import sys

HOST = "imap.gmail.com"
ENVF = os.path.expanduser(os.environ.get("GMAIL_ENV", "~/.claude/gmail.env"))

# All Mail is a superset including archived mail, which is where travel
# confirmations actually live once they are filed. The name contains a space and
# MUST stay quoted or the server answers "Could not parse command" and the search
# silently returns nothing.
ALL_MAIL = '"[Gmail]/All Mail"'

QUERIES = {
    "self":   "from:me to:me newer_than:{days}d",
    "inbox":  "in:inbox newer_than:{days}d",
    # Long window on purpose: a flight booked in June for September is exactly
    # what a location trigger needs, and a 3-day window would never see it.
    #
    # Precision matters more than recall here, because every false positive is a
    # location the brain might act on. Bare words were tried first and were
    # useless: "confirmation" matched Stripe debits, rent, and a VPN receipt;
    # "trip" matched newsletters titled "Inside Our Seattle Research Trip". So
    # this is sender-anchored, with quoted phrases for the subject fallback.
    # Gmail's index handles real phrase search, which raw IMAP SEARCH cannot.
    # Anchor on booking-shaped PHRASES, not senders. Sender matching was tried and
    # failed the other way: from:united.com returned thirty MileagePlus promos and
    # zero bookings, because airlines send far more marketing than confirmations.
    # An airline's promo list and its booking robot share a domain; they do not
    # share a subject line.
    "travel": (
        "newer_than:120d AND "
        "subject:(\"boarding pass\" OR \"flight confirmation\" OR \"your flight\""
        " OR \"e-ticket\" OR \"travel itinerary\" OR \"your itinerary\""
        " OR \"trip confirmation\" OR \"hotel confirmation\""
        " OR \"reservation confirmed\" OR \"booking confirmed\""
        " OR \"confirmation number\" OR \"you're all set\") "
        "-subject:(offer OR bonus OR deals OR earn OR sale OR \"buy miles\" OR survey) "
        "-from:(news OR deals OR offers OR marketing OR newsletter)"
    ),
}


def load_accounts():
    """
    You may have more than one mailbox, so every mode searches all of them.

    A single-mailbox reader is not just incomplete, it is misleading: searching
    one address and finding nothing reads as "no such mail exists", which is the
    exact silent-zero failure this whole script keeps running into. An empty
    travel search once meant "wrong mailbox", not "no travel".

    Accounts are GMAIL_ADDRESS / GMAIL_APP_PASSWORD, then _2, _3, and so on.
    """
    if not os.path.exists(ENVF):
        sys.exit(
            f"No credentials at {ENVF}\n"
            "  cp .claude/scripts/gmail.env.example ~/.claude/gmail.env\n"
            "  chmod 600 ~/.claude/gmail.env\n"
            "  then add an app password from https://myaccount.google.com/apppasswords"
        )
    env = {}
    with open(ENVF) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                env[k.strip()] = v.strip().strip('"').strip("'")

    accounts = []
    for suffix in [""] + [f"_{n}" for n in range(2, 6)]:
        addr = env.get(f"GMAIL_ADDRESS{suffix}")
        pw = env.get(f"GMAIL_APP_PASSWORD{suffix}")
        if addr and pw:
            accounts.append({"address": addr, "password": pw.replace(" ", "")})
    if not accounts:
        sys.exit(f"No GMAIL_ADDRESS / GMAIL_APP_PASSWORD pair found in {ENVF}")
    return accounts


def gmail_search(m, mailbox, query, limit, headers_only=True):
    """
    Search via Gmail's index, then fetch.

    The literal is not optional for real queries. Passing a Gmail query as a
    normal quoted argument works only while it is a single bare word; anything
    with parentheses, a colon, or spaces returns BAD "Could not parse command".
    Setting m.literal and calling search('UTF-8', 'X-GM-RAW') sends it as an IMAP
    literal, which handles all of it. Measured on a real mailbox: a
    ten-term raw IMAP SEARCH over All Mail did not finish in 120 seconds; the
    same thing through X-GM-RAW returned in 0.55.
    """
    typ, _ = m.select(mailbox, readonly=True)
    if typ != "OK":
        return []
    m.literal = query.encode("utf-8")
    try:
        typ, data = m.search("UTF-8", "X-GM-RAW")
    except imaplib.IMAP4.error:
        return []
    if typ != "OK" or not data or not data[0]:
        return []

    ids = data[0].split()[-limit:]
    spec = ("(BODY.PEEK[HEADER.FIELDS (DATE FROM TO SUBJECT MESSAGE-ID)])"
            if headers_only else "(BODY.PEEK[])")

    # One FETCH for the whole set, not one per message. Each command is a full
    # network round trip, so 22 of them took 80 seconds against a search that
    # itself took half a second. Batched, the same work is a single trip.
    idset = b",".join(reversed(ids)).decode()
    typ, raws = m.fetch(idset, spec)
    if typ != "OK" or not raws:
        return []

    out = []
    for item in raws:
        if not isinstance(item, tuple) or len(item) < 2:
            continue
        msg = email.message_from_bytes(item[1], policy=email.policy.default)
        rec = {
            "message_id": (msg.get("Message-ID") or "").strip("<>"),
            "date": msg.get("Date", ""),
            "from": msg.get("From", ""),
            "to": msg.get("To", ""),
            "subject": msg.get("Subject", ""),
            "body": "",
        }
        if not headers_only:
            body = ""
            if msg.is_multipart():
                for part in msg.walk():
                    if part.get_content_type() == "text/plain":
                        try:
                            body = part.get_content()
                            break
                        except Exception:
                            continue
            else:
                try:
                    body = msg.get_content()
                except Exception:
                    body = ""
            rec["body"] = (body or "").strip()[:8000]
        out.append(rec)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--self", action="store_true")
    ap.add_argument("--travel", action="store_true")
    ap.add_argument("--inbox", action="store_true")
    ap.add_argument("--query", help="arbitrary Gmail search string")
    ap.add_argument("--days", type=int, default=3)
    # Anchored window, for "everything since the last brief". A fixed --days
    # silently loses mail whenever a run is missed or late: --days 1 after a
    # 36-hour gap reads two thirds of the window. The brief reads all mail since
    # the previous brief, which is a moving boundary, not a constant.
    ap.add_argument("--since", help="YYYY-MM-DD; overrides --days")
    ap.add_argument("--limit", type=int, default=40)
    ap.add_argument("--bodies", action="store_true",
                    help="fetch full bodies; slow, so only when the text is needed")
    a = ap.parse_args()
    if not (a.self or a.travel or a.inbox or a.query):
        ap.error("pick one of --self, --travel, --inbox, --query")

    accounts = load_accounts()
    wanted = [k for k in ("self", "travel", "inbox") if getattr(a, k)]
    result = {k: [] for k in wanted}
    if a.query:
        result["query"] = []
    errors = []

    for acct in accounts:
        try:
            m = imaplib.IMAP4_SSL(HOST)
            m.login(acct["address"], acct["password"])
        except Exception as e:
            # One unreachable mailbox must not take the others down with it.
            # A .edu account on Google Workspace is the likely case: admins can
            # disable IMAP or app passwords outright, and that is a fact to
            # report rather than a crash.
            errors.append({"account": acct["address"], "error": str(e)[:200]})
            continue
        try:
            for name in wanted:
                q = QUERIES[name].format(days=a.days)
                if a.since:
                    # Gmail wants slashes. `after:` is inclusive of the date, so
                    # the last brief's own day is re-read; duplicates are cheaper
                    # than a gap, and the brief dedupes by message_id anyway.
                    q = q.replace(
                        f"newer_than:{a.days}d",
                        "after:" + a.since.replace("-", "/"),
                    )
                # Bodies matter for self-notes (they become captures verbatim)
                # and for the brief. Travel only needs headers to spot a place.
                bodies = a.bodies or name in ("self", "inbox")
                for msg in gmail_search(m, ALL_MAIL, q, a.limit, headers_only=not bodies):
                    msg["account"] = acct["address"]
                    result[name].append(msg)
            if a.query:
                for msg in gmail_search(m, ALL_MAIL, a.query, a.limit,
                                        headers_only=not a.bodies):
                    msg["account"] = acct["address"]
                    result["query"].append(msg)
        finally:
            try:
                m.close()
            except Exception:
                pass
            try:
                m.logout()
            except Exception:
                pass

    # Which mailboxes were actually reached is part of the answer. Without it an
    # empty result is ambiguous between "nothing there" and "never looked".
    result["_accounts_searched"] = [a_["address"] for a_ in accounts
                                    if a_["address"] not in [e["account"] for e in errors]]
    if errors:
        result["_errors"] = errors

    json.dump(result, sys.stdout, indent=1, ensure_ascii=False)
    print()


if __name__ == "__main__":
    main()
