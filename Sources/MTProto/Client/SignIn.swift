import Foundation

/// Signing in: a QR code scanned with the phone (Settings › Devices › Link Desktop Device), or a code Telegram sends,
/// then the cloud password when the account has one.
extension Client {
    public enum LoginToken: Sendable {
        /// Show this as a QR code until `expires`; scan it in Telegram on the phone.
        case show(url: String, expires: Date)
        /// Signed in; the user object.
        case signedIn(TLObject)
    }

    public struct SentCode: Sendable {
        public var phoneCodeHash: String
        /// `app` (in Telegram on another device), `sms`, `call`, `flashCall`, `email`…
        public var kind: String
        public var length: Int?
        /// Set when Telegram signed in straight away (`auth.sentCodeSuccess`).
        public var user: TLObject? = nil
    }

    /// Asks for a QR login token, or finishes the QR sign-in once the phone has accepted it (call again on
    /// `updateLoginToken`). Throws `SESSION_PASSWORD_NEEDED` when the cloud password is next.
    public func exportLoginToken() async throws -> LoginToken {
        let answer = try await invoke(
            TLObject(
                "auth.exportLoginToken", ["api_id": .int(identity.apiID), "api_hash": .string(identity.apiHash), "except_ids": .vector([])]))
        return try await loginToken(answer)
    }

    private func loginToken(_ answer: TLValue) async throws -> LoginToken {
        guard let token = answer.object else { throw TLError("unreadable login token") }
        switch token.name {
        case "auth.loginToken":
            let bytes = token.bytes("token") ?? Data()
            let encoded = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return .show(url: "tg://login?token=\(encoded)", expires: Date(timeIntervalSince1970: TimeInterval(token.int("expires") ?? 0)))
        case "auth.loginTokenMigrateTo":
            guard let dc = token.int("dc_id"), let bytes = token.bytes("token") else { throw TLError("unreadable login token") }
            moveAccount(to: Int(dc))
            return try await loginToken(try await invoke(TLObject("auth.importLoginToken", ["token": .bytes(bytes)])))
        case "auth.loginTokenSuccess":
            guard let authorization = token.object("authorization") else { throw TLError("unreadable authorization") }
            return .signedIn(try finish(authorization))
        default:
            throw TLError("unexpected \(token.name)")
        }
    }

    func moveAccount(to dc: Int) {
        var next = state
        next.mainDC = dc
        replaceState(next)
    }

    /// Sends a sign-in code to the phone number (with its country code).
    public func sendCode(phone: String) async throws -> SentCode {
        let answer = try await invoke(
            TLObject(
                "auth.sendCode",
                [
                    "phone_number": .string(phone), "api_id": .int(identity.apiID), "api_hash": .string(identity.apiHash),
                    "settings": TLObject("codeSettings").value,
                ]))
        guard let sent = answer.object, let hash = sent.string("phone_code_hash") else {
            if answer.object?.name == "auth.sentCodeSuccess", let authorization = answer.object?.object("authorization") {
                let user = try finish(authorization)
                return SentCode(phoneCodeHash: "", kind: "signedIn", length: nil, user: user)
            }
            throw TLError("unreadable sent code")
        }
        let type = sent.object("type")
        let kind = type.map { String($0.name.dropFirst("auth.sentCodeType".count)) } ?? "unknown"
        return SentCode(phoneCodeHash: hash, kind: kind.prefix(1).lowercased() + kind.dropFirst(), length: type?.int("length").map(Int.init))
    }

    /// Signs in with the code. Throws `SESSION_PASSWORD_NEEDED` when the cloud password is next.
    public func signIn(phone: String, phoneCodeHash: String, code: String) async throws -> TLObject {
        let answer = try await invoke(
            TLObject(
                "auth.signIn", ["phone_number": .string(phone), "phone_code_hash": .string(phoneCodeHash), "phone_code": .string(code)]))
        guard let authorization = answer.object else { throw TLError("unreadable authorization") }
        if authorization.name == "auth.authorizationSignUpRequired" {
            // Test servers start with no accounts: make one there, never on production.
            guard state.testServers else { throw RPCError(code: 400, message: "SIGN_UP_REQUIRED") }
            let made = try await invoke(
                TLObject(
                    "auth.signUp",
                    [
                        "phone_number": .string(phone), "phone_code_hash": .string(phoneCodeHash), "first_name": .string("Test"),
                        "last_name": .string("Account"),
                    ]))
            guard let signedUp = made.object else { throw TLError("unreadable authorization") }
            return try finish(signedUp)
        }
        return try finish(authorization)
    }

    /// Checks the cloud password (two-step verification) with SRP; the password itself never leaves the Mac.
    public func checkPassword(_ password: String) async throws -> TLObject {
        guard let info = try await invoke(TLObject("account.getPassword")).object else { throw TLError("unreadable password settings") }
        let check = try SRP.check(password: password, account: info)
        guard let authorization = try await invoke(TLObject("auth.checkPassword", ["password": check.value])).object else {
            throw TLError("unreadable authorization")
        }
        return try finish(authorization)
    }

    /// The hint the user set for the cloud password.
    public func passwordHint() async throws -> String? {
        try await invoke(TLObject("account.getPassword")).object?.string("hint")
    }

    public func logOut() async throws {
        _ = try? await invoke(TLObject("auth.logOut"))
        signedOut()
        await disconnect()
        var next = state
        next.keys = [:]
        replaceState(next)
    }

    private func finish(_ authorization: TLObject) throws -> TLObject {
        guard let user = authorization.object("user") else { throw TLError("no user in the authorization") }
        signedIn(authorization)
        return user
    }
}

/// The cloud password check (core.telegram.org/api/srp).
enum SRP {
    static func sh(_ data: Data, _ salt: Data) -> Data { Hash.sha256(salt, data, salt) }

    static func passwordHash(_ password: String, salt1: Data, salt2: Data) throws -> Data {
        let ph1 = sh(sh(Data(password.utf8), salt1), salt2)
        return sh(try Hash.pbkdf2SHA512(password: ph1, salt: salt1, rounds: 100_000), salt2)
    }

    static func check(password: String, account: TLObject, random: Data = Random.bytes(256)) throws -> TLObject {
        guard let algo = account.object("current_algo"), algo.name == "passwordKdfAlgoSHA256SHA256PBKDF2HMACSHA512iter100000SHA256ModPow",
            let salt1 = algo.bytes("salt1"), let salt2 = algo.bytes("salt2"), let g = algo.int("g"), let pBytes = algo.bytes("p"),
            let gBBytes = account.bytes("srp_B"), let srpID = account.long("srp_id")
        else { throw RPCError(code: 400, message: "PASSWORD_ALGO_UNKNOWN") }
        let p = BigUInt(pBytes)
        try DH.check(prime: p, g: g)
        let gB = BigUInt(gBBytes)
        guard !gB.isZero, gB < p else { throw TLError("bad srp_B") }
        let pad = { (value: BigUInt) in value.bytes(length: 256) }
        let gBig = BigUInt(UInt64(g))
        let x = BigUInt(try passwordHash(password, salt1: salt1, salt2: salt2))
        let v = gBig.power(x, modulus: p)
        let k = BigUInt(Hash.sha256(pad(p), pad(gBig)))
        var a = BigUInt(random)
        var gA = gBig.power(a, modulus: p)
        var u = BigUInt(Hash.sha256(pad(gA), pad(gB)))
        while u.isZero || gA.isZero {
            a = BigUInt(Random.bytes(256))
            gA = gBig.power(a, modulus: p)
            u = BigUInt(Hash.sha256(pad(gA), pad(gB)))
        }
        let kv = (k * v) % p
        let t = gB >= kv ? gB - kv : gB + p - kv
        let sA = t.power(a + u * x, modulus: p)
        let kA = Hash.sha256(pad(sA))
        let m1 = Hash.sha256(Hash.sha256(pad(p)).xor(Hash.sha256(pad(gBig))), Hash.sha256(salt1), Hash.sha256(salt2), pad(gA), pad(gB), kA)
        return TLObject("inputCheckPasswordSRP", ["srp_id": .long(srpID), "A": .bytes(pad(gA)), "M1": .bytes(m1)])
    }
}
