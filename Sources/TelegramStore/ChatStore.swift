import Foundation

public struct ChatStoreError: Error, CustomStringConvertible, Sendable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// The local copy of the account's chats: what the daemon receives goes in, and the tools read it.
///
/// One SQLite file in WAL mode, so tool processes read while the daemon writes.
public final class ChatStore: @unchecked Sendable {
    public static let schemaVersion: Int64 = 1

    let db: SQLiteConnection
    let lock = NSLock()
    public let path: String
    public let isReadOnly: Bool

    public init(path: String, readOnly: Bool) throws {
        self.path = path
        isReadOnly = readOnly
        if readOnly {
            guard FileManager.default.fileExists(atPath: path) else {
                throw ChatStoreError("No Telegram data yet. Open the Telegram MCP app and sign in (scan its code with Telegram › Settings › Devices › Link Desktop Device).")
            }
            db = try SQLiteConnection(path: path, readOnly: true)
        } else {
            let folder = (path as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            db = try SQLiteConnection(path: path, readOnly: false, create: true)
            try db.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = OFF")
            try createSchema()
            // Messages are private: nobody else on this Mac reads the file.
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path + suffix)
            }
        }
    }

    private func createSchema() throws {
        try db.execute(
            """
            CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS chats(
                peer TEXT PRIMARY KEY, kind INTEGER NOT NULL DEFAULT 0, name TEXT, last_message_at INTEGER,
                unread INTEGER NOT NULL DEFAULT 0, archived INTEGER NOT NULL DEFAULT 0, pinned INTEGER NOT NULL DEFAULT 0,
                muted_until INTEGER) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS contacts(
                peer TEXT PRIMARY KEY, saved_name TEXT, push_name TEXT, username TEXT, phone TEXT) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS groups(
                peer TEXT PRIMARY KEY, subject TEXT, topic TEXT, owner TEXT, created INTEGER, announce INTEGER NOT NULL DEFAULT 0) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS group_members(
                group_peer TEXT NOT NULL, member_peer TEXT NOT NULL, admin INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY(group_peer, member_peer)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS messages(
                rowid INTEGER PRIMARY KEY, chat TEXT NOT NULL, id TEXT NOT NULL, sender TEXT NOT NULL, from_me INTEGER NOT NULL,
                ts INTEGER NOT NULL, kind TEXT NOT NULL, text TEXT, quoted_id TEXT, status INTEGER,
                edited INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0, forwarded INTEGER NOT NULL DEFAULT 0,
                pinned INTEGER NOT NULL DEFAULT 0, lat REAL, lon REAL, media_kind TEXT, mime TEXT, file_name TEXT,
                file_size INTEGER, seconds INTEGER, voice INTEGER NOT NULL DEFAULT 0, media_ref BLOB, local_path TEXT,
                UNIQUE(chat, id));
            CREATE INDEX IF NOT EXISTS messages_chat_ts ON messages(chat, ts);
            CREATE INDEX IF NOT EXISTS messages_ts ON messages(ts);
            CREATE INDEX IF NOT EXISTS messages_sender_ts ON messages(sender, ts);
            CREATE TABLE IF NOT EXISTS reactions(
                chat TEXT NOT NULL, message_id TEXT NOT NULL, sender TEXT NOT NULL, emoji TEXT NOT NULL, ts INTEGER,
                PRIMARY KEY(chat, message_id, sender)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS chat_settings(peer TEXT PRIMARY KEY, ephemeral INTEGER NOT NULL DEFAULT 0) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS message_flags(
                chat TEXT NOT NULL, id TEXT NOT NULL, view_once INTEGER NOT NULL DEFAULT 0, expires_at INTEGER,
                PRIMARY KEY(chat, id)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS group_links(
                peer TEXT PRIMARY KEY, community TEXT, is_community INTEGER NOT NULL DEFAULT 0, announcements INTEGER NOT NULL DEFAULT 0) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS calls(
                id TEXT PRIMARY KEY, chat TEXT NOT NULL, ts INTEGER NOT NULL, video INTEGER NOT NULL DEFAULT 0, group_peer TEXT) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS media_texts(
                chat TEXT NOT NULL, id TEXT NOT NULL, kind TEXT NOT NULL, language TEXT, text TEXT NOT NULL,
                PRIMARY KEY(chat, id)) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS message_flags_expiry ON message_flags(expires_at) WHERE expires_at IS NOT NULL;
            CREATE TABLE IF NOT EXISTS polls(
                chat TEXT NOT NULL, id TEXT NOT NULL, secret BLOB, selectable INTEGER NOT NULL DEFAULT 0, options TEXT NOT NULL,
                counts TEXT, closed INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(chat, id)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS poll_votes(
                chat TEXT NOT NULL, poll_id TEXT NOT NULL, voter TEXT NOT NULL, options TEXT NOT NULL, ts INTEGER,
                PRIMARY KEY(chat, poll_id, voter)) WITHOUT ROWID;
            CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
                text, file_name, content='messages', content_rowid='rowid', tokenize='unicode61 remove_diacritics 2');
            CREATE TRIGGER IF NOT EXISTS messages_ai AFTER INSERT ON messages BEGIN
                INSERT INTO messages_fts(rowid, text, file_name) VALUES (new.rowid, new.text, new.file_name);
            END;
            CREATE TRIGGER IF NOT EXISTS messages_ad AFTER DELETE ON messages BEGIN
                INSERT INTO messages_fts(messages_fts, rowid, text, file_name) VALUES ('delete', old.rowid, old.text, old.file_name);
            END;
            CREATE TRIGGER IF NOT EXISTS messages_au AFTER UPDATE OF text, file_name ON messages BEGIN
                INSERT INTO messages_fts(messages_fts, rowid, text, file_name) VALUES ('delete', old.rowid, old.text, old.file_name);
                INSERT INTO messages_fts(rowid, text, file_name) VALUES (new.rowid, new.text, new.file_name);
            END;
            PRAGMA user_version = \(ChatStore.schemaVersion);
            """)
    }

    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    static func seconds(_ date: Date?) -> SQLValue { date.map { .int(Int64($0.timeIntervalSince1970)) } ?? .null }
    static func text(_ value: String?) -> SQLValue { value.map { .text($0) } ?? .null }
    static func date(_ row: SQLiteConnection.Row, _ column: Int32) -> Date? {
        row.optionalInt(column).flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
    }

    /// A name for an address nobody has named yet.
    public static func fallbackName(_ peer: String) -> String {
        guard let address = Peer(peer) else { return peer }
        switch address.kind {
        case .user: return "User \(address.id)"
        case .chat: return "Group \(address.id)"
        case .channel: return "Channel \(address.id)"
        }
    }

    /// A person's phone number (digits, with the country code), when Telegram shared it.
    public func phone(of peer: String) -> String {
        locked { (try? db.first("SELECT phone FROM contacts WHERE peer = ?", [.text(peer)]) { $0.optionalString(0) }) ?? nil } ?? ""
    }

    /// A person's or public chat's @username, when there is one.
    public func username(of peer: String) -> String? {
        locked { (try? db.first("SELECT username FROM contacts WHERE peer = ?", [.text(peer)]) { $0.optionalString(0) }) ?? nil }
    }

    /// The chat with this @username (case does not matter).
    public func peer(forUsername username: String) -> String? {
        let name = username.hasPrefix("@") ? String(username.dropFirst()) : username
        return locked {
            (try? db.first("SELECT peer FROM contacts WHERE username = ? COLLATE NOCASE", [.text(name)]) { $0.string(0) }) ?? nil
        }
    }

    // MARK: Meta

    public func meta(_ key: String) -> String? {
        locked { (try? db.first("SELECT value FROM meta WHERE key = ?", [.text(key)]) { $0.optionalString(0) }) ?? nil }
    }

    public func setMeta(_ key: String, _ value: String?) throws {
        try locked {
            if let value {
                try db.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [.text(key), .text(value)])
            } else {
                try db.run("DELETE FROM meta WHERE key = ?", [.text(key)])
            }
        }
    }

    /// The account's own address, once linked.
    public var ownPeer: String? { meta("own_peer") }

    /// The account's phone number (digits), once linked.
    public var ownPhone: String? { meta("own_phone") }

    /// The account's own name and @username (without the @), as Telegram shows them, once linked.
    public var ownIdentity: (name: String?, username: String?) {
        guard let own = ownPeer else { return (nil, nil) }
        let row = locked {
            try? db.first(
                "SELECT COALESCE(NULLIF(push_name, ''), NULLIF(saved_name, '')), NULLIF(username, '') FROM contacts WHERE peer = ?", [.text(own)]
            ) { ($0.optionalString(0), $0.optionalString(1)) }
        }
        return row ?? (nil, nil)
    }

    // MARK: Writing

    /// Runs changes in one transaction.
    public func write<T>(_ body: (Writer) throws -> T) throws -> T {
        try locked { try db.transaction { try body(Writer(db: db)) } }
    }

    /// The changes the daemon makes, inside ``write(_:)``.
    public struct Writer {
        let db: SQLiteConnection
    }

    /// Forgets everything (the account was unlinked).
    public func erase() throws {
        try locked {
            try db.execute(
                """
                DELETE FROM messages; DELETE FROM reactions; DELETE FROM chats; DELETE FROM contacts; DELETE FROM groups;
                DELETE FROM group_members; DELETE FROM meta;
                """)
        }
    }
}

extension ChatStore.Writer {
    public func upsertChat(
        _ peer: String, kind: Chat.Kind? = nil, name: String? = nil, lastMessageAt: Date? = nil, unread: Int? = nil, archived: Bool? = nil,
        pinned: Bool? = nil, mutedUntil: Date?? = nil
    ) throws {
        let resolved = kind ?? (Peer(peer)?.kind == .user ? .direct : .group)
        try db.run("INSERT OR IGNORE INTO chats(peer, kind) VALUES (?, ?)", [.text(peer), .int(Int64(resolved.rawValue))])
        if let name, !name.isEmpty { try db.run("UPDATE chats SET name = ? WHERE peer = ?", [.text(name), .text(peer)]) }
        if let lastMessageAt {
            try db.run(
                "UPDATE chats SET last_message_at = ?1 WHERE peer = ?2 AND (last_message_at IS NULL OR last_message_at < ?1)",
                [ChatStore.seconds(lastMessageAt), .text(peer)])
        }
        if let unread { try db.run("UPDATE chats SET unread = ? WHERE peer = ?", [.int(Int64(unread)), .text(peer)]) }
        if let archived { try db.run("UPDATE chats SET archived = ? WHERE peer = ?", [.int(archived ? 1 : 0), .text(peer)]) }
        if let pinned { try db.run("UPDATE chats SET pinned = ? WHERE peer = ?", [.int(pinned ? 1 : 0), .text(peer)]) }
        if let mutedUntil { try db.run("UPDATE chats SET muted_until = ? WHERE peer = ?", [ChatStore.seconds(mutedUntil), .text(peer)]) }
    }

    /// Someone is no longer in a group (the account itself, after leaving).
    public func removeGroupMember(group: String, member: String) throws {
        try db.run("DELETE FROM group_members WHERE group_peer = ? AND member_peer = ?", [.text(group), .text(member)])
    }

    /// `member` is in these groups and no others: drops them from every other group's members.
    public func keepMemberships(of member: String, to groups: [String]) throws {
        let current = Set(groups)
        var stored: [String] = []
        try db.query("SELECT group_peer FROM group_members WHERE member_peer = ?", [.text(member)]) { stored.append($0.string(0)) }
        for group in stored where !current.contains(group) { try removeGroupMember(group: group, member: member) }
    }

    /// A chat deleted on the phone: its messages up to `date` go, and the chat itself when nothing is left in it.
    /// `forgetGroup`: the account is no longer in that group, so what is known of the group goes too.
    /// Returns the files that were downloaded for the messages that went.
    @discardableResult
    public func deleteChat(_ peer: String, through date: Date, forgetGroup: Bool = false) throws -> [String] {
        var files: [String] = []
        try db.query("SELECT local_path FROM messages WHERE chat = ?1 AND ts <= ?2 AND local_path IS NOT NULL", [.text(peer), ChatStore.seconds(date)]) {
            files.append($0.string(0))
        }
        try db.run(
            "DELETE FROM reactions WHERE chat = ?1 AND message_id IN (SELECT id FROM messages WHERE chat = ?1 AND ts <= ?2)",
            [.text(peer), ChatStore.seconds(date)])
        try db.run("DELETE FROM messages WHERE chat = ?1 AND ts <= ?2", [.text(peer), ChatStore.seconds(date)])
        try dropOrphanPolls(peer)
        var left = 0
        try db.query("SELECT count(*) FROM messages WHERE chat = ?", [.text(peer)]) { left = Int($0.int(0)) }
        guard left == 0 else { return files }
        // A chat that only has its row (nothing of it was read yet) and is newer than the deletion stays.
        try db.run("DELETE FROM chats WHERE peer = ?1 AND (last_message_at IS NULL OR last_message_at <= ?2)", [.text(peer), ChatStore.seconds(date)])
        var kept = 0
        try db.query("SELECT count(*) FROM chats WHERE peer = ?", [.text(peer)]) { kept = Int($0.int(0)) }
        if forgetGroup, kept == 0 {
            try db.run("DELETE FROM group_members WHERE group_peer = ?", [.text(peer)])
            try db.run("DELETE FROM groups WHERE peer = ?", [.text(peer)])
        }
        return files
    }

    /// A poll's options, and its results as Telegram counts them (`counts` per option, when known).
    public func savePoll(chat: String, id: String, selectable: Int, options: [String], counts: [Int]? = nil, closed: Bool = false) throws {
        let list = String(decoding: (try? JSONEncoder().encode(options)) ?? Data("[]".utf8), as: UTF8.self)
        let tally = counts.map { String(decoding: (try? JSONEncoder().encode($0)) ?? Data("[]".utf8), as: UTF8.self) }
        try db.run(
            """
            INSERT INTO polls(chat, id, selectable, options, counts, closed) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
            ON CONFLICT(chat, id) DO UPDATE SET options = ?4, counts = COALESCE(?5, counts), closed = MAX(closed, ?6)
            """, [.text(chat), .text(id), .int(Int64(selectable)), .text(list), ChatStore.text(tally), .int(closed ? 1 : 0)])
    }

    /// New results for a poll (an `updateMessagePoll`).
    public func savePollResults(chat: String, id: String, counts: [Int], closed: Bool) throws {
        let tally = String(decoding: (try? JSONEncoder().encode(counts)) ?? Data("[]".utf8), as: UTF8.self)
        try db.run("UPDATE polls SET counts = ?, closed = MAX(closed, ?) WHERE chat = ? AND id = ?", [.text(tally), .int(closed ? 1 : 0), .text(chat), .text(id)])
    }

    /// One person's vote: the options they now pick (none: they took their vote back). An older vote does not replace a newer one.
    public func saveVote(chat: String, pollID: String, voter: String, options: [String], date: Date) throws {
        let list = String(decoding: (try? JSONEncoder().encode(options)) ?? Data("[]".utf8), as: UTF8.self)
        try db.run(
            """
            INSERT INTO poll_votes(chat, poll_id, voter, options, ts) VALUES (?1, ?2, ?3, ?4, ?5)
            ON CONFLICT(chat, poll_id, voter) DO UPDATE SET options = ?4, ts = ?5 WHERE ts IS NULL OR ts <= ?5
            """, [.text(chat), .text(pollID), .text(voter), .text(list), ChatStore.seconds(date)])
    }

    /// What was heard in a recording or read in a picture (`kind`: transcript, image, pdf). It is added to the message's
    /// text, after its caption, so that searching finds it.
    /// `replace`: heard again in another language, the earlier text gives way.
    public func saveMediaText(chat: String, id: String, kind: String, language: String?, text: String, replace: Bool = false) throws {
        var caption: String?
        var earlier: String?
        try db.query("SELECT text FROM media_texts WHERE chat = ? AND id = ?", [.text(chat), .text(id)]) { earlier = $0.string(0) }
        guard earlier == nil || replace else { return }
        try db.query("SELECT text FROM messages WHERE chat = ? AND id = ?", [.text(chat), .text(id)]) { caption = $0.optionalString(0) }
        if let earlier {
            // Take the earlier text off the end of the message's text, leaving its caption.
            if !earlier.isEmpty, let whole = caption, whole.hasSuffix(earlier) {
                let kept = String(whole.dropLast(earlier.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                caption = kept.isEmpty ? nil : kept
                try db.run("UPDATE messages SET text = ? WHERE chat = ? AND id = ?", [ChatStore.text(caption), .text(chat), .text(id)])
            }
            try db.run("DELETE FROM media_texts WHERE chat = ? AND id = ?", [.text(chat), .text(id)])
        }
        try db.run(
            "INSERT INTO media_texts(chat, id, kind, language, text) VALUES (?, ?, ?, ?, ?)",
            [.text(chat), .text(id), .text(kind), ChatStore.text(language), .text(text)])
        guard !text.isEmpty else { return }
        let whole = [caption, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        try db.run("UPDATE messages SET text = ? WHERE chat = ? AND id = ?", [.text(whole), .text(chat), .text(id)])
    }

    /// Where a group stands in a community: the community itself, one of its groups, or neither.
    public func setGroupLink(_ peer: String, community: String?, isCommunity: Bool, isAnnouncements: Bool) throws {
        guard community != nil || isCommunity else {
            try db.run("DELETE FROM group_links WHERE peer = ?", [.text(peer)])
            return
        }
        try db.run(
            "INSERT OR REPLACE INTO group_links(peer, community, is_community, announcements) VALUES (?, ?, ?, ?)",
            [.text(peer), ChatStore.text(community), .int(isCommunity ? 1 : 0), .int(isAnnouncements ? 1 : 0)])
    }

    /// A call that rang. Only the latest few hundred are kept.
    public func saveCall(id: String, chat: String, date: Date, video: Bool, group: String?) throws {
        try db.run(
            "INSERT OR IGNORE INTO calls(id, chat, ts, video, group_peer) VALUES (?, ?, ?, ?, ?)",
            [.text(id), .text(chat), ChatStore.seconds(date), .int(video ? 1 : 0), ChatStore.text(group)])
        try db.run("DELETE FROM calls WHERE id NOT IN (SELECT id FROM calls ORDER BY ts DESC LIMIT 500)")
    }

    /// The chat's timer for disappearing messages, in seconds (0: off).
    public func setEphemeral(_ peer: String, seconds: Int) throws {
        try db.run(
            "INSERT INTO chat_settings(peer, ephemeral) VALUES (?1, ?2) ON CONFLICT(peer) DO UPDATE SET ephemeral = ?2", [.text(peer), .int(Int64(max(0, seconds)))])
    }

    /// Deletes the messages whose timer ran out. Returns their downloaded files.
    @discardableResult
    public func purgeExpired(now: Date = Date()) throws -> [String] {
        let which = "(chat, id) IN (SELECT chat, id FROM message_flags WHERE expires_at IS NOT NULL AND expires_at <= ?1)"
        let values: [SQLValue] = [ChatStore.seconds(now)]
        var files: [String] = []
        var touched: Set<String> = []
        try db.query("SELECT chat, local_path FROM messages WHERE \(which)", values) { row in
            touched.insert(row.string(0))
            if let path = row.optionalString(1) { files.append(path) }
        }
        guard !touched.isEmpty else {
            try db.run("DELETE FROM message_flags WHERE expires_at IS NOT NULL AND expires_at <= ?1", values)
            return []
        }
        try db.run("DELETE FROM reactions WHERE (chat, message_id) IN (SELECT chat, id FROM message_flags WHERE expires_at IS NOT NULL AND expires_at <= ?1)", values)
        try db.run("DELETE FROM messages WHERE \(which)", values)
        try db.run("DELETE FROM message_flags WHERE expires_at IS NOT NULL AND expires_at <= ?1", values)
        for chat in touched { try dropOrphanPolls(chat) }
        return files
    }

    /// Polls, votes and flags whose message is gone.
    func dropOrphanPolls(_ chat: String) throws {
        try db.run("DELETE FROM media_texts WHERE chat = ?1 AND id NOT IN (SELECT id FROM messages WHERE chat = ?1)", [.text(chat)])
        try db.run("DELETE FROM message_flags WHERE chat = ?1 AND id NOT IN (SELECT id FROM messages WHERE chat = ?1)", [.text(chat)])
        try db.run("DELETE FROM polls WHERE chat = ?1 AND id NOT IN (SELECT id FROM messages WHERE chat = ?1)", [.text(chat)])
        try db.run("DELETE FROM poll_votes WHERE chat = ?1 AND poll_id NOT IN (SELECT id FROM messages WHERE chat = ?1)", [.text(chat)])
    }

    /// A chat emptied on the phone: its messages up to `date` go, the chat stays. Returns the downloaded files of what went.
    @discardableResult
    public func clearChat(_ peer: String, through date: Date, keepPinned: Bool = false) throws -> [String] {
        let which = "chat = ?1 AND ts <= ?2" + (keepPinned ? " AND pinned = 0" : "")
        let values: [SQLValue] = [.text(peer), ChatStore.seconds(date)]
        var files: [String] = []
        try db.query("SELECT local_path FROM messages WHERE \(which) AND local_path IS NOT NULL", values) { files.append($0.string(0)) }
        try db.run("DELETE FROM reactions WHERE chat = ?1 AND message_id IN (SELECT id FROM messages WHERE \(which))", values)
        try db.run("DELETE FROM messages WHERE \(which)", values)
        try db.run("UPDATE chats SET unread = 0 WHERE peer = ?1 AND (last_message_at IS NULL OR last_message_at <= ?2)", values)
        try dropOrphanPolls(peer)
        return files
    }

    /// One message deleted on this account only. Returns its downloaded file, if any.
    @discardableResult
    public func deleteMessage(chat: String, id: String) throws -> [String] {
        var files: [String] = []
        try db.query("SELECT local_path FROM messages WHERE chat = ? AND id = ? AND local_path IS NOT NULL", [.text(chat), .text(id)]) { files.append($0.string(0)) }
        try db.run("DELETE FROM reactions WHERE chat = ? AND message_id = ?", [.text(chat), .text(id)])
        try db.run("DELETE FROM messages WHERE chat = ? AND id = ?", [.text(chat), .text(id)])
        try dropOrphanPolls(chat)
        return files
    }

    public func setPinned(chat: String, id: String, _ starred: Bool) throws {
        try db.run("UPDATE messages SET pinned = ? WHERE chat = ? AND id = ?", [.int(starred ? 1 : 0), .text(chat), .text(id)])
    }

    /// Changes flags of a chat that exists; unlike ``upsertChat`` it never makes one.
    public func setChatFlags(_ peer: String, archived: Bool? = nil, pinned: Bool? = nil, mutedUntil: Date?? = nil) throws {
        if let archived { try db.run("UPDATE chats SET archived = ? WHERE peer = ?", [.int(archived ? 1 : 0), .text(peer)]) }
        if let pinned { try db.run("UPDATE chats SET pinned = ? WHERE peer = ?", [.int(pinned ? 1 : 0), .text(peer)]) }
        if let mutedUntil { try db.run("UPDATE chats SET muted_until = ? WHERE peer = ?", [ChatStore.seconds(mutedUntil), .text(peer)]) }
    }

    /// A chat marked read or unread by hand at `date`: ignored when a message came in after that.
    public func markRead(chat: String, _ read: Bool, ifNothingAfter date: Date) throws {
        try db.run(
            "UPDATE chats SET unread = \(read ? "0" : "MAX(unread, 1)") WHERE peer = ?1 AND (last_message_at IS NULL OR last_message_at <= ?2)",
            [.text(chat), ChatStore.seconds(date)])
    }

    /// What is known of a person (or a public chat's username). `nil` keeps what was stored.
    public func upsertContact(_ peer: String, savedName: String? = nil, pushName: String? = nil, username: String? = nil, phone: String? = nil) throws {
        func clean(_ value: String?) -> SQLValue { ChatStore.text(value.flatMap { $0.isEmpty ? nil : $0 }) }
        try db.run(
            """
            INSERT INTO contacts(peer, saved_name, push_name, username, phone) VALUES (?1, ?2, ?3, ?4, ?5)
            ON CONFLICT(peer) DO UPDATE SET saved_name = COALESCE(?2, saved_name), push_name = COALESCE(?3, push_name),
                username = COALESCE(?4, username), phone = COALESCE(?5, phone)
            """, [.text(peer), clean(savedName), clean(pushName), clean(username), clean(phone)])
    }

    /// The name the address book gives a person; nil takes it away (the contact was deleted on the phone).
    public func setSavedName(_ peer: String, _ name: String?) throws {
        guard let name, !name.isEmpty else {
            try db.run("UPDATE contacts SET saved_name = NULL WHERE peer = ?", [.text(peer)])
            return
        }
        try db.run(
            "INSERT INTO contacts(peer, saved_name) VALUES (?1, ?2) ON CONFLICT(peer) DO UPDATE SET saved_name = ?2", [.text(peer), .text(name)])
    }

    public func saveGroup(
        _ peer: String, subject: String, topic: String?, owner: String?, created: Date?, isAnnouncement: Bool, members: [(peer: String, isAdmin: Bool)]?
    ) throws {
        try db.run(
            """
            INSERT INTO groups(peer, subject, topic, owner, created, announce) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
            ON CONFLICT(peer) DO UPDATE SET subject = CASE WHEN ?2 = '' THEN subject ELSE ?2 END, topic = COALESCE(?3, topic),
                owner = COALESCE(?4, owner), created = COALESCE(?5, created), announce = ?6
            """, [.text(peer), .text(subject), ChatStore.text(topic), ChatStore.text(owner), ChatStore.seconds(created), .int(isAnnouncement ? 1 : 0)])
        try upsertChat(peer, kind: .group)
        if let members {
            try db.run("DELETE FROM group_members WHERE group_peer = ?", [.text(peer)])
            for member in members {
                try db.run(
                    "INSERT OR REPLACE INTO group_members(group_peer, member_peer, admin) VALUES (?, ?, ?)",
                    [.text(peer), .text(member.peer), .int(member.isAdmin ? 1 : 0)])
            }
        }
    }

    /// Adds a message; one already there only gains what it lacked. Returns whether it was new.
    /// `live` messages (not history) count as unread, or, sent by the account, show the chat was read.
    @discardableResult
    public func saveMessage(_ record: MessageRecord, live: Bool = false) throws -> Bool {
        let attachment = record.attachment
        try db.run(
            """
            INSERT OR IGNORE INTO messages(chat, id, sender, from_me, ts, kind, text, quoted_id, status, forwarded, pinned, lat, lon,
                media_kind, mime, file_name, file_size, seconds, voice, media_ref)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(record.chat), .text(record.id), .text(record.sender), .int(record.isFromMe ? 1 : 0), ChatStore.seconds(record.date),
                .text(record.kind), ChatStore.text(record.text), ChatStore.text(record.quotedID),
                record.status.map { .int(Int64($0.rawValue)) } ?? .null, .int(record.isForwarded ? 1 : 0), .int(record.isPinned ? 1 : 0),
                record.latitude.map { .double($0) } ?? .null, record.longitude.map { .double($0) } ?? .null,
                ChatStore.text(attachment?.kind), ChatStore.text(attachment?.mimetype), ChatStore.text(attachment?.fileName),
                attachment?.size.map { .int(Int64($0)) } ?? .null, attachment?.seconds.map { .int(Int64($0)) } ?? .null,
                .int(attachment?.isVoiceNote == true ? 1 : 0), record.mediaReference.map { .blob($0) } ?? .null,
            ])
        let inserted = db.changes > 0
        if inserted, record.isViewOnce || record.expiresAt != nil {
            try db.run(
                "INSERT OR REPLACE INTO message_flags(chat, id, view_once, expires_at) VALUES (?, ?, ?, ?)",
                [.text(record.chat), .text(record.id), .int(record.isViewOnce ? 1 : 0), ChatStore.seconds(record.expiresAt)])
        }
        if inserted {
            try upsertChat(record.chat, lastMessageAt: record.date)
            if live, !record.isFromMe {
                try db.run("UPDATE chats SET unread = unread + 1 WHERE peer = ?", [.text(record.chat)])
            } else if record.isFromMe, live {
                try db.run("UPDATE chats SET unread = 0 WHERE peer = ?", [.text(record.chat)])
            }
        } else if let status = record.status {
            try db.run(
                "UPDATE messages SET status = ?1 WHERE chat = ?2 AND id = ?3 AND (status IS NULL OR status < ?1)",
                [.int(Int64(status.rawValue)), .text(record.chat), .text(record.id)])
        }
        return inserted
    }

    /// Whether `sender` may change the message: its author, or for a deletion also an admin of the group.
    /// A nil sender is this Mac's own change, already checked.
    private func mayChange(chat: String, id: String, sender: String?, adminsToo: Bool) throws -> Bool {
        guard let sender else { return true }
        guard let author = try db.first("SELECT sender FROM messages WHERE chat = ? AND id = ?", [.text(chat), .text(id)], { $0.string(0) }) else {
            return false
        }
        if author == sender { return true }
        guard adminsToo else { return false }
        return try db.first(
            "SELECT 1 FROM group_members WHERE group_peer = ? AND member_peer = ? AND admin = 1", [.text(chat), .text(sender)], { _ in true }) ?? false
    }

    /// Replaces a message's text. `sender` is who asked: anyone but the author is ignored.
    public func applyEdit(chat: String, id: String, text: String?, from sender: String? = nil) throws {
        guard try mayChange(chat: chat, id: id, sender: sender, adminsToo: false) else { return }
        try db.run("UPDATE messages SET text = ?, edited = 1 WHERE chat = ? AND id = ?", [ChatStore.text(text), .text(chat), .text(id)])
    }

    /// Marks a message deleted for everyone. `sender` is who asked: the author, or an admin of the group.
    public func applyRevoke(chat: String, id: String, from sender: String? = nil) throws {
        guard try mayChange(chat: chat, id: id, sender: sender, adminsToo: true) else { return }
        try db.run(
            """
            UPDATE messages SET deleted = 1, text = NULL, file_name = NULL, media_ref = NULL, local_path = NULL, lat = NULL, lon = NULL
            WHERE chat = ? AND id = ?
            """, [.text(chat), .text(id)])
        try db.run("DELETE FROM reactions WHERE chat = ? AND message_id = ?", [.text(chat), .text(id)])
    }

    /// Sets a person's reaction to a message; an empty emoji removes it.
    public func applyReaction(chat: String, messageID: String, sender: String, emoji: String, date: Date) throws {
        if emoji.isEmpty {
            try db.run("DELETE FROM reactions WHERE chat = ? AND message_id = ? AND sender = ?", [.text(chat), .text(messageID), .text(sender)])
        } else {
            try db.run(
                "INSERT OR REPLACE INTO reactions(chat, message_id, sender, emoji, ts) VALUES (?, ?, ?, ?, ?)",
                [.text(chat), .text(messageID), .text(sender), .text(emoji), ChatStore.seconds(date)])
        }
    }

    /// Raises the status of sent messages (delivered, read); never lowers it.
    public func raiseStatus(chat: String?, ids: [String], to status: Message.Status) throws {
        for id in ids {
            if let chat {
                try db.run(
                    "UPDATE messages SET status = ?1 WHERE chat = ?2 AND id = ?3 AND from_me = 1 AND (status IS NULL OR status < ?1)",
                    [.int(Int64(status.rawValue)), .text(chat), .text(id)])
            } else {
                try db.run(
                    "UPDATE messages SET status = ?1 WHERE id = ?2 AND from_me = 1 AND (status IS NULL OR status < ?1)",
                    [.int(Int64(status.rawValue)), .text(id)])
            }
        }
    }

    public func setStatus(chat: String, id: String, _ status: Message.Status) throws {
        try db.run("UPDATE messages SET status = ? WHERE chat = ? AND id = ?", [.int(Int64(status.rawValue)), .text(chat), .text(id)])
    }

    public func markRead(chat: String) throws {
        try db.run("UPDATE chats SET unread = 0 WHERE peer = ?", [.text(chat)])
    }

    public func setLocalPath(chat: String, id: String, path: String?) throws {
        try db.run("UPDATE messages SET local_path = ? WHERE chat = ? AND id = ?", [ChatStore.text(path), .text(chat), .text(id)])
    }

    /// The other side read everything up to `maxID` (Telegram's message ids grow within a chat).
    public func readOutbox(chat: String, through maxID: Int) throws {
        try db.run(
            "UPDATE messages SET status = ?1 WHERE chat = ?2 AND from_me = 1 AND CAST(id AS INTEGER) <= ?3 AND (status IS NULL OR status < ?1)",
            [.int(Int64(Message.Status.read.rawValue)), .text(chat), .int(Int64(maxID))])
    }

    /// How many messages of the chat are unread, as Telegram counts them.
    public func setUnread(chat: String, _ count: Int) throws {
        try db.run("UPDATE chats SET unread = ? WHERE peer = ?", [.int(Int64(max(0, count))), .text(chat)])
    }

    /// Messages deleted on Telegram. Outside channels a message id is unique to the account, so no chat is needed.
    public func deleteMessages(ids: [String], in channel: String? = nil) throws {
        for id in ids {
            var chats: [String] = []
            if let channel {
                chats = [channel]
            } else {
                try db.query("SELECT chat FROM messages WHERE id = ? AND chat NOT LIKE 'channel:%'", [.text(id)]) { chats.append($0.string(0)) }
            }
            for chat in chats { try applyRevoke(chat: chat, id: id) }
        }
    }

    /// The reactions a message has now, as Telegram sends them: who reacted when known, otherwise counts.
    public func setReactions(chat: String, messageID: String, _ reactions: [(sender: String, emoji: String)], date: Date) throws {
        try db.run("DELETE FROM reactions WHERE chat = ? AND message_id = ?", [.text(chat), .text(messageID)])
        for reaction in reactions { try applyReaction(chat: chat, messageID: messageID, sender: reaction.sender, emoji: reaction.emoji, date: date) }
    }

    /// The highest message id stored for a chat.
    public func lastMessageID(chat: String) throws -> Int {
        Int(try db.scalarInt("SELECT MAX(CAST(id AS INTEGER)) FROM messages WHERE chat = ?", [.text(chat)]) ?? 0)
    }

    /// One person turned out to have two addresses: everything under `old` moves to `new`.
    public func mergeAddress(_ old: String, into new: String) throws {
        guard old != new else { return }
        let pair: [SQLValue] = [.text(new), .text(old)]
        try db.run("UPDATE OR IGNORE messages SET chat = ? WHERE chat = ?", pair)
        try db.run("DELETE FROM messages WHERE chat = ?", [.text(old)])
        try db.run("UPDATE messages SET sender = ? WHERE sender = ?", pair)
        try db.run("UPDATE OR IGNORE reactions SET chat = ? WHERE chat = ?", pair)
        try db.run("DELETE FROM reactions WHERE chat = ?", [.text(old)])
        // What is kept beside the messages follows them: timers, flags, polls and their votes, extracted text, calls.
        for (table, column) in [
            ("message_flags", "chat"), ("polls", "chat"), ("poll_votes", "chat"), ("poll_votes", "voter"), ("media_texts", "chat"), ("chat_settings", "peer"),
        ] {
            try db.run("UPDATE OR IGNORE \(table) SET \(column) = ? WHERE \(column) = ?", pair)
            try db.run("DELETE FROM \(table) WHERE \(column) = ?", [.text(old)])
        }
        try db.run("UPDATE calls SET chat = ? WHERE chat = ?", pair)
        try db.run("UPDATE OR IGNORE reactions SET sender = ? WHERE sender = ?", pair)
        try db.run("DELETE FROM reactions WHERE sender = ?", [.text(old)])
        try db.run("UPDATE OR IGNORE group_members SET member_peer = ? WHERE member_peer = ?", pair)
        try db.run("DELETE FROM group_members WHERE member_peer = ?", [.text(old)])
        if let chat = try db.first(
            "SELECT last_message_at, unread, archived, pinned, name FROM chats WHERE peer = ?", [.text(old)],
            { (ChatStore.date($0, 0), Int($0.int(1)), $0.int(2) != 0, $0.int(3) != 0, $0.optionalString(4)) })
        {
            try upsertChat(new, name: chat.4, lastMessageAt: chat.0, archived: chat.2 ? true : nil, pinned: chat.3 ? true : nil)
            if chat.1 > 0 { try db.run("UPDATE chats SET unread = unread + ? WHERE peer = ?", [.int(Int64(chat.1)), .text(new)]) }
            try db.run("DELETE FROM chats WHERE peer = ?", [.text(old)])
        }
        if let contact = try db.first(
            "SELECT saved_name, push_name, username FROM contacts WHERE peer = ?", [.text(old)],
            { ($0.optionalString(0), $0.optionalString(1), $0.optionalString(2)) })
        {
            try db.run("INSERT OR IGNORE INTO contacts(peer) VALUES (?)", [.text(new)])
            try db.run(
                """
                UPDATE contacts SET saved_name = COALESCE(saved_name, ?), push_name = COALESCE(push_name, ?),
                    username = COALESCE(username, ?) WHERE peer = ?
                """, [ChatStore.text(contact.0), ChatStore.text(contact.1), ChatStore.text(contact.2), .text(new)])
            try db.run("DELETE FROM contacts WHERE peer = ?", [.text(old)])
        }
    }
}
