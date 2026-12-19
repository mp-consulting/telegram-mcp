import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

public struct TransportError: Error, CustomStringConvertible, Sendable {
    public var description: String
    /// Telegram's transport error code (-404: the auth key is unknown, -429: too many connections).
    public var code: Int32?
    public init(_ description: String, code: Int32? = nil) {
        self.description = description
        self.code = code
    }
}

/// One TCP connection to a data centre, in MTProto's "intermediate" framing: `0xeeeeeeee` once, then each packet as a
/// 4-byte little-endian length and the payload. Packets arrive, in order, on `packets`.
public final class TCPTransport: @unchecked Sendable {
    public let host: String
    public let port: Int
    public let packets: AsyncThrowingStream<Data, Error>

    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let lock = NSLock()
    private var descriptor: Int32 = -1
    private var closed = false

    public init(host: String, port: Int) {
        self.host = host
        self.port = port
        (packets, continuation) = AsyncThrowingStream.makeStream(of: Data.self)
    }

    deinit { close() }

    /// Connects (blocking up to `timeout` seconds, off the caller's thread) and starts reading.
    public func connect(timeout: Double = 10) async throws {
        let host = host, port = port
        let descriptor: Int32 = try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread {
                do { continuation.resume(returning: try TCPTransport.open(host: host, port: port, timeout: timeout)) } catch { continuation.resume(throwing: error) }
            }
        }
        lock.withLock { self.descriptor = descriptor }
        try writeAll(Data([0xEE, 0xEE, 0xEE, 0xEE]))
        let thread = Thread { [weak self] in self?.readLoop(descriptor) }
        thread.name = "MTProto transport"
        thread.start()
    }

    public func send(_ payload: Data) throws {
        var packet = Data.le(UInt32(payload.count))
        packet.append(payload)
        try writeAll(packet)
    }

    public func close() {
        let descriptor: Int32 = lock.withLock {
            let current = self.descriptor
            self.descriptor = -1
            closed = true
            return current
        }
        if descriptor >= 0 {
            shutdown(descriptor, Int32(SHUT_RDWR))
            _ = systemClose(descriptor)
        }
        continuation.finish()
    }

    public var isClosed: Bool { lock.withLock { closed } }

    private func writeAll(_ data: Data) throws {
        let descriptor = lock.withLock { self.descriptor }
        guard descriptor >= 0 else { throw TransportError("not connected") }
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < buffer.count {
                let written = systemWrite(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw TransportError("the connection to Telegram closed while sending") }
                offset += written
            }
        }
    }

    private func readLoop(_ descriptor: Int32) {
        func readExactly(_ count: Int) -> Data? {
            var data = Data(count: count)
            var offset = 0
            while offset < count {
                let got = data.withUnsafeMutableBytes { systemRead(descriptor, $0.baseAddress! + offset, count - offset) }
                if got < 0 && errno == EINTR { continue }
                if got <= 0 { return nil }
                offset += got
            }
            return data
        }
        while true {
            guard let header = readExactly(4) else { break }
            let length = Int(header.uint32LE(at: 0) & 0x7FFF_FFFF)
            guard length > 0, length < 32 * 1024 * 1024, let payload = readExactly(length) else { break }
            if payload.count == 4 {
                // A transport error: a negative code (-404: no such auth key, -429: too many connections).
                let code = Int32(bitPattern: payload.uint32LE(at: 0))
                continuation.finish(throwing: TransportError("Telegram closed the connection (transport error \(code))", code: code))
                close()
                return
            }
            continuation.yield(payload)
        }
        let wasClosed = isClosed
        continuation.finish(throwing: wasClosed ? nil : TransportError("the connection to Telegram was lost"))
        close()
    }

    static func open(host: String, port: Int, timeout: Double) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &result) == 0, let first = result else {
            throw TransportError("could not resolve \(host)")
        }
        defer { freeaddrinfo(result) }
        var lastError = "could not connect to Telegram"
        var entry: UnsafeMutablePointer<addrinfo>? = first
        while let current = entry {
            let descriptor = socket(current.pointee.ai_family, current.pointee.ai_socktype, current.pointee.ai_protocol)
            if descriptor >= 0 {
                var limit = timeval(tv_sec: Int(timeout), tv_usec: 0)
                setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
                var one: Int32 = 1
                setsockopt(descriptor, Int32(IPPROTO_TCP), TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
                #if canImport(Darwin)
                setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                #endif
                if systemConnect(descriptor, current.pointee.ai_addr, current.pointee.ai_addrlen) == 0 { return descriptor }
                lastError = "could not connect to Telegram at \(host):\(port) (\(String(cString: strerror(errno))))"
                _ = systemClose(descriptor)
            }
            entry = current.pointee.ai_next
        }
        throw TransportError(lastError)
    }
}

private func systemRead(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
    #if canImport(Glibc)
    return Glibc.read(descriptor, buffer, count)
    #else
    return Darwin.read(descriptor, buffer, count)
    #endif
}

private func systemWrite(_ descriptor: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
    #if canImport(Glibc)
    return Glibc.send(descriptor, buffer, count, Int32(MSG_NOSIGNAL))
    #else
    return Darwin.write(descriptor, buffer, count)
    #endif
}

private func systemClose(_ descriptor: Int32) -> Int32 {
    #if canImport(Glibc)
    return Glibc.close(descriptor)
    #else
    return Darwin.close(descriptor)
    #endif
}

private func systemConnect(_ descriptor: Int32, _ address: UnsafeMutablePointer<sockaddr>?, _ length: socklen_t) -> Int32 {
    #if canImport(Glibc)
    return Glibc.connect(descriptor, address, length)
    #else
    return Darwin.connect(descriptor, address, length)
    #endif
}
