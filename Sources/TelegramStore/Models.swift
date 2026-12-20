import Foundation

/// A conversation: one person, or a group.
public struct Chat: Sendable, Equatable {
    public enum Kind: Int, Sendable {
        /// A person (or a bot), a group (basic or supergroup), a channel (posts from its admins only).
        case direct = 0, group = 1, channel = 2
    }

    /// The chat's address: `user:<id>`, `chat:<id>` (a basic group) or `channel:<id>` (a channel or supergroup).
    public var peer: String
    public var kind: Kind
    /// The group's subject, or the person's name (saved name, else the name they chose, else the number).
    public var name: String
    public var lastMessageAt: Date?
    public var unread: Int
    public var isArchived: Bool
    public var isPinned: Bool
    public var mutedUntil: Date?
    /// The latest message, when asked for.
    public var lastMessage: Message?
}

public struct Reaction: Sendable, Equatable {
    public var sender: String
    public var senderName: String
    public var emoji: String
}

/// A message's attachment, as far as reading goes (the keys to fetch it stay in the database).
public struct Attachment: Sendable, Equatable {
    /// image, video, audio, document or sticker.
    public var kind: String
    public var mimetype: String?
    public var fileName: String?
    public var size: Int?
    public var seconds: Int?
    public var isVoiceNote: Bool
    /// Where the file is, once fetched.
    public var localPath: String?

    public init(
        kind: String, mimetype: String? = nil, fileName: String? = nil, size: Int? = nil, seconds: Int? = nil, isVoiceNote: Bool = false,
        localPath: String? = nil
    ) {
        self.kind = kind
        self.mimetype = mimetype
        self.fileName = fileName
        self.size = size
        self.seconds = seconds
        self.isVoiceNote = isVoiceNote
        self.localPath = localPath
    }
}

public struct Message: Sendable, Equatable {
    public enum Status: Int, Sendable {
        case failed = 0, pending = 1, sent = 2, delivered = 3, read = 4, played = 5
    }

    public var rowID: Int64
    public var chat: String
    public var chatName: String
    public var id: String
    public var sender: String
    public var senderName: String
    public var isFromMe: Bool
    public var date: Date
    /// text, image, video, audio, document, sticker, contact, location, poll, system.
    public var kind: String
    public var text: String?
    public var attachment: Attachment?
    public var quotedID: String?
    public var status: Status?
    public var isEdited: Bool
    public var isDeleted: Bool
    public var isForwarded: Bool
    public var isPinned: Bool
    public var latitude: Double?
    public var longitude: Double?
    public var reactions: [Reaction]
    /// Sent to be seen once: its content is only on the phone.
    public var isViewOnce = false
    /// When the chat's timer deletes it.
    public var expiresAt: Date?
    /// Where part of the text comes from when this Mac worked it out: `transcript`, `image` or `pdf`.
    public var textSource: String?
}

public struct Contact: Sendable, Equatable {
    public var peer: String
    /// The number with its country code, digits only.
    public var phone: String
    public var name: String
    /// The name saved for them (on the phone, or in Contacts).
    public var savedName: String?
    /// The name they chose for themselves.
    public var pushName: String?
    /// Their @username, without the @.
    public var username: String?
    public var lastMessageAt: Date?
    public var messageCount: Int
}

public struct GroupMember: Sendable, Equatable {
    public var peer: String
    public var name: String
    public var isAdmin: Bool
}

public struct Group: Sendable, Equatable {
    public var peer: String
    public var subject: String
    public var topic: String?
    public var owner: String?
    public var created: Date?
    public var isAnnouncement: Bool
    public var members: [GroupMember]
    /// The community this group belongs to.
    public var community: String?
    /// A community: its groups are in `communityGroups`.
    public var isCommunity = false
    /// The community's own announcement group.
    public var isCommunityAnnouncements = false
    /// For a community: its groups this account is in.
    public var communityGroups: [String] = []
}

/// A message to write into the store.
public struct MessageRecord: Sendable {
    public var chat: String
    public var id: String
    public var sender: String
    public var isFromMe: Bool
    public var date: Date
    public var kind: String
    public var text: String?
    public var quotedID: String?
    public var status: Message.Status?
    public var isForwarded = false
    public var isPinned = false
    public var latitude: Double?
    public var longitude: Double?
    public var attachment: Attachment?
    /// What the daemon needs to fetch the file (opaque here).
    public var mediaReference: Data?
    public var isViewOnce = false
    public var expiresAt: Date?

    public init(chat: String, id: String, sender: String, isFromMe: Bool, date: Date, kind: String, text: String? = nil) {
        self.chat = chat
        self.id = id
        self.sender = sender
        self.isFromMe = isFromMe
        self.date = date
        self.kind = kind
        self.text = text
    }
}

/// A poll with its results as Telegram last sent them.
public struct Poll: Sendable, Equatable {
    public struct Option: Sendable, Equatable {
        public var name: String
        /// Who picked it, when the poll is public and they are known.
        public var voters: [String]
        /// How many picked it.
        public var count: Int
    }

    public var chat: String
    public var id: String
    public var question: String
    /// How many options one person may pick; 0: any number.
    public var selectable: Int
    public var options: [Option]
    public var date: Date
    /// False until Telegram has sent the poll's results.
    public var canReadVotes: Bool
    /// Closed: no more votes.
    public var isClosed = false
}

/// A call that rang while this Mac was connected.
public struct CallRecord: Sendable, Equatable {
    public var id: String
    public var chat: String
    public var name: String
    public var date: Date
    public var isVideo: Bool
    public var group: String?
}

/// What to look for in messages.
public struct MessageQuery: Sendable {
    public var text: String?
    public var chat: String?
    public var sender: String?
    public var fromMe: Bool?
    public var after: Date?
    public var before: Date?
    /// Message kinds (`image`, `document`…); `media` is every kind with a file.
    public var kinds: [String] = []
    public var pinned = false
    public var groupsOnly: Bool?
    public var limit = 50
    public var offset = 0
    public var oldestFirst = false
    /// Also events (`system` messages: joined Telegram, calls, pins, group changes), which reading a chat shows
    /// but searches and counts leave out.
    public var includeEvents = false

    public init() {}
}

public struct StoreCounts: Sendable, Equatable {
    public var chats: Int
    public var messages: Int
    public var contacts: Int
    public var groups: Int
    public var oldest: Date?
    public var newest: Date?
}

/// A Telegram chat address as the tools and the store write it: `user:<id>`, `chat:<id>` or `channel:<id>`.
public struct Peer: Sendable, Hashable, CustomStringConvertible {
    public enum Kind: String, Sendable { case user, chat, channel }

    public var kind: Kind
    public var id: Int64

    public init(_ kind: Kind, _ id: Int64) {
        self.kind = kind
        self.id = id
    }

    /// From `user:42` (also Bot API style numbers: `42`, `-42` for a basic group, `-100…` for a channel).
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let colon = trimmed.firstIndex(of: ":") {
            guard let kind = Kind(rawValue: String(trimmed[..<colon])), let id = Int64(trimmed[trimmed.index(after: colon)...]), id > 0 else { return nil }
            self.init(kind, id)
            return
        }
        guard let number = Int64(trimmed), number < 0 else { return nil }
        if number <= -1_000_000_000_000 {
            self.init(.channel, -number - 1_000_000_000_000)
        } else {
            self.init(.chat, -number)
        }
    }

    public var description: String { "\(kind.rawValue):\(id)" }
}
