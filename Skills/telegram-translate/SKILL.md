---
name: telegram-translate
description: Read and answer Telegram chats in another language. Use when the user asks what a message or a conversation in a language they do not read well says, or wants to reply to someone on Telegram in that person's language.
---

# Translate a chat

## Steps

1. Read the conversation with `get_messages` (`chat`, `limit`: 40), or the one message with `get_message`
   (`context`: 3).
2. Translate into the user's language, message by message, keeping who said what and when. Keep names, places,
   amounts, dates and times exactly as written.
3. Point out what a translation hides: a formal or informal tone, an idiom, a word with two readings, an
   abbreviation or slang you are not sure about.
4. To answer: ask what the user wants to say, or take their draft. Write it in the other person's language, in
   the register that person uses in the chat, and give the translation back so the user knows what is sent.
5. Send with `send_message` (`to`, `text`; `reply_to` to answer one message) only after the user has seen both
   versions and agreed.

## Rules

- When unsure of a meaning, say so and give both readings. Do not smooth it over.
- Voice notes, photos of text and documents are not read by this skill: say that they are there.
- Do not add politeness, emoji or content the user did not ask for.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
