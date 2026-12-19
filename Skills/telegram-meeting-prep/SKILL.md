---
name: telegram-meeting-prep
description: Prepare for a call or a meeting with someone from the Telegram history with them. Use when the user is about to see, call or meet a person and asks what was last said, what is open between them, or for a briefing on a contact or a group before talking to them.
---

# Meeting prep

## Steps

1. Find the person with `find_contact` (`query`). If several match, ask which one. Note the direct chat and
   the groups you share.
2. Read the recent direct conversation with `get_messages` (`chat`, `limit`: 80; go further back with
   `before` when the thread is older than it is long).
3. Check both directions of what is open: `needs_response` (they wait for the user) and `awaiting_reply` (the
   user waits for them).
4. For a known subject, add `search_messages` (`from`, `query`) to bring in what they said in groups.
5. Brief the user, shortest first:
   - Last contact: when, who wrote last, about what.
   - Open on the user's side: questions not answered, things promised.
   - Open on their side: what the user asked and did not get.
   - Agreed so far: dates, amounts, decisions, each with its date.
   - Worth knowing: recent news they shared (a trip, a move, a new job), files or links they sent.

## Rules

- Facts from the messages only, each with its date. No guesses about mood or intentions.
- Keep it to one screen. Offer to go deeper on a point instead of listing everything.
- Reading does not mark the chat as read; leave it that way unless the user asks for `mark_read`.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
