import Foundation
import MCP
import TelegramStore

extension TelegramToolbox {
    static let recipient = Schema.string("Who to write to: a chat address, a contact or group name, or a phone number with country code (+33…).")
    static let messageID = Schema.string("The message's id.")
    static let messageChat = Schema.string("The chat the message is in (needed only when the id alone is ambiguous).")

    var sendTools: [ToolDefinition] {
        [
            ToolDefinition(
                tool: Self.tool(
                    "send_message", "Send a message",
                    "Sends a text message to a person or a group. Depending on the user's settings it first waits for their OK in the menu bar app. Telegram formatting works: *bold*, _italic_, ~struck~, ```code```.",
                    Schema.object(
                        [
                            "to": Self.recipient, "text": Schema.string("The message."),
                            "reply_to": Schema.string("The id of a message in that chat to answer (shown quoted)."),
                        ], required: ["to", "text"]), kind: .send, openWorld: true),
                kind: .send, run: { [self] in try await sendMessage($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "send_file", "Send a file",
                    "Sends a file from this Mac: JPEG and PNG as photos, MP4 as video (or as a GIF that loops), audio as audio (or a voice note), WebP as a sticker when asked, anything else as a document. May wait for the user's OK.",
                    Schema.object(
                        [
                            "to": Self.recipient, "path": Schema.string("The file's absolute path."),
                            "caption": Schema.string("Text to send with it."),
                            "as_document": Schema.boolean("Send a photo or video as a file, uncompressed and with its name."),
                            "voice_note": Schema.boolean("Send audio as a voice note (it should be Ogg Opus)."),
                            "gif": Schema.boolean("Send an MP4 as a GIF: it loops, without sound."),
                            "sticker": Schema.boolean("Send a WebP image as a sticker (512 × 512, no caption)."),
                            "reply_to": Schema.string("The id of a message in that chat to answer."),
                        ], required: ["to", "path"]), kind: .send, openWorld: true),
                kind: .send, run: { [self] in try await sendFile($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "send_location", "Send a location", "Sends a place on the map. May wait for the user's OK.",
                    Schema.object(
                        [
                            "to": Self.recipient, "latitude": Schema.number("Latitude in degrees."), "longitude": Schema.number("Longitude in degrees."),
                            "name": Schema.string("The place's name."), "address": Schema.string("Its address."),
                        ], required: ["to", "latitude", "longitude"]), kind: .send, openWorld: true),
                kind: .send, run: { [self] in try await sendLocation($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "edit_message", "Edit a sent message",
                    "Replaces the text of a message the user sent in the last 15 minutes; the chat shows it as edited. May wait for the user's OK.",
                    Schema.object(["id": Self.messageID, "chat": Self.messageChat, "text": Schema.string("The new text.")], required: ["id", "text"]),
                    kind: .send, openWorld: true),
                kind: .send, run: { [self] in try await editMessage($0) }),
        ]
    }

    var changeTools: [ToolDefinition] {
        [
            ToolDefinition(
                tool: Self.tool(
                    "react_to_message", "React to a message",
                    "Puts an emoji reaction on a message (it replaces the user's earlier one); an empty emoji takes it back. The other people in the chat see it.",
                    Schema.object(
                        ["id": Self.messageID, "chat": Self.messageChat, "emoji": Schema.string("One emoji, or empty to remove the reaction.")],
                        required: ["id", "emoji"]), kind: .change, idempotent: true, openWorld: true),
                kind: .change, run: { [self] in try await react($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "mark_read", "Mark a chat as read",
                    "Marks a chat's unread messages as read, on every device. The senders see the blue ticks if the user shows read receipts.",
                    Schema.object(["chat": Self.chatArgument], required: ["chat"]), kind: .change, idempotent: true, openWorld: true),
                kind: .change, run: { [self] in try await markRead($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "delete_message", "Delete a message",
                    "Deletes a message. `for`: `everyone` (default) deletes a message the user sent for everyone in the chat, which shows that a message was deleted; `me` deletes any message on the user's own phone and devices only. It cannot be undone. May wait for the user's OK.",
                    Schema.object(
                        ["id": Self.messageID, "chat": Self.messageChat, "for": Schema.string("`everyone` (default) or `me`.")], required: ["id"]),
                    kind: .change, destructive: true,
                    openWorld: true),
                kind: .change, run: { [self] in try await deleteMessage($0) }),
        ]
    }

    var fileTools: [ToolDefinition] {
        [
            ToolDefinition(
                tool: Self.tool(
                    "save_attachment", "Save an attachment",
                    "Fetches a message's photo, video, audio or document and returns where it is on this Mac. With `destination`, copies it there. Telegram keeps files for a few weeks: older ones may be gone.",
                    Schema.object(
                        [
                            "id": Self.messageID, "chat": Self.messageChat,
                            "destination": Schema.string("A folder or file path to copy it to (default: Telegram MCP's own media folder)."),
                        ], required: ["id"]), kind: .fileWrite, idempotent: true),
                kind: .fileWrite, run: { [self] in try await saveAttachment($0) }),
            ToolDefinition(
                tool: Self.tool(
                    "export_chat", "Export a chat",
                    "Writes a chat's messages (all, or a period) to a file: text as Telegram exports it, Markdown, CSV or JSON.",
                    Schema.object(
                        [
                            "chat": Self.chatArgument, "path": Schema.string("Where to write the file."),
                            "format": Schema.string("Default: by the path's extension, else txt.", enum: ["txt", "md", "csv", "json"]),
                            "after": Schema.string("From this date (YYYY-MM-DD or ISO 8601)."), "before": Schema.string("Until this date."),
                        ], required: ["chat", "path"]), kind: .fileWrite),
                kind: .fileWrite, run: { [self] in try exportChat($0) }),
        ]
    }

    func sentReply(_ result: [String: Any], chat: String, what: String) -> ToolReply {
        let name = chatName(chat)
        return ToolReply(
            json: .obj([
                ("sent", .bool(true)), ("id", (result["id"] as? String).map { .string($0) }), ("chat", .string(result["chat"] as? String ?? chat)),
                ("to", .string(name)), ("server_version", .string(TelegramMCPVersion.build)),
            ]), summary: "\(what) to \(name)")
    }

    private func sendMessage(_ arguments: Arguments) async throws -> ToolReply {
        let chat = try resolveChat(try arguments.requiredString("to"), forSending: true)
        let text = try arguments.requiredString("text")
        guard text.count <= 60_000 else { throw ToolError("The message is too long for Telegram (65,536 characters at most).") }
        try await authorizeSend(tool: "send_message", chat: chat, text: text)
        var params: [String: Any] = ["chat": chat, "text": text]
        if let reply = try arguments.string("reply_to") { params["quoted_id"] = reply }
        return sentReply(try await daemon("send_text", params), chat: chat, what: "sent")
    }

    private func sendFile(_ arguments: Arguments) async throws -> ToolReply {
        let chat = try resolveChat(try arguments.requiredString("to"), forSending: true)
        let path = try pathGuard.checkAttachment(try arguments.requiredString("path"))
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw ToolError("No file at \(path).")
        }
        let caption = try arguments.string("caption") ?? ""
        try await authorizeSend(tool: "send_file", chat: chat, text: caption, attachments: [path])
        var params: [String: Any] = ["chat": chat, "path": path]
        if !caption.isEmpty { params["caption"] = caption }
        if try arguments.bool("as_document") == true { params["as_document"] = true }
        if try arguments.bool("voice_note") == true { params["voice_note"] = true }
        if try arguments.bool("gif") == true {
            guard path.lowercased().hasSuffix(".mp4") else { throw ToolError("Telegram plays GIFs from MP4 video: convert the file to MP4 first.") }
            params["gif"] = true
        }
        if try arguments.bool("sticker") == true {
            guard path.lowercased().hasSuffix(".webp") else { throw ToolError("A sticker is a WebP image (512 × 512).") }
            params["sticker"] = true
        }
        if let reply = try arguments.string("reply_to") { params["quoted_id"] = reply }
        return sentReply(try await daemon("send_file", params), chat: chat, what: "sent \((path as NSString).lastPathComponent)")
    }

    private func sendLocation(_ arguments: Arguments) async throws -> ToolReply {
        let chat = try resolveChat(try arguments.requiredString("to"), forSending: true)
        guard let latitude = try arguments.double("latitude"), let longitude = try arguments.double("longitude"), abs(latitude) <= 90,
            abs(longitude) <= 180
        else { throw ToolError("latitude and longitude are needed, in degrees") }
        let name = try arguments.string("name")
        try await authorizeSend(tool: "send_location", chat: chat, text: "📍 \(name ?? "") (\(latitude), \(longitude))")
        var params: [String: Any] = ["chat": chat, "latitude": latitude, "longitude": longitude]
        if let name { params["name"] = name }
        if let address = try arguments.string("address") { params["address"] = address }
        return sentReply(try await daemon("send_location", params), chat: chat, what: "sent a location")
    }

    private func editMessage(_ arguments: Arguments) async throws -> ToolReply {
        let message = try locate(arguments)
        guard message.isFromMe else { throw ToolError("Only the user's own messages can be edited.") }
        let text = try arguments.requiredString("text")
        try await authorizeSend(tool: "edit_message", chat: message.chat, text: text, what: "Editing a message")
        _ = try await daemon("edit", ["chat": message.chat, "id": message.id, "text": text])
        return ToolReply(json: .obj([("edited", .bool(true)), ("id", .string(message.id)), ("chat", .string(message.chat))]), summary: "edited a message to \(message.chatName)")
    }

    private func react(_ arguments: Arguments) async throws -> ToolReply {
        try requireChanges()
        let message = try locate(arguments)
        let emoji = (try arguments.string("emoji") ?? "").trimmingCharacters(in: .whitespaces)
        guard emoji.count <= 1 else { throw ToolError("emoji takes one emoji (or nothing, to remove the reaction)") }
        _ = try await daemon("react", ["chat": message.chat, "id": message.id, "emoji": emoji])
        return ToolReply(
            json: .obj([("reacted", .bool(!emoji.isEmpty)), ("removed", emoji.isEmpty ? .bool(true) : nil), ("id", .string(message.id)), ("chat", .string(message.chat))]),
            summary: emoji.isEmpty ? "removed a reaction in \(message.chatName)" : "reacted \(emoji) in \(message.chatName)")
    }

    private func markRead(_ arguments: Arguments) async throws -> ToolReply {
        try requireChanges()
        let chat = try resolveChat(try arguments.requiredString("chat"))
        let result = try await daemon("mark_read", ["chat": chat])
        let count = result["marked"] as? Int ?? 0
        return ToolReply(json: .obj([("chat", .string(chat)), ("marked_read", .int(Int64(count)))]), summary: "marked \(count) read in \(chatName(chat))")
    }

    private func deleteMessage(_ arguments: Arguments) async throws -> ToolReply {
        try requireChanges()
        let message = try locate(arguments)
        let scope = try arguments.string("for")?.lowercased() ?? "everyone"
        if scope == "me" {
            let name = chatName(message.chat)
            try await authorizeGroupChange(
                tool: "delete_message", title: "Delete a message for you in \(name)", to: [name],
                text: "Delete for me: " + (message.text ?? "(\(message.kind))"), what: "Deleting a message", also: "deletions")
            _ = try await daemon("message_state", ["chat": message.chat, "id": message.id, "delete": true])
            return ToolReply(
                json: .obj([("deleted", .bool(true)), ("for", .string("me")), ("id", .string(message.id)), ("chat", .string(message.chat))]),
                summary: "deleted a message for me in \(message.chatName)")
        }
        guard scope == "everyone" else { throw ToolError("for is everyone or me.") }
        guard message.isFromMe else { throw ToolError("Only the user's own messages can be deleted for everyone. Pass for: me to delete it on the user's side only.") }
        guard !message.isDeleted else { throw ToolError("That message is already deleted.") }
        try await authorizeSend(
            tool: "delete_message", chat: message.chat, text: "Delete for everyone: " + (message.text ?? "(\(message.kind))"),
            what: "Deleting a message")
        _ = try await daemon("revoke", ["chat": message.chat, "id": message.id])
        return ToolReply(json: .obj([("deleted", .bool(true)), ("id", .string(message.id)), ("chat", .string(message.chat))]), summary: "deleted a message in \(message.chatName)")
    }

    private func saveAttachment(_ arguments: Arguments) async throws -> ToolReply {
        let message = try locate(arguments)
        guard message.attachment != nil else { throw ToolError("That message has no file.") }
        let destination = try arguments.string("destination").map { try pathGuard.checkWrite($0) }
        let result = try await daemon("download", ["chat": message.chat, "id": message.id])
        guard var path = result["path"] as? String else { throw ToolError("The file could not be fetched.") }
        if let destination {
            var isDirectory: ObjCBool = false
            var target = destination
            if FileManager.default.fileExists(atPath: destination, isDirectory: &isDirectory), isDirectory.boolValue || destination.hasSuffix("/") {
                target = (destination as NSString).appendingPathComponent((path as NSString).lastPathComponent)
            }
            target = Self.unusedPath(target)
            try FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: path, toPath: target)
            path = target
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int
        return ToolReply(
            json: .obj([("path", .string(path)), ("size", size.map { .int(Int64($0)) }), ("mime", message.attachment?.mimetype.map { .string($0) })]),
            summary: "saved \((path as NSString).lastPathComponent)")
    }

    /// `path`, or `name 2.ext`, `name 3.ext`… when something is already there.
    static func unusedPath(_ path: String) -> String {
        guard FileManager.default.fileExists(atPath: path) else { return path }
        let base = (path as NSString).deletingPathExtension
        let ending = (path as NSString).pathExtension
        for number in 2...999 {
            let candidate = "\(base) \(number)" + (ending.isEmpty ? "" : ".\(ending)")
            if !FileManager.default.fileExists(atPath: candidate) { return candidate }
        }
        return path
    }

    private func exportChat(_ arguments: Arguments) throws -> ToolReply {
        let chat = try resolveChat(try arguments.requiredString("chat"))
        let path = try pathGuard.checkWrite(try arguments.requiredString("path"))
        let format = try arguments.string("format") ?? { ["md", "csv", "json"].contains((path as NSString).pathExtension.lowercased()) ? (path as NSString).pathExtension.lowercased() : "txt" }()
        guard ["txt", "md", "csv", "json"].contains(format) else { throw ToolError("format must be txt, md, csv or json") }
        var query = MessageQuery()
        query.chat = chat
        query.includeEvents = true
        query.after = try arguments.date("after")
        query.before = try arguments.date("before", endOfDay: true)
        query.oldestFirst = true
        query.limit = 1_000_000
        let messages = try store.messages(query)
        let name = chatName(chat)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH:mm"
        func body(_ message: Message) -> String {
            if message.isDeleted { return "(deleted)" }
            var parts: [String] = []
            if let file = message.attachment { parts.append("<\(file.isVoiceNote ? "voice" : file.kind)\(file.fileName.map { ": " + $0 } ?? "")>") }
            if let text = message.text, !text.isEmpty { parts.append(text) }
            if parts.isEmpty { parts.append("<\(message.kind)>") }
            return parts.joined(separator: " ")
        }
        func author(_ message: Message) -> String { message.isFromMe ? "Me" : message.senderName }
        var out: String
        switch format {
        case "json":
            out = JSON.obj([("chat", .string(chat)), ("name", .string(name)), ("messages", .array(messages.map { Render.message($0, inChat: true) }))])
                .serialized(pretty: true)
        case "csv":
            // Text other people wrote must not run as a formula when the file is opened in a spreadsheet.
            func cell(_ text: String) -> String {
                let safe = text.first.map { "=+-@\t\r".contains($0) } == true ? "'" + text : text
                return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            out = "date,from,kind,text,file,id\r\n"
            for message in messages {
                out += [stamp.string(from: message.date), author(message), message.kind, message.isDeleted ? "" : message.text ?? "", message.attachment?.fileName ?? "", message.id]
                    .map(cell).joined(separator: ",") + "\r\n"
            }
        case "md":
            out = "# \(name)\n"
            var day = ""
            let dayFormat = DateFormatter()
            dayFormat.locale = Locale(identifier: "en_US_POSIX")
            dayFormat.dateFormat = "yyyy-MM-dd"
            let time = DateFormatter()
            time.dateFormat = "HH:mm"
            for message in messages {
                let current = dayFormat.string(from: message.date)
                if current != day {
                    day = current
                    out += "\n## \(day)\n\n"
                }
                out += "- **\(author(message))** \(time.string(from: message.date)): \(body(message).replacingOccurrences(of: "\n", with: "\n  "))\n"
            }
        default:
            out = ""
            for message in messages { out += "[\(stamp.string(from: message.date))] \(author(message)): \(body(message))\n" }
        }
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(out.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        return ToolReply(
            json: .obj([("path", .string(path)), ("messages", .int(Int64(messages.count))), ("format", .string(format))]),
            summary: "exported \(messages.count) messages of \(name)")
    }
}
