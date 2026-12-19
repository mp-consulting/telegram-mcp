import Foundation
import TelegramStore

#if canImport(Glibc)
import Glibc
#endif

extension LinkDaemon {
    /// The `daemon` command: one per account folder (a lock), serving the socket until stopped.
    public static func main(log: @escaping @Sendable (String) -> Void) async throws -> Never {
        try FileManager.default.createDirectory(
            at: StorePaths.directory(for: StorePaths.account), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = open(StorePaths.daemonLock.path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            throw RequestError("Another Telegram MCP daemon is already running for this data folder.")
        }
        signal(SIGPIPE, SIG_IGN)
        // Started by another process, the daemon inherits what that one ignores: take the signals back.
        for number in [SIGTERM, SIGINT, SIGHUP] { signal(number, SIG_DFL) }
        let daemon = try LinkDaemon(log: log)
        let server = IPCServer(path: StorePaths.daemonSocket.path) { request in await daemon.handle(request: request) }
        try server.start()
        log("daemon started")
        await daemon.run()
        server.stop()
        exit(0)
    }
}
