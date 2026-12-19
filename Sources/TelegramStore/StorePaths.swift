import Foundation

/// Where Telegram MCP keeps its data.
public enum StorePaths {
    public static var supportDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["TELEGRAM_MCP_SUPPORT_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/telegram-mcp", isDirectory: true)
    }

    /// The account this process works for when none is named: the daemon is started for one (`daemon --account`).
    public static var account: String {
        ProcessInfo.processInfo.environment["TELEGRAM_MCP_ACCOUNT"].flatMap { $0.isEmpty ? nil : $0 } ?? Accounts.defaultID
    }

    /// One account's folder: the data folder itself for the first account, `accounts/<id>` for the others.
    public static func directory(for account: String) -> URL {
        account == Accounts.defaultID
            ? supportDirectory : supportDirectory.appendingPathComponent("accounts/\(account)", isDirectory: true)
    }

    /// Chats, messages, contacts: what the tools read.
    public static func chatDatabase(for account: String) -> URL { directory(for: account).appendingPathComponent("chats.sqlite") }
    /// The auth keys, update state and access hashes. Only the daemon opens it.
    public static func sessionDatabase(for account: String) -> URL { directory(for: account).appendingPathComponent("session.sqlite") }
    /// Attachments fetched so far.
    public static func mediaDirectory(for account: String) -> URL { directory(for: account).appendingPathComponent("media", isDirectory: true) }
    public static func daemonLog(for account: String) -> URL { directory(for: account).appendingPathComponent("daemon.log") }
    public static func daemonLock(for account: String) -> URL { directory(for: account).appendingPathComponent("daemon.lock") }

    /// The daemon's socket. A socket path holds about 100 bytes, so a long folder gets one in the temp folder.
    public static func daemonSocket(for account: String) -> URL {
        let folder = directory(for: account)
        let direct = folder.appendingPathComponent("daemon.sock")
        if direct.path.utf8.count < 100 { return direct }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in folder.path.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("telegram-mcp-\(String(hash, radix: 36)).sock")
    }

    public static var chatDatabase: URL { chatDatabase(for: account) }
    public static var sessionDatabase: URL { sessionDatabase(for: account) }
    public static var mediaDirectory: URL { mediaDirectory(for: account) }
    public static var daemonLog: URL { daemonLog(for: account) }
    public static var daemonLock: URL { daemonLock(for: account) }
    public static var daemonSocket: URL { daemonSocket(for: account) }
}

/// A Telegram number linked to this Mac. Each has its own folder, chats and daemon.
public struct Account: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// What the user calls it ("Work"); the number is shown beside it once linked.
    public var label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

/// The list of accounts, in `accounts.json`. The first account always exists and lives in the data folder itself.
public enum Accounts {
    public static let defaultID = "default"

    static var file: URL { StorePaths.supportDirectory.appendingPathComponent("accounts.json") }

    public static func list() -> [Account] {
        var accounts = (try? JSONDecoder().decode([Account].self, from: Data(contentsOf: file))) ?? []
        accounts.removeAll { !isValid($0.id) }
        if !accounts.contains(where: { $0.id == defaultID }) { accounts.insert(Account(id: defaultID, label: "Main"), at: 0) }
        return accounts
    }

    static func isValid(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 16 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func save(_ accounts: [Account]) throws {
        try FileManager.default.createDirectory(at: StorePaths.supportDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(accounts).write(to: file, options: .atomic)
    }

    /// Adds an account with a new id; link it next.
    @discardableResult
    public static func add(label: String) throws -> Account {
        var accounts = list()
        var id: String
        repeat { id = String(UInt32.random(in: 0x10_0000...0xFF_FFFF), radix: 16) } while accounts.contains { $0.id == id }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = Account(id: id, label: trimmed.isEmpty ? "Number \(accounts.count + 1)" : trimmed)
        accounts.append(account)
        try save(accounts)
        return account
    }

    public static func rename(_ id: String, to label: String) throws {
        var accounts = list()
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        // A number with no name cannot be told apart, nor named in a tool call.
        guard !trimmed.isEmpty, let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].label = trimmed
        try save(accounts)
    }

    /// Takes an account off the list, so nothing starts its daemon again. Its folder stays until `deleteData`.
    /// The first account stays.
    public static func forget(_ id: String) throws {
        guard id != defaultID, isValid(id) else { return }
        try save(list().filter { $0.id != id })
    }

    /// Deletes a forgotten account's chats and keys. Unlink it and stop its daemon first.
    public static func deleteData(_ id: String) {
        guard id != defaultID, isValid(id), !list().contains(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: StorePaths.directory(for: id))
    }

    /// Removes an added number for good: leaves its linked devices, stops its daemon, deletes its chats and keys.
    /// In this order: the daemon must be up to tell Telegram, and off the list before it stops so nobody restarts it.
    public static func remove(_ id: String, executable: String?) throws {
        guard id != defaultID, isValid(id) else { return }
        let client = DaemonClient(account: id)
        #if os(macOS)
        if let executable, FileManager.default.isExecutableFile(atPath: executable) { try? client.ensureRunning(executable: executable) }
        #endif
        try forget(id)
        _ = try? client.call("unlink", ["erase": true], timeout: 30)
        _ = try? client.call("stop", [:], timeout: 5)
        // The daemon answers, then exits 200 ms later.
        for _ in 0..<20 where client.isRunning { usleep(100_000) }
        deleteData(id)
    }
}

/// The app's own Telegram API id and hash (my.telegram.org › API development tools). Shared by every account.
/// `TELEGRAM_MCP_API_ID` and `TELEGRAM_MCP_API_HASH` override the file.
public struct TelegramAPI: Codable, Sendable, Equatable {
    public var apiID: Int32
    public var apiHash: String

    public init(apiID: Int32, apiHash: String) {
        self.apiID = apiID
        self.apiHash = apiHash
    }

    static var file: URL { StorePaths.supportDirectory.appendingPathComponent("telegram-api.json") }

    public var isValid: Bool { apiID > 0 && apiHash.count == 32 && apiHash.allSatisfy(\.isHexDigit) }

    public static func load() -> TelegramAPI? {
        let environment = ProcessInfo.processInfo.environment
        if let id = environment["TELEGRAM_MCP_API_ID"].flatMap({ Int32($0) }), let hash = environment["TELEGRAM_MCP_API_HASH"] {
            let api = TelegramAPI(apiID: id, apiHash: hash)
            return api.isValid ? api : nil
        }
        guard let api = try? JSONDecoder().decode(TelegramAPI.self, from: Data(contentsOf: file)), api.isValid else { return nil }
        return api
    }

    public func save() throws {
        guard isValid else { throw ChatStoreError("The API id is a number and the API hash 32 hexadecimal characters (my.telegram.org › API development tools).") }
        try FileManager.default.createDirectory(at: StorePaths.supportDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: TelegramAPI.file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: TelegramAPI.file.path)
    }
}
