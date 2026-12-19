<p align="center"><img src="docs/images/icon.png" width="128" height="128" alt="Telegram MCP icon"></p>

<h1 align="center">Telegram MCP</h1>

An [MCP](https://modelcontextprotocol.io) server that lets Claude read, search and answer your Telegram chats from
your Mac, with a menu bar app where you sign in and approve what gets sent. Written in Swift, with its own MTProto
client: no TDLib, no bot, no other runtime.

> [!WARNING]
> This is an unofficial client. It signs in to your account the way Telegram Desktop does, with an API id of your
> own. Telegram allows that, but it can restrict accounts that look automated: do not use it for bulk or scheduled
> messaging. Not affiliated with Telegram.

<p align="center">
<picture><source media="(prefers-color-scheme: light)" srcset="docs/images/tab-telegram-light.png"><img src="docs/images/tab-telegram.png" width="300" alt="The menu bar panel: sign-in status and what Claude asked for"></picture>
<picture><source media="(prefers-color-scheme: light)" srcset="docs/images/tab-claude-light.png"><img src="docs/images/tab-claude.png" width="300" alt="The Claude tab: connections and skills"></picture>
</p>
<p align="center">
<picture><source media="(prefers-color-scheme: light)" srcset="docs/images/approval-samples-light.png"><img src="docs/images/approval-samples.png" width="340" alt="Approvals: each request says what it will do"></picture>
<picture><source media="(prefers-color-scheme: light)" srcset="docs/images/settings-sending-light.png"><img src="docs/images/settings-sending.png" width="400" alt="Settings: what Claude may send and change"></picture>
</p>

## How it works

```
Telegram (MTProto) ⇄ daemon (telegram-mcp daemon) → chats.sqlite ← MCP servers (one per client) ← Claude
                          ↑ send, react, download …  ──────────────────┘
```

- **Sign in once.** The menu bar app (or `telegram-mcp link`) shows a QR code; scan it with Telegram › Settings ›
  Devices › Link Desktop Device. Or sign in with your phone number, the code Telegram sends, and your cloud
  password if you have one. Recent chats are then copied, and every message after that arrives live.
- **One daemon holds the connection** and writes what it receives to a SQLite database on this Mac, with a
  full-text index. It starts with the app, or when a client first needs it.
- **Reads are local.** Listing chats and searching your messages takes milliseconds and works offline.
- **Sends go through the daemon**, after you approve them.

### The API id

Telegram asks every app that is not its own for an API id and hash. Get yours once at
[my.telegram.org](https://my.telegram.org) › API development tools (create an app, any name), and enter them in the
menu bar app, or when `telegram-mcp link` asks. They are kept in `telegram-api.json` in the data folder, readable
only by you.

## Install

Build from source (Xcode 26, macOS 14 or later):

```sh
Scripts/build-app.sh --install     # builds, signs, copies to ~/Applications and opens the app
```

Then, in the menu bar app:

1. **Chats** tab › enter the API id and hash, then *Sign In…* and scan the code with your phone.
2. **Claude** tab › *Connect* for Claude Code and/or the Claude app.

Or from a terminal: `telegram-mcp link` (or `telegram-mcp link --phone +351…`), then `telegram-mcp install`.

Signed and notarized releases (`.dmg` and the Claude `.mcpb` extension) will follow on the
[releases page](https://github.com/mp-consulting/telegram-mcp/releases).

## What Claude can do

| | Tools |
|---|---|
| Read | `list_chats`, `get_messages`, `get_message`, `search_messages`, `find_contact`, `get_group`, `get_poll` |
| Overview | `unread_overview`, `needs_response`, `awaiting_reply`, `chat_statistics`, `wait_for_message`, `telegram_status` |
| Send | `send_message`, `send_file` (also stickers and GIFs), `send_location`, `send_poll`, `send_contact`, `edit_message` |
| Change | `react_to_message`, `mark_read`, `delete_message` (for everyone or for you), `pin_message` |
| Chats | `update_chat` (mute, pin, archive, mark unread), `clear_chat`, `delete_chat` |
| Groups | `create_group`, `update_group_members` (add, remove, make admin, invite), `rename_group`, `update_group` (description, admin-only settings, join requests), `join_group`, `leave_group`, `group_invite_link` |
| Files | `save_attachment`, `export_chat`, `extract_text` (voice note → text, text in photos and PDFs) |
| People | `check_numbers`, `get_profile` (bio, picture) |

Chats are named by address: `user:<id>`, `chat:<id>` (a basic group) or `channel:<id>` (a channel or supergroup).
Tools also take a name, an `@username`, a `t.me` link or a phone number with its country code.

Search understands words, a sender, a chat, a period and a kind (`document`, `image`, `link`, `voice`…). Photos,
videos, documents and voice notes are downloaded when you ask to save them.

Voice notes are transcribed and photos and PDFs read **on your Mac** (Apple's speech and text recognition; voice
notes need macOS 26): nothing is sent to a service, and the text is then found by search.

**Several accounts.** Sign in to as many as you have (*Add another account…* in the app, or
`telegram-mcp accounts add Work`). Each keeps its own chats. Every tool takes `account`; reading defaults to the
first one, and sending always asks which one when there are several.

Not there yet: secret chats (they live on one device only), stories, calls, forum topics, voting in polls, and
posting in channels you do not run.

## Skills

Thirteen Claude skills ship with the server (`telegram-mcp skills install`, or the app's Claude tab):

| Skill | What it does |
|---|---|
| `/telegram-catch-up` | What you missed: unread chats summarized, most important first |
| `/telegram-reply-writer` | Drafts replies in your voice after reading the conversation |
| `/telegram-follow-up` | Finds people who never answered and drafts short nudges |
| `/telegram-research` | Answers questions from your chats, quoting the messages |
| `/telegram-group-digest` | Summarizes a busy group: decisions, questions for you, dates |
| `/telegram-files` | Finds and saves the photos, documents and voice notes people sent |
| `/telegram-weekly-report` | Who you talked to, what is still open, where the noise is |
| `/telegram-plans` | Lists the plans, dates and places agreed in your chats |
| `/telegram-meeting-prep` | Briefs you on a person before a call: last contact, what is open |
| `/telegram-links` | Gathers the links, places and recommendations people sent, by topic |
| `/telegram-money` | Works out who owes what from the amounts mentioned in a chat |
| `/telegram-translate` | Translates a chat and drafts replies in the other person's language |
| `/telegram-voice-notes` | Lists voice notes by sender, transcribes them on your Mac and saves them |

## You stay in control

- **Sending asks first.** By default every message, file, edit and location waits for your OK in the menu bar app,
  which shows the recipient and the text. You can switch to *send right away* or *never* in Settings.
- **Reading never marks as read.** Only `mark_read` tells Telegram you have read a chat.
- **Read-only mode**: `telegram-mcp --read-only` offers only the reading tools.
- **Files**: saving and sending are limited to the folders you allow, and never touch keys, credentials or other
  apps' data.
- **Your data stays on the Mac.** Chats and the session keys are in `~/Library/Application Support/telegram-mcp`,
  readable only by your user. Nothing is sent anywhere except to Telegram, and to the AI client you ask.
- **Sign out any time**: Settings › Account, `telegram-mcp unlink [--erase]`, or Telegram › Settings › Devices on
  your phone.

## claude.ai and your phone

With Settings › Remote access on, the app serves MCP over HTTP with OAuth, for claude.ai through a tunnel you
run. See [docs/remote.md](docs/remote.md).

## Command line

```
telegram-mcp [--read-only] [--write-dir DIR]... [--attach-dir DIR]...   serve MCP over stdio
telegram-mcp link [--phone +NUMBER] | unlink [--erase] | status | daemon   (each takes --account NAME)
telegram-mcp accounts [add LABEL | rename ID LABEL | remove ID]
telegram-mcp doctor
telegram-mcp install | uninstall [claude-code | claude-desktop | all]
telegram-mcp skills [list | install | uninstall | export DIR]
telegram-mcp call <tool> ['{"json":"arguments"}']
telegram-mcp remote [--port N] [--listen ADDRESS] [--address URL]
```

## Development

```sh
swift build --scratch-path ~/Library/Caches/telegram-mcp-build
swift test  --scratch-path ~/Library/Caches/telegram-mcp-build
TELEGRAM_MCP_SUPPORT_DIR=/tmp/tg-demo telegram-mcp demo    # made-up chats to try the tools on
Scripts/update-schema.sh                                   # a newer Telegram API layer
```

Tests never touch a real account: the protocol is tested against a local fake Telegram server
(`Tests/MTProtoTests/FakeServer.swift`). See [CLAUDE.md](CLAUDE.md) for the layout and the rules.

## Credits

The protocol layer (`Sources/MTProto`) implements [MTProto 2.0](https://core.telegram.org/mtproto) from Telegram's
public documentation. Its TL schema (`TLSchemaText.swift`) is generated from [TDLib](https://github.com/tdlib/td)'s
copy of the API schema (Boost Software License 1.0). The MCP side uses the
[Swift MCP SDK](https://github.com/modelcontextprotocol/swift-sdk).

## License

MIT, except where a file says otherwise.
