import Foundation
import TelegramStore

/// A stored chat message (MCP has a `Message` of its own).
typealias Message = TelegramStore.Message

extension Render {
    static func status(_ status: Message.Status?) -> JSON? {
        switch status {
        case .failed: "failed"
        case .pending: "sending"
        case .sent: "sent"
        case .delivered: "delivered"
        case .read: "read"
        case .played: "played"
        case nil: nil
        }
    }

    static func attachment(_ attachment: Attachment) -> JSON {
        .obj([
            ("type", .string(attachment.isVoiceNote ? "voice" : attachment.kind)),
            ("name", attachment.fileName.map { .string($0) }),
            ("mime", attachment.mimetype.map { .string($0) }),
            ("size", attachment.size.map { .int(Int64($0)) }),
            ("seconds", attachment.seconds.map { .int(Int64($0)) }),
            ("path", attachment.localPath.map { .string($0) }),
        ])
    }

    /// A message. `inChat` leaves out the chat (the caller names it once); `limit` cuts long texts.
    static func message(_ message: Message, inChat: Bool = false, limit: Int = 0) -> JSON {
        .obj([
            ("id", .string(message.id)),
            ("chat", inChat ? nil : .string(message.chat)),
            ("chat_name", inChat ? nil : .string(message.chatName)),
            ("date", date(message.date)),
            ("from", .string(message.isFromMe ? "me" : message.senderName)),
            ("from_peer", message.isFromMe || (inChat && Peer(message.chat)?.kind == .user) ? nil : .string(message.sender)),
            ("kind", message.kind == "text" ? nil : .string(message.kind)),
            ("text", message.text.flatMap { $0.isEmpty ? nil : .string(truncate($0, limit)) }),
            ("file", message.attachment.map(attachment)),
            ("location", message.latitude.flatMap { latitude in message.longitude.map { .array([.double(latitude), .double($0)]) } }),
            ("reply_to", message.quotedID.map { .string($0) }),
            ("status", message.isFromMe ? status(message.status) : nil),
            ("edited", message.isEdited ? .bool(true) : nil),
            ("deleted", message.isDeleted ? .bool(true) : nil),
            ("forwarded", message.isForwarded ? .bool(true) : nil),
            ("pinned", message.isPinned ? .bool(true) : nil),
            ("text_from", message.textSource.map { .string($0) }),
            ("view_once", message.isViewOnce ? .bool(true) : nil),
            ("disappears_at", message.expiresAt.map(date)),
            (
                "reactions",
                message.reactions.isEmpty
                    ? nil : .array(message.reactions.map { .obj([("emoji", .string($0.emoji)), ("from", .string($0.senderName))]) })
            ),
        ])
    }

    static func kind(_ kind: Chat.Kind) -> String {
        switch kind {
        case .direct: "direct"
        case .group: "group"
        case .channel: "channel"
        }
    }

    static func chat(_ chat: Chat, preview: Int = 120) -> JSON {
        .obj([
            ("chat", .string(chat.peer)),
            ("name", .string(chat.name)),
            ("kind", .string(kind(chat.kind))),
            ("unread", chat.unread > 0 ? .int(Int64(chat.unread)) : nil),
            ("last_message_at", chat.lastMessageAt.map(date)),
            ("archived", chat.isArchived ? .bool(true) : nil),
            ("pinned", chat.isPinned ? .bool(true) : nil),
            ("muted", (chat.mutedUntil.map { $0 > Date() } ?? false) ? .bool(true) : nil),
            (
                "last_message",
                chat.lastMessage.map { last in
                    .obj([
                        ("from", .string(last.isFromMe ? "me" : last.senderName)),
                        ("kind", last.kind == "text" ? nil : .string(last.kind)),
                        ("text", last.text.flatMap { $0.isEmpty ? nil : .string(shortPreview($0, preview)) }),
                    ])
                }
            ),
        ])
    }
}

extension JSON: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}
