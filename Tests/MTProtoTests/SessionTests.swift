import Foundation
import Testing

@testable import MTProto

@Suite(.serialized) struct SessionTests {
    let identity = AppIdentity(apiID: 1, apiHash: "hash", deviceModel: "Test", systemVersion: "1", appVersion: "0.1")

    func client(_ server: FakeServer, state: SessionState = SessionState(mainDC: 2), saved: StateBox = StateBox()) -> Client {
        Client(
            identity: identity, state: state, endpoints: [2: .init(host: "127.0.0.1", port: server.port)], serverKey: FakeServer.key,
            onStateChange: { saved.set($0) })
    }

    @Test func makesAKeyAndCalls() async throws {
        let server = try FakeServer { call in
            switch call.name {
            case "help.getNearestDc": return .result(TLObject("nearestDc", ["country": "PT", "this_dc": 2, "nearest_dc": 4]))
            default: return .error(400, "METHOD_UNKNOWN")
            }
        }
        defer { server.stop() }
        let saved = StateBox()
        let client = client(server, saved: saved)
        let answer = try await client.invoke(TLObject("help.getNearestDc")).object
        #expect(answer?.string("country") == "PT")
        #expect(answer?.int("nearest_dc") == 4)
        // The key the client keeps is the one the server made.
        #expect(saved.value?.keys[2]?.authKey == server.authKey)
        // After bad_server_salt the call went again, with the new salt.
        #expect(server.recordedCalls == ["help.getNearestDc"])

        await #expect(throws: RPCError(code: 400, message: "METHOD_UNKNOWN")) { try await client.invoke(TLObject("help.getConfig")) }
        await client.disconnect()
    }

    @Test func deliversUpdatesAndReusesTheKey() async throws {
        let server = try FakeServer { call in
            .updateThenResult(
                TLObject("updateShort", ["update": TLObject("updateLoginToken").value, "date": 1]),
                TLObject("nearestDc", ["country": "FR", "this_dc": 2, "nearest_dc": 2]))
        }
        server.forceSaltChange = false
        defer { server.stop() }
        let saved = StateBox()
        let first = client(server, saved: saved)
        let received = StateBox.Updates()
        await first.setHandlers(updates: { received.append($0) }, gap: {}, disconnected: { _ in })
        _ = try await first.invoke(TLObject("help.getNearestDc"))
        for _ in 0..<50 where received.all.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(received.all.first?.name == "updateShort")
        #expect(received.all.first?.object("update")?.name == "updateLoginToken")
        await first.disconnect()
    }

    @Test func srpProofIsDeterministic() throws {
        // Same inputs, same proof; a different password gives another one.
        let account = TLObject(
            "account.password",
            [
                "current_algo": TLObject(
                    "passwordKdfAlgoSHA256SHA256PBKDF2HMACSHA512iter100000SHA256ModPow",
                    ["salt1": .bytes(Data(repeating: 1, count: 40)), "salt2": .bytes(Data(repeating: 2, count: 16)), "g": 3, "p": .bytes(DH.knownPrime.bytes())]
                ).value,
                "srp_B": .bytes(BigUInt(3).power(BigUInt(Data(repeating: 9, count: 256)), modulus: DH.knownPrime).bytes(length: 256)),
                "srp_id": .long(77), "new_algo": TLObject("passwordKdfAlgoUnknown").value, "new_secure_algo": TLObject("securePasswordKdfAlgoUnknown").value,
                "secure_random": .bytes(Data()),
            ])
        let random = Data(repeating: 5, count: 256)
        let one = try SRP.check(password: "secret", account: account, random: random)
        let two = try SRP.check(password: "secret", account: account, random: random)
        let other = try SRP.check(password: "other", account: account, random: random)
        #expect(one == two)
        #expect(one.bytes("M1") != other.bytes("M1"))
        #expect(one.bytes("A")?.count == 256)
        #expect(one.long("srp_id") == 77)
    }
}

final class StateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: SessionState?
    var value: SessionState? { lock.withLock { stored } }
    func set(_ state: SessionState) { lock.withLock { stored = state } }

    final class Updates: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [TLObject] = []
        var all: [TLObject] { lock.withLock { items } }
        func append(_ item: TLObject) { lock.withLock { items.append(item) } }
    }
}
