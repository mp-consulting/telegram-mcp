import Foundation
import MCP
import Testing
import TelegramFixtures
import TelegramStore

@testable import TelegramMCPKit

/// Records what the tools ask the daemon for.
final class FakeMessenger: Messenger, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(method: String, params: [String: Any])] = []
    var failure: String?
    /// Fails only calls whose `change` is this (a remove after an add that worked).
    var failingChange: String?

    var calls: [(method: String, params: [String: Any])] { lock.withLock { recorded } }

    func call(_ method: String, _ params: [String: Any], account: String) throws -> [String: Any] {
        var params = params
        params["_account"] = account
        lock.withLock { recorded.append((method, params)) }
        if let failure { throw ToolError(failure) }
        if let failingChange, params["change"] as? String == failingChange { throw ToolError("Telegram says too many group changes were made lately.") }
        switch method {
        case "status": return ["state": "connected", "peer": DemoData.me]
        case "mark_read": return ["marked": 2]
        case "download": return ["path": params["id"].map { "/tmp/demo-\($0).bin" } ?? ""]
        case "check_numbers": return ["numbers": ["33655500101": DemoData.lea]]
        case "create_group":
            let members = params["members"] as? [String] ?? []
            return ["group": "chat:5000099", "name": params["name"] ?? "", "members": Array(members.dropLast()), "not_added": Array(members.suffix(1))]
        case "chat_state":
            var out: [String: Any] = ["chat": params["chat"] ?? ""]
            if let until = (params["mute_until"] as? NSNumber)?.doubleValue { out["muted"] = until != 0 }
            for key in ["archived", "pinned", "read"] { if let value = params[key] as? Bool { out[key] = value } }
            return out
        case "delete_chat": return ["chat": params["chat"] ?? "", "deleted": true]
        case "group_from_link": return ["group": "channel:7000077", "name": "Voisins", "members": 12, "needs_approval": true]
        case "join_group": return ["group": "channel:7000077", "pending": true]
        case "group_settings":
            var out = params
            out["group"] = params["group"] ?? ""
            return out
        case "media_text": return ["chat": params["chat"] ?? "", "id": params["id"] ?? "", "kind": "transcript", "language": params["language"] ?? "fr-FR", "text": "On se retrouve samedi."]
        case "profile": return params["picture"] as? Bool == false ? ["about": "Disponible"] : ["about": "Disponible", "picture": "/tmp/profiles/x.jpg"]
        case "clear_chat": return ["chat": params["chat"] ?? "", "cleared": true]
        case "message_state": return ["chat": params["chat"] ?? "", "id": params["id"] ?? ""]
        case "chat_state_read": return [:]
        case "group_invite": return ["group": params["group"] ?? "", "link": "https://t.me/+" + (params["reset"] as? Bool == true ? "NEWCODE" : "OLDCODE")]
        case "group_members":
            let members = params["members"] as? [String] ?? []
            return ["results": members.enumerated().map { $0.offset == 0 ? ["peer": $0.element] : ["peer": $0.element, "error": 403] }]
        default: return ["id": "3EB0SENT", "chat": params["chat"] ?? "", "timestamp": 1]
        }
    }
}

@Suite struct ToolTests {
    let store: ChatStore
    let messenger = FakeMessenger()
    let toolbox: TelegramToolbox

    init() throws {
        let folder = NSTemporaryDirectory() + "telegram-tools-\(UUID().uuidString)"
        let store = try DemoData.makeStore(in: folder)
        self.store = store
        var settings = Settings()
        settings.sendPolicy = .allow
        try settings.save(to: URL(fileURLWithPath: folder + "/settings.json"))
        toolbox = TelegramToolbox(
            storeProvider: { _ in store }, accounts: { [Account(id: "default", label: "Main")] }, messenger: messenger, settings: SettingsProvider(url: URL(fileURLWithPath: folder + "/settings.json")),
            approvals: ApprovalCenter(), activity: nil)
    }

    func call(_ name: String, _ arguments: [String: Value] = [:]) async throws -> [String: Any] {
        let result = await toolbox.call(name, arguments: arguments)
        guard case .text(let text, _, _) = result.content.first else { throw ToolError("no text") }
        if result.isError == true { throw ToolError(text) }
        return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
    }

    func error(_ name: String, _ arguments: [String: Value] = [:]) async -> String {
        do {
            _ = try await call(name, arguments)
            return ""
        } catch { return String(describing: error) }
    }

    @Test func toolNamesAreUniqueAndDescribed() {
        let names = toolbox.definitions.map(\.tool.name)
        #expect(Set(names).count == names.count)
        #expect(names.count == 38)
        for definition in toolbox.definitions { #expect((definition.tool.description ?? "").count > 30) }
        let readOnly = TelegramToolbox(storeProvider: { [store] _ in store }, accounts: { [Account(id: "default", label: "Main")] }, messenger: messenger,
            settings: SettingsProvider(url: URL(fileURLWithPath: NSTemporaryDirectory() + "telegram-ro-\(UUID().uuidString).json")), activity: nil, readOnly: true)
        #expect(!readOnly.listedDefinitions.contains { $0.kind == .send || $0.kind == .change })
    }

    @Test func listChatsShowsLatestFirstWithPreview() async throws {
        let reply = try await call("list_chats", ["limit": 3])
        let chats = try #require(reply["chats"] as? [[String: Any]])
        #expect(chats.count == 3)
        #expect(chats[0]["name"] as? String == "Famille ❤️")
        #expect(chats[0]["unread"] as? Int == 2)
        #expect((chats[0]["last_message"] as? [String: Any])?["from"] as? String == "Hugo Besson")
        #expect(reply["has_more"] as? Bool == true)
        let found = try await call("list_chats", ["query": "lisbonne"])
        #expect((found["chats"] as? [[String: Any]])?.first?["chat"] as? String == DemoData.trip)
    }

    @Test func readingAChatByName() async throws {
        let reply = try await call("get_messages", ["chat": "lea"])
        #expect(reply["chat"] as? String == DemoData.lea)
        let messages = try #require(reply["messages"] as? [[String: Any]])
        #expect(messages.count == 6)
        #expect(messages[0]["text"] as? String == "Tu es libre samedi soir ? On fête les 30 ans de Paul 🎉")
        #expect(messages[1]["from"] as? String == "me")
        #expect(messages[1]["reply_to"] as? String == messages[0]["id"] as? String)
        #expect((messages[0]["reactions"] as? [[String: Any]])?.first?["emoji"] as? String == "🎉")
        #expect((messages[4]["file"] as? [String: Any])?["type"] as? String == "image")
        #expect(await error("get_messages", ["chat": "nobody at all"]).contains("No chat or contact matches"))
    }

    @Test func searchByWordsSenderAndKind() async throws {
        var reply = try await call("search_messages", ["query": "devis"])
        #expect((reply["messages"] as? [[String: Any]])?.count == 2)
        reply = try await call("search_messages", ["query": "devis", "from": "me"])
        #expect((reply["messages"] as? [[String: Any]])?.count == 1)
        reply = try await call("search_messages", ["kind": "document"])
        let files = try #require(reply["messages"] as? [[String: Any]])
        #expect(Set(files.compactMap { ($0["file"] as? [String: Any])?["name"] as? String }) == ["devis-cuisine-v2.pdf", "facture-2031.pdf"])
        reply = try await call("search_messages", ["from": "Inès", "in": "group"])
        #expect((reply["messages"] as? [[String: Any]])?.allSatisfy { ($0["chat"] as? String)?.hasPrefix("user:") == false } == true)
        reply = try await call("search_messages", ["kind": "link"])
        #expect((reply["messages"] as? [[String: Any]])?.count == 1)
    }

    @Test func unreadOverviewSkipsMutedChats() async throws {
        let reply = try await call("unread_overview")
        let chats = try #require(reply["chats"] as? [[String: Any]])
        #expect(Set(chats.compactMap { $0["name"] as? String }) == ["Famille ❤️", "Hugo Besson", "Tom", "Lisboa Agenda"])
        #expect(reply["unread_messages"] as? Int == 6)
        let all = try await call("unread_overview", ["include_muted": true])
        #expect((all["chats"] as? [[String: Any]])?.count == 5)
    }

    @Test func whoWaitsForWhom() async throws {
        let needs = try await call("needs_response")
        #expect(Set((needs["chats"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }) == ["Hugo Besson", "Tom", "Léa Fontaine"])
        let awaiting = try await call("awaiting_reply")
        let chats = try #require(awaiting["chats"] as? [[String: Any]])
        #expect(chats.map { $0["name"] as? String } == ["Inès Carvalho", "Sofia Almeida"])
        #expect(chats[0]["waiting_days"] as? Int == 4)
    }

    @Test func aChatWithOnlyAnEventShowsIt() async throws {
        let newcomer = "user:4242"
        try store.write { db in
            try db.upsertContact(newcomer, pushName: "Nora")
            try db.saveMessage(
                MessageRecord(chat: newcomer, id: "9001", sender: newcomer, isFromMe: false, date: Date().addingTimeInterval(-3600), kind: "system", text: "joined Telegram"),
                live: true)
        }
        let read = try #require((try await call("get_messages", ["chat": .string(newcomer)]))["messages"] as? [[String: Any]])
        #expect(read.count == 1)
        #expect(read.first?["kind"] as? String == "system")
        #expect(read.first?["text"] as? String == "joined Telegram")
        let listed = try #require((try await call("list_chats", ["query": "Nora"]))["chats"] as? [[String: Any]])
        #expect((listed.first?["last_message"] as? [String: Any])?["text"] as? String == "joined Telegram")
        let unread = try #require((try await call("unread_overview"))["chats"] as? [[String: Any]])
        #expect((unread.first { $0["chat"] as? String == newcomer }?["messages"] as? [[String: Any]])?.count == 1)
        // An event is not a message waiting for an answer, and search still leaves it out.
        let needs = try #require((try await call("needs_response"))["chats"] as? [[String: Any]])
        #expect(!needs.contains { $0["chat"] as? String == newcomer })
        #expect(((try await call("search_messages", ["query": "joined"]))["messages"] as? [[String: Any]])?.isEmpty ?? true)
    }

    @Test func contactsAndGroups() async throws {
        let reply = try await call("find_contact", ["query": "renard"])
        let contact = try #require((reply["contacts"] as? [[String: Any]])?.first)
        #expect(contact["phone"] as? String == "+33655500106")
        let group = try await call("get_group", ["chat": "Copro"])
        #expect(group["only_admins_can_write"] as? Bool == true)
        #expect((group["members"] as? [[String: Any]])?.count == 3)
    }

    @Test func sendingResolvesTheRecipient() async throws {
        let reply = try await call("send_message", ["to": "Hugo Besson", "text": "Le montant me va."])
        #expect(reply["sent"] as? Bool == true)
        #expect(reply["to"] as? String == "Hugo Besson")
        let sent = try #require(messenger.calls.last)
        #expect(sent.method == "send_text")
        #expect(sent.params["chat"] as? String == DemoData.hugo)
        #expect(sent.params["text"] as? String == "Le montant me va.")
        _ = try await call("send_message", ["to": "+44 7700 900999", "text": "hello"])
        #expect(messenger.calls.last?.params["chat"] as? String == "+447700900999")
        _ = try await call("send_message", ["to": "@someone_new", "text": "hello"])
        #expect(messenger.calls.last?.params["chat"] as? String == "@someone_new")
        _ = try await call("send_message", ["to": "https://t.me/lisboa_agenda", "text": "hello"])
        #expect(messenger.calls.last?.params["chat"] as? String == DemoData.agenda)
        #expect(await error("send_message", ["to": "0612", "text": "x"]).contains("No chat or contact"))
        // No country code: it could be anyone's number.
        #expect(await error("send_message", ["to": "0655500199", "text": "x"]).contains("country code"))
        // Part of a name reads a chat, but never picks who gets a message.
        #expect(await error("send_message", ["to": "Renard", "text": "x"]).contains("Did you mean"))
        #expect((try await call("get_messages", ["chat": "Renard"]))["chat"] as? String == DemoData.plumber)
    }

    @Test func groupsAreCreatedAndChanged() async throws {
        let made = try await call("create_group", ["name": " Vacances ", "members": ["Hugo Besson", .string(DemoData.lea), "+44 7700 900999"]])
        #expect(made["created"] as? Bool == true)
        #expect(made["group"] as? String == "chat:5000099")
        #expect(made["members"] as? Int == 2)
        #expect((made["not_added"] as? [String])?.count == 1)
        var sent = try #require(messenger.calls.last)
        #expect(sent.method == "create_group")
        #expect(sent.params["name"] as? String == "Vacances")
        #expect(sent.params["members"] as? [String] == [DemoData.hugo, DemoData.lea, "+447700900999"])

        let changed = try await call("update_group_members", ["group": .string(DemoData.family), "add": ["Hugo Besson", .string(DemoData.ines)], "remove": [.string(DemoData.marc)]])
        #expect((changed["added"] as? [String])?.count == 1)
        #expect((changed["removed"] as? [String])?.count == 1)
        let failed = try #require(changed["failed"] as? [[String: Any]])
        #expect(failed.count == 1)
        #expect(failed[0]["why"] as? String == "cannot be added (privacy settings): send them the invitation link")
        let changes = messenger.calls.suffix(2)
        #expect(changes.map(\.method) == ["group_members", "group_members"])
        #expect(changes.map { $0.params["change"] as? String } == ["add", "remove"])
        #expect(changes.allSatisfy { $0.params["group"] as? String == DemoData.family })

        // A remove that fails after the add went through still says who was added.
        messenger.failingChange = "remove"
        let half = try await call("update_group_members", ["group": .string(DemoData.family), "add": ["Hugo Besson"], "remove": [.string(DemoData.marc)]])
        #expect((half["added"] as? [String])?.count == 1)
        #expect(half["removed"] == nil)
        #expect(((half["failed"] as? [[String: Any]])?.first?["why"] as? String)?.hasPrefix("not removed: Telegram says") == true)
        #expect(await error("update_group_members", ["group": .string(DemoData.family), "remove": [.string(DemoData.marc)]]).contains("too many"))
        messenger.failingChange = nil

        // Admins: after adding, before removing.
        let admins = try await call("update_group_members", ["group": .string(DemoData.family), "add": [.string(DemoData.ines)], "promote": [.string(DemoData.ines)], "demote": [.string(DemoData.marc)]])
        #expect((admins["promoted"] as? [String])?.count == 1)
        #expect((admins["demoted"] as? [String])?.count == 1)
        #expect(messenger.calls.suffix(3).map { $0.params["change"] as? String } == ["add", "promote", "demote"])
        #expect(await error("update_group_members", ["group": .string(DemoData.family), "promote": [.string(DemoData.marc)], "demote": [.string(DemoData.marc)]]).contains("both promote and demote"))
        #expect(await error("update_group_members", ["group": .string(DemoData.family), "promote": [.string(DemoData.marc)], "remove": [.string(DemoData.marc)]]).contains("both promote and remove"))

        // The invitation link: read without an OK, replaced only with the send policy.
        let link = try await call("group_invite_link", ["group": .string(DemoData.family)])
        #expect(link["link"] as? String == "https://t.me/+OLDCODE")
        #expect(link["reset"] == nil)
        #expect(messenger.calls.last?.method == "group_invite")
        let fresh = try await call("group_invite_link", ["group": .string(DemoData.family), "reset": true])
        #expect(fresh["link"] as? String == "https://t.me/+NEWCODE")
        #expect(fresh["reset"] as? Bool == true)
        #expect(await error("group_invite_link", ["group": .string(DemoData.lea)]).contains("not a group"))

        let renamed = try await call("rename_group", ["group": .string(DemoData.trip), "name": "Lisbonne 2027"])
        #expect(renamed["renamed"] as? Bool == true)
        sent = try #require(messenger.calls.last)
        #expect(sent.method == "rename_group")
        #expect(sent.params["name"] as? String == "Lisbonne 2027")
        let left = try await call("leave_group", ["group": .string(DemoData.building)])
        #expect(left["left"] as? Bool == true)
        #expect(messenger.calls.last?.method == "leave_group")

        // What must never reach the daemon.
        let before = messenger.calls.count
        #expect(await error("create_group", ["name": "X", "members": []]).contains("at least one"))
        #expect(await error("create_group", ["name": "  ", "members": [.string(DemoData.lea)]]).contains("name"))
        #expect(await error("create_group", ["name": "X", "members": [.string(DemoData.family)]]).contains("a group, not a person"))
        #expect(await error("create_group", ["name": "X", "members": .array((0..<11).map { .string("+3365550\(1000 + $0)") })]).contains("At most 10"))
        #expect(await error("update_group_members", ["group": .string(DemoData.lea), "add": [.string(DemoData.hugo)]]).contains("not a group"))
        #expect(await error("update_group_members", ["group": .string(DemoData.family)]).contains("add, to remove"))
        #expect(await error("update_group_members", ["group": .string(DemoData.family), "add": [.string(DemoData.hugo)], "remove": [.string(DemoData.hugo)]]).contains("both"))
        #expect(await error("rename_group", ["group": .string(DemoData.family), "name": .string(String(repeating: "x", count: 101))]).contains("100 characters"))
        #expect(messenger.calls.count == before)
    }

    @Test func chatsAreMutedPinnedArchivedAndDeleted() async throws {
        let muted = try await call("update_chat", ["chat": .string(DemoData.lea), "mute": "8h"])
        #expect(muted["muted"] as? Bool == true)
        var sent = try #require(messenger.calls.last)
        #expect(sent.method == "chat_state")
        let until = try #require((sent.params["mute_until"] as? NSNumber)?.doubleValue)
        #expect(abs(until - Date().addingTimeInterval(8 * 3600).timeIntervalSince1970) < 60)
        _ = try await call("update_chat", ["chat": .string(DemoData.lea), "mute": "always"])
        #expect((messenger.calls.last?.params["mute_until"] as? NSNumber)?.doubleValue == -1)
        let off = try await call("update_chat", ["chat": .string(DemoData.lea), "mute": "OFF"])
        #expect(off["muted"] as? Bool == false)
        #expect((messenger.calls.last?.params["mute_until"] as? NSNumber)?.doubleValue == 0)

        let both = try await call("update_chat", ["chat": .string(DemoData.family), "archived": true, "pinned": false])
        #expect(both["archived"] as? Bool == true)
        #expect(both["pinned"] as? Bool == false)
        #expect(both["muted"] == nil)
        sent = try #require(messenger.calls.last)
        #expect(sent.params["archived"] as? Bool == true)
        #expect(sent.params["mute_until"] == nil)

        let before = messenger.calls.count
        #expect(await error("update_chat", ["chat": .string(DemoData.lea)]).contains("Say what to change"))
        #expect(await error("update_chat", ["chat": .string(DemoData.lea), "mute": "forever"]).contains("8h, 1w, always, off"))
        #expect(await error("update_chat", ["chat": .string(DemoData.lea), "archived": true, "pinned": true]).contains("both archived and pinned"))
        #expect(messenger.calls.count == before)

        let unread = try await call("update_chat", ["chat": .string(DemoData.lea), "unread": true])
        #expect(unread["unread"] as? Bool == true)
        #expect(messenger.calls.last?.params["read"] as? Bool == false)

        let anyMessage = try #require(try store.messages({ var q = MessageQuery(); q.chat = DemoData.lea; q.fromMe = false; q.limit = 1; return q }()).first)
        let pin = try await call("pin_message", ["id": .string(anyMessage.id), "chat": .string(DemoData.lea)])
        #expect(pin["pinned"] as? Bool == true)
        #expect(messenger.calls.last?.method == "message_state")
        #expect(messenger.calls.last?.params["pinned"] as? Bool == true)
        #expect(messenger.calls.last?.params["silent"] as? Bool == true)
        // Someone else's message: only for me.
        #expect(await error("delete_message", ["id": .string(anyMessage.id), "chat": .string(DemoData.lea)]).contains("for: me"))
        let forMe = try await call("delete_message", ["id": .string(anyMessage.id), "chat": .string(DemoData.lea), "for": "me"])
        #expect(forMe["for"] as? String == "me")
        #expect(messenger.calls.last?.params["delete"] as? Bool == true)
        let cleared = try await call("clear_chat", ["chat": .string(DemoData.family)])
        #expect(cleared["cleared"] as? Bool == true)
        #expect(messenger.calls.last?.method == "clear_chat")

        let deleted = try await call("delete_chat", ["chat": .string(DemoData.lea)])
        #expect(deleted["deleted"] as? Bool == true)
        sent = try #require(messenger.calls.last)
        #expect(sent.method == "delete_chat")
        #expect(sent.params["chat"] as? String == DemoData.lea)
        #expect(sent.params["check"] == nil)
        // Not on part of a name.
        #expect(await error("delete_chat", ["chat": "Léa Fontai"]).contains("exactly"))
    }

    @Test func groupsAreJoinedByLinkAndTheirSettingsChanged() async throws {
        let seen = try await call("join_group", ["link": "https://t.me/+AbCdEfGhIjKlMnOp", "preview": true])
        #expect(seen["name"] as? String == "Voisins")
        #expect(seen["members"] as? Int == 12)
        #expect(seen["joined"] == nil)
        #expect(messenger.calls.last?.method == "group_from_link")
        let asked = try await call("join_group", ["link": "https://t.me/+AbCdEfGhIjKlMnOp"])
        #expect(asked["pending_approval"] as? Bool == true)
        #expect(asked["joined"] == nil)
        #expect(messenger.calls.last?.method == "join_group")

        let changed = try await call("update_group", ["group": .string(DemoData.family), "description": " Dimanche chez mamie ", "admins_only_messages": true])
        #expect(changed["description"] as? String == "Dimanche chez mamie")
        #expect(changed["admins_only_messages"] as? Bool == true)
        #expect(changed["admins_only_add"] == nil)
        #expect(messenger.calls.last?.method == "group_settings")
        #expect(await error("update_group", ["group": .string(DemoData.family)]).contains("Say what to change"))
        #expect(await error("update_group", ["group": .string(DemoData.lea), "description": "x"]).contains("not a group"))

        _ = try await call("update_group_members", ["group": .string(DemoData.family), "add": ["+44 20 7946 0000"], "invite": true])
        #expect(messenger.calls.last?.params["invite"] as? Bool == true)
    }

    @Test func aVoiceNoteIsTranscribedOnRequest() async throws {
        let voice = try #require(try store.messages({ var q = MessageQuery(); q.kinds = ["voice"]; q.limit = 1; return q }()).first)
        let heard = try await call("extract_text", ["id": .string(voice.id), "chat": .string(voice.chat), "language": "fr"])
        #expect(heard["kind"] as? String == "transcript")
        #expect(heard["text"] as? String == "On se retrouve samedi.")
        #expect(messenger.calls.last?.method == "media_text")
        #expect(messenger.calls.last?.params["language"] as? String == "fr")
        let text = try #require(try store.messages({ var q = MessageQuery(); q.kinds = ["text"]; q.limit = 1; return q }()).first)
        #expect(await error("extract_text", ["id": .string(text.id), "chat": .string(text.chat)]).contains("no file"))
    }

    @Test func aProfileIsLookedUp() async throws {
        let profile = try await call("get_profile", ["who": "Léa Fontaine"])
        #expect(profile["about"] as? String == "Disponible")
        #expect(profile["picture"] as? String == "/tmp/profiles/x.jpg")
        #expect(messenger.calls.last?.params["chat"] as? String == DemoData.lea)
        let plain = try await call("get_profile", ["who": .string(DemoData.lea), "picture": false])
        #expect(plain["picture"] == nil)
    }

    @Test func aContactCardCarriesTheNameAndTheNumber() async throws {
        let sent = try await call("send_contact", ["to": .string(DemoData.family), "contact": "Léa Fontaine"])
        #expect(sent["sent"] as? Bool == true)
        let request = try #require(messenger.calls.last)
        #expect(request.method == "send_contact")
        #expect(request.params["name"] as? String == "Léa Fontaine")
        #expect(request.params["phones"] as? [String] == ["33655500101"])
        _ = try await call("send_contact", ["to": .string(DemoData.family), "contact": "+44 20 7946 0000", "name": "Plombier"])
        #expect(messenger.calls.last?.params["name"] as? String == "Plombier")
        #expect(messenger.calls.last?.params["phones"] as? [String] == ["442079460000"])
        #expect(await error("send_contact", ["to": .string(DemoData.lea), "contact": .string(DemoData.family)]).contains("phone number"))
    }

    @Test func pollsAreSentAndTheirVotesRead() async throws {
        let sent = try await call("send_poll", ["to": .string(DemoData.family), "question": "Samedi ou dimanche ?", "options": ["Samedi", "Dimanche"]])
        #expect(sent["sent"] as? Bool == true)
        let request = try #require(messenger.calls.last)
        #expect(request.method == "send_poll")
        #expect(request.params["options"] as? [String] == ["Samedi", "Dimanche"])
        #expect(request.params["multiple"] as? Bool == false)
        #expect(await error("send_poll", ["to": .string(DemoData.family), "question": "Q", "options": ["A"]]).contains("2 to 12"))
        #expect(await error("send_poll", ["to": .string(DemoData.family), "question": "Q", "options": ["A", "A "]]).contains("different"))

        try store.write { db in
            try db.saveMessage(
                MessageRecord(chat: DemoData.family, id: "POLL1", sender: DemoData.lea, isFromMe: false, date: Date(), kind: "poll", text: "Samedi ou dimanche ?\n• Samedi\n• Dimanche"),
                live: true)
            try db.savePoll(chat: DemoData.family, id: "POLL1", selectable: 1, options: ["Samedi", "Dimanche"])
            try db.saveVote(chat: DemoData.family, pollID: "POLL1", voter: DemoData.lea, options: ["Dimanche"], date: Date())
        }
        let poll = try await call("get_poll", ["id": "POLL1"])
        #expect(poll["question"] as? String == "Samedi ou dimanche ?")
        #expect(poll["votes"] as? Int == 1)
        let options = try #require(poll["options"] as? [[String: Any]])
        #expect(options.map { $0["votes"] as? Int } == [0, 1])
        #expect(options[1]["voters"] as? [String] == ["Léa Fontaine"])
        #expect(poll["votes_readable"] == nil)
        let text = try #require(try store.messages({ var q = MessageQuery(); q.chat = DemoData.lea; q.kinds = ["text"]; q.limit = 1; return q }()).first)
        #expect(await error("get_poll", ["id": .string(text.id), "chat": .string(DemoData.lea)]).contains("not a poll"))
    }

    @Test func groupChangesFollowTheSendPolicy() async throws {
        let folder = NSTemporaryDirectory() + "telegram-nogroups-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var settings = Settings()
        settings.sendPolicy = .never
        try settings.save(to: URL(fileURLWithPath: folder + "/settings.json"))
        let strict = TelegramToolbox(
            storeProvider: { [store] _ in store }, accounts: { [Account(id: "default", label: "Main")] }, messenger: messenger,
            settings: SettingsProvider(url: URL(fileURLWithPath: folder + "/settings.json")), activity: nil)
        for (tool, arguments) in [
            ("create_group", ["name": "X", "members": [.string(DemoData.lea)]] as [String: Value]),
            ("update_group_members", ["group": .string(DemoData.family), "remove": [.string(DemoData.marc)]]),
            ("rename_group", ["group": .string(DemoData.family), "name": "Y"]), ("leave_group", ["group": .string(DemoData.family)]),
            ("update_group_members", ["group": .string(DemoData.family), "promote": [.string(DemoData.marc)]]),
            ("group_invite_link", ["group": .string(DemoData.family), "reset": true]),
            ("delete_chat", ["chat": .string(DemoData.lea)]),
            ("clear_chat", ["chat": .string(DemoData.lea)]),
            ("update_group", ["group": .string(DemoData.family), "description": "x"]),
        ] {
            let result = await strict.call(tool, arguments: arguments)
            #expect(result.isError == true)
        }
        #expect(messenger.calls.isEmpty)
    }

    @Test func sendPolicyNeverRefuses() async throws {
        let folder = NSTemporaryDirectory() + "telegram-never-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var settings = Settings()
        settings.sendPolicy = .never
        try settings.save(to: URL(fileURLWithPath: folder + "/settings.json"))
        let strict = TelegramToolbox(
            storeProvider: { [store] _ in store }, accounts: { [Account(id: "default", label: "Main")] }, messenger: messenger, settings: SettingsProvider(url: URL(fileURLWithPath: folder + "/settings.json")),
            activity: nil)
        let result = await strict.call("send_message", arguments: ["to": .string(DemoData.lea), "text": "x"])
        #expect(result.isError == true)
        #expect(messenger.calls.isEmpty)
    }

    @Test func reactionsEditsAndDeletionsNameTheirMessage() async throws {
        let messages = try #require((try await call("get_messages", ["chat": .string(DemoData.lea)]))["messages"] as? [[String: Any]])
        let theirs = try #require(messages[0]["id"] as? String)
        let mine = try #require(messages[1]["id"] as? String)
        _ = try await call("react_to_message", ["id": .string(theirs), "emoji": "👍"])
        #expect(messenger.calls.last?.method == "react")
        #expect(messenger.calls.last?.params["chat"] as? String == DemoData.lea)
        #expect(await error("edit_message", ["id": .string(theirs), "text": "x"]).contains("own messages"))
        #expect(await error("delete_message", ["id": .string(theirs)]).contains("own messages"))
        _ = try await call("delete_message", ["id": .string(mine)])
        #expect(messenger.calls.last?.method == "revoke")
        _ = try await call("mark_read", ["chat": "Famille"])
        #expect(messenger.calls.last?.params["chat"] as? String == DemoData.family)
    }

    @Test func exportWritesTheChat() async throws {
        let path = NSTemporaryDirectory() + "telegram-export-\(UUID().uuidString)/lea.txt"
        let reply = try await call("export_chat", ["chat": .string(DemoData.lea), "path": .string(path)])
        #expect(reply["messages"] as? Int == 6)
        let text = try String(contentsOfFile: path, encoding: .utf8)
        #expect(text.contains("Léa Fontaine: 20h chez nous."))
        #expect(text.contains("Me: Parfait, je prends un fraisier."))
        #expect(text.contains("<image>"))
    }

    @Test func daemonErrorsComeBackAsToolErrors() async throws {
        messenger.failure = "No phone is linked."
        #expect(await error("send_message", ["to": .string(DemoData.lea), "text": "x"]).contains("No phone is linked"))
        let status = try await call("telegram_status")
        #expect(status["state"] as? String == "daemon_not_running")
        #expect(status["messages"] as? Int ?? 0 > 30)
    }

    @Test func severalNumbers() async throws {
        let folder = NSTemporaryDirectory() + "telegram-two-\(UUID().uuidString)"
        let work = try ChatStore(path: folder + "/work.sqlite", readOnly: false)
        try work.setMeta("own_peer", "user:2000200")
        try work.setMeta("own_phone", "351915550200")
        try work.write { db in
            try db.upsertContact("user:2000201", savedName: "Rui Costa")
            try db.saveMessage(
                MessageRecord(chat: "user:2000201", id: "W1", sender: "user:2000201", isFromMe: false, date: Date(), kind: "text", text: "Reunião às 10h"),
                live: true)
        }
        var settings = Settings()
        settings.sendPolicy = .allow
        try settings.save(to: URL(fileURLWithPath: folder + "/settings.json"))
        let both = TelegramToolbox(
            storeProvider: { [store] in $0 == "default" ? store : work },
            accounts: { [Account(id: "default", label: "Main"), Account(id: "a1b2c3", label: "Work")] },
            messenger: messenger, settings: SettingsProvider(url: URL(fileURLWithPath: folder + "/settings.json")), activity: nil)
        func run(_ name: String, _ arguments: [String: Value]) async -> (text: String, failed: Bool) {
            let result = await both.call(name, arguments: arguments)
            guard case .text(let text, _, _) = result.content.first else { return ("", true) }
            return (text, result.isError == true)
        }
        // Reads default to the first number, and take the other by label or number.
        #expect(await run("list_chats", [:]).text.contains("Famille"))
        #expect(await run("list_chats", ["account": "work"]).text.contains("Rui Costa"))
        #expect(await run("list_chats", ["account": "+351 915 550 200"]).text.contains("Rui Costa"))
        #expect(await run("list_chats", ["account": "nope"]).failed)
        // Sending never guesses which number.
        let unnamed = await run("send_message", ["to": "Rui Costa", "text": "ok"])
        #expect(unnamed.failed && unnamed.text.contains("Pass account"))
        #expect(messenger.calls.isEmpty)
        #expect(!(await run("send_message", ["to": "Rui Costa", "text": "ok", "account": "Work"])).failed)
        #expect(messenger.calls.last?.params["_account"] as? String == "a1b2c3")
        #expect(messenger.calls.last?.params["chat"] as? String == "user:2000201")
        let status = await run("telegram_status", ["account": "Work"])
        #expect(status.text.contains("\"accounts\"") && status.text.contains("+351915550200"))
    }
}
