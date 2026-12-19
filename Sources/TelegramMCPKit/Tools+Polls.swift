import Foundation
import MCP
import TelegramStore

// Polls: asking one, and reading the results; contact cards.

extension TelegramToolbox {
    var pollTools: [ToolDefinition] {
        [
            ToolDefinition(
                tool: Self.tool(
                    "send_poll", "Send a poll",
                    "Sends a poll to a chat: a question and 2 to 12 options. People pick one option, or several with `multiple`; votes are anonymous unless `public`. Read the results later with get_poll. May wait for the user's OK.",
                    Schema.object(
                        [
                            "to": Self.recipient, "question": Schema.string("The question."), "options": Schema.strings("The options, 2 to 12, each different."),
                            "multiple": Schema.boolean("Let people pick several options. Default false."),
                            "public": Schema.boolean("Show who voted for what. Default false (anonymous)."),
                        ], required: ["to", "question", "options"]), kind: .send, openWorld: true),
                kind: .send, run: { [self] in try await sendPoll($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "send_contact", "Send a contact card",
                    "Sends someone's contact card (name and phone number) to a chat, so the people there can write to them or save them. May wait for the user's OK.",
                    Schema.object(
                        [
                            "to": Self.recipient,
                            "contact": Schema.string("Whose card: a contact's name, address, or a phone number with its country code."),
                            "name": Schema.string("The name to put on the card, when it should differ from the saved one or the number is not a contact."),
                        ], required: ["to", "contact"]), kind: .send, openWorld: true),
                kind: .send, run: { [self] in try await sendContact($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "get_poll", "Read a poll's votes",
                    "A poll's question, its options and how many voted for each, as Telegram last reported (`votes_readable` false until it has); for a public poll, who voted when known.",
                    Schema.object(["id": Self.messageID, "chat": Self.messageChat], required: ["id"]), kind: .read),
                kind: .read, run: { [self] in try await getPoll($0) }),
        ]
    }

    private func sendPoll(_ arguments: Arguments) async throws -> ToolReply {
        let chat = try resolveChat(try arguments.requiredString("to"), forSending: true)
        let question = try arguments.requiredString("question").trimmingCharacters(in: .whitespacesAndNewlines)
        let options = try arguments.strings("options").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !question.isEmpty else { throw ToolError("question is empty") }
        guard (2...12).contains(options.count) else { throw ToolError("A poll needs 2 to 12 options.") }
        guard Set(options).count == options.count else { throw ToolError("Each option must be different.") }
        let multiple = try arguments.bool("multiple") ?? false
        let visible = try arguments.bool("public") ?? false
        try await authorizeSend(tool: "send_poll", chat: chat, text: (["📊 " + question] + options.map { "• " + $0 }).joined(separator: "\n"))
        return sentReply(try await daemon("send_poll", ["chat": chat, "question": question, "options": options, "multiple": multiple, "public": visible]), chat: chat, what: "sent a poll")
    }

    private func sendContact(_ arguments: Arguments) async throws -> ToolReply {
        let chat = try resolveChat(try arguments.requiredString("to"), forSending: true)
        let who = try resolveChat(try arguments.requiredString("contact"), forSending: true)
        var phone = Self.isPerson(who) ? (try? store)?.phone(of: who) ?? "" : ""
        if phone.isEmpty, who.hasPrefix("+") { phone = who.filter(\.isNumber) }
        guard Self.isPerson(who) || who.hasPrefix("+"), !phone.isEmpty else { throw ToolError("A card needs a person whose phone number Telegram shared with the user.") }
        var name = try arguments.string("name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty { name = chatName(who) }
        if name.isEmpty || name == who { name = "+" + phone }
        try await authorizeSend(tool: "send_contact", chat: chat, text: "👤 \(name) (+\(phone))")
        return sentReply(try await daemon("send_contact", ["chat": chat, "name": name, "phones": [phone]]), chat: chat, what: "sent \(name)'s contact card")
    }

    private func getPoll(_ arguments: Arguments) async throws -> ToolReply {
        let message = try locate(arguments)
        let store = try self.store
        guard let poll = try store.poll(chat: message.chat, id: message.id) else { throw ToolError("That message is not a poll.") }
        let total = poll.options.reduce(0) { $0 + $1.count }
        let options: [JSON] = poll.options.map { option in
            .obj([
                ("option", .string(option.name)), ("votes", .int(Int64(option.count))),
                ("voters", option.voters.isEmpty ? nil : .array(option.voters.map { .string(store.contactName($0)) })),
            ])
        }
        return ToolReply(
            json: .obj([
                ("id", .string(poll.id)), ("chat", .string(poll.chat)), ("question", .string(poll.question)),
                ("multiple", poll.selectable == 1 ? nil : .bool(true)), ("votes", .int(Int64(total))), ("closed", poll.isClosed ? .bool(true) : nil),
                ("options", .array(options)),
                ("votes_readable", poll.canReadVotes ? nil : .bool(false)),
            ]), summary: "read a poll in \(message.chatName)")
    }
}
