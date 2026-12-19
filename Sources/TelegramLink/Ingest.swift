import Foundation
import MTProto
import TelegramStore

/// Files what Telegram sends (users, chats, messages, updates) into the chat store, and keeps the access hashes.
struct Ingest {
    let chats: ChatStore
    let session: SessionStore
    /// The account's own address (`user:<id>`).
    let own: String

    // MARK: Addresses

    static func address(_ peer: TLObject?) -> String? {
        guard let peer else { return nil }
        switch peer.name {
        case "peerUser": return peer.long("user_id").map { "user:\($0)" }
        case "peerChat": return peer.long("chat_id").map { "chat:\($0)" }
        case "peerChannel": return peer.long("channel_id").map { "channel:\($0)" }
        default: return nil
        }
    }

    /// The `InputPeer` for an address; nil when the access hash is not known yet.
    func inputPeer(_ address: String) -> TLObject? {
        if address == own { return TLObject("inputPeerSelf") }
        guard let peer = Peer(address) else { return nil }
        switch peer.kind {
        case .chat: return TLObject("inputPeerChat", ["chat_id": .long(peer.id)])
        case .user:
            guard let hash = session.accessHash(address) else { return nil }
            return TLObject("inputPeerUser", ["user_id": .long(peer.id), "access_hash": .long(hash)])
        case .channel:
            guard let hash = session.accessHash(address) else { return nil }
            return TLObject("inputPeerChannel", ["channel_id": .long(peer.id), "access_hash": .long(hash)])
        }
    }

    func inputUser(_ address: String) -> TLObject? {
        if address == own { return TLObject("inputUserSelf") }
        guard let peer = Peer(address), peer.kind == .user, let hash = session.accessHash(address) else { return nil }
        return TLObject("inputUser", ["user_id": .long(peer.id), "access_hash": .long(hash)])
    }

    func inputChannel(_ address: String) -> TLObject? {
        guard let peer = Peer(address), peer.kind == .channel, let hash = session.accessHash(address) else { return nil }
        return TLObject("inputChannel", ["channel_id": .long(peer.id), "access_hash": .long(hash)])
    }

    // MARK: Users and chats

    static func name(_ user: TLObject) -> String {
        [user.string("first_name"), user.string("last_name")].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
    }

    /// Users and chats that came with an answer or an update.
    func entities(users: [TLObject], chats chatList: [TLObject]) throws {
        try chats.write { db in
            for user in users where user.name == "user" {
                guard let id = user.long("id") else { continue }
                let address = "user:\(id)"
                // A "min" user carries a hash that only works in the context it came with: keep a full one.
                if let hash = user.long("access_hash"), !user.flag("min") || session.accessHash(address) == nil { session.setAccessHash(address, hash) }
                let name = Ingest.name(user)
                let username = user.string("username") ?? user.objects("usernames").first(where: { $0.flag("active") })?.string("username")
                try db.upsertContact(
                    address, savedName: user.flag("contact") && !name.isEmpty ? name : nil, pushName: name.isEmpty ? nil : name, username: username,
                    phone: user.string("phone"))
                if user.flag("deleted") { try db.upsertContact(address, pushName: "Deleted account") }
            }
            for chat in chatList {
                guard let id = chat.long("id") else { continue }
                switch chat.name {
                case "chat", "chatForbidden":
                    let address = "chat:\(id)"
                    let title = chat.string("title") ?? ""
                    try db.saveGroup(
                        address, subject: title, topic: nil, owner: chat.flag("creator") ? own : nil,
                        created: chat.int("date").map { Date(timeIntervalSince1970: TimeInterval($0)) }, isAnnouncement: false, members: nil)
                    try db.upsertChat(address, kind: .group, name: title)
                case "channel", "channelForbidden":
                    let address = "channel:\(id)"
                    if let hash = chat.long("access_hash"), !chat.flag("min") || session.accessHash(address) == nil { session.setAccessHash(address, hash) }
                    let title = chat.string("title") ?? ""
                    let broadcast = chat.flag("broadcast")
                    try db.upsertChat(address, kind: broadcast ? .channel : .group, name: title)
                    if !broadcast {
                        let rights = chat.object("default_banned_rights")
                        try db.saveGroup(
                            address, subject: title, topic: nil, owner: chat.flag("creator") ? own : nil,
                            created: chat.int("date").map { Date(timeIntervalSince1970: TimeInterval($0)) },
                            isAnnouncement: rights?.flag("send_messages") ?? false, members: nil)
                    }
                    try db.upsertContact(address, pushName: title.isEmpty ? nil : title, username: chat.string("username"))
                default: break
                }
            }
        }
    }

    // MARK: Messages

    /// A message's record, or nil for `messageEmpty`.
    func record(_ message: TLObject) -> (record: MessageRecord, reactions: [(sender: String, emoji: String)]?, poll: TLObject?)? {
        guard message.name == "message" || message.name == "messageService", let id = message.int("id"),
            let chat = Ingest.address(message.object("peer_id"))
        else { return nil }
        let out = message.flag("out")
        // In a private chat the sender is the other person unless it is our own message; a channel post comes from the channel.
        let sender = out ? own : (Ingest.address(message.object("from_id")) ?? chat)
        let date = Date(timeIntervalSince1970: TimeInterval(message.int("date") ?? 0))
        var record = MessageRecord(chat: chat, id: String(id), sender: sender, isFromMe: out, date: date, kind: "text", text: nil)
        record.quotedID = message.object("reply_to")?.int("reply_to_msg_id").map(String.init)
        record.isForwarded = message.object("fwd_from") != nil
        record.isPinned = message.flag("pinned")
        if let ttl = message.int("ttl_period"), ttl > 0 { record.expiresAt = date.addingTimeInterval(TimeInterval(ttl)) }
        if out { record.status = .sent }
        var poll: TLObject?
        if message.name == "messageService" {
            record.kind = "system"
            record.text = Ingest.describe(action: message.object("action"))
        } else {
            let text = message.string("message") ?? ""
            record.text = text.isEmpty ? nil : text
            if let media = message.object("media") { poll = apply(media: media, to: &record) }
        }
        let reactions = message.object("reactions").map(Ingest.reactions)
        return (record, reactions, poll)
    }

    static func reactions(_ container: TLObject) -> [(sender: String, emoji: String)] {
        let recent = container.objects("recent_reactions").compactMap { reaction -> (String, String)? in
            guard let sender = address(reaction.object("peer_id")), let emoji = emoji(reaction.object("reaction")) else { return nil }
            return (sender, emoji)
        }
        if !recent.isEmpty { return recent }
        // Counts only (a channel, or a large group): one entry per reaction and count.
        var out: [(String, String)] = []
        for result in container.objects("results") {
            guard let emoji = emoji(result.object("reaction")) else { continue }
            for index in 0..<min(Int(result.int("count") ?? 0), 50) { out.append(("anonymous:\(emoji):\(index)", emoji)) }
        }
        return out
    }

    static func emoji(_ reaction: TLObject?) -> String? {
        switch reaction?.name {
        case "reactionEmoji": reaction?.string("emoticon")
        case "reactionCustomEmoji": "⭐️"
        case "reactionPaid": "⭐"
        default: nil
        }
    }

    /// Fills the record from the message's media; returns the poll, if it is one.
    func apply(media: TLObject, to record: inout MessageRecord) -> TLObject? {
        switch media.name {
        case "messageMediaPhoto":
            guard let photo = media.object("photo"), photo.name == "photo" else {
                record.kind = "image"
                record.isViewOnce = media.int("ttl_seconds") != nil
                return nil
            }
            record.kind = "image"
            let best = Ingest.largestSize(photo.objects("sizes"))
            record.attachment = Attachment(kind: "image", mimetype: "image/jpeg", size: best?.size)
            record.mediaReference = Ingest.reference(
                ["t": "photo", "id": photo.long("id") ?? 0, "hash": photo.long("access_hash") ?? 0, "ref": (photo.bytes("file_reference") ?? Data()).base64EncodedString(),
                 "thumb": best?.type ?? "y", "dc": Int(photo.int("dc_id") ?? 0), "size": best?.size ?? 0])
            record.isViewOnce = media.int("ttl_seconds") != nil
        case "messageMediaDocument":
            guard let document = media.object("document"), document.name == "document" else {
                record.kind = "document"
                return nil
            }
            let mime = document.string("mime_type") ?? "application/octet-stream"
            var name: String?
            var seconds: Int?
            var kind = "document"
            var voice = media.flag("voice")
            for attribute in document.objects("attributes") {
                switch attribute.name {
                case "documentAttributeFilename": name = attribute.string("file_name")
                case "documentAttributeAudio":
                    seconds = attribute.int("duration").map(Int.init)
                    voice = voice || attribute.flag("voice")
                    kind = "audio"
                case "documentAttributeVideo":
                    seconds = attribute.double("duration").map { Int($0.rounded()) }
                    kind = "video"
                case "documentAttributeSticker": kind = "sticker"
                case "documentAttributeAnimated": kind = "video"
                default: break
                }
            }
            if kind == "document", mime.hasPrefix("image/") { kind = "image" }
            record.kind = kind
            let size = document.long("size").map(Int.init)
            record.attachment = Attachment(kind: kind, mimetype: mime, fileName: name, size: size, seconds: seconds, isVoiceNote: voice)
            record.mediaReference = Ingest.reference(
                ["t": "doc", "id": document.long("id") ?? 0, "hash": document.long("access_hash") ?? 0,
                 "ref": (document.bytes("file_reference") ?? Data()).base64EncodedString(), "dc": Int(document.int("dc_id") ?? 0), "size": size ?? 0])
            record.isViewOnce = media.int("ttl_seconds") != nil
        case "messageMediaGeo", "messageMediaGeoLive", "messageMediaVenue":
            record.kind = "location"
            if let geo = media.object("geo"), geo.name == "geoPoint" {
                record.latitude = geo.double("lat")
                record.longitude = geo.double("long")
            }
            if media.name == "messageMediaVenue" {
                record.text = [media.string("title"), media.string("address")].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ", ")
            }
        case "messageMediaContact":
            record.kind = "contact"
            let name = [media.string("first_name"), media.string("last_name")].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
            let phone = media.string("phone_number") ?? ""
            record.text = [name, phone.isEmpty ? nil : (phone.hasPrefix("+") ? phone : "+" + phone)].compactMap { $0?.isEmpty == false ? $0 : nil }
                .joined(separator: " ")
        case "messageMediaPoll":
            guard let poll = media.object("poll") else { return nil }
            record.kind = "poll"
            let question = poll.object("question")?.string("text") ?? ""
            let answers = poll.objects("answers").map { $0.object("text")?.string("text") ?? "" }
            record.text = ([question] + answers.map { "• " + $0 }).joined(separator: "\n")
            return media
        case "messageMediaDice":
            record.text = (media.string("emoticon") ?? "🎲") + " \(media.int("value") ?? 0)"
        case "messageMediaWebPage":
            break  // The link is in the text.
        default:
            if record.text == nil { record.text = "(\(media.shortName.dropFirst("messageMedia".count)))" }
        }
        return nil
    }

    static func largestSize(_ sizes: [TLObject]) -> (type: String, size: Int)? {
        var best: (String, Int)?
        for size in sizes {
            guard let type = size.string("type") else { continue }
            let bytes: Int
            switch size.name {
            case "photoSize": bytes = Int(size.int("size") ?? 0)
            case "photoSizeProgressive": bytes = Int(size.vector("sizes").last?.int ?? 0)
            default: continue
            }
            if best == nil || bytes > best!.1 { best = (type, bytes) }
        }
        return best.map { (type: $0.0, size: $0.1) }
    }

    static func reference(_ fields: [String: Any]) -> Data? { try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) }

    /// What a service message says, in English.
    static func describe(action: TLObject?) -> String {
        guard let action else { return "" }
        switch action.name {
        case "messageActionChatCreate": return "created the group “\(action.string("title") ?? "")”"
        case "messageActionChannelCreate": return "created the channel “\(action.string("title") ?? "")”"
        case "messageActionChatEditTitle": return "changed the name to “\(action.string("title") ?? "")”"
        case "messageActionChatEditPhoto": return "changed the group picture"
        case "messageActionChatDeletePhoto": return "removed the group picture"
        case "messageActionChatAddUser": return "added \(action.vector("users").count) member(s)"
        case "messageActionChatDeleteUser": return "removed a member"
        case "messageActionChatJoinedByLink", "messageActionChatJoinedByRequest": return "joined by link"
        case "messageActionPinMessage": return "pinned a message"
        case "messageActionChatMigrateTo": return "upgraded the group"
        case "messageActionPhoneCall": return action.flag("video") ? "video call" : "call"
        case "messageActionScreenshotTaken": return "took a screenshot"
        case "messageActionHistoryClear": return "cleared the history"
        case "messageActionContactSignUp": return "joined Telegram"
        case "messageActionSetMessagesTTL": return "changed the auto-delete timer"
        default: return String(action.name.dropFirst("messageAction".count))
        }
    }

    /// Stores messages; `live` ones count as unread. Returns how many were new.
    @discardableResult
    func messages(_ list: [TLObject], live: Bool) throws -> Int {
        var added = 0
        try chats.write { db in
            for message in list {
                guard let (record, reactions, poll) = record(message) else { continue }
                if try db.saveMessage(record, live: live) { added += 1 }
                if let reactions { try db.setReactions(chat: record.chat, messageID: record.id, reactions, date: record.date) }
                if let poll { try savePoll(poll, chat: record.chat, id: record.id, db) }
            }
        }
        return added
    }

    func savePoll(_ media: TLObject, chat: String, id: String, _ db: ChatStore.Writer) throws {
        guard let poll = media.object("poll") else { return }
        let answers = poll.objects("answers")
        let options = answers.map { $0.object("text")?.string("text") ?? "" }
        let counts = Ingest.counts(media.object("results"), answers: answers)
        try db.savePoll(chat: chat, id: id, selectable: poll.flag("multiple_choice") ? 0 : 1, options: options, counts: counts, closed: poll.flag("closed"))
        if let pollID = poll.long("id") { session.savePoll(pollID, chat: chat, message: id) }
    }

    static func counts(_ results: TLObject?, answers: [TLObject]) -> [Int]? {
        guard let results, results.fields["results"] != nil else { return nil }
        let byOption = Dictionary(
            results.objects("results").compactMap { voters in voters.bytes("option").map { ($0, Int(voters.int("voters") ?? 0)) } },
            uniquingKeysWith: { first, _ in first })
        return answers.map { byOption[$0.bytes("option") ?? Data()] ?? 0 }
    }

    /// An edited message: its new text (and media).
    func edited(_ message: TLObject) throws {
        guard let (record, reactions, poll) = record(message) else { return }
        try chats.write { db in
            if try db.saveMessage(record) == false { try db.applyEdit(chat: record.chat, id: record.id, text: record.text) }
            if let reactions { try db.setReactions(chat: record.chat, messageID: record.id, reactions, date: record.date) }
            if let poll { try savePoll(poll, chat: record.chat, id: record.id, db) }
        }
    }

    // MARK: Dialogs

    /// One page of `messages.getDialogs`: chats with their state and last message.
    func dialogs(_ answer: TLObject) throws {
        try entities(users: answer.objects("users"), chats: answer.objects("chats"))
        try messages(answer.objects("messages"), live: false)
        try chats.write { db in
            for dialog in answer.objects("dialogs") where dialog.name == "dialog" {
                guard let address = Ingest.address(dialog.object("peer")) else { continue }
                let mute = dialog.object("notify_settings")?.int("mute_until").flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
                try db.upsertChat(address, archived: dialog.int("folder_id") == 1, pinned: dialog.flag("pinned"), mutedUntil: .some(mute))
                let unread = Int(dialog.int("unread_count") ?? 0)
                try db.setUnread(chat: address, dialog.flag("unread_mark") ? max(unread, 1) : unread)
                if let outbox = dialog.int("read_outbox_max_id") { try db.readOutbox(chat: address, through: Int(outbox)) }
                if let pts = dialog.int("pts"), Peer(address)?.kind == .channel, session.channelPts(address) == nil { session.setChannelPts(address, pts) }
            }
        }
    }

    // MARK: Updates

    /// Effects of one update on the store.
    func update(_ update: TLObject) throws {
        switch update.name {
        case "updateNewMessage", "updateNewChannelMessage", "updateNewScheduledMessage":
            if let message = update.object("message") { try messages([message], live: true) }
        case "updateEditMessage", "updateEditChannelMessage":
            if let message = update.object("message") { try edited(message) }
        case "updateDeleteMessages":
            try chats.write { try $0.deleteMessages(ids: update.vector("messages").compactMap(\.int).map(String.init)) }
        case "updateDeleteChannelMessages":
            guard let channel = update.long("channel_id") else { return }
            try chats.write { try $0.deleteMessages(ids: update.vector("messages").compactMap(\.int).map(String.init), in: "channel:\(channel)") }
        case "updateReadHistoryInbox":
            guard let address = Ingest.address(update.object("peer")) else { return }
            try chats.write { try $0.setUnread(chat: address, Int(update.int("still_unread_count") ?? 0)) }
        case "updateReadChannelInbox":
            guard let channel = update.long("channel_id") else { return }
            try chats.write { try $0.setUnread(chat: "channel:\(channel)", Int(update.int("still_unread_count") ?? 0)) }
        case "updateReadHistoryOutbox":
            guard let address = Ingest.address(update.object("peer")), let maxID = update.int("max_id") else { return }
            try chats.write { try $0.readOutbox(chat: address, through: Int(maxID)) }
        case "updateReadChannelOutbox":
            guard let channel = update.long("channel_id"), let maxID = update.int("max_id") else { return }
            try chats.write { try $0.readOutbox(chat: "channel:\(channel)", through: Int(maxID)) }
        case "updateMessageReactions":
            guard let address = Ingest.address(update.object("peer")), let id = update.int("msg_id"), let reactions = update.object("reactions") else { return }
            try chats.write { try $0.setReactions(chat: address, messageID: String(id), Ingest.reactions(reactions), date: Date()) }
        case "updateMessagePoll":
            guard let pollID = update.long("poll_id"), let target = session.poll(pollID), let results = update.object("results") else { return }
            let answers = update.object("poll")?.objects("answers") ?? []
            guard let counts = Ingest.counts(results, answers: answers), !counts.isEmpty else { return }
            try chats.write {
                try $0.savePollResults(chat: target.chat, id: target.message, counts: counts, closed: update.object("poll")?.flag("closed") ?? false)
            }
        case "updatePinnedMessages", "updatePinnedChannelMessages":
            let address = update.long("channel_id").map { "channel:\($0)" } ?? Ingest.address(update.object("peer"))
            guard let address else { return }
            let pinned = update.flag("pinned")
            try chats.write { db in
                for id in update.vector("messages").compactMap(\.int) { try db.setPinned(chat: address, id: String(id), pinned) }
            }
        case "updateDialogPinned":
            guard let address = Ingest.address(update.object("peer")?.object("peer")) else { return }
            try chats.write { try $0.setChatFlags(address, pinned: update.flag("pinned")) }
        case "updateFolderPeers":
            try chats.write { db in
                for folderPeer in update.objects("folder_peers") {
                    guard let address = Ingest.address(folderPeer.object("peer")) else { continue }
                    try db.setChatFlags(address, archived: folderPeer.int("folder_id") == 1)
                }
            }
        case "updateNotifySettings":
            guard let notify = update.object("peer"), notify.name == "notifyPeer", let address = Ingest.address(notify.object("peer")) else { return }
            let mute = update.object("notify_settings")?.int("mute_until").flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
            try chats.write { try $0.setChatFlags(address, mutedUntil: .some(mute)) }
        case "updateDialogUnreadMark":
            guard let address = Ingest.address(update.object("peer")?.object("peer")) else { return }
            try chats.write { try $0.markRead(chat: address, !update.flag("unread"), ifNothingAfter: Date()) }
        case "updateUserName":
            guard let id = update.long("user_id") else { return }
            let name = [update.string("first_name"), update.string("last_name")].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ")
            let username = update.objects("usernames").first(where: { $0.flag("active") })?.string("username")
            try chats.write { try $0.upsertContact("user:\(id)", pushName: name.isEmpty ? nil : name, username: username) }
        case "updateUserPhone":
            guard let id = update.long("user_id") else { return }
            try chats.write { try $0.upsertContact("user:\(id)", phone: update.string("phone")) }
        case "updateChatParticipants":
            guard let participants = update.object("participants"), participants.name == "chatParticipants", let chat = participants.long("chat_id") else { return }
            try members(of: "chat:\(chat)", participants.objects("participants"))
        default:
            break
        }
    }

    /// A basic group's members, from `chatParticipants`.
    func members(of group: String, _ participants: [TLObject]) throws {
        let list: [(peer: String, isAdmin: Bool)] = participants.compactMap { participant in
            guard let id = participant.long("user_id") else { return nil }
            return ("user:\(id)", participant.name != "chatParticipant")
        }
        let current = try chats.group(group)
        try chats.write { db in
            try db.saveGroup(group, subject: current?.subject ?? "", topic: current?.topic, owner: current?.owner, created: current?.created,
                isAnnouncement: current?.isAnnouncement ?? false, members: list)
        }
    }

    /// A message the server confirmed with `updateShortSentMessage`: stored from what was sent.
    func sent(_ answer: TLObject, chat: String, text: String?, quoted: String?) throws -> String? {
        guard let id = answer.int("id") else { return nil }
        var record = MessageRecord(
            chat: chat, id: String(id), sender: own, isFromMe: true, date: Date(timeIntervalSince1970: TimeInterval(answer.int("date") ?? 0)), kind: "text",
            text: text)
        record.quotedID = quoted
        record.status = .sent
        if let media = answer.object("media") { _ = apply(media: media, to: &record) }
        try chats.write { _ = try $0.saveMessage(record) }
        return String(id)
    }
}
