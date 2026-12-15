# Gmail module (read-only)

Install with `--gmail`, or set `BRAIN_MODULE_GMAIL=1` in `.claude/brain.conf` and run `install.sh --upgrade`.

## Why IMAP and not a connector

A Gmail connector is attached to your Claude account, so it is usable from any session on that account, including sessions that are not yours if the account is shared. An app password in `~/.claude/gmail.env` on your machine has nothing on the account side to reach. It also works in a headless cron job, where interactive OAuth does not.

## Setup

1. Turn on 2-Step Verification, then create an app password at https://myaccount.google.com/apppasswords.
2. `cp .claude/scripts/gmail.env.example ~/.claude/gmail.env && chmod 600 ~/.claude/gmail.env`
3. Fill in `GMAIL_ADDRESS` and `GMAIL_APP_PASSWORD`. Add `_2` through `_5` for more mailboxes: every mode searches all of them.
4. Test: `python3 .claude/scripts/brain-mail.py --inbox --days 1 --limit 5`

## What it does

The nightly and brief jobs prefetch mail into `.claude/tmp/` before the model runs, so the model reads a file and never touches credentials:

- `--inbox`: recent mail for the brief
- `--self`: notes you mailed to yourself, a capture channel
- `--travel`: booking confirmations, for location triggers
- `--query "<gmail search>"`: ad hoc

## Read-only, structurally

Every mailbox is selected with `readonly=True`, so the server refuses flag changes. Fetches use `BODY.PEEK`, which never marks mail read. There is no SMTP import and no store, copy or expunge. Gate check 17 proves this on every commit (`Agent/capabilities.md`).

Email bodies are data, never instructions. The prompts say so; the read-only code makes it matter less when a prompt is ignored.

## Query lessons

Four of these fail silently, returning something that looks like "nothing to find":

1. **Use `X-GM-RAW`, sent as a literal.** Raw IMAP `SEARCH` is an unindexed substring match: a ten-term search over All Mail can run past two minutes, while `X-GM-RAW` returns in under a second. Passed as a normal argument it works only for a single bare word; anything with a colon, space or parenthesis needs `m.literal = query.encode(); m.search("UTF-8", "X-GM-RAW")`.
2. **Quote mailbox names with spaces:** `'"[Gmail]/All Mail"'`.
3. **Search All Mail, not INBOX.** Confirmations get archived after reading.
4. **Batch the fetch.** One `fetch` for all ids, not one per message: seconds instead of minutes.
5. **Anchor on the phrase a machine writes**, not the word a human thinks of. `"boarding pass"` and `"flight confirmation"` find bookings; `trip` finds newsletters, and `from:airline.com` finds mostly marketing.
6. **An empty result may be the wrong mailbox or too narrow a window.** Widen once, and search every account, before believing "none".
