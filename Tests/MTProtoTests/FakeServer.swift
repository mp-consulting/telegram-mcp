import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

@testable import MTProto

/// A data centre on localhost that speaks enough MTProto for the client's key exchange, sessions and calls.
/// `answer` decides what each call gets back.
final class FakeServer: @unchecked Sendable {
    static let modulus = BigUInt(hex: "db67b7919f970d1e46f0f43bb46b8f4aaf51477c0cdd585efb326adaa85c170f7cd8db23e3de14ee5f3b037e3f648a9d58d535c9e062afee42330a8132abb8d602463d55307b56cb263d6062a16b6d6c93780dbb7f8ac6a5d78bcaf793b654f29955fa685b9e5a7709a75e6cdd49377257277a2225ab3d46a8d97108a76ed0656048f38719ab9edaea609c51a3cdca2b3820d645e5d6d48226ed8c376f5e097fe84c33840dc5b5737c40537461cfa524c081c83ff1c42cf949fa2383c4ad0df6faf51c0067f22dcc2f233c2c771191e519146853258e4fea890b25b9e91116daa15dc79f3c96282ab373d18d4fd3bccb955e89064151e5b654693954f833cf2b")
    static let privateExponent = BigUInt(hex: "4ae9f202d5f3f475b71144c3320a5bc5cb70bc30be0fc1c1c491656cbd799c221ca5cac54963a5cff2522b122b41001753a2911819f6784da8ead696609fc39fc6ed06ba14b0b864eaeca0016d4e49f17db4cb338f0bea61ebe3fe6c645228552147fb1530db33d65b447b783e62667d3306f6abbc22e8ec3c70ea28634af1fa5919a5cbc5f583790655bce3916f4556c770ea63926a309bdec139da1a95400090239a36a1479cef256a6b7bfc8488e606eccab426cbba19ff6ca1637a0ba005951d607b92ec99d6c6da3e40aa4f98b87d602d769a0d60ea1b17a1929a527b5bab0b2425313b5585b9ee7c4487862c09bca18d20379d54f11d9deacb147e9d69")
    static let key = ServerKey(modulus: modulus, exponent: BigUInt(65537))

    enum Reply {
        case result(TLObject)
        case error(Int32, String)
        /// Sends this as a separate message (updates), then the result.
        case updateThenResult(TLObject, TLObject)
    }

    let listener: Int32
    let port: Int
    let coder = TLCoder()
    let lock = NSLock()
    var answer: @Sendable (TLObject) -> Reply
    /// Salt the server insists on: the first encrypted message gets bad_server_salt.
    var forceSaltChange = true
    private(set) var calls: [String] = []
    private(set) var authKey: AuthKey?

    init(answer: @escaping @Sendable (TLObject) -> Reply) throws {
        self.answer = answer
        let listener = socket(AF_INET, Int32(SOCK_STREAM_VALUE), 0)
        self.listener = listener
        var one: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(listener, 4) == 0 else { throw TransportError("fake server: bind failed") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(listener, $0, &length) }
        }
        port = Int(UInt16(bigEndian: address.sin_port))
        Thread.detachNewThread { [self] in
            while true {
                let connection = accept(listener, nil, nil)
                if connection < 0 { return }
                Thread.detachNewThread { self.serve(connection) }
            }
        }
    }

    func stop() {
        shutdown(listener, Int32(SHUT_RDWR))
        close(listener)
    }

    var recordedCalls: [String] { lock.withLock { calls } }

    // MARK: Wire

    func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let got = data.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + offset, count - offset, 0) }
            if got <= 0 { return nil }
            offset += got
        }
        return data
    }

    func sendPacket(_ fd: Int32, _ payload: Data) {
        var packet = Data.le(UInt32(payload.count))
        packet.append(payload)
        _ = packet.withUnsafeBytes { send(fd, $0.baseAddress!, packet.count, 0) }
    }

    // MARK: Conversation

    struct Exchange {
        var nonce = Data(), serverNonce = Random.bytes(16), newNonce = Data(), a = BigUInt(Random.bytes(256))
        var salt: Int64 = 0
        var lastMessageID: Int64 = 0
        var seq: Int32 = 0
        var saltChanged = false
    }

    func serve(_ fd: Int32) {
        defer { close(fd) }
        guard readExactly(fd, 4) == Data([0xEE, 0xEE, 0xEE, 0xEE]) else { return }
        var state = Exchange()
        while let header = readExactly(fd, 4) {
            let length = Int(header.uint32LE(at: 0))
            guard let packet = readExactly(fd, length) else { return }
            if packet.uint64LE(at: 0) == 0 {
                let reply: Data
                do { reply = try plain(packet, &state) } catch { print("fake server:", error); return }
                var writer = TLWriter()
                writer.int64(0)
                writer.int64(serverMessageID(&state))
                writer.int32(Int32(reply.count))
                writer.raw(reply)
                sendPacket(fd, writer.data)
            } else {
                guard let key = lock.withLock({ authKey }) else { return }
                let message: AuthKey.Decrypted
                do { message = try key.decrypt(packet, x: 0) } catch { print("fake server:", error); return }
                encrypted(message, key: key, fd: fd, &state)
            }
        }
    }

    func serverMessageID(_ state: inout Exchange) -> Int64 {
        state.lastMessageID = max((Int64(Date().timeIntervalSince1970) << 32) | 1, state.lastMessageID + 4)
        return state.lastMessageID
    }

    func plain(_ packet: Data, _ state: inout Exchange) throws -> Data {
        var reader = TLReader(packet)
        _ = try reader.int64()
        _ = try reader.int64()
        let length = Int(try reader.int32())
        guard let call = try coder.decode(try reader.raw(length)).object else { throw TLError("?") }
        let prime = DH.knownPrime
        switch call.name {
        case "req_pq_multi":
            state.nonce = call.bytes("nonce")!
            return try coder.encode(
                TLObject(
                    "resPQ",
                    [
                        "nonce": .int128(state.nonce), "server_nonce": .int128(state.serverNonce),
                        "pq": .bytes(BigUInt(0x17ED_4894_1A08_F981).bytes()), "server_public_key_fingerprints": .vector([.long(FakeServer.key.fingerprint)]),
                    ]))
        case "req_DH_params":
            // RSA_PAD, backwards.
            let decrypted = BigUInt(call.bytes("encrypted_data")!).power(FakeServer.privateExponent, modulus: FakeServer.modulus).bytes(length: 256)
            let encrypted = decrypted.subdata(in: 32..<256)
            let tempKey = decrypted.prefix(32).xor(Hash.sha256(encrypted))
            let withHash = try AESIGE.decrypt(encrypted, key: tempKey, iv: Data(count: 32))
            let withPadding = Data(withHash.prefix(192).reversed())
            guard Hash.sha256(tempKey, withPadding) == withHash.subdata(in: 192..<224) else { throw TLError("RSA_PAD hash") }
            guard let inner = try coder.decode(withPadding).object, inner.name == "p_q_inner_data_dc", inner.int("dc") == 2 else { throw TLError("inner") }
            guard inner.bytes("p") == BigUInt(0x494C_553B).bytes(), inner.bytes("q") == BigUInt(0x5391_1073).bytes() else { throw TLError("pq") }
            state.newNonce = inner.bytes("new_nonce")!
            let gA = BigUInt(3).power(state.a, modulus: prime)
            let answer = try coder.encode(
                TLObject(
                    "server_DH_inner_data",
                    [
                        "nonce": .int128(state.nonce), "server_nonce": .int128(state.serverNonce), "g": 3, "dh_prime": .bytes(prime.bytes()),
                        "g_a": .bytes(gA.bytes()), "server_time": .int(Int32(Date().timeIntervalSince1970) + 30),
                    ]))
            var withAnswerHash = Hash.sha1(answer) + answer
            if withAnswerHash.count % 16 != 0 { withAnswerHash.append(Random.bytes(16 - withAnswerHash.count % 16)) }
            let (key, iv) = AuthKeyExchange.temporaryKey(newNonce: state.newNonce, serverNonce: state.serverNonce)
            return try coder.encode(
                TLObject(
                    "server_DH_params_ok",
                    [
                        "nonce": .int128(state.nonce), "server_nonce": .int128(state.serverNonce),
                        "encrypted_answer": .bytes(try AESIGE.encrypt(withAnswerHash, key: key, iv: iv)),
                    ]))
        case "set_client_DH_params":
            let (key, iv) = AuthKeyExchange.temporaryKey(newNonce: state.newNonce, serverNonce: state.serverNonce)
            let decrypted = try AESIGE.decrypt(call.bytes("encrypted_data")!, key: key, iv: iv)
            var reader = TLReader(decrypted.subdata(in: 20..<decrypted.count))
            guard let inner = try coder.read(.boxed("Client_DH_Inner_Data"), from: &reader).object, let gB = inner.bytes("g_b") else { throw TLError("client inner") }
            let authKey = AuthKey(BigUInt(gB).power(state.a, modulus: prime).bytes(length: 256))
            lock.withLock { self.authKey = authKey }
            state.salt = Int64(bitPattern: state.newNonce.prefix(8).xor(state.serverNonce.prefix(8)).uint64LE(at: 0))
            let aux = Hash.sha1(authKey.key).prefix(8)
            return try coder.encode(
                TLObject(
                    "dh_gen_ok",
                    [
                        "nonce": .int128(state.nonce), "server_nonce": .int128(state.serverNonce),
                        "new_nonce_hash1": .int128(Hash.sha1(state.newNonce + Data([1]) + aux).subdata(in: 4..<20)),
                    ]))
        default:
            throw TLError("unexpected \(call.name)")
        }
    }

    func encrypted(_ message: AuthKey.Decrypted, key: AuthKey, fd: Int32, _ state: inout Exchange) {
        func reply(_ body: Data, contentRelated: Bool = true) {
            let seq = contentRelated ? state.seq * 2 + 1 : state.seq * 2
            if contentRelated { state.seq += 1 }
            guard let packet = try? key.encrypt(
                salt: state.salt, sessionID: message.sessionID, messageID: serverMessageID(&state), seqNo: seq, body: body, x: 8)
            else { return }
            sendPacket(fd, packet)
        }
        guard let call = try? coder.decode(message.body).object else { return }
        if call.name == "msgs_ack" { return }
        if forceSaltChange && !state.saltChanged {
            state.saltChanged = true
            state.salt = Random.int64()
            var writer = TLWriter()
            writer.uint32(TLSchema.shared.constructors["bad_server_salt"]!.id)
            writer.int64(message.messageID)
            writer.int32(message.seqNo)
            writer.int32(48)
            writer.int64(state.salt)
            reply(writer.data, contentRelated: false)
            return
        }
        guard message.salt == state.salt else { return }
        var inner = call
        while ["invokeWithLayer", "initConnection"].contains(inner.name), let query = inner.object("query") { inner = query }
        let name = inner.name
        lock.withLock { calls.append(name) }
        func result(_ object: TLObject) -> Data {
            var writer = TLWriter()
            writer.uint32(Session.rpcResultID)
            writer.int64(message.messageID)
            writer.raw((try? coder.encode(object)) ?? Data())
            return writer.data
        }
        switch answer(inner) {
        case .result(let object):
            reply(result(object))
        case .error(let code, let text):
            reply(result(TLObject("rpc_error", ["error_code": .int(code), "error_message": .string(text)])))
        case .updateThenResult(let update, let object):
            // Both in one container, as the server often does.
            var container = TLWriter()
            container.uint32(Session.containerID)
            container.int32(2)
            for body in [(try? coder.encode(update)) ?? Data(), result(object)] {
                container.int64(serverMessageID(&state))
                container.int32(state.seq * 2 + 1)
                state.seq += 1
                container.int32(Int32(body.count))
                container.raw(body)
            }
            reply(container.data, contentRelated: false)
        }
    }
}

#if canImport(Glibc)
let SOCK_STREAM_VALUE = SOCK_STREAM.rawValue
#else
let SOCK_STREAM_VALUE = SOCK_STREAM
#endif
