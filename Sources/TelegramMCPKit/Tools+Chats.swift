import Foundation
import MCP
import TelegramStore

// A chat's own state: muted, pinned, archived, deleted. Kept by Telegram, so the user's other devices show the same.
// Nobody else sees it, except a pinned message, which the chat's other members see too.

extension TelegramToolbox {
    var chatTools: [ToolDefinition] {
        [
            ToolDefinition(
                tool: Self.tool(
                    "update_chat", "Mute, pin or archive a chat",
                    "Mutes, pins or archives a chat, marks it unread, or undoes that. The user's other devices follow; nobody else sees it. Archiving a chat unpins it. `unread` only puts the dot back on the chat: to send read receipts use mark_read.",
                    Schema.object(
                        [
                            "chat": Self.chatArgument, "archived": Schema.boolean("Archive the chat (true) or take it out of the archive (false)."),
                            "pinned": Schema.boolean("Pin the chat to the top (true) or unpin it (false)."),
                            "unread": Schema.boolean("Mark the chat unread (true), to come back to it later, or take the mark off (false)."),
                            "mute": Schema.string("How long to mute it: `8h`, `1w`, `always`, or `off` to unmute."),
                        ], required: ["chat"]), kind: .change, idempotent: true, openWorld: true),
                kind: .change, run: { [self] in try await updateChat($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "delete_chat", "Delete a chat",
                    "Deletes a chat with its whole history for the user, on their other devices as well as here (`for_everyone` also deletes it for the other person, in a private chat). It cannot be undone. A group must be left first (`leave_group`). May wait for the user's OK.",
                    Schema.object(
                        ["chat": Self.chatArgument, "for_everyone": Schema.boolean("In a private chat, delete it for the other person too. Default false.")],
                        required: ["chat"]), kind: .change, destructive: true, openWorld: true),
                kind: .change, run: { [self] in try await deleteChat($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "clear_chat", "Empty a chat",
                    "Deletes every message of a chat for the user, on their other devices as well as here, and keeps the chat in the list. It cannot be undone; the other people keep their copy. May wait for the user's OK.",
                    Schema.object(["chat": Self.chatArgument], required: ["chat"]), kind: .change, destructive: true, openWorld: true),
                kind: .change, run: { [self] in try await clearChat($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "pin_message", "Pin or unpin a message",
                    "Pins a message at the top of its chat, or unpins it. Everyone in the chat sees the pinned message (in a group, only admins may pin); find pinned messages again with `search_messages` and `pinned`. `silent` pins without notifying the members. May wait for the user's OK.",
                    Schema.object(
                        [
                            "id": Self.messageID, "chat": Self.messageChat, "pinned": Schema.boolean("False unpins it. Default true."),
                            "silent": Schema.boolean("Pin without a notification. Default true."),
                        ],
                        required: ["id"]), kind: .change, idempotent: true, openWorld: true),
                kind: .change, run: { [self] in try await pinMessage($0) }),
        ]
    }

    private func updateChat(_ arguments: Arguments) async throws -> ToolReply {
        try requireChanges()
        let chat = try resolveChat(try arguments.requiredString("chat"))
        let archived = try arguments.bool("archived")
        let pinned = try arguments.bool("pinned")
        var params: [String: Any] = ["chat": chat]
        var said: [String] = []
        if let mute = try arguments.string("mute")?.lowercased() {
            switch mute {
            case "off": params["mute_until"] = 0
            case "always": params["mute_until"] = -1
            case "8h": params["mute_until"] = Date().addingTimeInterval(8 * 3600).timeIntervalSince1970.rounded()
            case "1w": params["mute_until"] = Date().addingTimeInterval(7 * 86_400).timeIntervalSince1970.rounded()
            default: throw ToolError("mute is one of 8h, 1w, always, off.")
            }
            said.append(mute == "off" ? "unmuted" : "muted")
        }
        if archived == true, pinned == true { throw ToolError("A chat cannot be both archived and pinned.") }
        if let archived {
            params["archived"] = archived
            said.append(archived ? "archived" : "unarchived")
        }
        if let unread = try arguments.bool("unread") {
            params["read"] = !unread
            said.append(unread ? "marked unread" : "marked read")
        }
        if let pinned {
            params["pinned"] = pinned
            said.append(pinned ? "pinned" : "unpinned")
        }
        guard !said.isEmpty else { throw ToolError("Say what to change: archived, pinned, unread or mute.") }
        let result = try await daemon("chat_state", params)
        return ToolReply(
            json: .obj([
                ("chat", .string(chat)), ("name", .string(chatName(chat))), ("muted", (result["muted"] as? Bool).map { .bool($0) }),
                ("archived", (result["archived"] as? Bool).map { .bool($0) }), ("pinned", (result["pinned"] as? Bool).map { .bool($0) }),
                ("unread", (result["read"] as? Bool).map { .bool(!$0) }),
            ]), summary: "\(said.joined(separator: ", ")) \(chatName(chat))")
    }

    private func clearChat(_ arguments: Arguments) async throws -> ToolReply {
        try requireChanges()
        let chat = try resolveChat(try arguments.requiredString("chat"), forSending: true)
        let name = chatName(chat)
        try await authorizeGroupChange(
            tool: "clear_chat", title: "Empty the chat with \(name)", to: [name],
            text: "Every message goes, on your other devices too. It cannot be undone.", what: "Emptying a chat", also: "deletions")
        _ = try await daemon("clear_chat", ["chat": chat])
        return ToolReply(json: .obj([("cleared", .bool(true)), ("chat", .string(chat)), ("name", .string(name))]), summary: "emptied the chat \(name)")
    }

    private func pinMessage(_ arguments: Arguments) async throws -> ToolReply {
        try requireChanges()
        let message = try locate(arguments)
        let pinned = try arguments.bool("pinned") ?? true
        let silent = try arguments.bool("silent") ?? true
        try await authorizeGroupChange(
            tool: "pin_message", title: pinned ? "Pin a message in \(message.chatName)" : "Unpin a message in \(message.chatName)", to: [message.chatName],
            text: Render.truncate(message.text ?? "(\(message.kind))", 300), what: pinned ? "Pinning a message" : "Unpinning a message")
        _ = try await daemon("message_state", ["chat": message.chat, "id": message.id, "pinned": pinned, "silent": silent])
        return ToolReply(
            json: .obj([("id", .string(message.id)), ("chat", .string(message.chat)), ("pinned", .bool(pinned))]),
            summary: "\(pinned ? "pinned" : "unpinned") a message in \(message.chatName)")
    }

    private func deleteChat(_ arguments: Arguments) async throws -> ToolReply {
        try requireChanges()
        // By its exact name or its address: nothing is deleted on a guess.
        let chat = try resolveChat(try arguments.requiredString("chat"), forSending: true)
        let name = chatName(chat)
        // What the daemon would refuse is said before the user is asked for an OK.
        let everyone = try arguments.bool("for_everyone") ?? false
        if everyone, !Self.isPerson(chat) { throw ToolError("for_everyone is only for a private chat.") }
        if settings.current.sendPolicy == .confirm { _ = try await daemon("delete_chat", ["chat": chat, "check": true]) }
        try await authorizeGroupChange(
            tool: "delete_chat", title: "Delete the chat with \(name)", to: [name],
            text: everyone ? "The whole history goes, for \(name) too. It cannot be undone." : "The whole history goes, on your other devices too. It cannot be undone.",
            what: "Deleting a chat", also: "deletions")
        _ = try await daemon("delete_chat", ["chat": chat, "revoke": everyone])
        return ToolReply(json: .obj([("deleted", .bool(true)), ("chat", .string(chat)), ("name", .string(name))]), summary: "deleted the chat \(name)")
    }
}
