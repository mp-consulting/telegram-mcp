import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// The daemon's side of the socket: each connection sends one JSON line and gets one back.
public final class IPCServer: @unchecked Sendable {
    private let path: String
    private let handler: @Sendable (Data) async -> Data
    private var descriptor: Int32 = -1

    public init(path: String, handler: @escaping @Sendable (Data) async -> Data) {
        self.path = path
        self.handler = handler
    }

    public func start() throws {
        unlink(path)
        #if os(Linux)
        descriptor = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        #endif
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() { buffer[index] = byte }
        }
        // Only this user may connect.
        let previous = umask(0o177)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(previous)
        guard bound == 0, listen(descriptor, 16) == 0 else {
            let code = errno
            close(descriptor)
            throw POSIXError(.init(rawValue: code) ?? .EIO)
        }
        let listening = descriptor
        Thread.detachNewThread { [self] in
            while true {
                let connection = accept(listening, nil, nil)
                if connection < 0 {
                    if errno == EINTR { continue }
                    return
                }
                Thread.detachNewThread { self.serve(connection) }
            }
        }
    }

    public func stop() {
        if descriptor >= 0 { close(descriptor) }
        unlink(path)
    }

    private func serve(_ connection: Int32) {
        defer { close(connection) }
        #if canImport(Darwin)
        var noSignal: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var limit = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var request = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while request.last != 0x0A {
            let count = read(connection, &chunk, chunk.count)
            if count <= 0 { break }
            request.append(contentsOf: chunk[0..<count])
            if request.count > 4_000_000 { return }
        }
        guard !request.isEmpty else { return }
        let done = DispatchSemaphore(value: 0)
        let box = ResponseBox()
        let handler = self.handler
        let body = request
        Task.detached {
            box.data = await handler(body)
            done.signal()
        }
        done.wait()
        var response = box.data
        response.append(0x0A)
        response.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = write(connection, buffer.baseAddress! + offset, buffer.count - offset)
                if count <= 0 { return }
                offset += count
            }
        }
    }
}

private final class ResponseBox: @unchecked Sendable {
    var data = Data()
}
