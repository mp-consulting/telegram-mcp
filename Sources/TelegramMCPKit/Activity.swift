import Foundation

/// One tool call, as shown in the menu bar app. Never contains message bodies.
public struct ActivityEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID = UUID()
    public var date: Date
    public var pid: Int32
    public var client: String?
    public var tool: String
    public var ok: Bool
    public var milliseconds: Int
    /// Short outcome, e.g. "12 results" or "moved 3 to Archive".
    public var summary: String
    public var isWrite: Bool
    /// `message://` link of the message the call was about, when there is one.
    public var link: String?
    /// True on the line written when the call starts; the line written when it finishes has the same `id` and
    /// replaces it. A call that hangs (or a server that died) leaves only this one.
    public var running: Bool?
    /// Timing fields kept from the log format's first users; unused here.
    public var lockWaitMs: Int?
    public var events: Int?
    public var eventMs: Int?
    public var eventMaxMs: Int?
    public var verifyMs: Int?
    /// The server's ``TelegramMCPVersion/build`` (absent before 0.6.2), so the log shows which build each client runs.
    public var version: String?

    public init(
        id: UUID = UUID(), date: Date, pid: Int32, client: String?, tool: String, ok: Bool, milliseconds: Int, summary: String,
        isWrite: Bool, link: String? = nil, running: Bool? = nil, version: String? = TelegramMCPVersion.build
    ) {
        self.id = id
        self.version = version
        self.running = running
        self.link = link
        self.date = date
        self.pid = pid
        self.client = client
        self.tool = tool
        self.ok = ok
        self.milliseconds = milliseconds
        self.summary = summary
        self.isWrite = isWrite
    }
}

/// Append-only JSON-lines journal shared by all server processes.
public final class ActivityLog: @unchecked Sendable {
    public let url: URL
    /// Appends run here, one at a time.
    private let writes = DispatchQueue(label: "ActivityLog.writes", qos: .utility)
    private let maxBytes: Int

    public init(url: URL = SharedPaths.activityLog, maxBytes: Int = 1_000_000) {
        self.url = url
        self.maxBytes = maxBytes
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Written in the background, in order, so a tool's reply does not wait for the disk. `recent`, `stamp` and
    /// `flush` see every entry appended before them.
    public func append(_ entry: ActivityEntry) {
        writes.async { self.store(entry) }
    }

    /// Waits for the entries appended so far to reach the file.
    public func flush() {
        writes.sync {}
    }

    private func store(_ entry: ActivityEntry) {
        guard var line = try? Self.encoder.encode(entry) else { return }
        line.append(0x0A)
        SharedPaths.ensureDirectory(url.deletingLastPathComponent())
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
        if size > maxBytes {
            let rotated = url.appendingPathExtension("1")
            try? FileManager.default.removeItem(at: rotated)
            try? FileManager.default.moveItem(at: url, to: rotated)
        }
        // O_APPEND writes of one line are atomic across processes.
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { return }
        line.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }

    /// Most recent entries first, one per call: a finished call's line hides its `running` line. Reads only the end
    /// of the log, growing the window until it holds enough lines.
    public func recent(limit: Int = 50) -> [ActivityEntry] {
        flush()
        var entries: [ActivityEntry] = []
        var seen: Set<UUID> = []
        // The current file, then the rotated one if more entries are needed. Each call can take two lines.
        for file in [url, url.appendingPathExtension("1")] {
            guard entries.count < limit else { break }
            for line in Self.lastLines(of: file, count: 2 * (limit - entries.count)) {
                guard let entry = try? Self.decoder.decode(ActivityEntry.self, from: line), seen.insert(entry.id).inserted else { continue }
                entries.append(entry)
                if entries.count >= limit { break }
            }
        }
        return entries
    }

    /// Calls started more than `age` ago that never wrote their finished line: still running, or lost with their
    /// server.
    public func stuck(olderThan age: TimeInterval = 120, now: Date = Date(), window: Int = 400) -> [ActivityEntry] {
        recent(limit: window).filter { $0.running == true && now.timeIntervalSince($0.date) > age }
    }

    /// Size and modification date of the log and its rotated copy: when equal, `recent` returns the same entries.
    public struct Stamp: Equatable, Sendable {
        fileprivate var parts: [[Int64]]
    }

    public func stamp() -> Stamp {
        flush()
        return Stamp(parts: [url, url.appendingPathExtension("1")].map { file in
            var info = stat()
            guard stat(file.path, &info) == 0 else { return [] }
            return [Int64(info.st_size), Int64(info.modification.tv_sec), Int64(info.modification.tv_nsec), Int64(info.st_ino)]
        })
    }

    /// Up to `count` complete lines from the end of `file`, newest first.
    static func lastLines(of file: URL, count: Int) -> [Data] {
        guard count > 0, let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return [] }
        var window: UInt64 = 32 * 1024
        while true {
            let start = size > window ? size - window : 0
            guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.read(upToCount: Int(size - start))
            else { return [] }
            var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
            // Mid-file, the first line is cut off.
            if start > 0, !lines.isEmpty { lines.removeFirst() }
            if lines.count >= count || start == 0 { return lines.suffix(count).reversed().map { Data($0) } }
            window *= 4
        }
    }
}

/// A request to send a message, waiting for the user's decision in the menu bar app.
public struct ApprovalRequest: Codable, Sendable, Hashable, Identifiable {
    public enum Status: String, Codable, Sendable { case pending, approved, denied }
    /// What the user is asked to allow.
    public enum Kind: String, Codable, Sendable {
        /// Send a message.
        case send
        /// Move or trash many messages; `subject` says what, `bodyPreview` lists them.
        case change
        /// Unsubscribe from a mailing list; `to` holds where the request goes.
        case unsubscribe
        /// Create or turn on a Mail rule that sends mail or deletes it, or matches every message; `to` holds the
        /// addresses it forwards, redirects or replies to, `bodyPreview` its conditions and actions.
        case rule
        /// Connect a remote MCP client (claude.ai) over OAuth; `subject` names the app, `to` where approving sends
        /// the browser back, `bodyPreview` what it may do.
        case connect
    }

    public var id: UUID
    public var created: Date
    public var tool: String
    public var client: String?
    public var from: String?
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    public var bodyPreview: String
    public var attachments: [String]
    public var status: Status
    public var decided: Date?
    /// For a reply or forward: the original message, to look at before deciding.
    public var originalLink: String?
    /// Nil for requests written by older servers, which only asked about sending.
    public var kind: Kind?
    /// A scheduled send: when it goes out.
    public var sendAt: Date?
    /// The menu bar app's signature over the decision and everything shown (see ``SigningKey``).
    public var signature: String?

    public var action: Kind { kind ?? .send }

    /// What a decision signs: the request as the server wrote it, the answer and when it was given.
    func signedFields(status: Status, decided: Date?) -> [String] {
        [
            "approval", id.uuidString, status.rawValue, SigningKey.seconds(decided), tool, action.rawValue, from ?? "",
            SigningKey.list(to), SigningKey.list(cc), SigningKey.list(bcc), subject, bodyPreview, SigningKey.list(attachments),
            SigningKey.seconds(sendAt), originalLink ?? "",
        ]
    }

    public init(
        id: UUID, created: Date, tool: String, client: String?, from: String?, to: [String], cc: [String], bcc: [String],
        subject: String, bodyPreview: String, attachments: [String], status: Status, decided: Date?, originalLink: String? = nil,
        kind: Kind = .send, sendAt: Date? = nil
    ) {
        self.originalLink = originalLink
        self.kind = kind
        self.sendAt = sendAt
        self.id = id
        self.created = created
        self.tool = tool
        self.client = client
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.bodyPreview = bodyPreview
        self.attachments = attachments
        self.status = status
        self.decided = decided
    }
}

/// File-based approval queue: the server writes a request, the menu bar app
/// flips its status, the server polls. Works across any number of processes.
public final class ApprovalCenter: @unchecked Sendable {
    public let directory: URL
    public let heartbeat: URL
    let signing: SigningKeyProvider

    public init(
        directory: URL = SharedPaths.approvals, heartbeat: URL = SharedPaths.agentHeartbeat, signing: SigningKeyProvider = SigningKeyProvider()
    ) {
        self.directory = directory
        self.heartbeat = heartbeat
        self.signing = signing
    }

    private func write(_ request: ApprovalRequest) throws {
        SharedPaths.ensureDirectory(directory)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try Self.encoder.encode(request).write(to: file(request.id), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(request.id).path)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .prettyPrinted
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func file(_ id: UUID) -> URL { directory.appending(path: "\(id.uuidString).json") }

    /// True when the menu bar app has written its heartbeat recently.
    public func isAgentRunning(maxAge: TimeInterval = 20) -> Bool {
        guard let modified = (try? FileManager.default.attributesOfItem(atPath: heartbeat.path))?[.modificationDate] as? Date
        else { return false }
        return Date().timeIntervalSince(modified) < maxAge
    }

    /// Called by the menu bar app every few seconds. Only the modification date counts, so once the file
    /// exists a beat just touches it.
    public func beat() {
        if utimes(heartbeat.path, nil) == 0 { return }
        SharedPaths.ensureDirectory(heartbeat.deletingLastPathComponent())
        try? Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to: heartbeat, options: .atomic)
    }

    public func submit(_ request: ApprovalRequest) throws { try write(request) }

    public func load(_ id: UUID) -> ApprovalRequest? {
        guard let data = try? Data(contentsOf: file(id)) else { return nil }
        return try? Self.decoder.decode(ApprovalRequest.self, from: data)
    }

    public func pending() -> [ApprovalRequest] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? Self.decoder.decode(ApprovalRequest.self, from: Data(contentsOf: $0)) }
            .filter { $0.status == .pending }
            .sorted { $0.created < $1.created }
    }

    /// Records the user's answer, signed: the server takes an approval only with a valid signature.
    public func decide(_ id: UUID, approve: Bool) throws {
        guard var request = load(id) else { return }
        request.status = approve ? .approved : .denied
        request.decided = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        request.signature = try signing.key().sign(request.signedFields(status: request.status, decided: request.decided))
        try write(request)
    }

    public func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
    }

    /// Submits and waits for a decision. Returns the final status; `.pending` on timeout.
    public func requestApproval(_ request: ApprovalRequest, timeout: TimeInterval) async throws -> ApprovalRequest.Status {
        try submit(request)
        defer { remove(request.id) }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let current = load(request.id), current.status != .pending {
                // Checked against the request as this server wrote it: an answer written by anything but the
                // menu bar app, or for a request edited on disk, is no answer, and nothing is sent.
                let fields = request.signedFields(status: current.status, decided: current.decided)
                guard (try? signing.key())?.verify(current.signature, fields) == true else { return .denied }
                return current.status
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        return .pending
    }
}

extension ActivityEntry {
    /// The server build each client used last, most recent first (entries before 0.6.2 carry no version).
    public static func serverVersions(in entries: [ActivityEntry]) -> [(client: String, version: String?, date: Date)] {
        Dictionary(grouping: entries.filter { $0.client != nil }, by: { $0.client! })
            .compactMap { client, entries in entries.max { $0.date < $1.date }.map { (client, $0.version, $0.date) } }
            .sorted { $0.date > $1.date }
    }

    /// Clients whose last call in the past `window` ran a server older than `current`: they start another copy than
    /// the installed one (the Claude extension, an old build), or have not restarted since an update.
    public static func clientsOnOlderServer(
        in entries: [ActivityEntry], current: String = TelegramMCPVersion.current, now: Date = Date(), window: TimeInterval = 3600
    ) -> [(client: String, version: String?)] {
        serverVersions(in: entries.filter { now.timeIntervalSince($0.date) < window })
            .filter { TelegramMCPVersion.isOlder($0.version, than: current) }
            .map { ($0.client, $0.version) }
    }
}

extension stat {
    /// When the file last changed (`st_mtimespec` on Apple platforms, `st_mtim` on Linux).
    var modification: timespec {
        #if os(Linux)
        st_mtim
        #else
        st_mtimespec
        #endif
    }
}
