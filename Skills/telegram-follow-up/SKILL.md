---
name: telegram-follow-up
description: Find Telegram messages the user sent that never got an answer and draft short nudges. Use when the user asks who hasn't replied on Telegram, what they are waiting on, or to chase or nudge someone.
---

# Follow-ups

## Steps

1. Call `awaiting_reply` (`days: 14`, `min_days: 2`; adjust if the user names a period). Each result is a
   chat where the user wrote last and nobody answered since.
2. Drop what needs no answer: a thank-you, an "ok", a closing message. If unsure, read the end of the
   conversation with `get_messages`.
3. Present the list: who, what was asked, how many days ago, and whether the message was read (a read message
   with no reply is a different situation from one that was never delivered).
4. Ask which ones to chase. For each, draft one short, friendly line that refers to the original ask, in the
   language of that chat, and send it with `send_message` (`reply_to` the original message's `id`) once the user
   agrees.

## Rules

- One nudge per conversation. If the user already nudged recently, say so instead of drafting another.
- No guilt, no invented deadlines.
- Never send without the user's go-ahead on the exact text.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
