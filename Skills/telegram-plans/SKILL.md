---
name: telegram-plans
description: Find the plans, dates and commitments made in Telegram chats. Use when the user asks what they agreed to on Telegram, what is planned this week, when and where something is happening, or wants the dates from a chat or a group listed or added to their calendar.
---

# Plans and dates

## Steps

1. Scope it. One chat or group: `get_messages` (`chat`, `after`). Everything recent: `list_chats`, then the
   chats with activity in the period. For a known subject, `search_messages` with `query` and `after`.
2. Look for what makes a plan: a day or a time, a place (also `search_messages` with `kind`: `location`), and
   somebody saying yes. Read the messages after a proposal with `get_message` (`context`: 5): plans change, and
   the last agreed version is the plan.
3. List them in date order: what, when, where, with whom, in which chat, and whether the user confirmed, was
   only asked, or has not answered. Put what needs an answer from the user first.
4. Turn relative days ("Thursday", "next week") into dates using the date of the message, not today's.
5. If the user wants them in a calendar and a calendar tool is available, propose the events and create them
   only after they agree.

## Rules

- A date somebody proposed is not a plan until the others agreed. Say "proposed" when that is all there is.
- Give the time as written, with the zone only if the chat mentions one. Do not guess a time that was not said.
- Nothing is sent from this skill. To confirm or decline, draft the reply and send it with `send_message` only
  on the user's go-ahead.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
