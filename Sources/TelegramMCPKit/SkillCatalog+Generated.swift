// Generated from Skills/*/SKILL.md by Scripts/embed-skills.sh. Do not edit by hand.

extension SkillCatalog {
    static let embedded: [(folder: String, content: String)] = [
        ("telegram-catch-up", #"""
---
name: telegram-catch-up
description: Catch up on Telegram. Use when the user asks what they missed, what's new on Telegram, to go through their unread chats, or for a morning message review. Summarizes unread chats by importance and offers to reply or mark them read.
---

# Catch-up

## Steps

1. Call `unread_overview` (muted and archived chats are left out; pass `include_muted: true` only if the user
   asks about everything). It returns each unread chat with its latest unread messages.
2. If a chat has more unread messages than were returned and it looks important, read the rest with
   `get_messages` (`chat`, `after` set to the oldest unread message's time).
3. Sort what you found into three groups:
   - **Needs you**: a direct question, a request, something with a date, a person waiting.
   - **Worth knowing**: news from people the user talks to, decisions made in groups.
   - **Noise**: greetings, forwarded jokes, long group chatter that asks nothing of the user.
4. Present it compactly: one line per chat for the first two groups (who, what they want, when it arrived), and
   one line in total for the noise ("12 more messages in 3 groups, nothing addressed to you").
   Voice notes, photos and documents have no text: say that one arrived, do not guess its content.
5. Offer the next step: draft replies (`send_message`), react with a quick acknowledgement
   (`react_to_message`), or mark chats as read (`mark_read`).

## Rules

- Reading never marks anything as read. Call `mark_read` only when the user asks: the other person then sees
  blue ticks.
- Never send without showing the text first, unless the user dictated it word for word.
- Quote names and times as the tools return them; if `telegram_status` says the link is down, tell the user the
  list may be out of date.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->

"""#),
        ("telegram-files", #"""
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

"""#),
        ("telegram-follow-up", #"""
---
name: telegram-follow-up
description: Find Telegram messages the user sent that never got an answer and draft short nudges. Use when the user asks who hasn't replied on Telegram, what they are waiting on, or to chase or nudge someone.
---

# Follow-ups

## Steps

1. Call `awaiting_reply` (`days: 14`, `min_days: 2`; adjust if the user names a period). Each result is a
   chat where the user wrote last and nobody answered since.
2. Drop what needs no answer: a thank-you, an "ok", a closing message. If unsure, read the end of the
   conversation with `get_messages`.
3. Present the list: who, what was asked, how many days ago, and whether the message was read (a read message
   with no reply is a different situation from one that was never delivered).
4. Ask which ones to chase. For each, draft one short, friendly line that refers to the original ask, in the
   language of that chat, and send it with `send_message` (`reply_to` the original message's `id`) once the user
   agrees.

## Rules

- One nudge per conversation. If the user already nudged recently, say so instead of drafting another.
- No guilt, no invented deadlines.
- Never send without the user's go-ahead on the exact text.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->

"""#),
        ("telegram-group-digest", #"""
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

"""#),
        ("telegram-links", #"""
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

"""#),
        ("telegram-meeting-prep", #"""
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

"""#),
        ("telegram-money", #"""
---
name: telegram-money
description: Work out who owes what from Telegram chats. Use when the user asks who owes them money, what they owe, how to split a shared expense discussed on Telegram, or whether someone paid them back.
---

# Who owes what

## Steps

1. Scope it: one group (a trip, a flat, a gift) or one person. Read the period with `get_messages` (`chat`,
   `after`) and search for amounts and payment words with `search_messages` (`chat`, `query`: paid, owe, split,
   transfer, the currency names and symbols used, and the same in the user's other languages).
2. For each expense note: who paid, how much, the currency, for what, for whom, and the date. Then the
   repayments: who said they paid whom, and whether the other person confirmed.
3. Read around every amount with `get_message` (`context`: 4). Amounts get corrected in the next message.
4. Show the list of expenses first, then the balance per person, then the fewest payments that settle it.
5. Mark what is uncertain: an amount without a payer, "I'll pay you back" without an amount, a payment nobody
   confirmed.

## Rules

- This is a reading of messages, not a ledger. Say so, and ask the user to check before anyone is asked for
  money.
- Never mix currencies into one total; keep one balance per currency.
- Do not message anybody about money from this skill. If the user wants a reminder sent, draft it, show it, and
  use `send_message` only on their go-ahead.
- Account numbers, card numbers and payment links found in the chats are not repeated in the answer.

<!-- Installed by Telegram MCP (https://github.com/mp-consulting/telegram-mcp). -->

"""#),
        ("telegram-plans", #"""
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

"""#),
        ("telegram-reply-writer", #"""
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

"""#),
        ("telegram-research", #"""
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

"""#),
        ("telegram-translate", #"""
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

"""#),
        ("telegram-voice-notes", #"""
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

"""#),
        ("telegram-weekly-report", #"""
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

"""#),
    ]
}
