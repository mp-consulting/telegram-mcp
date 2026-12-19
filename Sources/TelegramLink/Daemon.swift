import Foundation
import MTProto
import TelegramStore

/// The one process that holds the Telegram connection: it files what arrives into the chat store and does what
/// the MCP servers and the menu bar app ask for over its socket.
public actor LinkDaemon {
    public enum State: String, Sendable {
        /// Not signed in, and not trying.
        case unlinked
        /// Showing a QR code for the phone to scan.
        case pairing
        /// Waiting for the code Telegram sent.
        case code
        /// Waiting for the account's cloud password.
        case password
        case connecting
        case connected
        /// Telegram will not let this session in (signed out from another device, or the account is banned).
        case refused
    }

    let session: SessionStore
    let chats: ChatStore
    let log: @Sendable (String) -> Void
    var client: Client?
    var state: State = .unlinked
    var detail: String?
    var qr: (url: String, expires: Date)?
    var qrRounds = 0
    var qrTask: Task<Void, Never>?
    var pendingPhone: (phone: String, hash: String, kind: String)?
    var passwordHint: String?
    var connectedSince: Date?
    var lastSync: Date?
    var own = ""
    var syncTask: Task<Void, Never>?
    var reconnectTask: Task<Void, Never>?
    var updatesContinuation: AsyncStream<TLObject>.Continuation?
    var differenceRunning = false
    /// Limits for the first sync, so a new sign-in looks like a client opening, not a scraper.
    static let dialogLimit = 300
    static let historyPerChat = 60

    public init(log: @escaping @Sendable (String) -> Void = { _ in }) throws {
        self.log = log
        session = try SessionStore(path: StorePaths.sessionDatabase.path)
        chats = try ChatStore(path: StorePaths.chatDatabase.path, readOnly: false)
    }

    var ingest: Ingest { Ingest(chats: chats, session: session, own: own) }

    static var identity: AppIdentity? {
        guard let api = TelegramAPI.load() else { return nil }
        #if os(macOS)
        let system = "macOS " + ProcessInfo.processInfo.operatingSystemVersionString
        #else
        let system = "Linux"
        #endif
        return AppIdentity(
            apiID: api.apiID, apiHash: api.apiHash, deviceModel: "Telegram MCP (Mac)", systemVersion: system, appVersion: TelegramLinkVersion.current,
            languageCode: Locale.current.language.languageCode?.identifier ?? "en")
    }

    /// The client, made on first use (it needs the app's API id and hash).
    func makeClient() throws -> Client {
        if let client { return client }
        guard let identity = LinkDaemon.identity else {
            throw RequestError("Telegram MCP needs an API id and hash: get them at my.telegram.org › API development tools, then enter them in the app's settings.")
        }
        let session = self.session
        // TELEGRAM_MCP_TEST_SERVERS=1 signs a new session in to Telegram's test data centres (use its own data folder).
        let fresh = SessionState(testServers: ProcessInfo.processInfo.environment["TELEGRAM_MCP_TEST_SERVERS"] == "1")
        let made = Client(identity: identity, state: session.state ?? fresh, onStateChange: { session.state = $0 })
        client = made
        let (stream, continuation) = AsyncStream.makeStream(of: TLObject.self)
        updatesContinuation = continuation
        Task { [weak self] in
            for await updates in stream { await self?.process(updates) }
        }
        Task {
            await made.setHandlers(
                updates: { continuation.yield($0) },
                gap: { [weak self] in Task { await self?.difference() } },
                disconnected: { [weak self] error in Task { await self?.disconnected(error) } })
        }
        return made
    }

    /// Runs until the process ends.
    public func run() async {
        own = chats.ownPeer ?? ""
        if session.state?.userID != nil {
            state = .connecting
            startSync()
        }
        while true { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
    }

    // MARK: Connection

    private func startSync() {
        syncTask?.cancel()
        syncTask = Task { await self.connect() }
    }

    private func connect() async {
        do {
            let client = try makeClient()
            guard let me = try await client.invoke(TLObject("users.getUsers", ["id": .vector([TLObject("inputUserSelf").value])])).vector?.first?.object
            else { throw RequestError("Telegram did not say who is signed in") }
            try await signedIn(me)
            state = .connected
            detail = nil
            connectedSince = Date()
            do { try await catchUp() } catch let error as RPCError where Self.isSignedOut(error) {
                throw error
            } catch {
                // Connected all the same: updates keep coming, and the next reconnect or refresh catches up.
                log("catching up failed: \(error)")
            }
        } catch let error as RPCError where Self.isSignedOut(error) {
            await lostSession(error)
        } catch {
            if state == .connected || state == .connecting {
                state = .connecting
                detail = String(describing: error)
                log("connecting failed: \(error)")
                scheduleReconnect()
            }
        }
    }

    static func isSignedOut(_ error: RPCError) -> Bool {
        ["AUTH_KEY_UNREGISTERED", "SESSION_REVOKED", "SESSION_EXPIRED", "USER_DEACTIVATED", "USER_DEACTIVATED_BAN", "AUTH_KEY_PERM_EMPTY", "AUTH_KEY_DUPLICATED"].contains(error.message)
    }

    private func lostSession(_ error: RPCError) async {
        log("signed out by Telegram: \(error.message)")
        state = error.message.hasPrefix("USER_DEACTIVATED") ? .refused : .unlinked
        detail = error.message.hasPrefix("USER_DEACTIVATED") ? "Telegram deactivated this account." : "This session was ended (signed out on another device?)."
        stopWork()
        await client?.disconnect()
        client = nil
        session.erase()
    }

    private func disconnected(_ error: Error?) {
        guard state == .connected else { return }
        state = .connecting
        detail = error.map { String(describing: $0) }
        log("disconnected: \(detail ?? "")")
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard reconnectTask == nil else { return }
        reconnectTask = Task {
            var delay: UInt64 = 2
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                if await self.reconnectOnce() { break }
                delay = min(delay * 2, 120)
            }
            self.reconnectFinished()
        }
    }

    private func reconnectFinished() { reconnectTask = nil }

    private func reconnectOnce() async -> Bool {
        guard state == .connecting, session.state?.userID != nil else { return true }
        await connect()
        return state != .connecting
    }

    /// Records the signed-in account; another account than before starts from an empty store.
    func signedIn(_ user: TLObject) async throws {
        guard let id = user.long("id") else { return }
        let address = "user:\(id)"
        if let previous = chats.ownPeer, previous != address {
            try? chats.erase()
            session.updateState = nil
        }
        own = address
        try chats.setMeta("own_peer", address)
        try chats.setMeta("own_phone", user.string("phone"))
        try chats.setMeta("own_username", user.string("username"))
        try ingest.entities(users: [user], chats: [])
        qrTask?.cancel()
        qr = nil
        pendingPhone = nil
        passwordHint = nil
    }

    // MARK: Sync

    /// After connecting: what was missed (or, the first time, the recent chats).
    func catchUp() async throws {
        guard let client else { return }
        if session.updateState == nil {
            guard let state = try await client.invoke(TLObject("updates.getState")).object else { return }
            try await contacts()
            try await syncDialogs(first: true)
            session.updateState = SessionStore.UpdateState(
                pts: state.int("pts") ?? 0, qts: state.int("qts") ?? 0, date: state.int("date") ?? 0, seq: state.int("seq") ?? 0)
        } else {
            await difference()
            try await syncDialogs(first: false)
        }
        lastSync = Date()
    }

    func contacts() async throws {
        guard let client, let answer = try await client.invoke(TLObject("contacts.getContacts", ["hash": .long(0)])).object else { return }
        try ingest.entities(users: answer.objects("users"), chats: [])
    }

    /// Reads the chat list; for each chat with newer messages than stored, fetches them.
    func syncDialogs(first: Bool) async throws {
        guard let client else { return }
        var offsetDate: Int32 = 0
        var offsetID: Int32 = 0
        var offsetPeer = TLObject("inputPeerEmpty")
        var seen = 0
        var tops: [(address: String, top: Int, stored: Int)] = []
        let limit = first ? Self.dialogLimit : 100
        while seen < limit {
            guard
                let page = try await client.invoke(
                    TLObject(
                        "messages.getDialogs",
                        [
                            "offset_date": .int(offsetDate), "offset_id": .int(offsetID), "offset_peer": offsetPeer.value, "limit": .int(100),
                            "hash": .long(0),
                        ])
                ).object, page.name != "messages.dialogsNotModified"
            else { break }
            // The top messages first: tops below are compared with what was stored before this page.
            for dialog in page.objects("dialogs") where dialog.name == "dialog" {
                guard let address = Ingest.address(dialog.object("peer")), let top = dialog.int("top_message") else { continue }
                let stored = Int(try chats.write { try $0.lastMessageID(chat: address) })
                tops.append((address, stored < top ? Int(top) : 0, stored))
            }
            try ingest.dialogs(page)
            let dialogs = page.objects("dialogs")
            seen += dialogs.count
            guard dialogs.count == 100, let last = dialogs.last, let lastAddress = Ingest.address(last.object("peer")),
                let lastMessage = page.objects("messages").first(where: {
                    Ingest.address($0.object("peer_id")) == lastAddress && $0.int("id") == last.int("top_message")
                }), let peer = ingest.inputPeer(lastAddress)
            else { break }
            offsetDate = lastMessage.int("date") ?? 0
            offsetID = last.int("top_message") ?? 0
            offsetPeer = peer
        }
        var fetched = 0
        for (address, top, stored) in tops where top > 0 {
            // `stored` was read before the dialogs page stored each top message: fetch everything after it.
            try await history(address, after: first ? 0 : stored, limit: first ? Self.historyPerChat : 100)
            fetched += 1
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        log("synced \(seen) chats, history of \(fetched)")
    }

    /// Messages of one chat newer than `after` (the newest `limit` of them).
    func history(_ address: String, after: Int, limit: Int) async throws {
        guard let client, let peer = ingest.inputPeer(address) else { return }
        do {
            guard
                let answer = try await client.invoke(
                    TLObject(
                        "messages.getHistory",
                        [
                            "peer": peer.value, "offset_id": 0, "offset_date": 0, "add_offset": 0, "limit": .int(Int32(limit)), "max_id": 0,
                            "min_id": .int(Int32(after)), "hash": .long(0),
                        ])
                ).object
            else { return }
            try ingest.entities(users: answer.objects("users"), chats: answer.objects("chats"))
            try ingest.messages(answer.objects("messages"), live: false)
        } catch let error as RPCError {
            if let wait = error.floodWait {
                log("flood wait \(wait) s while reading history")
                try await Task.sleep(nanoseconds: UInt64(min(wait, 60)) * 1_000_000_000)
            } else if !["CHANNEL_PRIVATE", "CHANNEL_INVALID", "PEER_ID_INVALID", "CHAT_FORBIDDEN"].contains(error.message) {
                throw error
            }
        }
    }

    /// `updates.getDifference` until the common box is up to date.
    func difference() async {
        guard let client, !differenceRunning, var box = session.updateState else { return }
        differenceRunning = true
        defer { differenceRunning = false }
        do {
            for _ in 0..<20 {
                guard
                    let answer = try await client.invoke(
                        TLObject("updates.getDifference", ["pts": .int(box.pts), "date": .int(box.date), "qts": .int(box.qts)])
                    ).object
                else { return }
                switch answer.name {
                case "updates.differenceEmpty":
                    box.date = answer.int("date") ?? box.date
                    box.seq = answer.int("seq") ?? box.seq
                    session.updateState = box
                    return
                case "updates.difference", "updates.differenceSlice":
                    try ingest.entities(users: answer.objects("users"), chats: answer.objects("chats"))
                    try ingest.messages(answer.objects("new_messages"), live: true)
                    for update in answer.objects("other_updates") { try? ingest.update(update) }
                    if let next = answer.object(answer.name == "updates.difference" ? "state" : "intermediate_state") {
                        box = SessionStore.UpdateState(
                            pts: next.int("pts") ?? box.pts, qts: next.int("qts") ?? box.qts, date: next.int("date") ?? box.date, seq: next.int("seq") ?? box.seq)
                        session.updateState = box
                    }
                    if answer.name == "updates.difference" { return }
                case "updates.differenceTooLong":
                    box.pts = answer.int("pts") ?? box.pts
                    session.updateState = box
                    try await syncDialogs(first: false)
                    return
                default: return
                }
            }
        } catch {
            log("catching up failed: \(error)")
        }
    }

    // MARK: Updates

    /// pts bookkeeping for the common box: false for an update already seen, a gap starts getDifference.
    func accept(pts: Int32?, count: Int32?) -> Bool {
        guard let pts, let count, var box = session.updateState else { return true }
        if box.pts + count == pts || box.pts == 0 {
            box.pts = pts
            session.updateState = box
            return true
        }
        if box.pts + count > pts { return false }
        Task { await self.difference() }
        return false
    }

    func process(_ updates: TLObject) async {
        do {
            switch updates.name {
            case "updatesTooLong":
                await difference()
            case "updateShortMessage", "updateShortChatMessage":
                guard accept(pts: updates.int("pts"), count: updates.int("pts_count")) else { return }
                try ingest.messages([Self.message(fromShort: updates, own: own)], live: true)
            case "updateShort":
                if let update = updates.object("update") { try await handle(update) }
            case "updates", "updatesCombined":
                try ingest.entities(users: updates.objects("users"), chats: updates.objects("chats"))
                for update in updates.objects("updates") { try await handle(update) }
            default:
                break
            }
        } catch {
            log("an update could not be stored: \(error)")
        }
    }

    private func handle(_ update: TLObject) async throws {
        if update.name == "updateLoginToken" {
            await loginTokenAccepted()
            return
        }
        // Updates of the common box carry pts; channel updates have their own and are taken as they come.
        if update.long("channel_id") == nil, update.object("message")?.object("peer_id")?.name != "peerChannel",
            !accept(pts: update.int("pts"), count: update.int("pts_count"))
        {
            return
        }
        if update.name == "updateChannelTooLong", let channel = update.long("channel_id") {
            let address = "channel:\(channel)"
            try await history(address, after: try chats.write { try $0.lastMessageID(chat: address) }, limit: 100)
            return
        }
        try ingest.update(update)
    }

    /// `updateShortMessage` and `updateShortChatMessage` as a `message`.
    static func message(fromShort short: TLObject, own: String) -> TLObject {
        var fields = short.fields
        let out = short.flag("out")
        if short.name == "updateShortMessage", let user = short.long("user_id") {
            fields["peer_id"] = TLObject("peerUser", ["user_id": .long(user)]).value
            let ownID = Peer(own)?.id ?? 0
            fields["from_id"] = TLObject("peerUser", ["user_id": .long(out ? ownID : user)]).value
        } else if let chat = short.long("chat_id"), let from = short.long("from_id") {
            fields["peer_id"] = TLObject("peerChat", ["chat_id": .long(chat)]).value
            fields["from_id"] = TLObject("peerUser", ["user_id": .long(from)]).value
        }
        return TLObject("message", fields)
    }

    // MARK: Signing in

    struct RequestError: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    func startQR() async throws {
        let client = try makeClient()
        qrRounds = 0
        try await showLoginToken(client)
    }

    private func showLoginToken(_ client: Client) async throws {
        do {
            switch try await client.exportLoginToken() {
            case .show(let url, let expires):
                state = .pairing
                detail = nil
                qr = (url, expires)
                qrTask?.cancel()
                qrTask = Task { [weak self] in
                    let wait = max(5, expires.timeIntervalSinceNow)
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    if Task.isCancelled { return }
                    await self?.refreshQR()
                }
            case .signedIn(let user):
                try await finishSignIn(user)
            }
        } catch let error as RPCError where error.is("SESSION_PASSWORD_NEEDED") {
            try await askPassword()
        }
    }

    private func refreshQR() async {
        guard state == .pairing, let client else { return }
        qrRounds += 1
        // About three minutes of codes, as WhatsApp MCP shows: then stop until someone wants to sign in again.
        guard qrRounds < 6 else {
            state = .unlinked
            qr = nil
            detail = "The code expired."
            return
        }
        do { try await showLoginToken(client) } catch {
            state = .unlinked
            qr = nil
            detail = String(describing: error)
        }
    }

    private func loginTokenAccepted() async {
        guard state == .pairing, let client else { return }
        do { try await showLoginToken(client) } catch {
            detail = String(describing: error)
        }
    }

    private func askPassword() async throws {
        qrTask?.cancel()
        qr = nil
        state = .password
        detail = nil
        passwordHint = try? await client?.passwordHint()
    }

    func finishSignIn(_ user: TLObject) async throws {
        try await signedIn(user)
        state = .connected
        connectedSince = Date()
        log("signed in")
        syncTask?.cancel()
        syncTask = Task {
            do { try await self.catchUp() } catch { self.syncFailed(error) }
        }
    }

    private func syncFailed(_ error: Error) { log("first sync failed: \(error)") }

    func sendCode(phone: String) async throws {
        let client = try makeClient()
        let digits = phone.filter(\.isNumber)
        guard digits.count >= 7 else { throw RequestError("Give the phone number with its country code (+33…).") }
        let sent = try await client.sendCode(phone: "+" + digits)
        if sent.kind == "signedIn" {
            if let user = sent.user { try await finishSignIn(user) }
            return
        }
        qrTask?.cancel()
        qr = nil
        pendingPhone = ("+" + digits, sent.phoneCodeHash, sent.kind)
        state = .code
        detail = sent.kind == "app" ? "Telegram sent the code to your other devices." : "Telegram sent the code by \(sent.kind)."
    }

    func enterCode(_ code: String) async throws {
        guard let client, let pending = pendingPhone else { throw RequestError("Ask for a code first.") }
        do {
            let user = try await client.signIn(phone: pending.phone, phoneCodeHash: pending.hash, code: code.filter(\.isNumber))
            try await finishSignIn(user)
        } catch let error as RPCError where error.is("SESSION_PASSWORD_NEEDED") {
            try await askPassword()
        } catch let error as RPCError where error.is("PHONE_CODE_INVALID") {
            throw RequestError("That code is not right.")
        } catch let error as RPCError where error.is("PHONE_CODE_EXPIRED") {
            state = .unlinked
            pendingPhone = nil
            throw RequestError("That code expired. Ask for a new one.")
        } catch let error as RPCError where error.is("SIGN_UP_REQUIRED") {
            throw RequestError("This number has no Telegram account. Sign up in Telegram's own app first.")
        }
    }

    func enterPassword(_ password: String) async throws {
        guard let client, state == .password else { throw RequestError("No password is asked for right now.") }
        do {
            let user = try await client.checkPassword(password)
            try await finishSignIn(user)
        } catch let error as RPCError where error.is("PASSWORD_HASH_INVALID") {
            throw RequestError("That password is not right.")
        }
    }

    /// Stops what runs for the session being ended, so none of it writes to the stores after they are erased.
    private func stopWork() {
        syncTask?.cancel()
        syncTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        qrTask?.cancel()
        qrTask = nil
    }

    func signOut(erase: Bool) async throws {
        stopWork()
        if let client { try? await client.logOut() }
        await client?.disconnect()
        client = nil
        session.erase()
        if erase { try chats.erase() }
        state = .unlinked
        detail = nil
        qr = nil
        pendingPhone = nil
        own = erase ? "" : own
    }

    // MARK: Requests

    /// One request from the socket, answered as JSON.
    public func handle(request data: Data) async -> Data {
        func encode(_ object: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{\"ok\":false}".utf8) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let method = object["method"] as? String else {
            return encode(["ok": false, "error": "not a request"])
        }
        let params = object["params"] as? [String: Any] ?? [:]
        do {
            return encode(["ok": true, "result": try await dispatch(method, params)])
        } catch let error as RPCError {
            if Self.isSignedOut(error), state == .connected || state == .connecting { await lostSession(error) }
            return encode(["ok": false, "error": Self.explain(error)])
        } catch {
            return encode(["ok": false, "error": String(describing: error)])
        }
    }

    static func explain(_ error: RPCError) -> String {
        if let wait = error.floodWait { return "Telegram asks to wait \(wait) s before doing that again (FLOOD_WAIT)." }
        switch error.message {
        case "CHAT_WRITE_FORBIDDEN": return "The user may not write in this chat."
        case "CHAT_ADMIN_REQUIRED": return "Only an admin of the chat can do that."
        case "USER_PRIVACY_RESTRICTED": return "This person's privacy settings do not allow it."
        case "MESSAGE_ID_INVALID": return "Telegram does not know that message (deleted?)."
        case "MESSAGE_NOT_MODIFIED": return "Nothing changed."
        case "MESSAGE_EDIT_TIME_EXPIRED": return "That message is too old to edit."
        case "PEER_FLOOD": return "Telegram limits this account for now (too many messages to people who do not know it)."
        case "USER_IS_BLOCKED", "YOU_BLOCKED_USER": return "One of you has blocked the other."
        case "INVITE_HASH_EXPIRED", "INVITE_HASH_INVALID": return "That invitation link no longer works."
        case "USERNAME_NOT_OCCUPIED", "USERNAME_INVALID": return "Nobody on Telegram has that username."
        case "REACTION_INVALID": return "That reaction is not allowed in this chat."
        default: return error.description
        }
    }

    func status() -> [String: Any] {
        var out: [String: Any] = ["state": state.rawValue, "pid": Int(ProcessInfo.processInfo.processIdentifier)]
        if let detail { out["detail"] = detail }
        if state == .pairing, let qr {
            out["qr"] = qr.url
            out["qr_expires"] = Int(qr.expires.timeIntervalSince1970)
        }
        if state == .code, let pendingPhone { out["code_sent_by"] = pendingPhone.kind }
        if state == .password, let passwordHint, !passwordHint.isEmpty { out["password_hint"] = passwordHint }
        if !own.isEmpty, state != .unlinked || chats.ownPeer != nil {
            out["peer"] = own
            if let phone = chats.ownPhone { out["phone"] = phone }
            if let username = chats.meta("own_username") { out["username"] = username }
        }
        if TelegramAPI.load() == nil { out["needs_api"] = true }
        if let connectedSince, state == .connected { out["connected_since"] = Int(connectedSince.timeIntervalSince1970) }
        if let lastSync { out["last_sync"] = Int(lastSync.timeIntervalSince1970) }
        if let counts = try? chats.counts() {
            out["chats"] = counts.chats
            out["messages"] = counts.messages
        }
        return out
    }

    func requireConnection() throws -> Client {
        switch state {
        case .connected:
            if let client { return client }
            throw RequestError("Not connected to Telegram right now. Try again in a moment.")
        case .unlinked, .pairing, .code, .password:
            throw RequestError("Not signed in to Telegram. Open the Telegram MCP app and sign in.")
        case .connecting: throw RequestError("Not connected to Telegram right now\(detail.map { " (\($0))" } ?? ""). Try again in a moment.")
        case .refused: throw RequestError(detail ?? "Telegram refused the connection.")
        }
    }

    private func dispatch(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "status": return status()
        case "link":
            if let phone = params["phone"] as? String {
                try await sendCode(phone: phone)
            } else if state != .connected, state != .connecting {
                try await startQR()
            }
            return status()
        case "link_code":
            try await enterCode(params["code"] as? String ?? "")
            return status()
        case "link_password":
            try await enterPassword(params["password"] as? String ?? "")
            return status()
        case "unlink":
            try await signOut(erase: params["erase"] as? Bool == true)
            return status()
        case "stop":
            log("daemon stopping on request")
            Task {
                try? await Task.sleep(nanoseconds: 200_000_000)
                exit(0)
            }
            return [:]
        case "reconnect":
            await client?.disconnect()
            if session.state?.userID != nil {
                state = .connecting
                startSync()
            }
            return status()
        case "refresh":
            _ = try requireConnection()
            try await syncDialogs(first: false)
            return status()
        default:
            return try await action(method, params)
        }
    }
}

public enum TelegramLinkVersion {
    /// Sent to Telegram as the app version; kept in step with `TelegramMCPVersion.current`.
    nonisolated(unsafe) public static var current = "0.1.0"
}
