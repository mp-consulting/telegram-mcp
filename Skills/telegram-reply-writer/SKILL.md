---
name: telegram-reply-writer
description: Draft Telegram replies in the user's own voice. Use when the user asks to reply to, answer or write back to someone on Telegram, or to write a Telegram message to a person or group. Reads the conversation first and shows the text before sending.
---

# Reply writer

## Steps

1. Find the chat: `list_chats` with `query` (a name, a group subject or a phone number). If several match, ask.
2. Read the conversation with `get_messages` (`chat`, `limit: 40`). Note what the last messages ask, and how the
   user writes to this person: language, length, formality, emoji, whether they use punctuation.
3. Write the reply the way the user writes in this chat. Telegram messages are short: one to three sentences,
   no greeting line or signature unless the user's own messages have them. Answer every question asked.
4. Show the text and who it goes to. When the reply answers one message among several, say you will quote it
   (`reply_to` with that message's `id`).
5. Once the user agrees, send with `send_message` (`to`, `text`, optionally `reply_to`). The server may still
   ask the user to confirm in the menu bar app.
6. A typo in a message just sent can be fixed with `edit_message` (within about 15 minutes); a message sent
   to the wrong chat can be removed for everyone with `delete_message`.

## Rules

- Send only what the user approved, to the chat they named. Never send to a group when they meant one person.
- Do not invent facts, dates or promises. If the answer needs something only the user knows, ask.
- A new number that is not in any chat: check it first with `check_numbers`.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
