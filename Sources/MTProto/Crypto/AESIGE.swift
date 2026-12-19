import Crypto
import Foundation
import _CryptoExtras

#if canImport(CommonCrypto)
import CommonCrypto
#endif

/// AES-256 in IGE mode, as MTProto encrypts: c[i] = E(p[i] ⊕ c[i-1]) ⊕ p[i-1], with the IV giving c[-1] and p[-1].
public enum AESIGE {
    public static func encrypt(_ data: Data, key: Data, iv: Data) throws -> Data { try run(data, key: key, iv: iv, encrypt: true) }
    public static func decrypt(_ data: Data, key: Data, iv: Data) throws -> Data { try run(data, key: key, iv: iv, encrypt: false) }

    static func run(_ data: Data, key: Data, iv: Data, encrypt: Bool) throws -> Data {
        guard key.count == 32, iv.count == 32 else { throw TLError("AES-IGE needs a 32-byte key and IV") }
        guard data.count % 16 == 0 else { throw TLError("AES-IGE: \(data.count) bytes is not a whole number of blocks") }
        let block = try BlockCipher(key: key, encrypt: encrypt)
        let input = [UInt8](data)
        var output = [UInt8](repeating: 0, count: input.count)
        let ivBytes = [UInt8](iv)
        // Encrypting: x = c[-1] = iv[0..16], y = p[-1] = iv[16..32]. Decrypting: the roles swap.
        var previousOut = encrypt ? Array(ivBytes[0..<16]) : Array(ivBytes[16..<32])
        var previousIn = encrypt ? Array(ivBytes[16..<32]) : Array(ivBytes[0..<16])
        var buffer = [UInt8](repeating: 0, count: 16)
        var offset = 0
        while offset < input.count {
            for index in 0..<16 { buffer[index] = input[offset + index] ^ previousOut[index] }
            try block.apply(&buffer)
            for index in 0..<16 {
                let value = buffer[index] ^ previousIn[index]
                output[offset + index] = value
                previousIn[index] = input[offset + index]
                previousOut[index] = value
            }
            offset += 16
        }
        return Data(output)
    }
}

/// One AES-256 block at a time: CommonCrypto (fast, the key schedule once) on Apple systems, swift-crypto elsewhere.
final class BlockCipher {
    #if canImport(CommonCrypto)
    private var cryptor: CCCryptorRef?
    #else
    private let key: SymmetricKey
    private let encrypt: Bool
    #endif

    init(key: Data, encrypt: Bool) throws {
        #if canImport(CommonCrypto)
        let status = key.withUnsafeBytes { raw in
            CCCryptorCreate(
                CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode), raw.baseAddress,
                key.count, nil, &cryptor)
        }
        guard status == kCCSuccess else { throw TLError("AES could not start (\(status))") }
        #else
        self.key = SymmetricKey(data: key)
        self.encrypt = encrypt
        #endif
    }

    deinit {
        #if canImport(CommonCrypto)
        if let cryptor { CCCryptorRelease(cryptor) }
        #endif
    }

    func apply(_ block: inout [UInt8]) throws {
        #if canImport(CommonCrypto)
        var out = [UInt8](repeating: 0, count: 16)
        var moved = 0
        let status = CCCryptorUpdate(cryptor, block, 16, &out, 16, &moved)
        guard status == kCCSuccess, moved == 16 else { throw TLError("AES failed (\(status))") }
        block = out
        #else
        if encrypt { try AES.permute(&block, key: key) } else { try AES.inversePermute(&block, key: key) }
        #endif
    }
}

/// AES-256-CTR, for obfuscated transports and CDN files.
public final class AESCTR {
    private let cipher: BlockCipher
    private var counter: [UInt8]
    private var stream = [UInt8]()
    private var used = 16

    public init(key: Data, iv: Data) throws {
        cipher = try BlockCipher(key: key, encrypt: true)
        counter = [UInt8](iv)
    }

    public func apply(_ data: Data) throws -> Data {
        var output = [UInt8](data)
        for index in output.indices {
            if used == 16 {
                stream = counter
                try cipher.apply(&stream)
                used = 0
                // Big-endian increment.
                var position = 15
                while position >= 0 {
                    counter[position] &+= 1
                    if counter[position] != 0 { break }
                    position -= 1
                }
            }
            output[index] ^= stream[used]
            used += 1
        }
        return Data(output)
    }
}
