import Foundation

#if canImport(Glibc)
import Glibc
#endif

public struct DaemonError: Error, CustomStringConvertible, Sendable {
    public var description: String
    /// The daemon is not running (as opposed to: it answered with an error).
    public var isUnreachable: Bool

    public init(_ description: String, isUnreachable: Bool = false) {
        self.description = description
        self.isUnreachable = isUnreachable
    }
}

/// Talks to the daemon that holds the Telegram connection: one JSON line out, one back, over its Unix socket.
public struct DaemonClient: Sendable {
    public var socketPath: String

    /// The account whose daemon this is.
    public var account: String

    public init(account: String = StorePaths.account) {
        self.account = account
        socketPath = StorePaths.daemonSocket(for: account).path
    }

    static func connect(_ path: String) -> Int32? {
        #if canImport(Glibc)
        let stream = Int32(SOCK_STREAM.rawValue)
        #else
        let stream = SOCK_STREAM
        #endif
        let descriptor = socket(AF_UNIX, stream, 0)
        guard descriptor >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else {
            close(descriptor)
            return nil
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() { buffer[index] = byte }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Foundation.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    public var isRunning: Bool {
        guard let descriptor = DaemonClient.connect(socketPath) else { return false }
        close(descriptor)
        return true
    }

    /// Calls a method and returns its result object. Blocks until the daemon answers (sending can take a while).
    public func call(_ method: String, _ params: [String: Any] = [:], timeout: Double = 120) throws -> [String: Any] {
        guard let descriptor = DaemonClient.connect(socketPath) else {
            throw DaemonError("The Telegram MCP daemon is not running. Open the Telegram MCP app.", isUnreachable: true)
        }
        defer { close(descriptor) }
        var limit = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var request = try JSONSerialization.data(withJSONObject: ["method": method, "params": params])
        request.append(0x0A)
        let sent = request.withUnsafeBytes { buffer -> Bool in
            var offset = 0
            while offset < buffer.count {
                let count = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if count <= 0 { return false }
                offset += count
            }
            return true
        }
        guard sent else { throw DaemonError("could not reach the Telegram MCP daemon", isUnreachable: true) }
        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(descriptor, &chunk, chunk.count)
            if count < 0 { throw DaemonError("The Telegram MCP daemon did not answer within \(Int(timeout)) s. It may still finish: look at the chat before trying again.") }
            if count == 0 { break }
            response.append(contentsOf: chunk[0..<count])
            if chunk[count - 1] == 0x0A { break }
        }
        guard let object = try JSONSerialization.jsonObject(with: response) as? [String: Any] else {
            throw DaemonError("the Telegram MCP daemon answered with something unreadable")
        }
        if object["ok"] as? Bool == true { return object["result"] as? [String: Any] ?? [:] }
        throw DaemonError(object["error"] as? String ?? "the Telegram MCP daemon reported an error")
    }
}

#if canImport(Darwin)
extension DaemonClient {
    /// Starts `executable daemon` in its own session, so it outlives the process (and the terminal) that started it.
    public static func launchDaemon(executable: String, account: String = StorePaths.account) throws {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
            posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", descriptor == STDIN_FILENO ? O_RDONLY : O_WRONLY, 0)
        }
        let arguments = [executable, "daemon", "--account", account]
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { for pointer in argv { free(pointer) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, executable, &actions, &attributes, &argv, environ)
        guard code == 0 else { throw DaemonError("could not start the Telegram MCP daemon (\(String(cString: strerror(code))))", isUnreachable: true) }
    }

    /// Makes sure a daemon answers, starting one from `executable` when none does.
    public func ensureRunning(executable: String, wait: Double = 5) throws {
        if isRunning { return }
        try DaemonClient.launchDaemon(executable: executable, account: account)
        let deadline = Date().addingTimeInterval(wait)
        while Date() < deadline {
            if isRunning { return }
            usleep(100_000)
        }
        throw DaemonError("the Telegram MCP daemon did not start (see \(StorePaths.daemonLog(for: account).path))", isUnreachable: true)
    }
}
#endif
