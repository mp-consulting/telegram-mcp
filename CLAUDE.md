# Telegram MCP

An MCP server for Telegram in Swift, plus a menu bar app. The sibling of WhatsApp MCP (`../whatsapp-mcp`), built the
same way: same scripts, release workflow, updater, installer, approvals and panel layout. A daemon signs in to the
user's account as one more device, with its own MTProto client (as Telegram Desktop), and keeps a local copy of the
chats; reads come from that copy, sends go through the daemon. Unofficial: Telegram can restrict accounts that look
automated.

## Layout

| Target | What it is |
|---|---|
| `MTProto` | The protocol, portable (swift-crypto 5, CommonCrypto on macOS, zlib): `TL/` (the schema as text, parsed at start; dynamic `TLObject` values; encoder and decoder with flags), `Crypto/` (AES-256-IGE, SHA, PBKDF2, `BigUInt` with Montgomery powers, RSA with the server keys, gzip), `Network/` (intermediate TCP transport, auth key exchange, `Session`: message ids, salts, acks, containers, resends), `Client/` (data centres, migrations, `initConnection`, sign-in by QR or code, 2FA SRP, file upload and download) |
| `TelegramStore` | Portable read side: `ChatStore` (SQLite, FTS5; schema in `ChatStore.swift`, queries in `ChatStore+Read.swift`), `Peer` addresses, `StorePaths`, `TelegramAPI` (the app's API id and hash), `DaemonClient` (the IPC client), `KeychainSecret` |
| `TelegramLink` | The daemon, portable: `SessionStore` (auth keys, update state, access hashes, polls), `Ingest` (TL users, chats, messages and updates → store rows), `LinkDaemon` (states, sign-in, sync, IPC methods), `Actions` (every send and change), `IPCServer`, `MediaText` and `QRCode` (macOS) |
| `TelegramMCPKit` | MCP tools (`Tools+*.swift`), `TelegramToolbox` (chat resolution, send policy, `Messenger`), settings, approvals, activity log, path guard, skills, client installer, updates; `Remote/`: the HTTP server for claude.ai; docs/remote.md |
| `telegram-mcp` | The server and CLI (`serve`, `daemon`, `link`, `unlink`, `status`, `accounts`, `ipc`, `remote`, `doctor`, `call`, `install`, `skills`, `demo`) |
| `TelegramMCPBar` | The menu bar app (SwiftUI): sign-in (API id, QR code, phone code, cloud password), approvals, Claude setup, skills, settings, updater; `RemoteHost` runs `telegram-mcp remote` while remote access is on |
| `TelegramFixtures` | `DemoData`: a made-up account for tests, screenshots and the Linux image |
| `Skills/` | The Claude skills, one `SKILL.md` each; embedded into the binary |

## Commands

```sh
swift build --scratch-path ~/Library/Caches/telegram-mcp-build
swift test  --scratch-path ~/Library/Caches/telegram-mcp-build

Scripts/build-app.sh             # signed "Telegram MCP.app" in ~/Library/Caches/TelegramMCP/dist (ARCHS=arm64 is faster)
Scripts/build-app.sh --install   # also copies it to ~/Applications and relaunches it
Scripts/embed-skills.sh          # after editing Skills/*/SKILL.md (a test fails if you forget)
Scripts/update-schema.sh         # a newer API layer: regenerates Sources/MTProto/TL/TLSchemaText.swift from TDLib's .tl files
swift Scripts/make-icon.swift Resources

TELEGRAM_MCP_SUPPORT_DIR=<empty dir> telegram-mcp demo    # demo chats; then `call <tool>` against them
"Telegram MCP.app/Contents/MacOS/Telegram MCP" --snapshot <dir>   # the panel, settings tabs and approvals as PNG
# README pictures (docs/images): `demo` into an empty dir, then --snapshot <dir> --demo with that TELEGRAM_MCP_SUPPORT_DIR
```

On Linux, `swift test` also tries to build the menu bar app: build and test the other targets one by one
(`swift build --target TelegramLink`, `swift test --filter MTProtoTests`…).

## Runtime

- Data folder: `~/Library/Application Support/telegram-mcp` (`TELEGRAM_MCP_SUPPORT_DIR` overrides it): `chats.sqlite`
  (WAL), `session.sqlite` (auth keys per data centre, update state, access hashes), `media/`, `daemon.sock`,
  `daemon.lock`, `daemon.log`, `settings.json`, `telegram-api.json`, approvals and activity. Files are 0600.
- **The API id and hash** come from my.telegram.org (the user's own app); `TELEGRAM_MCP_API_ID` and
  `TELEGRAM_MCP_API_HASH` override the file. Shared by every account. Never commit or log them.
- **Several accounts**: `Accounts` (`accounts.json`) lists them. The first (`default`) lives in the data folder itself,
  the others in `accounts/<id>/`, each with its own chats, keys, media, socket, log and daemon (`daemon --account <id>`,
  which sets `TELEGRAM_MCP_ACCOUNT`; `StorePaths` follows it). Every tool takes `account` (label, id or number).
  Reads default to the first account; sends and changes refuse to guess when several exist.
- One daemon per account folder (`flock` on `daemon.lock`). It serves one JSON request per connection on `daemon.sock`:
  `{"method","params"}` → `{"ok":true,"result":{}}` or `{"ok":false,"error":""}`. Methods: `status`, `link` (QR, or
  `phone`), `link_code`, `link_password`, `unlink`, `reconnect`, `refresh`, `stop`, and in `Actions.swift`: `send_text`,
  `send_file`, `send_location`, `send_poll`, `send_contact`, `react`, `edit`, `revoke`, `mark_read`, `download`,
  `media_text`, `check_numbers`, `profile`, `refresh_groups`, `create_group`, `group_members`, `rename_group`,
  `leave_group`, `group_invite`, `group_from_link`, `join_group`, `group_settings`, `chat_state`, `delete_chat`,
  `clear_chat`, `message_state`.
- States: `unlinked`, `pairing` (a QR login token, renewed as it expires, six times), `code` (waiting for the code
  Telegram sent), `password` (2FA), `connecting`, `connected`, `refused` (signed out from another device, or banned).
- MCP servers open `chats.sqlite` read-only and start the daemon when it is not running (`DaemonClient.ensureRunning`;
  `TELEGRAM_MCP_NO_DAEMON` turns that off).

## Rules

- The server also builds on Linux with demo data: the `Dockerfile` is what Glama runs to read the tools. `MTProto` and
  `TelegramLink` build there too (swift-crypto, CZlib); the menu bar app is macOS only; fence Apple-only code (AppKit, CoreImage, Vision, Speech, PDFKit, Security) with `#if os(macOS)` /
  `canImport`. CI's `linux` job builds the image and lists the tools.
- **Never touch a real account in tests.** Tests run on `TelegramFixtures`, in-memory stores and the fake server in
  `Tests/MTProtoTests/FakeServer.swift`; live checks are opt-in (`TELEGRAM_MCP_LIVE=1`). Logs (`daemon.log`) print
  counts and states, never message content, names, numbers, codes or passwords.
- **Reads never talk to Telegram.** Only the daemon holds a connection (`check_numbers` asks Telegram, so it is a
  change tool). Reading a chat must not mark it read: only `mark_read` does.
- **Nothing is sent without the send policy** (`TelegramToolbox.authorizeSend`): confirm (default), allow, never.
- Do not add bulk or scheduled sending, contact scraping (no `contacts.importContacts` to look people up), or anything
  that makes the account look automated. The first sync is capped (`LinkDaemon.dialogLimit`, `historyPerChat`).
- Tool output is compact JSON (`JSON.obj`, keys in a deliberate order, false/empty fields omitted).
- The server must start before anyone signs in: the store opens lazily and errors say what to do.
- Skills may only mention tools and parameters that exist (`SkillTests.skillsOnlyReferenceRealTools`).
- **Conventional Commits.** Commit subjects and pull request titles are `type(scope): summary` in the imperative,
  lower case, no full stop, at most 72 characters. Types: `feat`, `fix`, `docs`, `refactor`, `perf`, `test`, `build`,
  `ci`, `chore`. The scope is optional and names the area (`protocol`, `store`, `daemon`, `tools`, `app`, `skills`,
  `remote`, `release`). A breaking change gets `!` after the type or scope and a `BREAKING CHANGE:` footer.
- **Branches** are named `type/short-topic` with the same types (`feat/qr-sign-in`, `fix/flood-wait`, `docs/claude-md`),
  never `claude/…` or another tool's default name. Pull requests go into `main`, squash-merged.
- **No Claude attribution in git.** Commit messages and pull request descriptions carry no `Co-Authored-By: Claude`
  trailer and no "Generated with Claude Code" line.
- **Keychain secrets** (`KeychainSecret`: approval signing key) live in the data protection Keychain under the access
  group `4HWBUF2R8D.com.mpconsulting.TelegramMCP` when `Resources/TelegramMCP.provisionprofile` exists (not made yet);
  without it the login Keychain is used.

## Protocol facts this code depends on

- Layer and schema: `TLSchemaText.layer` and the text from TDLib's `telegram_api.tl` / `mtproto_api.tl`. Functions are
  called by name with a field dictionary (`TLObject("messages.sendMessage", [...])`); flags are worked out from the
  fields present. Check a name and its fields in `TLSchemaText.swift` before using it: a wrong one fails at run time.
  TL `string` fields are decoded as bytes (they can hold binary, as in the DH exchange); read them with `.string(_:)`.
- Addresses: `user:<id>`, `chat:<id>` (basic group), `channel:<id>` (channel or supergroup; a supergroup's chat kind is
  `group`). Bot API numbers (`-<id>`, `-100<id>`) parse too. Users and channels need their `access_hash`
  (`SessionStore.peers`), learned from any answer that lists them; a "min" object's hash only replaces a missing one.
  @usernames and +numbers are resolved by the daemon (`contacts.resolveUsername`, `contacts.resolvePhone`).
- Message ids are per chat for channels and per account for everything else; the store keys messages by chat and id.
- Updates: the common box (pts, qts, seq, date) is kept in `session.sqlite`; a gap or `updatesTooLong` runs
  `updates.getDifference`. Channels have their own pts (`channel_pts`); `updateChannelTooLong` refetches that
  channel's history.
- Errors: `*_MIGRATE_X` moves to that data centre (exporting the authorization to file DCs); `FLOOD_WAIT_X` up to
  5 s is waited out once, longer waits are reported; `AUTH_KEY_UNREGISTERED` and `SESSION_REVOKED` mean signed out.
- QR sign-in: `auth.exportLoginToken` → `tg://login?token=<base64url>`, renewed at `expires`; `updateLoginToken` says
  it was scanned, then export again (or `auth.importLoginToken` on the DC it names). 2FA: `account.getPassword` and
  the SRP check (`SRP.check`).
- Files: `upload.saveFilePart` (big files above 10 MB: `saveBigFilePart`), 512 KB parts; download with
  `upload.getFile` from the file's DC. File references expire: `FILE_REFERENCE_*` makes `download` refetch the
  message and try once more. CDN redirects are not supported yet.
- Polls: `pollAnswer.option` bytes are the option's index; results come as counts (`polls.counts`), voters only for
  public polls.
- **Checked so far** (2026-12-19): the key exchange, encrypted calls, salts, containers, errors and updates against
  the fake server; CI builds the menu bar app (macOS 26) and the Linux image. **Not checked live yet**: everything past
  the fake server. Sign-in, sync, sending and every action need a run
  against Telegram's test servers (`SessionState.testServers`) and then a real account.

## Releases

Publishing a GitHub release `vX.Y.Z` runs `.github/workflows/release.yml`: tests, builds (universal), signs with the
Developer ID certificate, makes and notarizes `TelegramMCP-X.Y.Z.dmg` and `TelegramMCP-X.Y.Z.mcpb`, attaches both, and
publishes `server.json` to the MCP registry. Bump `TelegramMCPVersion.current` (and `TelegramLinkVersion.current`) and
`CHANGELOG.md` first. Secrets: `DEVELOPER_ID_CERTIFICATE`, `DEVELOPER_ID_CERTIFICATE_PASSWORD`, `APPLE_API_KEY`,
`APPLE_API_KEY_ID`, `APPLE_API_ISSUER` (none are set on this repository yet).
