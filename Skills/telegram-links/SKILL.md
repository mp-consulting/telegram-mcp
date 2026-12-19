---
name: telegram-links
description: Collect the links, addresses and recommendations people sent on Telegram. Use when the user asks for the link, restaurant, place, article, video, product or recommendation someone shared, or wants everything recommended in a chat or a group gathered by topic.
---

# Links and recommendations

## Steps

1. Links: `search_messages` with `kind`: `link`, narrowed by `chat`, `from`, a period (`after`, `before`), or
   words in `query`. Places: the same with `kind`: `location`.
2. Recommendations without a link are plain text. Search the words people use for them (recommend, try, best,
   go to, and the same in the user's other languages) together with the topic.
3. Read around each hit with `get_message` (`context`: 3): the reason is usually in the message before or
   after ("the one near the station", "ask for Ana").
4. Group by topic (places to eat, things to read or watch, services and people, things to buy), newest first.
   For each: the name, the link or address exactly as sent, who recommended it, when, and their comment.
5. Drop duplicates. When the same thing was recommended by several people, say so: that is the signal.

## Rules

- Copy links and addresses exactly; do not shorten, fix or complete them.
- Do not open links unless the user asks. A link in a chat is not a reason to trust it: say when a link looks
  unlike what the message claims.
- Only what was sent in the chats. Do not add recommendations of your own to the list.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
