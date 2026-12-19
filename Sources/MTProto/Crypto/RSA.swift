import Foundation

/// Telegram's server key, used once per auth key to send the client's half of the key exchange.
public struct ServerKey: Sendable {
    public var modulus: BigUInt
    public var exponent: BigUInt

    /// The low 64 bits of SHA-1 over the TL-serialized modulus and exponent.
    public var fingerprint: Int64 {
        var writer = TLWriter()
        writer.bytes(modulus.bytes())
        writer.bytes(exponent.bytes())
        let hash = Hash.sha1(writer.data)
        return Int64(bitPattern: hash.uint64LE(at: 12))
    }

    public init(modulus: BigUInt, exponent: BigUInt) {
        self.modulus = modulus
        self.exponent = exponent
    }

    /// From a PKCS#1 `RSA PUBLIC KEY` PEM.
    public init(pem: String) throws {
        let base64 = pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard let der = Data(base64Encoded: base64) else { throw TLError("RSA: the key is not base64") }
        var reader = DERReader([UInt8](der))
        try reader.enterSequence()
        modulus = BigUInt(Data(try reader.integer()))
        exponent = BigUInt(Data(try reader.integer()))
    }

    /// Raw RSA: `data ^ e mod n`, 256 bytes.
    public func encrypt(_ data: Data) -> Data {
        BigUInt(data).power(exponent, modulus: modulus).bytes(length: 256)
    }

    /// RSA_PAD, MTProto 2.0: the inner data padded, hashed with a temporary AES key, IGE-encrypted, then RSA.
    public func encryptPadded(_ data: Data) throws -> Data {
        guard data.count <= 144 else { throw TLError("RSA_PAD: \(data.count) bytes is too long") }
        let withPadding = data + Random.bytes(192 - data.count)
        let reversed = Data(withPadding.reversed())
        while true {
            let tempKey = Random.bytes(32)
            let withHash = reversed + Hash.sha256(tempKey, withPadding)
            let encrypted = try AESIGE.encrypt(withHash, key: tempKey, iv: Data(count: 32))
            let keyXor = tempKey.xor(Hash.sha256(encrypted))
            let candidate = keyXor + encrypted
            if BigUInt(candidate) < modulus { return encrypt(candidate) }
        }
    }

    /// The production key (TDLib's `PublicRsaKeySharedMain`).
    public static let production = try! ServerKey(
        pem: """
            -----BEGIN RSA PUBLIC KEY-----
            MIIBCgKCAQEA6LszBcC1LGzyr992NzE0ieY+BSaOW622Aa9Bd4ZHLl+TuFQ4lo4g
            5nKaMBwK/BIb9xUfg0Q29/2mgIR6Zr9krM7HjuIcCzFvDtr+L0GQjae9H0pRB2OO
            62cECs5HKhT5DZ98K33vmWiLowc621dQuwKWSQKjWf50XYFw42h21P2KXUGyp2y/
            +aEyZ+uVgLLQbRA1dEjSDZ2iGRy12Mk5gpYc397aYp438fsJoHIgJ2lgMv5h7WY9
            t6N/byY9Nw9p21Og3AoXSL2q/2IJ1WRUhebgAdGVMlV1fkuOQoEzR7EdpqtQD9Cs
            5+bfo3Nhmcyvk5ftB0WkJ9z6bNZ7yxrP8wIDAQAB
            -----END RSA PUBLIC KEY-----
            """)

    /// The test servers' key.
    public static let test = try! ServerKey(
        pem: """
            -----BEGIN RSA PUBLIC KEY-----
            MIIBCgKCAQEAyMEdY1aR+sCR3ZSJrtztKTKqigvO/vBfqACJLZtS7QMgCGXJ6XIR
            yy7mx66W0/sOFa7/1mAZtEoIokDP3ShoqF4fVNb6XeqgQfaUHd8wJpDWHcR2OFwv
            plUUI1PLTktZ9uW2WE23b+ixNwJjJGwBDJPQEQFBE+vfmH0JP503wr5INS1poWg/
            j25sIWeYPHYeOrFp/eXaqhISP6G+q2IeTaWTXpwZj4LzXq5YOpk4bYEQ6mvRq7D1
            aHWfYmlEGepfaYR8Q0YqvvhYtMte3ITnuSJs171+GDqpdKcSwHnd6FudwGO4pcCO
            j4WcDuXc2CTHgH8gFTNhp/Y8/SpDOhvn9QIDAQAB
            -----END RSA PUBLIC KEY-----
            """)
}

/// Just enough DER for a PKCS#1 public key.
struct DERReader {
    let bytes: [UInt8]
    var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func header(_ tag: UInt8) throws -> Int {
        guard offset < bytes.count, bytes[offset] == tag else { throw TLError("RSA: unexpected DER") }
        offset += 1
        guard offset < bytes.count else { throw TLError("RSA: short DER") }
        var length = Int(bytes[offset])
        offset += 1
        if length & 0x80 != 0 {
            let count = length & 0x7F
            length = 0
            for _ in 0..<count {
                guard offset < bytes.count else { throw TLError("RSA: short DER") }
                length = length << 8 | Int(bytes[offset])
                offset += 1
            }
        }
        return length
    }

    mutating func enterSequence() throws { _ = try header(0x30) }

    mutating func integer() throws -> [UInt8] {
        let length = try header(0x02)
        guard offset + length <= bytes.count else { throw TLError("RSA: short DER") }
        defer { offset += length }
        return Array(bytes[offset..<(offset + length)])
    }
}

/// Splits the server's pq (below 2⁶³) into its two primes: Pollard's rho, Brent's variant.
public enum Factor {
    public static func split(_ pq: UInt64) -> (UInt64, UInt64)? {
        if pq % 2 == 0 { return (2, pq / 2) }
        var seed: UInt64 = 1
        while seed < 64 {
            if let divisor = brent(pq, c: seed), divisor != 1, divisor != pq {
                let other = pq / divisor
                return (min(divisor, other), max(divisor, other))
            }
            seed += 1
        }
        return nil
    }

    static func mulmod(_ a: UInt64, _ b: UInt64, _ m: UInt64) -> UInt64 {
        let (high, low) = a.multipliedFullWidth(by: b)
        return m.dividingFullWidth((high, low)).remainder
    }

    static func gcd(_ a: UInt64, _ b: UInt64) -> UInt64 {
        var (a, b) = (a, b)
        while b != 0 { (a, b) = (b, a % b) }
        return a
    }

    static func brent(_ n: UInt64, c: UInt64) -> UInt64? {
        var y: UInt64 = 2, r: UInt64 = 1, q: UInt64 = 1, g: UInt64 = 1, x: UInt64 = 2, ys: UInt64 = 2
        let m: UInt64 = 128
        func f(_ v: UInt64) -> UInt64 { (mulmod(v, v, n) &+ c) % n }
        while g == 1 {
            x = y
            for _ in 0..<r { y = f(y) }
            var k: UInt64 = 0
            while k < r && g == 1 {
                ys = y
                for _ in 0..<min(m, r - k) {
                    y = f(y)
                    q = mulmod(q, x > y ? x - y : y - x, n)
                }
                g = gcd(q, n)
                k += m
            }
            r *= 2
            if r > 1 << 40 { return nil }
        }
        if g == n {
            repeat {
                ys = f(ys)
                g = gcd(x > ys ? x - ys : ys - x, n)
            } while g == 1
        }
        return g
    }
}
