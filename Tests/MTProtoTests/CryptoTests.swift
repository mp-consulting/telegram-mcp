import Foundation
import Testing

@testable import MTProto

func hex(_ text: String) -> Data {
    var data = Data()
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        data.append(UInt8(text[index..<next], radix: 16)!)
        index = next
    }
    return data
}

extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}

@Suite struct CryptoTests {
    // Reference values from Python's `cryptography` and `hashlib`.
    @Test func aesIGEMatchesReference() throws {
        let key = Data(0..<32), iv = Data(32..<64)
        let plain = Data((0..<64).map { UInt8(($0 * 7) % 256) })
        let encrypted = try AESIGE.encrypt(plain, key: key, iv: iv)
        #expect(encrypted.hexString == "cc0c5d515adb2aaaae819c8bbd2731cf61b0d03bea09707d9ff68ee10dd151ad0298448342333558988043fdead0e3d8451fd4df8eaf9d97b6659f82bdec1fbe")
        #expect(try AESIGE.decrypt(encrypted, key: key, iv: iv) == plain)
    }

    @Test func modularPowerMatchesReference() {
        let a = BigUInt(hex("ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bbca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bbca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bbca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bbca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bbca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bbca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bbca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb"))
        let e = BigUInt(hex("3f79bb7b435b05321651daefd374cdc681dc06faa65e374e38337b88ca046dea3f79bb7b435b05321651daefd374cdc681dc06faa65e374e38337b88ca046dea3f79bb7b435b05321651daefd374cdc681dc06faa65e374e38337b88ca046dea3f79bb7b435b05321651daefd374cdc681dc06faa65e374e38337b88ca046dea3f79bb7b435b05321651daefd374cdc681dc06faa65e374e38337b88ca046dea3f79bb7b435b05321651daefd374cdc681dc06faa65e374e38337b88ca046dea3f79bb7b435b05321651daefd374cdc681dc06faa65e374e38337b88ca046dea3f79bb7b435b05321651daefd374cdc681dc06faa65e374e38337b88ca046dea"))
        let m = BigUInt(hex("62c66a7a5dd70c3146618063c344e531e6d4b59e379808443ce962b3abd63c5a62c66a7a5dd70c3146618063c344e531e6d4b59e379808443ce962b3abd63c5a62c66a7a5dd70c3146618063c344e531e6d4b59e379808443ce962b3abd63c5a62c66a7a5dd70c3146618063c344e531e6d4b59e379808443ce962b3abd63c5a62c66a7a5dd70c3146618063c344e531e6d4b59e379808443ce962b3abd63c5a62c66a7a5dd70c3146618063c344e531e6d4b59e379808443ce962b3abd63c5a62c66a7a5dd70c3146618063c344e531e6d4b59e379808443ce962b3abd63c5a62c66a7a5dd70c3146618063c344e531e6d4b59e379808443ce962b3abd63c5b"))
        #expect(a.power(e, modulus: m).description == "527ea2ef52108955744e6692e4f032136aa5299376741deaa4d923645b14921efc5dde6b8df7186d95872484d31707f8f70aa7a9105a161c4116a234846f62be4f05ba3172f3a5053a79536c9f2b134a864c4134c8960ff4a966aa9bdd2fb0005fba99f8473e059ef373df0b4a027151c466ba0e28da646e8deda0bb3618181a7801fbcbac49622055e4d26d7e72913403ca2b6c70a632929a99ea72892f47fd234d73704701b3ff756f4a3cf38505606da3dc6f02804d723317e76250fba97159f5450b83d3df0c45f0ade5ef36c574a4fcb3a1b78f34cc714ce4739611d3f46fd3b39cd6f131c88c8f0bd30922ab3a9ae7f4a8a882bce71e0dec95b3086f16")
        #expect(((a * e) % m).description == "06b3855fe9046037cd5d12f34df77f9fc761d55dbde8f07725a425a443dbd6978b26952f5c2662371956103225da2df4aa54190ed78fb156f4945703eb07ec08bfa6c098c5c7553d49b2f37cc37207d7a825ada4148241843f67645cf421260232fc5d052075a378496c4a2f804a5cbd816ad8787ec103c02e3ccf5627a364e528c24cef0a17e3b2e4c2fe1c2c57fc806982615c058a9547e759490849b4d9ecad83073b24b28556da05777e231ed7b27682af094d463153923e92cfbffc3e3fe7c8e0cd337b14cf54428cac545a79ee64f112186569396ad07a5b54e7fe41ddf079898f55a8bc7b6dd1de523f157a2334f243cbd9eff049cf7d654ff6720a44")
        #expect((a + e - e) == a)
        #expect(BigUInt(5).power(BigUInt(3), modulus: BigUInt(13)) == BigUInt(8))
    }

    @Test func pbkdf2MatchesReference() throws {
        let key = try Hash.pbkdf2SHA512(password: Data("password".utf8), salt: Data("salt".utf8), rounds: 100_000)
        #expect(key.hexString == "f5d17022c96af46c0a1dc49a58bbe654a28e98104883e4af4de974cda2c74122dd082f4105a93fc80692ca4eb1a784cfeda81bfaa33f5192cc9143d818bd7581")
    }

    @Test func factorsTheDocumentationExample() {
        // core.telegram.org/mtproto/samples-auth_key
        let pair = Factor.split(0x17ED_4894_1A08_F981)
        #expect(pair?.0 == 0x494C_553B)
        #expect(pair?.1 == 0x5391_1073)
        for _ in 0..<5 {
            let p = [UInt64(1_000_000_007), 998_244_353, 2_147_483_647].randomElement()!
            let q = [UInt64(1_000_000_009), 754_974_721, 167_772_161].randomElement()!
            guard p != q else { continue }
            let found = Factor.split(p * q)
            #expect(found?.0 == min(p, q) && found?.1 == max(p, q))
        }
    }

    @Test func serverKeyFingerprint() {
        #expect(UInt64(bitPattern: ServerKey.production.fingerprint) == 0xD09D_1D85_DE64_FD85)
        #expect(ServerKey.production.exponent == BigUInt(65537))
    }

    @Test func gzipRoundTrip() throws {
        let data = Data(String(repeating: "telegram ", count: 300).utf8)
        #expect(try Gzip.inflate(try Gzip.deflate(data)) == data)
    }
}
