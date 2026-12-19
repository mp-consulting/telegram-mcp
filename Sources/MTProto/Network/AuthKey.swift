import Foundation

/// The 2048-bit key shared with one data centre, made once by Diffie-Hellman and kept.
public struct AuthKey: Sendable, Equatable, Codable {
    public var key: Data
    public var id: Int64

    public init(_ key: Data) {
        self.key = key
        id = Int64(bitPattern: Hash.sha1(key).uint64LE(at: 12))
    }

    /// MTProto 2.0: the message key and the AES key and IV for a message. `x` is 0 from the client, 8 from the server.
    func messageKey(for plaintext: Data, x: Int) -> Data {
        let large = Hash.sha256(key.subdata(in: (88 + x)..<(120 + x)), plaintext)
        return large.subdata(in: 8..<24)
    }

    func aesKeyIV(messageKey: Data, x: Int) -> (key: Data, iv: Data) {
        let a = Hash.sha256(messageKey, key.subdata(in: x..<(x + 36)))
        let b = Hash.sha256(key.subdata(in: (40 + x)..<(76 + x)), messageKey)
        let aesKey = a.subdata(in: 0..<8) + b.subdata(in: 8..<24) + a.subdata(in: 24..<32)
        let aesIV = b.subdata(in: 0..<8) + a.subdata(in: 8..<24) + b.subdata(in: 24..<32)
        return (aesKey, aesIV)
    }

    /// An outgoing message: auth key id, message key, the encrypted salt, session, id, seq_no, length, body and padding.
    public func encrypt(salt: Int64, sessionID: Int64, messageID: Int64, seqNo: Int32, body: Data, x: Int = 0) throws -> Data {
        var plain = TLWriter()
        plain.int64(salt)
        plain.int64(sessionID)
        plain.int64(messageID)
        plain.int32(seqNo)
        plain.int32(Int32(body.count))
        plain.raw(body)
        var plaintext = plain.data
        // 12 to 1024 bytes of padding, to a multiple of 16.
        var padding = 16 - (plaintext.count % 16)
        if padding < 12 { padding += 16 }
        padding += 16 * Int.random(in: 0...3)
        plaintext.append(Random.bytes(padding))
        let messageKey = messageKey(for: plaintext, x: x)
        let (aesKey, aesIV) = aesKeyIV(messageKey: messageKey, x: x)
        var packet = Data.le(id)
        packet.append(messageKey)
        packet.append(try AESIGE.encrypt(plaintext, key: aesKey, iv: aesIV))
        return packet
    }

    public struct Decrypted: Sendable {
        public var salt: Int64
        public var sessionID: Int64
        public var messageID: Int64
        public var seqNo: Int32
        public var body: Data
    }

    /// An incoming message, checked: key id, message key (over the whole plaintext) and length.
    public func decrypt(_ packet: Data, x: Int = 8) throws -> Decrypted {
        guard packet.count >= 24 + 32, (packet.count - 24) % 16 == 0 else { throw TransportError("MTProto: malformed packet") }
        let packet = Data(packet)
        guard Int64(bitPattern: packet.uint64LE(at: 0)) == id else { throw TransportError("MTProto: packet for another auth key") }
        let messageKey = packet.subdata(in: 8..<24)
        let (aesKey, aesIV) = aesKeyIV(messageKey: messageKey, x: x)
        let plaintext = try AESIGE.decrypt(packet.subdata(in: 24..<packet.count), key: aesKey, iv: aesIV)
        guard self.messageKey(for: plaintext, x: x) == messageKey else { throw TransportError("MTProto: message key mismatch") }
        var reader = TLReader(plaintext)
        let salt = try reader.int64()
        let sessionID = try reader.int64()
        let messageID = try reader.int64()
        let seqNo = try reader.int32()
        let length = Int(try reader.int32())
        let padding = reader.remaining - length
        guard length >= 0, length % 4 == 0, padding >= 12, padding <= 1024 else { throw TransportError("MTProto: bad message length") }
        return Decrypted(salt: salt, sessionID: sessionID, messageID: messageID, seqNo: seqNo, body: try reader.raw(length))
    }
}

/// Makes a new auth key with a data centre (core.telegram.org/mtproto/auth_key), over unencrypted messages.
struct AuthKeyExchange {
    let transport: TCPTransport
    let dc: Int32
    let serverKey: ServerKey
    let coder = TLCoder()
    var iterator: AsyncThrowingStream<Data, Error>.AsyncIterator
    var lastMessageID: Int64 = 0

    struct Result {
        var authKey: AuthKey
        var salt: Int64
        var timeOffset: Int
    }

    init(transport: TCPTransport, dc: Int32, serverKey: ServerKey) {
        self.transport = transport
        self.dc = dc
        self.serverKey = serverKey
        iterator = transport.packets.makeAsyncIterator()
    }

    mutating func call(_ object: TLObject) async throws -> TLObject {
        let body = try coder.encode(object)
        var writer = TLWriter()
        writer.int64(0)
        lastMessageID = max(MessageIDs.make(offset: 0), lastMessageID + 4)
        writer.int64(lastMessageID)
        writer.int32(Int32(body.count))
        writer.raw(body)
        try transport.send(writer.data)
        guard let packet = try await iterator.next() else { throw TransportError("the connection closed during the key exchange") }
        var reader = TLReader(packet)
        guard try reader.int64() == 0 else { throw TransportError("MTProto: expected an unencrypted answer") }
        _ = try reader.int64()
        let length = Int(try reader.int32())
        guard let answer = try coder.decode(try reader.raw(length)).object else { throw TransportError("MTProto: unreadable answer") }
        return answer
    }

    mutating func run() async throws -> Result {
        let nonce = Random.bytes(16)
        let resPQ = try await call(TLObject("req_pq_multi", ["nonce": .int128(nonce)]))
        guard resPQ.name == "resPQ", resPQ.bytes("nonce") == nonce, let serverNonce = resPQ.bytes("server_nonce"),
            let pqBytes = resPQ.bytes("pq")
        else { throw TransportError("MTProto: bad resPQ") }
        guard resPQ.vector("server_public_key_fingerprints").compactMap(\.long).contains(serverKey.fingerprint) else {
            throw TransportError("MTProto: the server does not offer the known RSA key")
        }
        let pq = pqBytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard let (p, q) = Factor.split(pq) else { throw TransportError("MTProto: could not factor pq") }
        let pData = BigUInt(p).bytes(), qData = BigUInt(q).bytes()
        let newNonce = Random.bytes(32)
        let inner = try coder.encode(
            TLObject(
                "p_q_inner_data_dc",
                [
                    "pq": .bytes(pqBytes), "p": .bytes(pData), "q": .bytes(qData), "nonce": .int128(nonce),
                    "server_nonce": .int128(serverNonce), "new_nonce": .int256(newNonce), "dc": .int(dc),
                ]))
        let params = try await call(
            TLObject(
                "req_DH_params",
                [
                    "nonce": .int128(nonce), "server_nonce": .int128(serverNonce), "p": .bytes(pData), "q": .bytes(qData),
                    "public_key_fingerprint": .long(serverKey.fingerprint), "encrypted_data": .bytes(try serverKey.encryptPadded(inner)),
                ]))
        guard params.name == "server_DH_params_ok", params.bytes("nonce") == nonce, params.bytes("server_nonce") == serverNonce,
            let encryptedAnswer = params.bytes("encrypted_answer")
        else { throw TransportError("MTProto: the server refused the DH parameters") }

        let (tmpKey, tmpIV) = Self.temporaryKey(newNonce: newNonce, serverNonce: serverNonce)
        let answerWithHash = try AESIGE.decrypt(encryptedAnswer, key: tmpKey, iv: tmpIV)
        var reader = TLReader(answerWithHash.subdata(in: 20..<answerWithHash.count))
        guard let innerData = try coder.read(.boxed("Server_DH_inner_data"), from: &reader).object else {
            throw TransportError("MTProto: unreadable DH answer")
        }
        let answerLength = reader.offset
        guard Hash.sha1(answerWithHash.subdata(in: 20..<(20 + answerLength))) == answerWithHash.prefix(20) else {
            throw TransportError("MTProto: DH answer hash mismatch")
        }
        guard innerData.bytes("nonce") == nonce, innerData.bytes("server_nonce") == serverNonce, let g = innerData.int("g"),
            let primeBytes = innerData.bytes("dh_prime"), let gABytes = innerData.bytes("g_a"), let serverTime = innerData.int("server_time")
        else { throw TransportError("MTProto: bad DH answer") }
        let prime = BigUInt(primeBytes)
        let gA = BigUInt(gABytes)
        try DH.check(prime: prime, g: g)
        try DH.checkPublic(gA, prime: prime)
        let timeOffset = Int(serverTime) - Int(Date().timeIntervalSince1970)

        for retry in 0..<3 {
            let b = BigUInt(Random.bytes(256))
            let gB = BigUInt(UInt64(g)).power(b, modulus: prime)
            try DH.checkPublic(gB, prime: prime)
            let clientInner = try coder.encode(
                TLObject(
                    "client_DH_inner_data",
                    ["nonce": .int128(nonce), "server_nonce": .int128(serverNonce), "retry_id": .long(Int64(retry)), "g_b": .bytes(gB.bytes())]))
            var withHash = Hash.sha1(clientInner) + clientInner
            if withHash.count % 16 != 0 { withHash.append(Random.bytes(16 - withHash.count % 16)) }
            let answer = try await call(
                TLObject(
                    "set_client_DH_params",
                    [
                        "nonce": .int128(nonce), "server_nonce": .int128(serverNonce),
                        "encrypted_data": .bytes(try AESIGE.encrypt(withHash, key: tmpKey, iv: tmpIV)),
                    ]))
            let authKey = AuthKey(gA.power(b, modulus: prime).bytes(length: 256))
            let auxHash = Hash.sha1(authKey.key).prefix(8)
            func expected(_ number: UInt8) -> Data { Hash.sha1(newNonce + Data([number]) + auxHash).subdata(in: 4..<20) }
            switch answer.name {
            case "dh_gen_ok":
                guard answer.bytes("new_nonce_hash1") == expected(1) else { throw TransportError("MTProto: new_nonce_hash1 mismatch") }
                let salt = Int64(bitPattern: newNonce.prefix(8).xor(serverNonce.prefix(8)).uint64LE(at: 0))
                return Result(authKey: authKey, salt: salt, timeOffset: timeOffset)
            case "dh_gen_retry":
                guard answer.bytes("new_nonce_hash2") == expected(2) else { throw TransportError("MTProto: new_nonce_hash2 mismatch") }
                continue
            default:
                throw TransportError("MTProto: the server refused the key (\(answer.name))")
            }
        }
        throw TransportError("MTProto: the key exchange did not settle")
    }

    static func temporaryKey(newNonce: Data, serverNonce: Data) -> (Data, Data) {
        let newServer = Hash.sha1(newNonce + serverNonce)
        let serverNew = Hash.sha1(serverNonce + newNonce)
        let newNew = Hash.sha1(newNonce + newNonce)
        let key = newServer + serverNew.prefix(12)
        let iv = serverNew.subdata(in: 12..<20) + newNew + newNonce.prefix(4)
        return (key, iv)
    }
}

enum DH {
    /// The prime Telegram has always sent; any other one is checked for being a safe prime.
    static let knownPrime = BigUInt(
        hex: "c71caeb9c6b1c9048e6c522f70f13f73980d40238e3e21c14934d037563d930f48198a0aa7c14058229493d22530f4dbfa336f6e0ac925139543aed44cce7c3720fd51f69458705ac68cd4fe6b6b13abdc9746512969328454f18faf8c595f642477fe96bb2a941d5bcd1d4ac8cc49880708fa9b378e3c4f3a9060bee67cf9a4a4a695811051907e162753b56b0f6b410dba74d8a84b2a14b3144e0ef1284754fd17ed950d5965b4b9dd46582db1178d169c6bc465b0d6ff9ca3928fef5b9ae4e418fc15e83ebea0f87fa9ff5eed70050ded2849f47bf959d956850ce929851f0d8115f635b105ee2e4e15d04b2454bf6f4fadf034b10403119cd8e3b92fcc5b")

    static func check(prime: BigUInt, g: Int32) throws {
        guard prime.bitWidth == 2048, prime.isOdd, (2...7).contains(g) else { throw TransportError("MTProto: unsafe DH parameters") }
        if prime == knownPrime { return }
        // p and (p-1)/2 prime (a few Miller-Rabin rounds: this happens at most once per key).
        guard millerRabin(prime), millerRabin((prime - BigUInt(1)).shiftedRight(by: 1)) else {
            throw TransportError("MTProto: the DH prime is not a safe prime")
        }
    }

    static func checkPublic(_ value: BigUInt, prime: BigUInt) throws {
        let bound = BigUInt(1).shiftedLeft(by: 2048 - 64)
        guard value > BigUInt(1), value < prime - BigUInt(1), value >= bound, value <= prime - bound else {
            throw TransportError("MTProto: DH value out of range")
        }
    }

    static func millerRabin(_ n: BigUInt, rounds: Int = 4) -> Bool {
        guard n.isOdd else { return false }
        let one = BigUInt(1), minusOne = n - one
        var d = minusOne
        var r = 0
        while !d.isOdd {
            d = d.shiftedRight(by: 1)
            r += 1
        }
        for _ in 0..<rounds {
            let a = BigUInt(Random.bytes(n.bitWidth / 8 - 1)) % (n - BigUInt(3)) + BigUInt(2)
            var x = a.power(d, modulus: n)
            if x == one || x == minusOne { continue }
            var composite = true
            for _ in 0..<max(r - 1, 0) {
                x = (x * x) % n
                if x == minusOne {
                    composite = false
                    break
                }
            }
            if composite { return false }
        }
        return true
    }
}

extension BigUInt {
    init(hex: String) {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self.init(data)
    }

    func shiftedRight(by bits: Int) -> BigUInt {
        let whole = bits / 32
        let part = UInt32(bits % 32)
        guard whole < limbs.count else { return BigUInt() }
        var result = [UInt32](repeating: 0, count: limbs.count - whole)
        for index in 0..<result.count {
            result[index] = limbs[index + whole] >> part
            if part > 0, index + whole + 1 < limbs.count { result[index] |= limbs[index + whole + 1] << (32 - part) }
        }
        return BigUInt(limbs: result)
    }
}

/// MTProto message ids: about the server's unix time × 2³², a multiple of 4 from the client.
enum MessageIDs {
    static func make(offset: Int) -> Int64 {
        let now = Date().timeIntervalSince1970 + Double(offset)
        let seconds = Int64(now)
        let fraction = Int64((now - Double(seconds)) * 4_294_967_296)
        return (seconds << 32 | fraction) & ~3
    }
}
