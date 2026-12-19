---
name: telegram-catch-up
description: Catch up on Telegram. Use when the user asks what they missed, what's new on Telegram, to go through their unread chats, or for a morning message review. Summarizes unread chats by importance and offers to reply or mark them read.
---

# Catch-up

## Steps

1. Call `unread_overview` (muted and archived chats are left out; pass `include_muted: true` only if the user
   asks about everything). It returns each unread chat with its latest unread messages.
2. If a chat has more unread messages than were returned and it looks important, read the rest with
   `get_messages` (`chat`, `after` set to the oldest unread message's time).
3. Sort what you found into three groups:
   - **Needs you**: a direct question, a request, something with a date, a person waiting.
   - **Worth knowing**: news from people the user talks to, decisions made in groups.
   - **Noise**: greetings, forwarded jokes, long group chatter that asks nothing of the user.
4. Present it compactly: one line per chat for the first two groups (who, what they want, when it arrived), and
   one line in total for the noise ("12 more messages in 3 groups, nothing addressed to you").
   Voice notes, photos and documents have no text: say that one arrived, do not guess its content.
5. Offer the next step: draft replies (`send_message`), react with a quick acknowledgement
   (`react_to_message`), or mark chats as read (`mark_read`).

## Rules

- Reading never marks anything as read. Call `mark_read` only when the user asks: the other person then sees
  blue ticks.
- Never send without showing the text first, unless the user dictated it word for word.
- Quote names and times as the tools return them; if `telegram_status` says the link is down, tell the user the
  list may be out of date.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
