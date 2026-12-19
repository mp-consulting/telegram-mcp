---
name: telegram-voice-notes
description: List the voice notes received on Telegram, say what they say and save them. Use when the user asks which voice messages they have, who sent them voice notes, what a voice note says, to transcribe voice messages, or to save them to a folder.
---

# Voice notes

## Steps

1. Find them: `search_messages` with `kind`: `voice`, narrowed by `chat`, `from` or a period (`after`,
   `before`). Use `in`: `direct` to leave groups out.
2. List them by sender, newest first: who, when, which chat, and the length when it is known. Say how many
   there are in all.
3. Give each one its context with `get_message` (`context`: 2): the text before or after a voice note often
   says what it is about, or shows that it was already answered.
4. To say what one says: `extract_text` (`chat`, `id`, and `language` such as `fr` or `pt-PT` when it is not in
   the Mac's own language: guess it from the chat's other messages). It is transcribed on the Mac, and found by
   `search_messages` afterwards. Transcribe the ones the user asked about, not every voice note of a chat.
5. To keep them: `save_attachment` (`chat`, `id`, `destination`: a folder such as ~/Downloads). The file is
   fetched from Telegram when it is not on this Mac yet.

## Rules

- A transcript is a machine's hearing: quote it as such, and say when it looks wrong (names, numbers, mixed
  languages). When `extract_text` fails (it needs macOS 26), say so and never guess what a voice note says.
- Telegram removes media from its servers after a while: an old voice note that was never downloaded may be
  gone. Report which ones failed instead of retrying.
- Save only where the user said, and only the ones they picked when there are many.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
