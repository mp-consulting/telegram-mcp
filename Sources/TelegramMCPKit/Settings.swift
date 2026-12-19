import Foundation
import TelegramStore

/// Files shared by the MCP server processes and the menu bar app.
public enum SharedPaths {
    public static var supportDirectory: URL { StorePaths.supportDirectory }

    public static var settings: URL { supportDirectory.appending(path: "settings.json") }
    public static var activityLog: URL { supportDirectory.appending(path: "activity.jsonl") }
    public static var approvals: URL { supportDirectory.appending(path: "approvals", directoryHint: .isDirectory) }
    public static var agentHeartbeat: URL { supportDirectory.appending(path: "agent.heartbeat") }

    static func ensureDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}

/// How outgoing messages are handled.
public enum SendPolicy: String, Codable, Sendable, CaseIterable {
    /// Send immediately when asked.
    case allow
    /// Ask in the menu bar app first; refuse if it is not running.
    case confirm
    /// Never send.
    case never
}

/// User settings, stored as JSON and editable from the menu bar app. The
/// server re-reads the file when it changes, so toggles apply immediately.
public struct Settings: Codable, Sendable, Equatable {
    /// Ask first by default: a prompt injected through a message can only send what the user approves.
    public var sendPolicy: SendPolicy = .confirm
    /// Allow marking chats read, reacting, editing and deleting sent messages.
    public var allowChanges = true
    /// When non-empty, saved attachments and exports may only go inside these folders.
    public var writeDirectories: [String] = []
    /// When non-empty, outgoing attachments may only come from these folders.
    public var attachDirectories: [String] = []
    /// Show "typing…" in the chat for a moment before a message goes out. The account shows as online meanwhile.
    public var showTyping = false
    /// Seconds to wait for a send approval.
    public var approvalTimeout: Double = 120
    /// Let the menu bar app look for a new release once a day.
    public var checkForUpdates = true
    /// Refresh installed Claude skills when the app ships newer versions of them.
    public var updateInstalledSkills = true
    /// Serve MCP over HTTP for claude.ai and the Claude apps (through a tunnel such as cloudflared), with OAuth.
    public var remoteAccess = false
    /// The address clients use, as published by the tunnel: `https://mcp.example.com/me/telegram`. Its path is where the
    /// server answers, and the metadata's issuer and endpoints are built from it.
    public var remoteAddress = ""
    /// The local port the tunnel forwards to.
    public var remotePort = 8590
    /// The interface to listen on: empty for every one (a tunnel on another machine), `127.0.0.1` for one on this Mac.
    public var remoteListen = ""

    public init() {}

    /// What applies when the settings file exists but cannot be read: nothing is sent or changed
    /// until the user fixes it, rather than falling back to the permissive defaults.
    public static var failClosed: Settings {
        var settings = Settings()
        settings.sendPolicy = .never
        settings.allowChanges = false
        return settings
    }

    public init(from decoder: Decoder) throws {
        // Every key is optional so older/newer files keep loading, and a key with the wrong type costs
        // only that key. The two safety switches fail closed instead of falling back to their defaults.
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Settings()
        func field<T: Decodable>(_ key: CodingKeys, _ fallback: T, unreadable: T? = nil) -> T {
            guard container.contains(key) else { return fallback }
            do { return try container.decodeIfPresent(T.self, forKey: key) ?? fallback } catch { return unreadable ?? fallback }
        }
        sendPolicy = field(.sendPolicy, defaults.sendPolicy, unreadable: .never)
        allowChanges = field(.allowChanges, defaults.allowChanges, unreadable: false)
        writeDirectories = field(.writeDirectories, [])
        attachDirectories = field(.attachDirectories, [])
        approvalTimeout = field(.approvalTimeout, defaults.approvalTimeout)
        showTyping = field(.showTyping, defaults.showTyping)
        checkForUpdates = field(.checkForUpdates, defaults.checkForUpdates)
        updateInstalledSkills = field(.updateInstalledSkills, defaults.updateInstalledSkills)
        remoteAccess = field(.remoteAccess, defaults.remoteAccess)
        remoteAddress = field(.remoteAddress, defaults.remoteAddress)
        remotePort = field(.remotePort, defaults.remotePort)
        remoteListen = field(.remoteListen, defaults.remoteListen)
    }

    /// The defaults when there is no file; `failClosed` when the file exists but is not valid settings JSON.
    public static func load(from url: URL = SharedPaths.settings) -> Settings {
        read(from: url) ?? failClosed
    }

    /// nil when the file exists but cannot be read or decoded.
    static func read(from url: URL) -> Settings? {
        guard FileManager.default.fileExists(atPath: url.path) else { return Settings() }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Settings.self, from: data)
    }

    public func save(to url: URL = SharedPaths.settings) throws {
        SharedPaths.ensureDirectory(url.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// Settings file plus command-line overrides, reloaded when the file changes.
public final class SettingsProvider: @unchecked Sendable {
    private let url: URL
    private let overrides: (inout Settings) -> Void
    private let lock = NSLock()
    private var base = Settings()
    private var cached = Settings()
    private var cachedModification: timespec?
    private var loaded = false

    public init(url: URL = SharedPaths.settings, overrides: @escaping @Sendable (inout Settings) -> Void = { _ in }) {
        self.url = url
        self.overrides = overrides
    }

    public var current: Settings {
        lock.lock()
        defer { lock.unlock() }
        // One stat(2) per look (this runs several times per tool call); the file is read again only when it changed.
        var info = stat()
        let modified = stat(url.path, &info) == 0 ? info.modification : nil
        if !loaded || modified?.tv_sec != cachedModification?.tv_sec || modified?.tv_nsec != cachedModification?.tv_nsec {
            // A file caught mid-write or broken by hand keeps the last good settings; with none yet, fail closed.
            var settings = Settings.read(from: url) ?? (loaded ? base : Settings.failClosed)
            base = settings
            overrides(&settings)
            cached = settings
            cachedModification = modified
            loaded = true
        }
        return cached
    }
}
