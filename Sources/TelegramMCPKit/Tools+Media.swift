import Foundation
import MCP
import TelegramStore

// What a file says: a voice note's words, the text in a photo or a PDF. Worked out on the Mac, never sent anywhere.

extension TelegramToolbox {
    var mediaTools: [ToolDefinition] {
        [
            ToolDefinition(
                tool: Self.tool(
                    "extract_text", "Transcribe a voice note or read the text in a photo or PDF",
                    "Says what a voice note or audio message says, or what is written in a photo or a PDF, worked out on this Mac (nothing is sent to a service). The result is kept with the message, so search_messages finds it afterwards. A voice note needs macOS 26 or later; pass `language` when it is not in the Mac's own language.",
                    Schema.object(
                        [
                            "id": Self.messageID, "chat": Self.messageChat,
                            "language": Schema.string("The language spoken, for a voice note: `fr`, `en`, `pt-PT`… Default: the Mac's language."),
                        ], required: ["id"]), kind: .fileWrite, idempotent: true),
                kind: .fileWrite, run: { [self] in try await extractText($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "get_profile", "Read someone's about text and profile picture",
                    "Asks Telegram for a person's bio and profile picture, or a group's or channel's description and picture, as far as they show them to the user. The picture is saved on this Mac and its path returned. For one person or group the user asked about, not for lists.",
                    Schema.object(
                        ["who": Self.chatArgument, "picture": Schema.boolean("Fetch the picture too. Default true.")], required: ["who"]),
                    kind: .change, idempotent: true, openWorld: true),
                // Not a read: it asks Telegram, which reads never do.
                kind: .change, run: { [self] in try await getProfile($0) }),
        ]
    }

    private func getProfile(_ arguments: Arguments) async throws -> ToolReply {
        try requireChanges()
        let chat = try resolveChat(try arguments.requiredString("who"))
        var params: [String: Any] = ["chat": chat]
        if try arguments.bool("picture") == false { params["picture"] = false }
        let result = try await daemon("profile", params)
        return ToolReply(
            json: .obj([
                ("chat", .string(chat)), ("name", .string(chatName(chat))), ("about", (result["about"] as? String).map { .string($0) }),
                ("picture", (result["picture"] as? String).map { .string($0) }),
            ]), summary: "looked at the profile of \(chatName(chat))")
    }

    private func extractText(_ arguments: Arguments) async throws -> ToolReply {
        let message = try locate(arguments)
        guard message.attachment != nil else { throw ToolError("That message has no file.") }
        var params: [String: Any] = ["chat": message.chat, "id": message.id]
        if let language = try arguments.string("language") { params["language"] = language }
        let result = try await daemon("media_text", params)
        let text = result["text"] as? String ?? ""
        let kind = result["kind"] as? String ?? ""
        return ToolReply(
            json: .obj([
                ("id", .string(message.id)), ("chat", .string(message.chat)), ("from", .string(message.isFromMe ? "me" : message.senderName)),
                ("kind", .string(kind)), ("language", (result["language"] as? String).map { .string($0) }),
                ("text", text.isEmpty ? nil : .string(text)), ("empty", text.isEmpty ? .bool(true) : nil),
            ]), summary: kind == "transcript" ? "transcribed a voice note in \(message.chatName)" : "read the text of a file in \(message.chatName)")
    }
}
