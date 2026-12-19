import Foundation
import MTProto
import TelegramStore

// What the MCP servers ask the daemon to do: send, change and fetch. Each method checks its parameters, asks
// Telegram, files the answer in the store and returns what the tool reports.

extension LinkDaemon {
    func action(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "send_text": return try await sendText(params)
        case "send_file": return try await sendFile(params)
        case "send_location": return try await sendLocation(params)
        case "send_poll": return try await sendPoll(params)
        case "send_contact": return try await sendContact(params)
        case "react": return try await react(params)
        case "edit": return try await edit(params)
        case "revoke": return try await revoke(params)
        case "mark_read": return try await markRead(params)
        case "download": return try await download(params)
        case "media_text": return try await mediaText(params)
        case "check_numbers": return try await checkNumbers(params)
        case "profile": return try await profile(params)
        case "refresh_groups":
            _ = try requireConnection()
            try await syncDialogs(first: false)
            return [:]
        case "create_group": return try await createGroup(params)
        case "group_members": return try await groupMembers(params)
        case "rename_group": return try await renameGroup(params)
        case "leave_group": return try await leaveGroup(params)
        case "group_invite": return try await groupInvite(params)
        case "group_from_link": return try await groupFromLink(params)
        case "join_group": return try await joinGroup(params)
        case "group_settings": return try await groupSettings(params)
        case "chat_state": return try await chatState(params)
        case "delete_chat": return try await deleteChat(params)
        case "clear_chat": return try await clearChat(params)
        case "message_state": return try await messageState(params)
        default: throw RequestError("unknown method \(method)")
        }
    }

    // MARK: Addresses

    /// The chat named by `params[key]`: an address (`user:42`, `chat:7`, `channel:9`, or a Bot API number), an
    /// @username or t.me link, or a +phone number. Usernames and numbers are asked of Telegram.
    func resolve(_ params: [String: Any], _ key: String = "chat") async throws -> (address: String, peer: TLObject) {
        guard let text = (params[key] as? String)?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { throw RequestError("\(key) is missing") }
        return try await resolve(text)
    }

    func resolve(_ text: String) async throws -> (address: String, peer: TLObject) {
        if let peer = Peer(text) {
            let address = peer.description
            if let input = ingest.inputPeer(address) { return (address, input) }
            if let username = chats.username(of: address) { return try await resolve("@" + username) }
            throw RequestError("Telegram MCP cannot reach \(address) yet: it has not seen that chat. Find it by its @username instead.")
        }
        let client = try requireConnection()
        var answer: TLValue
        if let username = Self.username(in: text) {
            answer = try await client.invoke(TLObject("contacts.resolveUsername", ["username": .string(username)]))
        } else if text.hasPrefix("+") || text.allSatisfy({ $0.isNumber || $0 == " " || $0 == "-" }) {
            let digits = text.filter(\.isNumber)
            guard digits.count >= 6 else { throw RequestError("\(text) is not a chat address, a username or a phone number") }
            do {
                answer = try await client.invoke(TLObject("contacts.resolvePhone", ["phone": .string(digits)]))
            } catch let error as RPCError where error.message == "PHONE_NOT_OCCUPIED" {
                throw RequestError("+\(digits) is not on Telegram, or does not let people find it by its number.")
            }
        } else {
            throw RequestError("\(text) is not a chat address, a username or a phone number")
        }
        guard let resolved = answer.object, let address = Ingest.address(resolved.object("peer")) else { throw RequestError("Telegram did not find \(text)") }
        try ingest.entities(users: resolved.objects("users"), chats: resolved.objects("chats"))
        guard let input = ingest.inputPeer(address) else { throw RequestError("Telegram did not give access to \(text)") }
        return (address, input)
    }

    /// `@name`, `t.me/name`, `https://t.me/name/123`, `tg://resolve?domain=name`; nil for anything else (invitation links included).
    static func username(in text: String) -> String? {
        var rest = text.trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("@") { rest.removeFirst() }
        else if let range = rest.range(of: "tg://resolve?domain=") {
            rest = String(rest[range.upperBound...].prefix { $0 != "&" })
        } else if let range = rest.range(of: "t.me/") ?? rest.range(of: "telegram.me/") {
            rest = String(rest[range.upperBound...].prefix { $0 != "/" && $0 != "?" })
            if rest.hasPrefix("+") || rest == "joinchat" { return nil }
        } else {
            return nil
        }
        guard rest.count >= 4, rest.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), rest.first?.isLetter == true else { return nil }
        return rest
    }

    /// The hash of an invitation link (`t.me/+abc`, `t.me/joinchat/abc`, `tg://join?invite=abc`).
    static func inviteHash(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let range = trimmed.range(of: "tg://join?invite=") { return String(trimmed[range.upperBound...].prefix { $0 != "&" }) }
        for marker in ["t.me/+", "t.me/joinchat/", "telegram.me/joinchat/", "telegram.me/+"] {
            if let range = trimmed.range(of: marker) {
                let hash = String(trimmed[range.upperBound...].prefix { $0 != "/" && $0 != "?" })
                return hash.isEmpty ? nil : hash
            }
        }
        return nil
    }

    func inputChannel(_ address: String) throws -> TLObject {
        guard let channel = ingest.inputChannel(address) else { throw RequestError("Telegram MCP cannot reach \(address) yet") }
        return channel
    }

    func inputUser(_ address: String) async throws -> TLObject {
        let address = try await resolve(address).address
        guard let user = ingest.inputUser(address) else { throw RequestError("\(address) is not a person") }
        return user
    }

    func messageID(_ params: [String: Any], _ key: String = "id") throws -> Int32 {
        if let number = params[key] as? Int, let id = Int32(exactly: number) { return id }
        guard let text = params[key] as? String, let id = Int32(text.split(separator: "#").last ?? "") else { throw RequestError("\(key) is not a message id") }
        return id
    }

    // MARK: Answers

    /// Files an `Updates` answer and returns the id of the message sent with `randomID`.
    @discardableResult
    func file(_ answer: TLValue, chat: String? = nil, randomID: Int64? = nil, text: String? = nil, quoted: String? = nil) async throws -> String? {
        guard let updates = answer.object else { return nil }
        if updates.name == "updateShortSentMessage" {
            _ = accept(pts: updates.int("pts"), count: updates.int("pts_count"))
            guard let chat else { return nil }
            return try ingest.sent(updates, chat: chat, text: text, quoted: quoted)
        }
        var id: String?
        let list = updates.name == "updateShort" ? [updates.object("update")].compactMap { $0 } : updates.objects("updates")
        for update in list where update.name == "updateMessageID" {
            if randomID == nil || update.long("random_id") == randomID { id = update.int("id").map(String.init) }
        }
        if id == nil, randomID != nil {
            // Some answers carry the new message without `updateMessageID`.
            id = list.compactMap { $0.object("message") }.first { $0.flag("out") }?.int("id").map(String.init)
        }
        await process(updates)
        return id
    }

    /// `messages.affectedMessages` / `affectedHistory`: moves the common update box on.
    func affected(_ answer: TLValue) {
        guard let object = answer.object else { return }
        _ = accept(pts: object.int("pts"), count: object.int("pts_count"))
    }

    func replyTo(_ params: [String: Any]) -> TLObject? {
        guard let quoted = params["quoted_id"] as? String, let id = Int32(quoted.split(separator: "#").last ?? "") else { return nil }
        return TLObject("inputReplyToMessage", ["reply_to_msg_id": .int(id)])
    }

    /// Shows "typing…" for a moment first, as a person would, when the user's settings ask for it.
    func typing(_ client: Client, _ peer: TLObject, _ params: [String: Any], seconds: Double) async {
        guard params["typing"] as? Bool == true else { return }
        _ = try? await client.invoke(TLObject("messages.setTyping", ["peer": peer.value, "action": TLObject("sendMessageTypingAction").value]))
        try? await Task.sleep(nanoseconds: UInt64(min(max(seconds, 0.8), 3) * 1_000_000_000))
    }

    // MARK: Sending

    func sendText(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (chat, peer) = try await resolve(params)
        guard let text = params["text"] as? String, !text.isEmpty else { throw RequestError("text is missing") }
        await typing(client, peer, params, seconds: Double(text.count) * 0.03)
        let randomID = Random.int64()
        var fields: [String: TLValue] = ["peer": peer.value, "message": .string(text), "random_id": .long(randomID)]
        let reply = replyTo(params)
        if let reply { fields["reply_to"] = reply.value }
        let answer = try await client.invoke(TLObject("messages.sendMessage", fields))
        let id = try await file(answer, chat: chat, randomID: randomID, text: text, quoted: reply?.int("reply_to_msg_id").map(String.init))
        return ["chat": chat, "id": id ?? ""]
    }

    func sendMedia(_ client: Client, chat: String, peer: TLObject, media: TLObject, caption: String, params: [String: Any]) async throws -> [String: Any] {
        let randomID = Random.int64()
        var fields: [String: TLValue] = ["peer": peer.value, "media": media.value, "message": .string(caption), "random_id": .long(randomID)]
        let reply = replyTo(params)
        if let reply { fields["reply_to"] = reply.value }
        let answer = try await client.invoke(TLObject("messages.sendMedia", fields))
        let id = try await file(answer, chat: chat, randomID: randomID, text: caption.isEmpty ? nil : caption, quoted: reply?.int("reply_to_msg_id").map(String.init))
        return ["chat": chat, "id": id ?? ""]
    }

    static func mimeType(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "heic": "image/heic"
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "mp3": "audio/mpeg"
        case "m4a": "audio/mp4"
        case "ogg", "oga", "opus": "audio/ogg"
        case "wav": "audio/wav"
        case "pdf": "application/pdf"
        case "txt", "md": "text/plain"
        case "csv": "text/csv"
        case "json": "application/json"
        case "zip": "application/zip"
        case "doc": "application/msword"
        case "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xls": "application/vnd.ms-excel"
        case "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "ppt": "application/vnd.ms-powerpoint"
        case "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        default: "application/octet-stream"
        }
    }

    func sendFile(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (chat, peer) = try await resolve(params)
        guard let path = params["path"] as? String else { throw RequestError("path is missing") }
        let url = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: url)
        guard data.count <= 2_000_000_000 else { throw RequestError("Telegram takes files up to 2 GB.") }
        let name = url.lastPathComponent
        let mime = Self.mimeType(path)
        let caption = params["caption"] as? String ?? ""
        let voice = params["voice_note"] as? Bool == true
        let gif = params["gif"] as? Bool == true
        let sticker = params["sticker"] as? Bool == true
        let asDocument = params["as_document"] as? Bool == true
        let uploaded = try await client.upload(data, name: name)
        let media: TLObject
        if !asDocument, !sticker, ["image/jpeg", "image/png", "image/heic", "image/webp"].contains(mime) {
            media = TLObject("inputMediaUploadedPhoto", ["file": uploaded.value])
        } else {
            var attributes: [TLValue] = [TLObject("documentAttributeFilename", ["file_name": .string(name)]).value]
            var type = mime
            if voice {
                type = mime.hasPrefix("audio/") ? mime : "audio/ogg"
                attributes.append(TLObject("documentAttributeAudio", ["voice": true, "duration": .int(Int32(Self.duration(url)))]).value)
            } else if gif {
                type = "video/mp4"
                attributes.append(TLObject("documentAttributeAnimated").value)
                attributes.append(TLObject("documentAttributeVideo", ["nosound": true, "duration": .double(Self.duration(url)), "w": 0, "h": 0]).value)
            } else if sticker {
                type = "image/webp"
                attributes.append(TLObject("documentAttributeSticker", ["alt": "", "stickerset": TLObject("inputStickerSetEmpty").value]).value)
            } else if !asDocument, mime.hasPrefix("video/") {
                attributes.append(TLObject("documentAttributeVideo", ["supports_streaming": true, "duration": .double(Self.duration(url)), "w": 0, "h": 0]).value)
            } else if !asDocument, mime.hasPrefix("audio/") {
                attributes.append(TLObject("documentAttributeAudio", ["duration": .int(Int32(Self.duration(url)))]).value)
            }
            var fields: [String: TLValue] = ["file": uploaded.value, "mime_type": .string(type), "attributes": .vector(attributes)]
            if asDocument { fields["force_file"] = true }
            if gif { fields["nosound_video"] = true }
            media = TLObject("inputMediaUploadedDocument", fields)
        }
        return try await sendMedia(client, chat: chat, peer: peer, media: media, caption: caption, params: params)
    }

    /// A recording's length in seconds; 0 when it cannot be read (Telegram then shows no length).
    static func duration(_ url: URL) -> Double {
        #if os(macOS)
        return MediaText.duration(of: url)
        #else
        return 0
        #endif
    }

    func sendLocation(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (chat, peer) = try await resolve(params)
        guard let latitude = params["latitude"] as? Double, let longitude = params["longitude"] as? Double else { throw RequestError("latitude and longitude are needed") }
        let point = TLObject("inputGeoPoint", ["lat": .double(latitude), "long": .double(longitude)])
        let media: TLObject
        if let name = params["name"] as? String {
            media = TLObject(
                "inputMediaVenue",
                ["geo_point": point.value, "title": .string(name), "address": .string(params["address"] as? String ?? ""), "provider": "", "venue_id": "", "venue_type": ""])
        } else {
            media = TLObject("inputMediaGeoPoint", ["geo_point": point.value])
        }
        return try await sendMedia(client, chat: chat, peer: peer, media: media, caption: "", params: params)
    }

    func sendPoll(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (chat, peer) = try await resolve(params)
        guard let question = params["question"] as? String, let options = params["options"] as? [String], (2...12).contains(options.count) else {
            throw RequestError("a poll needs a question and 2 to 12 options")
        }
        if params["public"] as? Bool == true, Peer(chat)?.kind == .channel, chats.chatKind(chat) == .channel {
            throw RequestError("A poll in a channel cannot show who voted.")
        }
        func text(_ string: String) -> TLValue { TLObject("textWithEntities", ["text": .string(string), "entities": []]).value }
        let answers: [TLValue] = options.enumerated().map { index, option in
            TLObject("pollAnswer", ["text": text(option), "option": .bytes(Data([UInt8(index)]))]).value
        }
        var poll: [String: TLValue] = ["id": .long(Random.int64()), "question": text(question), "answers": .vector(answers), "hash": .long(0)]
        if params["multiple"] as? Bool == true { poll["multiple_choice"] = true }
        if params["public"] as? Bool == true { poll["public_voters"] = true }
        let media = TLObject("inputMediaPoll", ["poll": TLObject("poll", poll).value])
        return try await sendMedia(client, chat: chat, peer: peer, media: media, caption: "", params: params)
    }

    func sendContact(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (chat, peer) = try await resolve(params)
        guard let name = params["name"] as? String, let phone = (params["phones"] as? [String])?.first else { throw RequestError("name and phones are needed") }
        let parts = name.split(separator: " ", maxSplits: 1).map(String.init)
        let digits = phone.filter(\.isNumber)
        let media = TLObject(
            "inputMediaContact",
            ["phone_number": .string("+" + digits), "first_name": .string(parts.first ?? name), "last_name": .string(parts.count > 1 ? parts[1] : ""), "vcard": ""])
        return try await sendMedia(client, chat: chat, peer: peer, media: media, caption: "", params: params)
    }

    // MARK: Messages

    func react(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (chat, peer) = try await resolve(params)
        let id = try messageID(params)
        let emoji = params["emoji"] as? String ?? ""
        var fields: [String: TLValue] = ["peer": peer.value, "msg_id": .int(id)]
        if !emoji.isEmpty { fields["reaction"] = [TLObject("reactionEmoji", ["emoticon": .string(emoji)]).value] }
        try await file(try await client.invoke(TLObject("messages.sendReaction", fields)))
        try chats.write { db in
            if emoji.isEmpty {
                try db.applyReaction(chat: chat, messageID: String(id), sender: own, emoji: "", date: Date())
            } else {
                try db.applyReaction(chat: chat, messageID: String(id), sender: own, emoji: emoji, date: Date())
            }
        }
        return ["chat": chat, "id": String(id)]
    }

    func edit(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (chat, peer) = try await resolve(params)
        let id = try messageID(params)
        guard let text = params["text"] as? String, !text.isEmpty else { throw RequestError("text is missing") }
        try await file(try await client.invoke(TLObject("messages.editMessage", ["peer": peer.value, "id": .int(id), "message": .string(text)])))
        try chats.write { try $0.applyEdit(chat: chat, id: String(id), text: text) }
        return ["chat": chat, "id": String(id)]
    }

    /// Deletes messages, for everyone (`revoke`) or for this account only.
    func delete(_ ids: [Int32], in chat: String, peer: TLObject, revoke: Bool) async throws {
        let client = try requireConnection()
        if Peer(chat)?.kind == .channel {
            guard revoke else { throw RequestError("In a channel or a supergroup a message can only be deleted for everyone.") }
            // The answer carries the channel's own pts, not the common box's: it must not move the common box.
            _ = try await client.invoke(TLObject("channels.deleteMessages", ["channel": try inputChannel(chat).value, "id": .vector(ids.map { .int($0) })]))
        } else {
            var fields: [String: TLValue] = ["id": .vector(ids.map { .int($0) })]
            if revoke { fields["revoke"] = true }
            affected(try await client.invoke(TLObject("messages.deleteMessages", fields)))
        }
        _ = peer
    }

    func revoke(_ params: [String: Any]) async throws -> [String: Any] {
        let (chat, peer) = try await resolve(params)
        let id = try messageID(params)
        try await delete([id], in: chat, peer: peer, revoke: true)
        try chats.write { try $0.applyRevoke(chat: chat, id: String(id)) }
        return ["chat": chat, "id": String(id)]
    }

    func markRead(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (chat, peer) = try await resolve(params)
        let unread = (try? chats.chat(chat))?.unread ?? 0
        let last = Int32(clamping: try chats.write { try $0.lastMessageID(chat: chat) })
        if Peer(chat)?.kind == .channel {
            _ = try await client.invoke(TLObject("channels.readHistory", ["channel": try inputChannel(chat).value, "max_id": .int(last)]))
        } else {
            affected(try await client.invoke(TLObject("messages.readHistory", ["peer": peer.value, "max_id": .int(last)])))
        }
        _ = try? await client.invoke(TLObject("messages.markDialogUnread", ["peer": TLObject("inputDialogPeer", ["peer": peer.value]).value]))
        try chats.write { try $0.markRead(chat: chat) }
        return ["chat": chat, "marked": unread]
    }

    func messageState(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (chat, peer) = try await resolve(params)
        let id = try messageID(params)
        if params["delete"] as? Bool == true {
            try await delete([id], in: chat, peer: peer, revoke: false)
            _ = try chats.write { try $0.deleteMessage(chat: chat, id: String(id)) }
            return ["chat": chat, "id": String(id), "deleted": true]
        }
        if let pinned = params["pinned"] as? Bool {
            var fields: [String: TLValue] = ["peer": peer.value, "id": .int(id)]
            if !pinned { fields["unpin"] = true }
            if params["silent"] as? Bool != false { fields["silent"] = true }
            try await file(try await client.invoke(TLObject("messages.updatePinnedMessage", fields)))
            try chats.write { try $0.setPinned(chat: chat, id: String(id), pinned) }
            return ["chat": chat, "id": String(id), "pinned": pinned]
        }
        throw RequestError("say what to change: pinned or delete")
    }

    // MARK: Files

    static func location(_ reference: [String: Any]) -> TLObject? {
        guard let id = (reference["id"] as? NSNumber)?.int64Value, let hash = (reference["hash"] as? NSNumber)?.int64Value,
            let ref = (reference["ref"] as? String).flatMap({ Data(base64Encoded: $0) })
        else { return nil }
        switch reference["t"] as? String {
        case "photo":
            return TLObject(
                "inputPhotoFileLocation",
                ["id": .long(id), "access_hash": .long(hash), "file_reference": .bytes(ref), "thumb_size": .string(reference["thumb"] as? String ?? "y")])
        case "doc":
            return TLObject("inputDocumentFileLocation", ["id": .long(id), "access_hash": .long(hash), "file_reference": .bytes(ref), "thumb_size": ""])
        default: return nil
        }
    }

    /// Asks Telegram for the message again: file references expire, and a fresh copy carries a new one.
    func refetch(chat: String, id: Int32) async throws {
        let client = try requireConnection()
        let ids: TLValue = [TLObject("inputMessageID", ["id": .int(id)]).value]
        let answer =
            Peer(chat)?.kind == .channel
            ? try await client.invoke(TLObject("channels.getMessages", ["channel": try inputChannel(chat).value, "id": ids]))
            : try await client.invoke(TLObject("messages.getMessages", ["id": ids]))
        guard let messages = answer.object else { return }
        try ingest.entities(users: messages.objects("users"), chats: messages.objects("chats"))
        for message in messages.objects("messages") { try ingest.edited(message) }
    }

    static func safeName(_ text: String) -> String {
        String(text.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" ? $0 : "_" }.prefix(120))
    }

    func download(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (chat, _) = try await resolve(params)
        let id = try messageID(params)
        guard let message = try chats.message(chat: chat, id: String(id)) else { throw RequestError("no message \(id) in \(chat)") }
        guard let attachment = message.attachment else { throw RequestError("that message has no file") }
        if let path = attachment.localPath, FileManager.default.fileExists(atPath: path) {
            return ["path": path, "size": (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0]
        }
        guard !message.isViewOnce else { throw RequestError("that file was sent to be seen once: open it in Telegram") }
        var data: Data?
        for attempt in 0..<2 {
            guard let blob = try chats.mediaReference(chat: chat, id: String(id)),
                let reference = try JSONSerialization.jsonObject(with: blob) as? [String: Any], let location = Self.location(reference)
            else { throw RequestError("Telegram MCP does not know where that file is") }
            let dc = (reference["dc"] as? Int).flatMap { $0 > 0 ? $0 : nil }
            let size = (reference["size"] as? Int).flatMap { $0 > 0 ? $0 : nil }
            do {
                data = try await client.download(location, dc: dc, size: size)
                break
            } catch let error as RPCError where error.message.hasPrefix("FILE_REFERENCE_") && attempt == 0 {
                try await refetch(chat: chat, id: id)
            }
        }
        guard let data else { throw RequestError("the file could not be fetched") }
        let folder = StorePaths.mediaDirectory.appendingPathComponent(Self.safeName(chat), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let ext: String
        switch attachment.mimetype ?? "" {
        case "image/jpeg": ext = "jpg"
        case "image/png": ext = "png"
        case "image/webp": ext = "webp"
        case "video/mp4": ext = "mp4"
        case "audio/ogg": ext = "ogg"
        case "audio/mpeg": ext = "mp3"
        case "application/pdf": ext = "pdf"
        default: ext = attachment.kind == "image" ? "jpg" : "bin"
        }
        let name = attachment.fileName.map(Self.safeName) ?? "\(id).\(ext)"
        let destination = folder.appendingPathComponent("\(id)-\(name)")
        try data.write(to: destination, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        try chats.write { try $0.setLocalPath(chat: chat, id: String(id), path: destination.path) }
        return ["path": destination.path, "size": data.count]
    }

    /// What is said in a voice note, or written in a photo or a PDF: worked out on this Mac, once, and kept with the message.
    func mediaText(_ params: [String: Any]) async throws -> [String: Any] {
        #if os(macOS)
        let (chat, _) = try await resolve(params)
        let id = String(try messageID(params))
        guard let message = try chats.message(chat: chat, id: id) else { throw RequestError("no message \(id) in \(chat)") }
        func answer(_ kind: String, _ language: String?, _ text: String) -> [String: Any] {
            var out: [String: Any] = ["chat": chat, "id": id, "kind": kind, "text": text]
            if let language { out["language"] = language }
            return out
        }
        let asked = (params["language"] as? String)?.lowercased().replacingOccurrences(of: "_", with: "-")
        let known = try chats.mediaText(chat: chat, id: id)
        if let known {
            let sameLanguage = asked.map { (known.language ?? "").lowercased().hasPrefix($0.split(separator: "-").first.map(String.init) ?? $0) } ?? true
            if known.kind != "transcript" || sameLanguage { return answer(known.kind, known.language, known.text) }
        }
        guard let attachment = message.attachment else { throw RequestError("that message has no file") }
        let mime = String((attachment.mimetype ?? "").prefix { $0 != ";" })
        let kind: String
        switch attachment.kind {
        case "audio": kind = "transcript"
        case "image", "sticker": kind = "image"
        case "document" where mime == "application/pdf": kind = "pdf"
        case "document" where mime.hasPrefix("image/"): kind = "image"
        default: throw RequestError("only voice notes, audio, photos and PDFs can be read this way")
        }
        guard let path = try await download(params)["path"] as? String else { throw RequestError("the file could not be fetched") }
        let url = URL(fileURLWithPath: path)
        var language: String?
        var text: String
        do {
            switch kind {
            case "transcript": (text, language) = try await MediaText.transcript(of: url, language: params["language"] as? String)
            case "pdf": text = try MediaText.text(inPDFAt: url)
            default: text = try MediaText.text(inImageAt: url)
            }
        } catch let failure as MediaText.Failure { throw RequestError(failure.description) }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = (kind, language, text)
        let again = known != nil
        try chats.write { try $0.saveMediaText(chat: chat, id: id, kind: found.0, language: found.1, text: found.2, replace: again) }
        return answer(kind, language, text)
        #else
        throw RequestError("Reading files needs a Mac.")
        #endif
    }

    // MARK: People

    func checkNumbers(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let phones = (params["phones"] as? [String] ?? []).map { $0.filter(\.isNumber) }.filter { $0.count >= 6 }
        guard phones.count <= 20 else { throw RequestError("at most 20 numbers") }
        var found: [String: String] = [:]
        for phone in phones {
            do {
                guard let resolved = try await client.invoke(TLObject("contacts.resolvePhone", ["phone": .string(phone)])).object,
                    let address = Ingest.address(resolved.object("peer"))
                else { continue }
                try ingest.entities(users: resolved.objects("users"), chats: resolved.objects("chats"))
                found[phone] = address
            } catch let error as RPCError where error.message == "PHONE_NOT_OCCUPIED" || error.message == "PHONE_NUMBER_INVALID" {
                continue
            }
        }
        return ["numbers": found]
    }

    func profile(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (chat, peer) = try await resolve(params)
        var about: String?
        var photo: (id: Int64, dc: Int)?
        switch Peer(chat)?.kind {
        case .user:
            guard let user = ingest.inputUser(chat) else { throw RequestError("\(chat) is not reachable") }
            guard let full = try await client.invoke(TLObject("users.getFullUser", ["id": user.value])).object else { break }
            try ingest.entities(users: full.objects("users"), chats: full.objects("chats"))
            about = full.object("full_user")?.string("about")
            let id = Peer(chat)?.id
            if let picture = full.objects("users").first(where: { $0.long("id") == id })?.object("photo"), picture.name == "userProfilePhoto",
                let photoID = picture.long("photo_id")
            {
                photo = (photoID, Int(picture.int("dc_id") ?? 0))
            }
        case .chat, .channel:
            let request =
                Peer(chat)?.kind == .chat
                ? TLObject("messages.getFullChat", ["chat_id": .long(Peer(chat)!.id)])
                : TLObject("channels.getFullChannel", ["channel": try inputChannel(chat).value])
            guard let full = try await client.invoke(request).object else { break }
            try ingest.entities(users: full.objects("users"), chats: full.objects("chats"))
            about = full.object("full_chat")?.string("about")
            if let picture = full.object("full_chat")?.object("chat_photo"), picture.name == "photo", let photoID = picture.long("id") {
                photo = (photoID, Int(picture.int("dc_id") ?? 0))
            }
        case nil: break
        }
        var out: [String: Any] = ["chat": chat]
        if let about, !about.isEmpty { out["about"] = about }
        if params["picture"] as? Bool != false, let photo {
            let location = TLObject("inputPeerPhotoFileLocation", ["big": true, "peer": peer.value, "photo_id": .long(photo.id)])
            let data = try await client.download(location, dc: photo.dc > 0 ? photo.dc : nil, size: nil)
            let folder = StorePaths.mediaDirectory.appendingPathComponent("profiles", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let destination = folder.appendingPathComponent(Self.safeName(chat) + ".jpg")
            try data.write(to: destination, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            out["picture"] = destination.path
        }
        return out
    }

    // MARK: Groups

    func people(_ params: [String: Any], _ key: String) throws -> [String] {
        guard let list = params[key] as? [String], !list.isEmpty else { throw RequestError("\(key) is missing") }
        guard list.count <= 10 else { throw RequestError("at most 10 people at a time") }
        return list
    }

    func createGroup(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        guard let name = params["name"] as? String, !name.isEmpty else { throw RequestError("name is missing") }
        var users: [TLValue] = []
        var members: [String] = []
        for person in try people(params, "members") {
            let address = try await resolve(person).address
            guard let user = ingest.inputUser(address) else { throw RequestError("\(person) is not a person") }
            users.append(user.value)
            members.append(address)
        }
        guard let invited = try await client.invoke(TLObject("messages.createChat", ["users": .vector(users), "title": .string(name)])).object,
            let updates = invited.object("updates")
        else { throw RequestError("Telegram did not create the group") }
        let group = updates.objects("chats").first.flatMap { $0.long("id") }.map { "chat:\($0)" }
        await process(updates)
        let missing = invited.objects("missing_invitees").compactMap { $0.long("user_id").map { "user:\($0)" } }
        var out: [String: Any] = ["name": name, "members": members.filter { !missing.contains($0) }, "not_added": missing]
        if let group { out["group"] = group }
        return out
    }

    func memberError(_ error: RPCError) -> Int {
        switch error.message {
        case "USER_PRIVACY_RESTRICTED", "USER_NOT_MUTUAL_CONTACT", "USER_CHANNELS_TOO_MUCH", "USER_KICKED", "USER_BANNED_IN_CHANNEL": 403
        case "USER_NOT_PARTICIPANT", "PARTICIPANT_ID_INVALID": 404
        case "USER_ALREADY_PARTICIPANT": 409
        case "USER_IS_BLOCKED", "YOU_BLOCKED_USER", "USER_BLOCKED": 401
        default: Int(error.code)
        }
    }

    func groupMembers(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (group, peer) = try await resolve(params, "group")
        guard let kind = Peer(group)?.kind, kind != .user else { throw RequestError("\(group) is not a group") }
        guard let change = params["change"] as? String, ["add", "remove", "promote", "demote"].contains(change) else {
            throw RequestError("change is add, remove, promote or demote")
        }
        var results: [[String: Any]] = []
        var refused: [String] = []
        for person in try people(params, "members") {
            let address = try await resolve(person).address
            guard let user = ingest.inputUser(address) else {
                results.append(["peer": address, "error": 400])
                continue
            }
            do {
                switch (change, kind) {
                case ("add", .chat):
                    let invited = try await client.invoke(
                        TLObject("messages.addChatUser", ["chat_id": .long(Peer(group)!.id), "user_id": user.value, "fwd_limit": .int(50)]))
                    if let updates = invited.object?.object("updates") { await process(updates) }
                    if invited.object?.objects("missing_invitees").isEmpty == false { throw RPCError(code: 403, message: "USER_PRIVACY_RESTRICTED") }
                case ("add", _):
                    let invited = try await client.invoke(TLObject("channels.inviteToChannel", ["channel": try inputChannel(group).value, "users": [user.value]]))
                    if let updates = invited.object?.object("updates") { await process(updates) }
                    if invited.object?.objects("missing_invitees").isEmpty == false { throw RPCError(code: 403, message: "USER_PRIVACY_RESTRICTED") }
                case ("remove", .chat):
                    try await file(try await client.invoke(TLObject("messages.deleteChatUser", ["chat_id": .long(Peer(group)!.id), "user_id": user.value])))
                case ("remove", _):
                    let rights = TLObject("chatBannedRights", ["view_messages": true, "until_date": .int(0)])
                    try await file(
                        try await client.invoke(
                            TLObject("channels.editBanned", ["channel": try inputChannel(group).value, "participant": ingest.inputPeer(address)!.value, "banned_rights": rights.value])))
                case (_, .chat):
                    _ = try await client.invoke(
                        TLObject("messages.editChatAdmin", ["chat_id": .long(Peer(group)!.id), "user_id": user.value, "is_admin": .bool(change == "promote")]))
                default:
                    var rights: [String: TLValue] = [:]
                    if change == "promote" {
                        for right in ["change_info", "delete_messages", "ban_users", "invite_users", "pin_messages", "manage_call", "other"] { rights[right] = true }
                    }
                    try await file(
                        try await client.invoke(
                            TLObject("channels.editAdmin", ["channel": try inputChannel(group).value, "user_id": user.value, "admin_rights": TLObject("chatAdminRights", rights).value])))
                }
                if change == "remove" { try? chats.write { try $0.removeGroupMember(group: group, member: address) } }
                results.append(["peer": address])
            } catch let error as RPCError {
                if error.floodWait != nil || error.message == "CHAT_ADMIN_REQUIRED" { throw error }
                let code = memberError(error)
                if code == 403 { refused.append(address) }
                results.append(["peer": address, "error": code])
            }
        }
        // Those whose privacy settings keep them from being added get the invitation link, when the user asked for it.
        if change == "add", params["invite"] as? Bool == true, !refused.isEmpty, let link = try? await inviteLink(group, peer: peer, reset: false) {
            for (index, entry) in results.enumerated() where refused.contains(entry["peer"] as? String ?? "") {
                if (try? await sendText(["chat": entry["peer"] as? String ?? "", "text": link])) != nil { results[index]["invited"] = true }
            }
        }
        if kind == .chat { try? await refreshMembers(group) }
        return ["group": group, "results": results]
    }

    func refreshMembers(_ group: String) async throws {
        guard let peer = Peer(group), peer.kind == .chat else { return }
        let client = try requireConnection()
        guard let full = try await client.invoke(TLObject("messages.getFullChat", ["chat_id": .long(peer.id)])).object else { return }
        try ingest.entities(users: full.objects("users"), chats: full.objects("chats"))
        if let participants = full.object("full_chat")?.object("participants"), participants.name == "chatParticipants" {
            try ingest.members(of: group, participants.objects("participants"))
        }
    }

    func renameGroup(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (group, _) = try await resolve(params, "group")
        guard let name = params["name"] as? String, !name.isEmpty else { throw RequestError("name is missing") }
        switch Peer(group)?.kind {
        case .chat: try await file(try await client.invoke(TLObject("messages.editChatTitle", ["chat_id": .long(Peer(group)!.id), "title": .string(name)])))
        case .channel: try await file(try await client.invoke(TLObject("channels.editTitle", ["channel": try inputChannel(group).value, "title": .string(name)])))
        default: throw RequestError("\(group) is not a group")
        }
        return ["group": group, "name": name]
    }

    func leaveGroup(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (group, _) = try await resolve(params, "group")
        switch Peer(group)?.kind {
        case .chat:
            try await file(try await client.invoke(TLObject("messages.deleteChatUser", ["chat_id": .long(Peer(group)!.id), "user_id": TLObject("inputUserSelf").value])))
        case .channel: try await file(try await client.invoke(TLObject("channels.leaveChannel", ["channel": try inputChannel(group).value])))
        default: throw RequestError("\(group) is not a group")
        }
        if !own.isEmpty { try? chats.write { try $0.removeGroupMember(group: group, member: own) } }
        return ["group": group, "left": true]
    }

    func inviteLink(_ group: String, peer: TLObject, reset: Bool) async throws -> String {
        let client = try requireConnection()
        if !reset, let kind = Peer(group)?.kind {
            let request =
                kind == .chat
                ? TLObject("messages.getFullChat", ["chat_id": .long(Peer(group)!.id)])
                : TLObject("channels.getFullChannel", ["channel": try inputChannel(group).value])
            if let link = try await client.invoke(request).object?.object("full_chat")?.object("exported_invite")?.string("link") { return link }
        }
        var fields: [String: TLValue] = ["peer": peer.value]
        if reset { fields["legacy_revoke_permanent"] = true }
        guard let link = try await client.invoke(TLObject("messages.exportChatInvite", fields)).object?.string("link") else {
            throw RequestError("Telegram gave no invitation link")
        }
        return link
    }

    func groupInvite(_ params: [String: Any]) async throws -> [String: Any] {
        let (group, peer) = try await resolve(params, "group")
        guard Peer(group)?.kind != .user else { throw RequestError("\(group) is not a group") }
        if let username = chats.username(of: group), params["reset"] as? Bool != true, Peer(group)?.kind == .channel {
            return ["group": group, "link": "https://t.me/\(username)"]
        }
        return ["group": group, "link": try await inviteLink(group, peer: peer, reset: params["reset"] as? Bool == true)]
    }

    func groupFromLink(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        guard let link = params["link"] as? String else { throw RequestError("link is missing") }
        if let hash = Self.inviteHash(in: link) {
            guard let invite = try await client.invoke(TLObject("messages.checkChatInvite", ["hash": .string(hash)])).object else {
                throw RequestError("Telegram did not answer")
            }
            switch invite.name {
            case "chatInvite":
                var out: [String: Any] = ["name": invite.string("title") ?? "", "members": Int(invite.int("participants_count") ?? 0)]
                if let about = invite.string("about"), !about.isEmpty { out["description"] = about }
                if invite.flag("request_needed") { out["needs_approval"] = true }
                return out
            default:
                guard let chat = invite.object("chat") else { throw RequestError("Telegram did not answer") }
                try ingest.entities(users: [], chats: [chat])
                let address = chat.name.hasPrefix("channel") ? "channel:\(chat.long("id") ?? 0)" : "chat:\(chat.long("id") ?? 0)"
                return ["group": address, "name": chat.string("title") ?? "", "members": Int(chat.int("participants_count") ?? 0), "already_member": true]
            }
        }
        guard Self.username(in: link) != nil else { throw RequestError("That is not a Telegram invitation link (t.me/+…, t.me/joinchat/…, or t.me/<name>).") }
        let (address, _) = try await resolve(link)
        guard Peer(address)?.kind == .channel else { throw RequestError("That link is a person, not a group or channel.") }
        var out: [String: Any] = ["group": address, "name": (try? chats.chat(address))?.name ?? ""]
        if let full = try await client.invoke(TLObject("channels.getFullChannel", ["channel": try inputChannel(address).value])).object?.object("full_chat") {
            out["members"] = Int(full.int("participants_count") ?? 0)
            if let about = full.string("about"), !about.isEmpty { out["description"] = about }
        }
        return out
    }

    func joinGroup(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        guard let link = params["link"] as? String else { throw RequestError("link is missing") }
        let answer: TLValue
        do {
            if let hash = Self.inviteHash(in: link) {
                answer = try await client.invoke(TLObject("messages.importChatInvite", ["hash": .string(hash)]))
            } else {
                let (address, _) = try await resolve(link)
                guard Peer(address)?.kind == .channel else { throw RequestError("That link is a person, not a group or channel.") }
                answer = try await client.invoke(TLObject("channels.joinChannel", ["channel": try inputChannel(address).value]))
            }
        } catch let error as RPCError where error.message == "INVITE_REQUEST_SENT" {
            return ["pending": true]
        } catch let error as RPCError where error.message == "USER_ALREADY_PARTICIPANT" {
            return ["joined": true, "already_member": true]
        }
        var out: [String: Any] = ["joined": true]
        guard let result = answer.object else { return out }
        let updates = result.name == "messages.chatInviteJoinResultOk" ? result.object("updates") : result
        if let updates {
            if let chat = updates.objects("chats").first, let id = chat.long("id") {
                out["group"] = chat.name.hasPrefix("channel") ? "channel:\(id)" : "chat:\(id)"
            }
            await process(updates)
        }
        if result.name == "messages.chatInviteJoinResultWebView" { throw RequestError("This group asks new members to go through a bot first: join it in Telegram.") }
        return out
    }

    func groupSettings(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (group, peer) = try await resolve(params, "group")
        guard let kind = Peer(group)?.kind, kind != .user else { throw RequestError("\(group) is not a group") }
        var out: [String: Any] = ["group": group]
        if let description = params["description"] as? String {
            do {
                _ = try await client.invoke(TLObject("messages.editChatAbout", ["peer": peer.value, "about": .string(description)]))
            } catch let error as RPCError where error.message == "CHAT_ABOUT_NOT_MODIFIED" {}
            out["description"] = description
        }
        let switches = ["admins_only_messages", "admins_only_info", "admins_only_add"]
        if switches.contains(where: { params[$0] is Bool }) {
            // The current rights first: only what was asked changes.
            let request =
                kind == .chat
                ? TLObject("messages.getChats", ["id": [.long(Peer(group)!.id)]])
                : TLObject("channels.getChannels", ["id": [try inputChannel(group).value]])
            let current = try await client.invoke(request).object?.objects("chats").first?.object("default_banned_rights")
            var rights = current?.fields ?? [:]
            rights["flags"] = nil
            if rights["until_date"] == nil { rights["until_date"] = .int(0) }
            func set(_ keys: [String], _ value: Bool) { for key in keys { rights[key] = value ? .bool(true) : nil } }
            if let value = params["admins_only_messages"] as? Bool {
                set(["send_messages", "send_media", "send_stickers", "send_gifs", "send_games", "send_inline", "embed_links", "send_polls", "send_photos", "send_videos",
                     "send_roundvideos", "send_audios", "send_voices", "send_docs", "send_plain"], value)
                out["admins_only_messages"] = value
            }
            if let value = params["admins_only_info"] as? Bool {
                set(["change_info", "pin_messages"], value)
                out["admins_only_info"] = value
            }
            if let value = params["admins_only_add"] as? Bool {
                set(["invite_users"], value)
                out["admins_only_add"] = value
            }
            do {
                try await file(
                    try await client.invoke(TLObject("messages.editChatDefaultBannedRights", ["peer": peer.value, "banned_rights": TLObject("chatBannedRights", rights).value])))
            } catch let error as RPCError where error.message == "CHAT_NOT_MODIFIED" {}
        }
        if let value = params["approve_new_members"] as? Bool {
            guard kind == .channel else {
                throw RequestError("Join requests are for supergroups: make the invitation link ask for approval in Telegram, or upgrade the group.")
            }
            do {
                try await file(try await client.invoke(TLObject("channels.toggleJoinRequest", ["channel": try inputChannel(group).value, "enabled": .bool(value)])))
            } catch let error as RPCError where error.message == "CHAT_NOT_MODIFIED" {}
            out["approve_new_members"] = value
        }
        return out
    }

    // MARK: Chats

    func chatState(_ params: [String: Any]) async throws -> [String: Any] {
        let client = try requireConnection()
        let (chat, peer) = try await resolve(params)
        var out: [String: Any] = ["chat": chat]
        let dialogPeer = TLObject("inputDialogPeer", ["peer": peer.value])
        if let mute = params["mute_until"] as? Double ?? (params["mute_until"] as? Int).map(Double.init) {
            let until: Int32 = mute < 0 ? Int32.max : Int32(clamping: Int64(mute))
            let settings = TLObject("inputPeerNotifySettings", ["mute_until": .int(until)])
            _ = try await client.invoke(
                TLObject("account.updateNotifySettings", ["peer": TLObject("inputNotifyPeer", ["peer": peer.value]).value, "settings": settings.value]))
            try chats.write { try $0.setChatFlags(chat, mutedUntil: .some(until == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(until)))) }
            out["muted"] = until != 0
        }
        if let archived = params["archived"] as? Bool {
            let folder = TLObject("inputFolderPeer", ["peer": peer.value, "folder_id": .int(archived ? 1 : 0)])
            try await file(try await client.invoke(TLObject("folders.editPeerFolders", ["folder_peers": [folder.value]])))
            try chats.write { try $0.setChatFlags(chat, archived: archived) }
            out["archived"] = archived
        }
        if let pinned = params["pinned"] as? Bool {
            var fields: [String: TLValue] = ["peer": dialogPeer.value]
            if pinned { fields["pinned"] = true }
            _ = try await client.invoke(TLObject("messages.toggleDialogPin", fields))
            try chats.write { try $0.setChatFlags(chat, pinned: pinned) }
            out["pinned"] = pinned
        }
        if let read = params["read"] as? Bool {
            if read {
                _ = try await markRead(["chat": chat])
            } else {
                _ = try await client.invoke(TLObject("messages.markDialogUnread", ["unread": true, "peer": dialogPeer.value]))
                try chats.write { try $0.markRead(chat: chat, false, ifNothingAfter: Date()) }
            }
            out["read"] = read
        }
        return out
    }

    /// Deletes a chat's history for this account (and, in a private chat, for the other person when `revoke`).
    func deleteHistory(_ chat: String, peer: TLObject, revoke: Bool, justClear: Bool) async throws {
        let client = try requireConnection()
        if Peer(chat)?.kind == .channel {
            try await file(try await client.invoke(TLObject("channels.deleteHistory", ["channel": try inputChannel(chat).value, "max_id": .int(0)])))
            return
        }
        var fields: [String: TLValue] = ["peer": peer.value, "max_id": .int(0)]
        if revoke { fields["revoke"] = true }
        if justClear { fields["just_clear"] = true }
        // Telegram deletes in batches and says how far it got.
        for _ in 0..<100 {
            let answer = try await client.invoke(TLObject("messages.deleteHistory", fields))
            affected(answer)
            guard let offset = answer.object?.int("offset"), offset > 0 else { return }
        }
    }

    func deleteChat(_ params: [String: Any]) async throws -> [String: Any] {
        let (chat, peer) = try await resolve(params)
        let revoke = params["revoke"] as? Bool == true
        if revoke, Peer(chat)?.kind != .user { throw RequestError("for_everyone is only for a private chat") }
        if Peer(chat)?.kind == .channel, chats.chatKind(chat) == .channel {
            throw RequestError("A channel's posts are not yours to delete: leave the channel instead (leave_group).")
        }
        if params["check"] as? Bool == true { return ["chat": chat] }
        try await deleteHistory(chat, peer: peer, revoke: revoke, justClear: false)
        _ = try chats.write { try $0.deleteChat(chat, through: Date()) }
        return ["chat": chat, "deleted": true]
    }

    func clearChat(_ params: [String: Any]) async throws -> [String: Any] {
        let (chat, peer) = try await resolve(params)
        try await deleteHistory(chat, peer: peer, revoke: false, justClear: true)
        _ = try chats.write { try $0.clearChat(chat, through: Date()) }
        return ["chat": chat, "cleared": true]
    }
}

extension ChatStore {
    /// The chat's kind as stored (a supergroup is a `channel:` address of kind group).
    func chatKind(_ address: String) -> Chat.Kind? { (try? chat(address))?.kind }
}
