---
name: telegram-weekly-report
description: Weekly or monthly Telegram report. Use when the user asks for a summary, recap or statistics of their Telegram activity, who they talk to most, or how their week on Telegram went.
---

# Weekly report

## Steps

1. `chat_statistics` for the period (`after`, `before`; default the last 7 days): messages received and sent,
   busiest chats, busiest hours.
2. `needs_response` (`days: 7`): people still waiting for the user.
3. `awaiting_reply` (`days: 7`): people the user is waiting for.
4. Write the report:
   - **In short**: two sentences on volume and on what stands out compared with a normal week.
   - **Open on your side** and **open on theirs**: names, what about, since when.
   - **Where the messages came from**: the top chats, with groups and people apart.
   - **Noise**: groups with many messages and none from the user; suggest muting them in Telegram.
5. Offer the follow-ups: answer the people waiting, nudge the silent ones.

## Rules

- Counts come from the tools; never estimate.
- Keep message content out of the report unless it is needed to say what is open.
- This server cannot mute, archive or leave chats: say where to do it in Telegram.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
