# Changelog

## Unreleased

- Requires macOS 15.
- The updater reads the macOS version a new release needs before replacing the app: on an older macOS it keeps the app that runs, says which macOS the release needs, and doesn't offer that release again until macOS is updated. Versions up to 0.1.2 don't have this check.

## 0.1.2 (2026-12-20)

- Reading a chat shows its events ("joined Telegram", calls, pins, group changes): a chat that held only one no longer looked empty. Search and the reply lists still leave them out.
- Deleting a message or a chat and emptying a chat ask with a red card, and take a click: Return keeps.
- The public address for claude.ai applies on Return, instead of restarting the remote server at every keystroke (which broke a connection being made).
- The account shows as its Telegram name and @username.
- File folders are chosen with a folder picker.
- The panel is tidier: its Settings tab keeps sending and remote access, it fits its content, and long tool names get a short title.

## 0.1.1 (2026-12-19)

- Messages that arrived while the app was offline are fetched after a reconnect.
- A failed step in the chat sync no longer leaves the account stuck on "connecting".
- Signing out from another device is noticed at once; signing out stops the sync first.
- Big attachments no longer time out after 120 s when saved or read.
- `tg://resolve?domain=…&post=…` links resolve.
- A new app icon, and the app's wording is Telegram's: "Accounts" instead of "Numbers", one name for the send setting.
- Test servers: `TELEGRAM_MCP_TEST_SERVERS=1`.
- Listed in the MCP registry (the description was too long).

## 0.1.0 (2026-12-19)

First version, built like WhatsApp MCP:

- Its own MTProto 2.0 client in Swift (`MTProto`): TL schema of layer 236, auth key exchange, encrypted sessions,
  data centre migrations, sign-in by QR code or phone code, two-step verification, file upload and download.
- A daemon that signs in as one more device, copies recent chats (capped, so a new sign-in looks like a client
  opening), follows updates live and catches up on gaps.
- 38 tools: reading, searching and overviews from the local copy; sending messages, files, locations, polls and
  contact cards after the user's OK; reactions, edits, deletions, pins; muting, pinning, archiving, clearing and
  deleting chats; creating and managing groups; invitation links; profiles; `extract_text` on the Mac.
- The menu bar app: API id setup, sign-in (QR, phone code, cloud password), approvals, Claude setup, skills,
  settings, remote access for claude.ai.
- Thirteen Claude skills.
