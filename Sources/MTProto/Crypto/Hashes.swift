import Crypto
import Foundation
import _CryptoExtras

public enum Hash {
    public static func sha1(_ data: Data) -> Data { Data(Insecure.SHA1.hash(data: data)) }
    public static func sha1(_ parts: Data...) -> Data {
        var hasher = Insecure.SHA1()
        for part in parts { hasher.update(data: part) }
        return Data(hasher.finalize())
    }

    public static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    public static func sha256(_ parts: Data...) -> Data {
        var hasher = SHA256()
        for part in parts { hasher.update(data: part) }
        return Data(hasher.finalize())
    }

    public static func sha512(_ data: Data) -> Data { Data(SHA512.hash(data: data)) }

    /// PBKDF2 with HMAC-SHA512, as the 2FA password check uses (100 000 rounds).
    public static func pbkdf2SHA512(password: Data, salt: Data, rounds: Int, length: Int = 64) throws -> Data {
        let key = try KDF.Insecure.PBKDF2.deriveKey(
            from: password, salt: salt, using: .sha512, outputByteCount: length, unsafeUncheckedRounds: rounds)
        return key.withUnsafeBytes { Data($0) }
    }
}

public enum Random {
    public static func bytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    public static func int64() -> Int64 { Int64.random(in: .min ... .max) }
}

extension Data {
    func xor(_ other: Data) -> Data {
        Data(zip(self, other).map { $0 ^ $1 })
    }

    /// Little-endian integer at `offset`.
    func uint64LE(at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<8 { value |= UInt64(self[self.startIndex + offset + index]) << (8 * UInt64(index)) }
        return value
    }

    func uint32LE(at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for index in 0..<4 { value |= UInt32(self[self.startIndex + offset + index]) << (8 * UInt32(index)) }
        return value
    }

    static func le<T: FixedWidthInteger>(_ value: T) -> Data { Swift.withUnsafeBytes(of: value.littleEndian) { Data($0) } }
}
