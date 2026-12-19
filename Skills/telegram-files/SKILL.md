---
name: telegram-files
description: Find and save photos, documents, videos and voice notes received on Telegram. Use when the user asks where a file someone sent on Telegram is, to save or collect attachments from a chat, or to export a conversation to a file.
---

# Files

## Steps

1. Find the messages: `search_messages` with `kind` (`document`, `image`, `video`, `audio`, `voice`, or `media`
   for all of them), plus `chat`, `from`, a period, or words from the caption or file name in `query`.
2. List what you found: file name or type, size, who sent it, when. Ask which ones to save if there are many.
3. Save each one with `save_attachment` (`chat`, `id`, `destination`: a folder such as ~/Downloads, or a full
   file path). The file is downloaded from Telegram when it is not on this Mac yet.
4. To keep a whole conversation, use `export_chat` (`chat`, `path`, `format`: txt, md, csv or json; optionally
   `after` and `before`).

## Rules

- Telegram deletes media from its servers after a while: an old file that was never downloaded may be gone.
  Report which ones failed instead of retrying in a loop.
- Save only where the user said. Never overwrite a file: pick the folder and let the tool name it.
- To pass a file on to someone else, `send_file` needs the user's go-ahead like any other message.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->
