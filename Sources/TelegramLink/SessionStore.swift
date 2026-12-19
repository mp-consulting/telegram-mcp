import Foundation
import MTProto
import TelegramStore

/// What only the daemon reads: the auth keys (`SessionState`), the update state, and the access hashes Telegram
/// requires to address a person or a channel. One SQLite file, owner-only.
public final class SessionStore: @unchecked Sendable {
    let db: SQLiteConnection
    let lock = NSLock()

    public init(path: String) throws {
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        db = try SQLiteConnection(path: path, readOnly: false, create: true)
        try db.execute(
            """
            PRAGMA journal_mode = WAL;
            CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value BLOB) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS peers(peer TEXT PRIMARY KEY, access_hash INTEGER NOT NULL) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS channel_pts(peer TEXT PRIMARY KEY, pts INTEGER NOT NULL) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS polls(poll_id INTEGER PRIMARY KEY, chat TEXT NOT NULL, message_id TEXT NOT NULL);
            """)
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path + suffix) }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    func data(_ key: String) -> Data? {
        locked { (try? db.first("SELECT value FROM kv WHERE key = ?", [.text(key)]) { $0.data(0) }) ?? nil }
    }

    func setData(_ key: String, _ value: Data?) {
        locked {
            if let value {
                try? db.run("INSERT OR REPLACE INTO kv(key, value) VALUES (?, ?)", [.text(key), .blob(value)])
            } else {
                try? db.run("DELETE FROM kv WHERE key = ?", [.text(key)])
            }
        }
    }

    // MARK: Session

    public var state: SessionState? {
        get { data("session").flatMap { try? JSONDecoder().decode(SessionState.self, from: $0) } }
        set { setData("session", newValue.flatMap { try? JSONEncoder().encode($0) }) }
    }

    /// pts, qts, date, seq of the common update box.
    public struct UpdateState: Codable, Sendable, Equatable {
        public var pts: Int32
        public var qts: Int32
        public var date: Int32
        public var seq: Int32
    }

    public var updateState: UpdateState? {
        get { data("updates").flatMap { try? JSONDecoder().decode(UpdateState.self, from: $0) } }
        set { setData("updates", newValue.flatMap { try? JSONEncoder().encode($0) }) }
    }

    /// Forgets the keys and everything learned with them (signed out).
    public func erase() {
        locked { try? db.execute("DELETE FROM kv; DELETE FROM peers; DELETE FROM channel_pts; DELETE FROM polls;") }
    }

    // MARK: Peers

    func setAccessHash(_ peer: String, _ hash: Int64) {
        locked { try? db.run("INSERT OR REPLACE INTO peers(peer, access_hash) VALUES (?, ?)", [.text(peer), .int(hash)]) }
    }

    func accessHash(_ peer: String) -> Int64? {
        locked { (try? db.first("SELECT access_hash FROM peers WHERE peer = ?", [.text(peer)]) { $0.int(0) }) ?? nil }
    }

    func channelPts(_ peer: String) -> Int32? {
        locked { (try? db.first("SELECT pts FROM channel_pts WHERE peer = ?", [.text(peer)]) { Int32($0.int(0)) }) ?? nil }
    }

    func setChannelPts(_ peer: String, _ pts: Int32) {
        locked { try? db.run("INSERT OR REPLACE INTO channel_pts(peer, pts) VALUES (?, ?)", [.text(peer), .int(Int64(pts))]) }
    }

    func savePoll(_ pollID: Int64, chat: String, message: String) {
        locked { try? db.run("INSERT OR REPLACE INTO polls(poll_id, chat, message_id) VALUES (?, ?, ?)", [.int(pollID), .text(chat), .text(message)]) }
    }

    func poll(_ pollID: Int64) -> (chat: String, message: String)? {
        locked { (try? db.first("SELECT chat, message_id FROM polls WHERE poll_id = ?", [.int(pollID)]) { ($0.string(0), $0.string(1)) }) ?? nil }
    }
}
