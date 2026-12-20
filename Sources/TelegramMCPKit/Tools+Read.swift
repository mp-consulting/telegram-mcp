import Foundation
import MCP
import TelegramStore

extension TelegramToolbox {
    static let chatArgument = Schema.string("The chat: its address (user:…, chat:…, channel:…), an @username or t.me link, a contact, group or channel name, or a phone number with country code.")
    static let kinds = ["text", "image", "video", "audio", "voice", "document", "sticker", "contact", "location", "poll", "media", "link"]

    var readTools: [ToolDefinition] {
        [
            ToolDefinition(
                tool: Self.tool(
                    "telegram_status", "Telegram status",
                    "Whether this Mac is linked to the user's Telegram and connected, as which number, and how much is stored locally (chats, messages, the period covered). Call it when other tools report that nothing is linked, or to see how far back the local history goes.",
                    Schema.object([:]), kind: .read),
                kind: .read, run: { [self] _ in try await status() }),
            ToolDefinition(
                tool: Self.tool(
                    "list_chats", "List chats",
                    "Chats, most recent first, each with its last message. Filter by name, kind or unread. Use it to see what is going on or to find a chat's address.",
                    Schema.object([
                        "query": Schema.string("Part of a chat's name or of a phone number."),
                        "kind": Schema.string("Only people (and bots), only groups, or only channels.", enum: ["direct", "group", "channel"]),
                        "unread_only": Schema.boolean("Only chats with unread messages."),
                        "include_archived": Schema.boolean("Also archived chats (default true)."),
                        "limit": Schema.integer("Chats to return (default 30).", minimum: 1, maximum: 200),
                        "offset": Schema.integer("Chats to skip, for the next page.", minimum: 0),
                    ]), kind: .read),
                kind: .read, run: { [self] in try listChats($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "get_messages", "Read a chat",
                    "The messages of one chat, oldest first: the latest ones by default, or a period, or the ones around a message (`around`). Returns `has_more` and `before` to page further back.",
                    Schema.object(
                        [
                            "chat": Self.chatArgument,
                            "limit": Schema.integer("Messages to return (default 40).", minimum: 1, maximum: 300),
                            "before": Schema.string("Only messages before this date (YYYY-MM-DD or ISO 8601)."),
                            "after": Schema.string("Only messages from this date on."),
                            "around": Schema.string("A message id: return it with the messages before and after it."),
                        ], required: ["chat"]), kind: .read),
                kind: .read, run: { [self] in try getMessages($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "search_messages", "Search messages",
                    "Finds messages across all chats (or one) by words, sender, period and kind. Words match whole words without regard to case or accents, the last one as a prefix; \"quoted words\" match as a phrase; file names are searched too. Newest first.",
                    Schema.object([
                        "query": Schema.string("Words to look for."),
                        "chat": Self.chatArgument,
                        "from": Schema.string("Only messages written by this person (name, number or address), or \"me\"."),
                        "after": Schema.string("Only messages from this date on (YYYY-MM-DD or ISO 8601)."),
                        "before": Schema.string("Only messages before this date."),
                        "kind": Schema.string("Only this kind of message; `media` is anything with a file, `link` anything with a URL.", enum: Self.kinds),
                        "in": Schema.string("Only chats with people, or only groups.", enum: ["direct", "group"]),
                        "pinned": Schema.boolean("Only pinned messages."),
                        "limit": Schema.integer("Messages to return (default 30).", minimum: 1, maximum: 200),
                        "offset": Schema.integer("Messages to skip, for the next page.", minimum: 0),
                    ]), kind: .read),
                kind: .read, run: { [self] in try searchMessages($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "get_message", "Get a message",
                    "One message in full, with the message it answers and, if asked, the messages around it.",
                    Schema.object(
                        [
                            "chat": Self.chatArgument,
                            "id": Schema.string("The message's id."),
                            "context": Schema.integer("Messages to include before and after (default 0).", minimum: 0, maximum: 50),
                        ], required: ["id"]), kind: .read),
                kind: .read, run: { [self] in try getMessage($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "find_contact", "Find a contact",
                    "People and groups by name or phone number: their chat address, names, number, and when they last wrote. Without a query, the people written with most recently.",
                    Schema.object([
                        "query": Schema.string("Part of a name, or a phone number."),
                        "limit": Schema.integer("Results to return (default 20).", minimum: 1, maximum: 100),
                    ]), kind: .read),
                kind: .read, run: { [self] in try findContact($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "get_group", "Get a group", "A group's subject, description and members.",
                    Schema.object(["chat": Self.chatArgument], required: ["chat"]), kind: .read),
                kind: .read, run: { [self] in try getGroup($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "unread_overview", "Unread overview",
                    "Every chat with unread messages, with those messages. The place to start for \"what's new on Telegram\".",
                    Schema.object([
                        "include_muted": Schema.boolean("Also muted chats (default false)."),
                        "include_archived": Schema.boolean("Also archived chats (default false)."),
                        "max_chats": Schema.integer("Chats to return (default 25).", minimum: 1, maximum: 100),
                        "max_messages": Schema.integer("Unread messages to show per chat (default 10).", minimum: 1, maximum: 50),
                    ]), kind: .read),
                kind: .read, run: { [self] in try unreadOverview($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "needs_response", "Chats waiting for the user",
                    "Chats with people where the last message is theirs and the user has not answered, oldest wait first. Groups are left out unless asked.",
                    Schema.object([
                        "days": Schema.integer("How far back to look (default 14).", minimum: 1, maximum: 365),
                        "include_groups": Schema.boolean("Also groups (default false)."),
                        "limit": Schema.integer("Chats to return (default 25).", minimum: 1, maximum: 100),
                    ]), kind: .read),
                kind: .read, run: { [self] in try pending($0, mine: false) }),
            ToolDefinition(
                tool: Self.tool(
                    "awaiting_reply", "Chats waiting for the other person",
                    "Chats with people where the user wrote last and has had no answer for a while, longest wait first.",
                    Schema.object([
                        "min_days": Schema.integer("Only waits of at least this many days (default 2).", minimum: 0, maximum: 365),
                        "days": Schema.integer("How far back to look (default 30).", minimum: 1, maximum: 365),
                        "limit": Schema.integer("Chats to return (default 25).", minimum: 1, maximum: 100),
                    ]), kind: .read),
                kind: .read, run: { [self] in try pending($0, mine: true) }),
            ToolDefinition(
                tool: Self.tool(
                    "chat_statistics", "Chat statistics",
                    "How many messages were received and sent in a period, per chat, busiest first.",
                    Schema.object([
                        "after": Schema.string("From this date (default: 30 days ago)."),
                        "before": Schema.string("Until this date."),
                        "limit": Schema.integer("Chats to return (default 20).", minimum: 1, maximum: 100),
                    ]), kind: .read),
                kind: .read, run: { [self] in try statistics($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "wait_for_message", "Wait for a message",
                    "Waits until a new message arrives (in one chat, or anywhere) and returns it, or returns nothing when the time is up.",
                    Schema.object([
                        "chat": Self.chatArgument,
                        "timeout": Schema.integer("Seconds to wait (default 60).", minimum: 1, maximum: 300),
                    ]), kind: .read),
                kind: .read, run: { [self] in try await waitForMessage($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "check_numbers", "Check phone numbers",
                    "Asks Telegram which phone numbers have an account, and under which chat address. For a number the user gave before writing to it, not for lists.",
                    Schema.object(["phones": Schema.strings("Phone numbers with their country codes.")], required: ["phones"]), kind: .change,
                    idempotent: true, openWorld: true),
                // Not a read: it asks Telegram, which reads never do.
                kind: .change, run: { [self] in try await checkNumbers($0) }),
        ]
    }

    private func status() async throws -> ToolReply {
        var pairs: [(String, JSON?)] = []
        var summary = "not linked"
        do {
            let status = try await daemon("status")
            let state = status["state"] as? String ?? "unknown"
            summary = state
            pairs.append(("state", .string(state)))
            if let detail = status["detail"] as? String { pairs.append(("detail", .string(detail))) }
            if let phone = status["phone"] as? String, !phone.isEmpty { pairs.append(("number", .string("+" + phone))) }
            if let username = status["username"] as? String { pairs.append(("username", .string("@" + username))) }
            if ["unlinked", "pairing", "code", "password"].contains(state) {
                pairs.append(("next_step", "Open the Telegram MCP menu bar app and sign in: scan its code with Telegram › Settings › Devices › Link Desktop Device, or use your phone number."))
            }
        } catch {
            pairs.append(("state", "daemon_not_running"))
            pairs.append(("detail", .string(String(describing: error))))
        }
        if let store = try? store, let counts = try? store.counts() {
            pairs.append(("chats", .int(Int64(counts.chats))))
            pairs.append(("messages", .int(Int64(counts.messages))))
            pairs.append(("oldest_message", counts.oldest.map(Render.date)))
            pairs.append(("newest_message", counts.newest.map(Render.date)))
        }
        let accounts = accountList()
        if accounts.count > 1 {
            // What `account` takes, and what each one is.
            pairs.append(("account", .string(accountName(account))))
            pairs.append((
                "accounts",
                .array(accounts.map { item in
                    let stored = try? store(of: item.id)
                    let own = stored?.ownPeer
                    return JSON.obj([
                        ("id", .string(item.id)), ("label", .string(item.label)), ("number", stored?.ownPhone.map { .string("+" + $0) }),
                        ("linked", .bool(own != nil)),
                    ])
                })
            ))
        }
        pairs.append(("send_policy", .string(settings.current.sendPolicy.rawValue)))
        pairs.append(("server_version", .string(TelegramMCPVersion.build)))
        return ToolReply(json: .obj(pairs), summary: summary)
    }

    private func listChats(_ arguments: Arguments) throws -> ToolReply {
        let limit = try arguments.int("limit", default: 30, in: 1...200)
        let offset = try arguments.int("offset", default: 0, in: 0...100_000)
        let kind: Chat.Kind? = try arguments.string("kind").map { $0 == "group" ? .group : $0 == "channel" ? .channel : .direct }
        let chats = try store.chats(
            matching: try arguments.string("query"), kind: kind, unreadOnly: try arguments.bool("unread_only") ?? false,
            includeArchived: try arguments.bool("include_archived") ?? true, withLastMessage: true, limit: limit + 1, offset: offset)
        let page = chats.prefix(limit)
        return ToolReply(
            json: .obj([
                ("chats", .array(page.map { Render.chat($0) })), ("has_more", chats.count > limit ? .bool(true) : nil),
                ("next_offset", chats.count > limit ? .int(Int64(offset + limit)) : nil),
            ]), summary: "\(page.count) chats")
    }

    private func getMessages(_ arguments: Arguments) throws -> ToolReply {
        let chat = try resolveChat(try arguments.requiredString("chat"))
        let limit = try arguments.int("limit", default: 40, in: 1...300)
        let store = try self.store
        var messages: [Message]
        var hasMore = false
        if let around = try arguments.string("around") {
            messages = try store.context(chat: chat, id: around, before: limit / 2, after: limit / 2)
            guard !messages.isEmpty else { throw ToolError("No message \(around) in that chat.") }
        } else {
            var query = MessageQuery()
            query.chat = chat
            query.includeEvents = true
            query.after = try arguments.date("after")
            query.before = try arguments.date("before", endOfDay: true)
            query.limit = limit + 1
            // From a start date with no end: the first ones after it. Otherwise the latest ones.
            query.oldestFirst = query.after != nil && query.before == nil
            let found = try store.messages(query)
            hasMore = found.count > limit
            messages = Array(found.prefix(limit))
            if !query.oldestFirst { messages.reverse() }
        }
        let info = try store.chat(chat)
        return ToolReply(
            json: .obj([
                ("chat", .string(chat)), ("name", .string(info?.name ?? chatName(chat))),
                ("kind", .string(info.map { Render.kind($0.kind) } ?? (Self.isPerson(chat) ? "direct" : "group"))),
                ("unread", (info?.unread ?? 0) > 0 ? .int(Int64(info?.unread ?? 0)) : nil),
                ("messages", .array(messages.map { Render.message($0, inChat: true) })),
                ("has_more", hasMore ? .bool(true) : nil),
                ("before", hasMore ? messages.first.map { Render.date($0.date) } : nil),
            ]), summary: "\(messages.count) messages")
    }

    func resolveSender(_ text: String) throws -> (peer: String?, fromMe: Bool?) {
        if ["me", "myself", "moi"].contains(text.lowercased()) { return (nil, true) }
        let peer = try resolveChat(text)
        guard Self.isPerson(peer) || Peer(peer)?.kind == .channel else { throw ToolError("from must be a person, not a group") }
        return (peer, nil)
    }

    private func searchMessages(_ arguments: Arguments) throws -> ToolReply {
        var query = MessageQuery()
        query.text = try arguments.string("query")
        if let chat = try arguments.string("chat") { query.chat = try resolveChat(chat) }
        if let from = try arguments.string("from") { (query.sender, query.fromMe) = try resolveSender(from) }
        query.after = try arguments.date("after")
        query.before = try arguments.date("before", endOfDay: true)
        if let kind = try arguments.string("kind") {
            guard Self.kinds.contains(kind) else { throw ToolError("kind must be one of \(Self.kinds.joined(separator: ", "))") }
            query.kinds = [kind]
        }
        if let scope = try arguments.string("in") { query.groupsOnly = scope == "group" }
        query.pinned = try arguments.bool("pinned") ?? false
        let limit = try arguments.int("limit", default: 30, in: 1...200)
        query.limit = limit + 1
        query.offset = try arguments.int("offset", default: 0, in: 0...1_000_000)
        let found = try store.messages(query)
        let page = found.prefix(limit)
        return ToolReply(
            json: .obj([
                ("messages", .array(page.map { Render.message($0, limit: 600) })), ("has_more", found.count > limit ? .bool(true) : nil),
                ("next_offset", found.count > limit ? .int(Int64(query.offset + limit)) : nil),
            ]), summary: "\(page.count) messages")
    }

    /// The message a call names by `id` and, when the id is in several chats, `chat`.
    func locate(_ arguments: Arguments) throws -> Message {
        let id = try arguments.requiredString("id")
        let store = try self.store
        if let chat = try arguments.string("chat") {
            guard let message = try store.message(chat: try resolveChat(chat), id: id) else { throw ToolError("No message \(id) in that chat.") }
            return message
        }
        let found = try store.messages(id: id)
        guard let first = found.first else { throw ToolError("No message \(id).") }
        guard found.count == 1 else { throw ToolError("Message id \(id) is in \(found.count) chats: pass chat too.") }
        return first
    }

    private func getMessage(_ arguments: Arguments) throws -> ToolReply {
        let message = try locate(arguments)
        let context = try arguments.int("context", default: 0, in: 0...50)
        let store = try self.store
        var pairs: [(String, JSON?)] = [("message", Render.message(message))]
        if let quoted = message.quotedID, let original = try store.message(chat: message.chat, id: quoted) {
            pairs.append(("reply_to", Render.message(original, inChat: true, limit: 600)))
        }
        if context > 0 {
            let around = try store.context(chat: message.chat, id: message.id, before: context, after: context)
            pairs.append(("context", .array(around.map { Render.message($0, inChat: true, limit: 600) })))
        }
        return ToolReply(json: .obj(pairs), summary: "message from \(message.isFromMe ? "me" : message.senderName)")
    }

    private func findContact(_ arguments: Arguments) throws -> ToolReply {
        let query = try arguments.string("query")
        let limit = try arguments.int("limit", default: 20, in: 1...100)
        let store = try self.store
        let people = try store.contacts(matching: query, limit: limit)
        let groups = query == nil ? [] : try store.chats(matching: query, kind: .group, limit: limit)
        return ToolReply(
            json: .obj([
                (
                    "contacts",
                    .array(
                        people.map { contact in
                            .obj([
                                ("chat", .string(contact.peer)), ("name", .string(contact.name)), ("phone", .string("+" + contact.phone)),
                                ("saved_name", contact.savedName.map { .string($0) }),
                                ("telegram_name", contact.pushName.flatMap { $0 == contact.name ? nil : .string($0) }),
                                ("last_message_at", contact.lastMessageAt.map(Render.date)),
                                ("messages", contact.messageCount > 0 ? .int(Int64(contact.messageCount)) : nil),
                            ])
                        })
                ), ("groups", groups.isEmpty ? nil : .array(groups.map { Render.chat($0) })),
            ]), summary: "\(people.count) contacts, \(groups.count) groups")
    }

    private func getGroup(_ arguments: Arguments) throws -> ToolReply {
        let chat = try resolveChat(try arguments.requiredString("chat"))
        guard let group = try store.group(chat) else { throw ToolError("\(chat) is not a group this account is in.") }
        return ToolReply(
            json: .obj([
                ("chat", .string(group.peer)), ("subject", .string(group.subject)), ("description", group.topic.map { .string($0) }),
                ("created", group.created.map(Render.date)), ("owner", group.owner.map { .string(chatName($0)) }),
                ("only_admins_can_write", group.isAnnouncement ? .bool(true) : nil),
                ("community", group.community.map { .string(chatName($0)) }), ("community_chat", group.community.map { .string($0) }),
                ("community_announcements", group.isCommunityAnnouncements ? .bool(true) : nil), ("is_community", group.isCommunity ? .bool(true) : nil),
                (
                    "community_groups",
                    group.communityGroups.isEmpty ? nil : .array(group.communityGroups.map { .obj([("name", .string(chatName($0))), ("chat", .string($0))]) })
                ),
                (
                    "members",
                    .array(
                        group.members.map {
                            .obj([("name", .string($0.name)), ("chat", .string($0.peer)), ("admin", $0.isAdmin ? .bool(true) : nil)])
                        })
                ),
            ]), summary: "\(group.members.count) members")
    }

    private func unreadOverview(_ arguments: Arguments) throws -> ToolReply {
        let store = try self.store
        let includeMuted = try arguments.bool("include_muted") ?? false
        let maxChats = try arguments.int("max_chats", default: 25, in: 1...100)
        let maxMessages = try arguments.int("max_messages", default: 10, in: 1...50)
        var chats = try store.chats(unreadOnly: true, includeArchived: try arguments.bool("include_archived") ?? false, limit: 500)
        if !includeMuted { chats = chats.filter { !($0.mutedUntil.map { $0 > Date() } ?? false) } }
        let total = chats.reduce(0) { $0 + $1.unread }
        let out: [JSON] = try chats.prefix(maxChats).map { chat in
            var query = MessageQuery()
            query.chat = chat.peer
            query.fromMe = false
            // Events count as unread too ("joined Telegram"); without them such a chat would show no messages.
            query.includeEvents = true
            query.limit = min(chat.unread, maxMessages)
            let messages = try store.messages(query).reversed()
            return .obj([
                ("chat", .string(chat.peer)), ("name", .string(chat.name)), ("kind", .string(chat.kind == .group ? "group" : "direct")),
                ("unread", .int(Int64(chat.unread))), ("messages", .array(messages.map { Render.message($0, inChat: true, limit: 500) })),
            ])
        }
        return ToolReply(
            json: .obj([
                ("unread_chats", .int(Int64(chats.count))), ("unread_messages", .int(Int64(total))), ("chats", .array(out)),
                ("more_chats", chats.count > maxChats ? .int(Int64(chats.count - maxChats)) : nil),
            ]), summary: "\(total) unread in \(chats.count) chats")
    }

    private func pending(_ arguments: Arguments, mine: Bool) throws -> ToolReply {
        let days = try arguments.int("days", default: mine ? 30 : 14, in: 1...365)
        let minDays = mine ? try arguments.int("min_days", default: 2, in: 0...365) : 0
        let limit = try arguments.int("limit", default: 25, in: 1...100)
        let groups = mine ? false : (try arguments.bool("include_groups") ?? false)
        let now = Date()
        let chats = try store.chats(kind: groups ? nil : .direct, includeArchived: false, withLastMessage: true, lastMessageIsEvent: false, limit: 400)
        let waiting = chats.filter { chat in
            guard let last = chat.lastMessage, last.isFromMe == mine, !last.isDeleted else { return false }
            let age = now.timeIntervalSince(last.date)
            return age <= Double(days) * 86400 && age >= Double(minDays) * 86400
        }.sorted { ($0.lastMessage?.date ?? now) < ($1.lastMessage?.date ?? now) }
        let out: [JSON] = waiting.prefix(limit).compactMap { chat in
            guard let last = chat.lastMessage else { return nil }
            return .obj([
                ("chat", .string(chat.peer)), ("name", .string(chat.name)), ("kind", chat.kind == .group ? "group" : nil),
                ("waiting_days", .int(Int64(now.timeIntervalSince(last.date) / 86400))), ("last_message", Render.message(last, inChat: true, limit: 400)),
            ])
        }
        return ToolReply(json: .obj([("chats", .array(out))]), summary: "\(out.count) chats")
    }

    private func statistics(_ arguments: Arguments) throws -> ToolReply {
        let after = try arguments.date("after") ?? Date().addingTimeInterval(-30 * 86400)
        let before = try arguments.date("before", endOfDay: true)
        let rows = try store.activity(after: after, before: before, limit: try arguments.int("limit", default: 20, in: 1...100))
        let counts = try store.counts()
        return ToolReply(
            json: .obj([
                ("after", Render.date(after)), ("before", before.map(Render.date)),
                ("stored_messages", .int(Int64(counts.messages))), ("stored_from", counts.oldest.map(Render.date)),
                (
                    "chats",
                    .array(
                        rows.map {
                            .obj([
                                ("chat", .string($0.chat.peer)), ("name", .string($0.chat.name)), ("received", .int(Int64($0.received))),
                                ("sent", .int(Int64($0.sent))),
                            ])
                        })
                ),
            ]), summary: "\(rows.count) chats")
    }

    private func waitForMessage(_ arguments: Arguments) async throws -> ToolReply {
        let timeout = try arguments.int("timeout", default: 60, in: 1...300)
        let chat = try arguments.string("chat").map { try resolveChat($0) }
        let store = try self.store
        var query = MessageQuery()
        query.chat = chat
        query.fromMe = false
        query.limit = 20
        let newest = try store.messages(query).first?.rowID ?? 0
        let deadline = Date().addingTimeInterval(TimeInterval(timeout))
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            let fresh = try store.messages(query).filter { $0.rowID > newest }
            if !fresh.isEmpty {
                return ToolReply(
                    json: .obj([("messages", .array(fresh.reversed().map { Render.message($0, limit: 1000) }))]), summary: "\(fresh.count) new")
            }
        }
        return ToolReply(json: .obj([("messages", .array([])), ("timed_out", .bool(true))]), summary: "nothing new")
    }

    private func checkNumbers(_ arguments: Arguments) async throws -> ToolReply {
        let phones = try arguments.strings("phones")
        try requireChanges()
        guard !phones.isEmpty, phones.count <= 20 else { throw ToolError("phones takes 1 to 20 numbers") }
        let found = (try await daemon("check_numbers", ["phones": phones]))["numbers"] as? [String: String] ?? [:]
        let out: [JSON] = phones.map { phone in
            let digits = phone.filter(\.isNumber)
            return .obj([("phone", .string(phone)), ("on_telegram", .bool(found[digits] != nil)), ("chat", found[digits].map { .string($0) })])
        }
        return ToolReply(json: .obj([("numbers", .array(out))]), summary: "\(found.count) of \(phones.count) on Telegram")
    }
}
