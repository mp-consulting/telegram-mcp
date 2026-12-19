---
name: telegram-group-digest
description: Summarize a busy Telegram group. Use when the user asks what happened in a group, for a recap or digest of a group chat, what was decided, or whether anything in a group concerns them.
---

# Group digest

## Steps

1. Find the group with `list_chats` (`kind: "group"`, `query`). `get_group` gives its members, so first names in
   the messages can be told apart.
2. Read the period asked for with `get_messages` (`chat`, `after`, `limit: 200`); page with `before` if the group
   wrote more than that. Without a period, read the unread messages, or the last two days.
3. Write the digest in this order:
   - **For you**: questions addressed to the user, messages quoting theirs, tasks given to them.
   - **Decisions and dates**: what was agreed, with who said it and when.
   - **Open questions**: asked and not answered.
   - **The rest** in one or two lines, with the number of messages it covers.
4. Offer to answer what is addressed to the user (`send_message` with `reply_to`), or to mark the group as read
   (`mark_read`).

## Rules

- Attribute decisions to people by name. Do not merge two people's positions.
- Polls, photos and voice notes: say they exist; do not guess their content or result.
- A group marked `only_admins_can_write` is an announcement channel: the user may not be able to answer there.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
