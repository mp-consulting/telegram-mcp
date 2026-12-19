---
name: telegram-research
description: Find information in Telegram chats and answer questions from it. Use when the user asks what someone said on Telegram, to find a message, an address, a date, a price, a link or a file someone sent, or to summarize what was discussed with a person or in a group.
---

# Research

## Steps

1. Turn the question into searches. `search_messages` takes words (`query`), a person (`from`), a chat (`chat`),
   a period (`after`, `before`) and a `kind` (for instance `link`, `document`, `location`). Start narrow; widen if
   nothing comes back. Search matches whole words and word beginnings, without accents: try the other
   languages the user writes in, and synonyms.
2. A hit is one message. Read around it with `get_message` (`context: 5`) or `get_messages` (`around`) before
   concluding: the answer is often in the next message.
3. Answer the question first, then show the evidence: who said it, in which chat, when, quoted briefly.
4. If several messages disagree (a time that changed, a price that was renegotiated), give the latest and say
   that it replaced an earlier one.

## Rules

- Only what the messages say. If the history does not cover the period (see `telegram_status` for the range
  stored on this Mac), say so rather than answering "nothing found".
- Photos, voice notes and documents are not searchable by content, only by caption and file name.
- Quote sparingly and exactly; do not paraphrase a quote.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
