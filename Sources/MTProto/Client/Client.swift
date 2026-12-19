import Foundation

/// Who this client says it is. Telegram gives each app an `api_id` and `api_hash` (my.telegram.org).
public struct AppIdentity: Sendable, Codable, Equatable {
    public var apiID: Int32
    public var apiHash: String
    public var deviceModel: String
    public var systemVersion: String
    public var appVersion: String
    public var languageCode: String

    public init(apiID: Int32, apiHash: String, deviceModel: String, systemVersion: String, appVersion: String, languageCode: String = "en") {
        self.apiID = apiID
        self.apiHash = apiHash
        self.deviceModel = deviceModel
        self.systemVersion = systemVersion
        self.appVersion = appVersion
        self.languageCode = languageCode
    }
}

/// What a client keeps between launches: the auth key per data centre, which one holds the account, salts.
public struct SessionState: Sendable, Codable, Equatable {
    public struct Key: Sendable, Codable, Equatable {
        public var authKey: AuthKey
        public var salt: Int64
        public var timeOffset: Int
    }

    public var mainDC: Int
    public var keys: [Int: Key]
    /// Data centres where this account's authorization was imported (for files kept there).
    public var authorizedDCs: Set<Int>
    public var userID: Int64?
    public var testServers: Bool

    public init(mainDC: Int = 2, testServers: Bool = false) {
        self.mainDC = mainDC
        keys = [:]
        authorizedDCs = []
        self.testServers = testServers
    }
}

/// Telegram's data centres. The client starts from these and follows `*_MIGRATE_n`.
public enum DataCenters {
    public static let production: [Int: String] = [
        1: "149.154.175.53", 2: "149.154.167.51", 3: "149.154.175.100", 4: "149.154.167.91", 5: "91.108.56.130",
    ]
    public static let test: [Int: String] = [1: "149.154.175.10", 2: "149.154.167.40", 3: "149.154.175.117"]
}

/// A Telegram client: sessions per data centre, the connection header on each, migrations, and updates.
public actor Client {
    public let identity: AppIdentity
    public private(set) var state: SessionState
    private var sessions: [Int: Session] = [:]
    private var connecting: [Int: Task<Session, Error>] = [:]
    private var initialized: Set<Int> = []
    private let onStateChange: @Sendable (SessionState) -> Void
    private var updateHandler: (@Sendable (TLObject) -> Void)?
    private var gapHandler: (@Sendable () -> Void)?
    private var disconnectHandler: (@Sendable (Error?) -> Void)?

    /// Where to connect instead of Telegram's data centres, and with which server key (tests).
    private let endpoints: [Int: Endpoint]?
    private let serverKey: ServerKey?

    public struct Endpoint: Sendable {
        public var host: String
        public var port: Int
        public init(host: String, port: Int) {
            self.host = host
            self.port = port
        }
    }

    public init(
        identity: AppIdentity, state: SessionState, endpoints: [Int: Endpoint]? = nil, serverKey: ServerKey? = nil,
        onStateChange: @escaping @Sendable (SessionState) -> Void
    ) {
        self.identity = identity
        self.state = state
        self.endpoints = endpoints
        self.serverKey = serverKey
        self.onStateChange = onStateChange
    }

    /// Updates as the server pushes them (`updates`, `updateShort…`).
    public func setHandlers(
        updates: @escaping @Sendable (TLObject) -> Void, gap: @escaping @Sendable () -> Void, disconnected: @escaping @Sendable (Error?) -> Void
    ) {
        updateHandler = updates
        gapHandler = gap
        disconnectHandler = disconnected
    }

    public var isAuthorized: Bool { state.userID != nil }

    func endpoint(of dc: Int) throws -> Endpoint {
        if let endpoints {
            guard let endpoint = endpoints[dc] else { throw TransportError("no address for data centre \(dc)") }
            return endpoint
        }
        let table = state.testServers ? DataCenters.test : DataCenters.production
        guard let address = table[dc] else { throw TransportError("no address for data centre \(dc)") }
        return Endpoint(host: address, port: 443)
    }

    private func change(_ body: (inout SessionState) -> Void) {
        body(&state)
        onStateChange(state)
    }

    func replaceState(_ next: SessionState) {
        state = next
        onStateChange(state)
    }

    // MARK: Sessions

    func session(for dc: Int) async throws -> Session {
        if let session = sessions[dc], await !session.isClosed { return session }
        if let task = connecting[dc] { return try await task.value }
        let task = Task { try await self.open(dc) }
        connecting[dc] = task
        defer { connecting[dc] = nil }
        let session = try await task.value
        sessions[dc] = session
        return session
    }

    private func open(_ dc: Int) async throws -> Session {
        let endpoint = try endpoint(of: dc)
        let transport = TCPTransport(host: endpoint.host, port: endpoint.port)
        try await transport.connect()
        var key = state.keys[dc]
        if key == nil {
            var exchange = AuthKeyExchange(
                transport: transport, dc: Int32(state.testServers ? 10_000 + dc : dc), serverKey: serverKey ?? (state.testServers ? .test : .production))
            let made = try await exchange.run()
            key = SessionState.Key(authKey: made.authKey, salt: made.salt, timeOffset: made.timeOffset)
            change { $0.keys[dc] = key }
        }
        let isMain = dc == state.mainDC
        let session = Session(
            transport: transport, authKey: key!.authKey, salt: key!.salt, timeOffset: key!.timeOffset,
            onUpdates: { [weak self] updates in
                guard isMain else { return }
                Task { await self?.deliver(updates) }
            },
            onNewSession: { [weak self] in
                guard isMain else { return }
                Task { await self?.deliverGap() }
            },
            onClose: { [weak self] error in
                Task { await self?.closed(dc, error) }
            },
            onSaltChange: { [weak self] salt, offset in
                Task { await self?.keep(dc, salt: salt, offset: offset) }
            })
        await session.start()
        initialized.remove(dc)
        return session
    }

    private func deliver(_ updates: TLObject) { updateHandler?(updates) }
    private func deliverGap() { gapHandler?() }

    private func closed(_ dc: Int, _ error: Error?) {
        sessions[dc] = nil
        initialized.remove(dc)
        if let code = (error as? TransportError)?.code, code == -404 {
            // The server no longer knows this key: make a new one next time.
            change { $0.keys[dc] = nil }
        }
        if dc == state.mainDC { disconnectHandler?(error) }
    }

    private func keep(_ dc: Int, salt: Int64, offset: Int) {
        change {
            $0.keys[dc]?.salt = salt
            $0.keys[dc]?.timeOffset = offset
        }
    }

    public func disconnect() async {
        for (_, session) in sessions { await session.close() }
        sessions = [:]
        initialized = []
    }

    // MARK: Calls

    /// Calls a function on the account's data centre, following migrations; waits out short flood limits.
    public func invoke(_ function: TLObject) async throws -> TLValue {
        try await invoke(function, dc: nil)
    }

    /// Calls a function on a given data centre (files), importing the authorization there first.
    public func invoke(_ function: TLObject, dc requested: Int?) async throws -> TLValue {
        var dc = requested ?? state.mainDC
        for _ in 0..<5 {
            do {
                if dc != state.mainDC, isAuthorized, !state.authorizedDCs.contains(dc) { try await importAuthorization(to: dc) }
                return try await call(function, on: dc)
            } catch let error as RPCError {
                if let target = error.migrateDC {
                    if requested == nil && !error.message.hasPrefix("FILE_") {
                        change { $0.mainDC = target }
                        await sessions[dc]?.close()
                    }
                    dc = target
                    continue
                }
                if let wait = error.floodWait, wait <= 5 {
                    try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000 + 200_000_000)
                    continue
                }
                if error.is("AUTH_KEY_UNREGISTERED") || error.is("SESSION_REVOKED") || error.is("USER_DEACTIVATED")
                    || error.is("USER_DEACTIVATED_BAN") || error.is("AUTH_KEY_DUPLICATED")
                {
                    if dc == state.mainDC { change { $0.userID = nil } }
                }
                throw error
            }
        }
        throw TransportError("Telegram kept redirecting the call")
    }

    private func call(_ function: TLObject, on dc: Int) async throws -> TLValue {
        let session = try await session(for: dc)
        guard !initialized.contains(dc) else { return try await session.invoke(function) }
        // The first call on a connection says which layer and app this is.
        let wrapped = TLObject(
            "invokeWithLayer",
            [
                "layer": .int(TLSchema.layer),
                "query": TLObject(
                    "initConnection",
                    [
                        "api_id": .int(identity.apiID), "device_model": .string(identity.deviceModel),
                        "system_version": .string(identity.systemVersion), "app_version": .string(identity.appVersion),
                        "system_lang_code": .string(identity.languageCode), "lang_pack": "", "lang_code": .string(identity.languageCode),
                        "query": function.value,
                    ]
                ).value,
            ])
        let result = try await session.invoke(wrapped, resultType: Session.resultType(of: function))
        initialized.insert(dc)
        return result
    }

    private func importAuthorization(to dc: Int) async throws {
        guard let exported = try await call(TLObject("auth.exportAuthorization", ["dc_id": .int(Int32(dc))]), on: state.mainDC).object,
            let id = exported.long("id"), let bytes = exported.bytes("bytes")
        else { throw TransportError("could not export the authorization") }
        _ = try await call(TLObject("auth.importAuthorization", ["id": .long(id), "bytes": .bytes(bytes)]), on: dc)
        change { $0.authorizedDCs.insert(dc) }
    }

    /// Records the signed-in user (after a sign-in, or from `users.getFullUser(self)`).
    public func signedIn(_ authorization: TLObject) {
        guard let user = authorization.object("user"), let id = user.long("id") else { return }
        change {
            $0.userID = id
            $0.authorizedDCs = []
        }
    }

    public func signedOut() {
        change {
            $0.userID = nil
            $0.authorizedDCs = []
        }
    }
}
