import Foundation

/// An error the server answered a call with (`rpc_error`).
public struct RPCError: Error, CustomStringConvertible, Sendable, Equatable {
    public var code: Int32
    public var message: String

    public init(code: Int32, message: String) {
        self.code = code
        self.message = message
    }

    public var description: String { "Telegram: \(message) (\(code))" }

    /// The number at the end of `FLOOD_WAIT_30`, `PHONE_MIGRATE_4`…
    public var number: Int? { message.split(separator: "_").last.flatMap { Int($0) } }

    /// Seconds to wait before trying again.
    public var floodWait: Int? { message.hasPrefix("FLOOD_WAIT_") || message.hasPrefix("FLOOD_PREMIUM_WAIT_") ? number : nil }

    /// The data centre the account, phone or file lives in.
    public var migrateDC: Int? {
        for prefix in ["PHONE_MIGRATE_", "USER_MIGRATE_", "NETWORK_MIGRATE_", "FILE_MIGRATE_", "STATS_MIGRATE_"] where message.hasPrefix(prefix) {
            return number
        }
        return nil
    }

    public func `is`(_ name: String) -> Bool { message == name }
}

/// One encrypted MTProto session over one connection: sends calls, matches their answers, acknowledges what the
/// server sends, follows salt and clock corrections, and hands updates to `onUpdates`.
actor Session {
    let transport: TCPTransport
    let authKey: AuthKey
    private(set) var salt: Int64
    private(set) var timeOffset: Int
    let sessionID = Random.int64()
    private var seqCount: Int32 = 0
    private var lastMessageID: Int64 = 0
    private var pending: [Int64: Pending] = [:]
    private var acks: [Int64] = []
    private var readTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private(set) var isClosed = false
    let coder = TLCoder()
    let onUpdates: @Sendable (TLObject) -> Void
    /// The server started a new session: updates may have been missed.
    let onNewSession: @Sendable () -> Void
    let onClose: @Sendable (Error?) -> Void
    /// Salt and clock corrections, to keep for the next connection.
    let onSaltChange: @Sendable (Int64, Int) -> Void

    struct Pending {
        var body: Data
        var resultType: TLType
        var continuation: CheckedContinuation<TLValue, Error>
    }

    init(
        transport: TCPTransport, authKey: AuthKey, salt: Int64, timeOffset: Int, onUpdates: @escaping @Sendable (TLObject) -> Void,
        onNewSession: @escaping @Sendable () -> Void, onClose: @escaping @Sendable (Error?) -> Void,
        onSaltChange: @escaping @Sendable (Int64, Int) -> Void
    ) {
        self.transport = transport
        self.authKey = authKey
        self.salt = salt
        self.timeOffset = timeOffset
        self.onUpdates = onUpdates
        self.onNewSession = onNewSession
        self.onClose = onClose
        self.onSaltChange = onSaltChange
    }

    func start() {
        readTask = Task { [transport] in
            var failure: Error?
            do {
                for try await packet in transport.packets { self.receive(packet) }
            } catch { failure = error }
            self.finish(failure)
        }
        pingTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                if Task.isCancelled { break }
                // The server closes the connection 75 s after the last ping: a dead link is noticed.
                _ = try? await self.invoke(TLObject("ping_delay_disconnect", ["ping_id": .long(Random.int64()), "disconnect_delay": 75]))
            }
        }
    }

    func close() {
        transport.close()
        finish(TransportError("closed"))
    }

    private func finish(_ error: Error?) {
        guard !isClosed else { return }
        isClosed = true
        pingTask?.cancel()
        readTask?.cancel()
        let failed = pending
        pending = [:]
        for (_, call) in failed { call.continuation.resume(throwing: error ?? TransportError("the connection to Telegram closed")) }
        onClose(error)
    }

    // MARK: Sending

    func nextMessageID() -> Int64 {
        lastMessageID = max(MessageIDs.make(offset: timeOffset), lastMessageID + 4)
        return lastMessageID
    }

    func nextSeqNo(contentRelated: Bool) -> Int32 {
        if contentRelated {
            defer { seqCount += 1 }
            return seqCount * 2 + 1
        }
        return seqCount * 2
    }

    /// Calls a function and waits for its result. `resultType` comes from the schema unless given.
    func invoke(_ function: TLObject, resultType: TLType? = nil) async throws -> TLValue {
        guard !isClosed else { throw TransportError("the connection to Telegram closed") }
        let body = try coder.encode(function)
        let type = resultType ?? Session.resultType(of: function)
        return try await withCheckedThrowingContinuation { continuation in
            do {
                let id = try send(body, contentRelated: true)
                pending[id] = Pending(body: body, resultType: type, continuation: continuation)
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    /// What a call answers with: the function's declared type, or for the wrappers, the wrapped call's.
    static func resultType(of function: TLObject) -> TLType {
        if ["invokeWithLayer", "initConnection", "invokeWithoutUpdates", "invokeAfterMsg", "invokeWithTakeout"].contains(function.name),
            let inner = function.object("query")
        {
            return resultType(of: inner)
        }
        return TLSchema.shared.functions[function.name]?.resultType ?? .boxed("Object")
    }

    @discardableResult
    private func send(_ body: Data, contentRelated: Bool) throws -> Int64 {
        flushAcks()
        let id = nextMessageID()
        let packet = try authKey.encrypt(
            salt: salt, sessionID: sessionID, messageID: id, seqNo: nextSeqNo(contentRelated: contentRelated), body: body)
        try transport.send(packet)
        return id
    }

    private func flushAcks() {
        guard !acks.isEmpty else { return }
        let ids = acks
        acks = []
        guard let body = try? coder.encode(TLObject("msgs_ack", ["msg_ids": .vector(ids.map { .long($0) })])) else { return }
        let id = nextMessageID()
        if let packet = try? authKey.encrypt(salt: salt, sessionID: sessionID, messageID: id, seqNo: nextSeqNo(contentRelated: false), body: body) {
            try? transport.send(packet)
        }
    }

    /// Sends a call again under a new message id (after a salt or clock correction).
    private func resend(_ oldID: Int64) {
        guard let call = pending.removeValue(forKey: oldID) else { return }
        do {
            let id = try send(call.body, contentRelated: true)
            pending[id] = call
        } catch {
            call.continuation.resume(throwing: error)
        }
    }

    // MARK: Receiving

    private func receive(_ packet: Data) {
        guard let message = try? authKey.decrypt(packet), message.sessionID == sessionID else { return }
        handle(messageID: message.messageID, seqNo: message.seqNo, body: message.body)
        if acks.count >= 8 { flushAcks() }
    }

    static let rpcResultID: UInt32 = 0xF35C_6D01
    static let containerID: UInt32 = 0x73F1_F8DC
    static let rpcErrorID: UInt32 = 0x2144_CA19

    private func handle(messageID: Int64, seqNo: Int32, body: Data) {
        if seqNo & 1 == 1 { acks.append(messageID) }
        var reader = TLReader(body)
        guard let constructor = try? reader.uint32() else { return }
        switch constructor {
        case Session.containerID:
            guard let count = try? reader.int32() else { return }
            for _ in 0..<count {
                guard let innerID = try? reader.int64(), let innerSeq = try? reader.int32(), let length = try? reader.int32(),
                    let innerBody = try? reader.raw(Int(length))
                else { return }
                handle(messageID: innerID, seqNo: innerSeq, body: innerBody)
            }
        case Session.rpcResultID:
            guard let requestID = try? reader.int64(), let call = pending.removeValue(forKey: requestID) else { return }
            do {
                call.continuation.resume(returning: try decodeResult(&reader, as: call.resultType))
            } catch {
                call.continuation.resume(throwing: error)
            }
        case TLCoder.gzipPackedID:
            guard let packed = try? reader.bytes(), let inflated = try? Gzip.inflate(packed) else { return }
            handle(messageID: messageID, seqNo: seqNo & ~1, body: inflated)
        default:
            guard let object = try? coder.decode(body).object else { return }
            handleService(object, messageID: messageID)
        }
    }

    private func decodeResult(_ reader: inout TLReader, as type: TLType) throws -> TLValue {
        var probe = reader
        var id = try probe.uint32()
        if id == TLCoder.gzipPackedID {
            let inflated = try Gzip.inflate(try probe.bytes())
            reader = TLReader(inflated)
            probe = reader
            id = try probe.uint32()
        }
        if id == Session.rpcErrorID {
            guard let error = try coder.read(.boxed("RpcError"), from: &reader).object else { throw TLError("unreadable rpc_error") }
            throw RPCError(code: error.int("error_code") ?? 0, message: error.string("error_message") ?? "")
        }
        return try coder.read(type, from: &reader)
    }

    private func handleService(_ object: TLObject, messageID: Int64) {
        switch object.name {
        case "pong":
            if let id = object.long("msg_id"), let call = pending.removeValue(forKey: id) { call.continuation.resume(returning: object.value) }
        case "bad_server_salt":
            if let newSalt = object.long("new_server_salt") { salt = newSalt }
            onSaltChange(salt, timeOffset)
            if let id = object.long("bad_msg_id") { resend(id) }
        case "bad_msg_notification":
            guard let id = object.long("bad_msg_id") else { return }
            switch object.int("error_code") {
            case 16, 17:
                // Our clock is off: the server's message id carries its time.
                timeOffset = Int(messageID >> 32) - Int(Date().timeIntervalSince1970)
                onSaltChange(salt, timeOffset)
                resend(id)
            case 32, 33:
                seqCount += 8
                resend(id)
            default:
                if let call = pending.removeValue(forKey: id) {
                    call.continuation.resume(throwing: TransportError("MTProto: bad message (\(object.int("error_code") ?? 0))"))
                }
            }
        case "new_session_created":
            if let newSalt = object.long("server_salt") {
                salt = newSalt
                onSaltChange(salt, timeOffset)
            }
            onNewSession()
        case "msgs_ack", "msg_detailed_info", "msg_new_detailed_info", "future_salts", "msgs_state_info":
            break
        default:
            if TLSchema.shared.constructors[object.name]?.result == "Updates" { onUpdates(object) }
        }
    }
}
