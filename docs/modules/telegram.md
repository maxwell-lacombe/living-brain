# Telegram module (send to yourself)

Install with `--telegram`, or set `BRAIN_MODULE_TELEGRAM=1` in `.claude/brain.conf` and run `install.sh --upgrade`.

It does two things: delivers the morning brief to your phone (`BRAIN_BRIEF_DELIVERY="telegram"`), and sends job alerts (a failed pass, a refused commit, a sync stuck mid-rebase).

## Setup

1. In Telegram, message @BotFather, send `/newbot`, and copy the token.
2. `cp .claude/scripts/telegram.env.example ~/.claude/telegram.env && chmod 600 ~/.claude/telegram.env`
3. Put the token in `TELEGRAM_BOT_TOKEN`.
4. Send your new bot any message, then open `https://api.telegram.org/bot<TOKEN>/getUpdates` and copy `result[0].message.chat.id` into `TELEGRAM_ALLOWED_CHAT_ID`.
5. Test: `echo "hello from the brain" | python3 .claude/scripts/brain-telegram-send.py`

## Hard-scoped to you

The destination comes only from `TELEGRAM_ALLOWED_CHAT_ID`. There is no recipient argument or flag. A sender that can be pointed at someone else is one prompt injection away from messaging anyone; this one cannot be redirected without editing the file. Gate check 17 proves the absence of a destination argument on every commit.

## Rendering

The vault copy of the brief stays plain Markdown. The sender converts to Telegram HTML (three characters to escape, not MarkdownV2's eighteen, any of which would make a brief with a decimal point fail to send), sends one message per section, and notifies only on the first, so the bot is not muted after a week.

This module only sends. It does not receive messages or capture anything.
